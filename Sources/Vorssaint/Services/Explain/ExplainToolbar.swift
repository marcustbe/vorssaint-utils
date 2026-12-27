// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// The recording time with pauses taken out, shared by everything that
/// stamps a moment of an Explain recording (frames, clicks, places), so they
/// stay in step with the voice file, which skips the paused stretches too.
final class ExplainClock: @unchecked Sendable {
    private let lock = NSLock()
    private let start: TimeInterval
    private var pausedTotal: TimeInterval = 0
    private var pausedAt: TimeInterval?

    init(start: TimeInterval) {
        self.start = start
    }

    var isPaused: Bool { lock.withLock { pausedAt != nil } }

    func pause(at uptime: TimeInterval) {
        lock.withLock { if pausedAt == nil { pausedAt = uptime } }
    }

    func resume(at uptime: TimeInterval) {
        lock.withLock {
            guard let pausedAt else { return }
            pausedTotal += max(0, uptime - pausedAt)
            self.pausedAt = nil
        }
    }

    /// Recording time at `uptime`, or nil while paused (nothing is noted then).
    func time(at uptime: TimeInterval) -> TimeInterval? {
        lock.withLock {
            guard pausedAt == nil else { return nil }
            return max(0, uptime - start - pausedTotal)
        }
    }

    /// Recording time so far; holds still while paused.
    func elapsed(at uptime: TimeInterval) -> TimeInterval {
        lock.withLock { max(0, (pausedAt ?? uptime) - start - pausedTotal) }
    }
}

/// The small bar that floats at the bottom of the screen while Explain
/// records (after Loom's control bar): stop with the running time, pause,
/// pen, start over and throw away. It is left out of the frames, never takes
/// the keyboard or comes forward, so the paste at the end still lands in
/// the app you were in. Drag it by its grip. Plain AppKit views: SwiftUI
/// buttons in a panel that is never key dropped clicks after the first few.
@MainActor
final class ExplainToolbar {
    enum Action { case stop, pause, pen, restart, discard }

    @MainActor
    final class Model {
        var elapsed: TimeInterval = 0 { didSet { if elapsed != oldValue { onChange?() } } }
        var isPaused = false { didSet { if isPaused != oldValue { onChange?() } } }
        var isPenOn = false { didSet { if isPenOn != oldValue { onChange?() } } }
        var canDraw = true { didSet { if canDraw != oldValue { onChange?() } } }
        /// After stop, while the voice is turned into text.
        var isSaving = false { didSet { if isSaving != oldValue { onChange?() } } }
        /// Time left in the last minute before the length limit, else nil.
        var remaining: TimeInterval? {
            didSet { if remaining.map(Int.init) != oldValue.map(Int.init) { onChange?() } }
        }
        /// Set when the mic has sent only silence so far ("No sound from Booth Mic").
        var micWarning: String? { didSet { if micWarning != oldValue { onChange?() } } }
        /// The throw-away button waiting for its second click.
        var confirming: Action? { didSet { if confirming != oldValue { onChange?() } } }
        fileprivate var onChange: (() -> Void)?
    }

    var onAction: ((Action) -> Void)?
    var windowNumber: Int? { panel?.windowNumber }
    /// Where the bar is on screen (Cocoa coordinates), nil while hidden.
    var frame: NSRect? { panel?.isVisible == true ? panel?.frame : nil }
    let model = Model()

    /// The headless probe puts the bar below the desktop picture.
    static var probeLevel: NSWindow.Level?
    private static let bottomGap: CGFloat = 28
    private static let height: CGFloat = 48
    private static let inset: CGFloat = 6

    private var panel: NSPanel?
    private var confirmTimer: Timer?
    private var stopButton: BarButton?
    private var pauseButton: BarButton?
    private var penButton: BarButton?
    private var restartButton: BarButton?
    private var discardButton: BarButton?

    init() {
        model.onChange = { [weak self] in self?.refresh() }
    }

    func show() {
        model.elapsed = 0
        model.isPaused = false
        model.isPenOn = false
        model.isSaving = false
        model.remaining = nil
        model.confirming = nil
        let panel = self.panel ?? makePanel()
        self.panel = panel
        refresh()
        let size = panel.frame.size
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens.first
        if let visible = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: (visible.midX - size.width / 2).rounded(),
                                         y: visible.minY + Self.bottomGap))
        }
        panel.orderFrontRegardless()
    }

    /// Moves the bar along when the pointer goes to another screen, to the
    /// same spot there. Waits while a button is held, so it never leaves
    /// during its own drag, a pen stroke or a window being carried over.
    func follow(pointer: NSPoint, buttonsHeld: Bool) {
        guard !buttonsHeld, let panel, panel.isVisible else { return }
        let screens = NSScreen.screens
        let middle = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        guard let target = screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }),
              !NSMouseInRect(middle, target.frame, false) else { return }
        if let current = screens.first(where: { NSMouseInRect(middle, $0.frame, false) }) {
            panel.setFrameOrigin(ExplainSupport.barOrigin(bar: panel.frame, from: current.visibleFrame,
                                                          to: target.visibleFrame))
        } else {
            // Its screen was unplugged.
            let visible = target.visibleFrame
            panel.setFrameOrigin(NSPoint(x: (visible.midX - panel.frame.width / 2).rounded(),
                                         y: visible.minY + Self.bottomGap))
        }
    }

    func hide() {
        confirmTimer?.invalidate()
        confirmTimer = nil
        model.confirming = nil
        panel?.orderOut(nil)
    }

    /// Throw away takes a second click within three seconds (the button
    /// turns into a red "Delete"), so one stray click never loses a recording.
    private func tapped(_ action: Action) {
        switch action {
        case .discard:
            if model.confirming == action {
                clearConfirm()
                onAction?(action)
            } else {
                model.confirming = action
                confirmTimer?.invalidate()
                let timer = Timer(timeInterval: 3, repeats: false) { _ in
                    MainActor.assumeIsolated { [weak self] in self?.clearConfirm() }
                }
                RunLoop.main.add(timer, forMode: .common)
                confirmTimer = timer
            }
        default:
            clearConfirm()
            onAction?(action)
        }
    }

    private func clearConfirm() {
        confirmTimer?.invalidate()
        confirmTimer = nil
        model.confirming = nil
    }

    private func refresh() {
        stopButton?.title = model.isSaving ? "Saving"
            : model.remaining.map { Self.clock($0.rounded(.up)) + " left" } ?? Self.clock(model.elapsed)
        if !model.isSaving, model.remaining == nil, model.micWarning != nil {
            stopButton?.title = Self.clock(model.elapsed) + " · No mic sound"
        }
        stopButton?.toolTip = model.micWarning.map { "\($0) Stop and send (⌘⇧6)" } ?? "Stop and send (⌘⇧6)"
        stopButton?.dimmedTitle = model.isPaused || model.isSaving
        stopButton?.isBusy = model.isSaving
        stopButton?.isEnabled = !model.isSaving
        pauseButton?.isEnabled = !model.isSaving
        restartButton?.isEnabled = !model.isSaving
        discardButton?.isEnabled = !model.isSaving
        pauseButton?.symbol = model.isPaused ? "play.fill" : "pause.fill"
        pauseButton?.toolTip = model.isPaused ? "Resume" : "Pause"
        penButton?.style = model.isPenOn ? .selected : .plain
        penButton?.isEnabled = model.canDraw && !model.isPaused && !model.isSaving
        let confirmingDiscard = model.confirming == .discard
        discardButton?.style = confirmingDiscard ? .warning : .plain
        discardButton?.label = confirmingDiscard ? "Delete" : nil
        discardButton?.toolTip = confirmingDiscard ? "Click again to throw the recording away" : "Throw away"
        fitPanel()
    }

    /// Keeps the bar's middle in place when a button grows ("Delete").
    private func fitPanel() {
        guard let panel, let row = panel.contentView.flatMap(Self.stack(in:)) else { return }
        row.layoutSubtreeIfNeeded()
        let width = row.fittingSize.width
        guard abs(width - panel.frame.width) > 0.5 else { return }
        let frame = NSRect(x: (panel.frame.midX - width / 2).rounded(), y: panel.frame.minY,
                           width: width, height: panel.frame.height)
        panel.setFrame(frame, display: true)
    }

    private static func stack(in view: NSView) -> NSStackView? {
        if let stack = view as? NSStackView { return stack }
        for child in view.subviews { if let stack = stack(in: child) { return stack } }
        return nil
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds)
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    private func makePanel() -> NSPanel {
        let side = Self.height - Self.inset * 2
        let stop = BarButton(kind: .stop, side: side) { [weak self] in self?.tapped(.stop) }
        stop.toolTip = "Stop and send (⌘⇧6)"
        let pause = BarButton(kind: .icon("pause.fill"), side: side) { [weak self] in self?.tapped(.pause) }
        let pen = BarButton(kind: .icon("pencil.and.scribble"), side: side) { [weak self] in self?.tapped(.pen) }
        pen.toolTip = "Draw on the screen (\(ExplainPenKey.toggleShortcut), or hold the pen key)"
        let restart = BarButton(kind: .icon("arrow.counterclockwise"), side: side) { [weak self] in self?.tapped(.restart) }
        restart.toolTip = "Start over"
        let discard = BarButton(kind: .icon("trash"), side: side) { [weak self] in self?.tapped(.discard) }
        (stopButton, pauseButton, penButton, restartButton, discardButton) = (stop, pause, pen, restart, discard)

        let grip = GripView()
        grip.toolTip = "Drag to move"
        let row = NSStackView(views: [grip, stop, Divider(), pause, pen, Divider(), restart, discard])
        row.orientation = .horizontal
        row.spacing = 2
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: Self.inset, left: Self.inset, bottom: Self.inset, right: Self.inset)
        row.setCustomSpacing(4, after: grip)
        row.translatesAutoresizingMaskIntoConstraints = false
        stop.title = Self.clock(0)
        let width = row.fittingSize.width

        let frame = NSRect(x: 0, y: 0, width: width, height: Self.height)
        let panel = BarPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // Above the pen's ink panels, so it still takes clicks while drawing.
        panel.level = Self.probeLevel ?? .screenSaver
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let background: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: frame)
            glass.cornerRadius = Self.height / 2
            let content = NSView(frame: frame)
            glass.contentView = content
            content.addSubview(row)
            background = glass
            pin(row, to: content)
        } else {
            let effect = NSVisualEffectView(frame: frame)
            effect.material = .hudWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = Self.height / 2
            effect.layer?.cornerCurve = .continuous
            effect.layer?.masksToBounds = true
            effect.addSubview(row)
            background = effect
            pin(row, to: effect)
        }
        panel.contentView = background
        panel.setContentSize(frame.size)
        return panel
    }

    private func pin(_ row: NSView, to parent: NSView) {
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            row.topAnchor.constraint(equalTo: parent.topAnchor),
            row.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
        ])
    }

    /// Takes clicks without coming forward or taking the keyboard.
    private final class BarPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }
}

/// One round button of the bar: an SF Symbol, or the red stop dot with the
/// running time. Hover and press fills as on Vorssaint's other panels.
private final class BarButton: NSView {
    enum Kind { case icon(String), stop }
    enum Style { case plain, selected, warning }

    var symbol: String = "" { didSet { if symbol != oldValue { needsDisplay = true } } }
    var title: String = "" {
        didSet {
            guard title != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var dimmedTitle = false { didSet { if dimmedTitle != oldValue { needsDisplay = true } } }
    var style: Style = .plain { didSet { if style != oldValue { needsDisplay = true } } }
    var isEnabled = true { didSet { if isEnabled != oldValue { needsDisplay = true } } }
    /// Text beside the icon ("Delete"); widens the button.
    var label: String? {
        didSet {
            guard label != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    /// The stop button's dot turns into a spinning arc while saving.
    var isBusy = false {
        didSet {
            guard isBusy != oldValue else { return }
            spinTimer?.invalidate()
            spinTimer = nil
            if isBusy {
                let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.spin = (self.spin + 6).truncatingRemainder(dividingBy: 360)
                        self.needsDisplay = true
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                spinTimer = timer
            }
            needsDisplay = true
        }
    }
    private var spinTimer: Timer?
    private var spin: CGFloat = 0

    private let kind: Kind
    private let side: CGFloat
    private let action: () -> Void
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }

    private static let titleFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
    private static let labelFont = NSFont.systemFont(ofSize: 13, weight: .semibold)

    init(kind: Kind, side: CGFloat, action: @escaping () -> Void) {
        self.kind = kind
        self.side = side
        self.action = action
        if case .icon(let name) = kind { symbol = name }
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        switch kind {
        case .icon:
            guard let label else { return NSSize(width: side, height: side) }
            let text = (label as NSString).size(withAttributes: [.font: Self.labelFont]).width
            return NSSize(width: (12 + 16 + 5 + text + 14).rounded(.up), height: side)
        case .stop:
            // Width for "00:00" so the bar never changes size as time runs;
            // wider only for a longer title ("0:04 · No mic sound").
            let clock = ("00:00" as NSString).size(withAttributes: [.font: Self.titleFont]).width
            let text = max(clock, (title as NSString).size(withAttributes: [.font: Self.titleFont]).width)
            return NSSize(width: (6 + 24 + 7 + text + 12).rounded(.up), height: side)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressed = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled else { return }
        pressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { action() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let red = ExplainPointerHalo.ringColor
        switch style {
        case .selected:
            NSColor.controlAccentColor.setFill()
            shape.fill()
        case .warning:
            red.setFill()
            shape.fill()
        case .plain:
            break
        }
        if isEnabled, pressed || hovering {
            let amount: CGFloat = pressed ? (dark ? 0.24 : 0.16) : (dark ? 0.10 : 0.07)
            (dark ? NSColor.white : NSColor.black).withAlphaComponent(amount).setFill()
            shape.fill()
        }

        switch kind {
        case .stop:
            let dot = NSRect(x: 6, y: (bounds.height - 24) / 2, width: 24, height: 24)
            if isBusy {
                let arc = NSBezierPath()
                arc.appendArc(withCenter: NSPoint(x: dot.midX, y: dot.midY), radius: 8.5,
                              startAngle: -spin, endAngle: -spin + 270)
                arc.lineWidth = 2.5
                arc.lineCapStyle = .round
                NSColor.secondaryLabelColor.setStroke()
                arc.stroke()
            } else {
                red.setFill()
                NSBezierPath(ovalIn: dot).fill()
                NSColor.white.setFill()
                NSBezierPath(roundedRect: dot.insetBy(dx: 7.5, dy: 7.5), xRadius: 2, yRadius: 2).fill()
            }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: Self.titleFont,
                .foregroundColor: dimmedTitle ? NSColor.secondaryLabelColor : NSColor.labelColor,
            ]
            let text = title as NSString
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: dot.maxX + 7, y: ((bounds.height - size.height) / 2).rounded()),
                      withAttributes: attributes)
        case .icon:
            let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: toolTip)?
                .withSymbolConfiguration(configuration) else { return }
            let tint: NSColor = style == .plain ? .labelColor : .white
            let tinted = NSImage(size: image.size, flipped: false) { rect in
                image.draw(in: rect)
                tint.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            if let label {
                let attributes: [NSAttributedString.Key: Any] = [.font: Self.labelFont, .foregroundColor: tint]
                let text = label as NSString
                let size = text.size(withAttributes: attributes)
                tinted.draw(at: NSPoint(x: 12, y: ((bounds.height - image.size.height) / 2).rounded()),
                            from: .zero, operation: .sourceOver, fraction: 1)
                text.draw(at: NSPoint(x: 12 + 16 + 5, y: ((bounds.height - size.height) / 2).rounded()),
                          withAttributes: attributes)
                return
            }
            let origin = NSPoint(x: ((bounds.width - image.size.width) / 2).rounded(),
                                 y: ((bounds.height - image.size.height) / 2).rounded())
            tinted.draw(at: origin, from: .zero, operation: .sourceOver, fraction: isEnabled ? 1 : 0.3)
        }
    }
}

/// The thin line between groups of buttons.
private final class Divider: NSView {
    override var intrinsicContentSize: NSSize { NSSize(width: 7, height: 18) }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        (dark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.12)).setFill()
        NSRect(x: 3, y: 0, width: 1, height: bounds.height).fill()
    }
}

/// Moves the bar when dragged: three short lines at its left end.
private final class GripView: NSView {
    override var intrinsicContentSize: NSSize { NSSize(width: 12, height: 22) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.tertiaryLabelColor.setFill()
        for index in 0..<3 {
            let x = 2 + CGFloat(index) * 3.5
            NSBezierPath(roundedRect: NSRect(x: x, y: 5, width: 1.5, height: bounds.height - 10),
                         xRadius: 0.75, yRadius: 0.75).fill()
        }
    }
}
