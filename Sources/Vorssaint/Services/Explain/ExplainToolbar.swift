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
/// records (after Loom's control bar): stop with the running time, stop and
/// start a new Ghost chat with the recording, pause, pen, start over and throw away. It is left out of the frames, never takes
/// the keyboard or comes forward, so the paste at the end still lands in
/// the app you were in. Drag it from anywhere, its
/// buttons too. It fades up into focus and back out. Plain AppKit views: SwiftUI
/// buttons in a panel that is never key dropped clicks after the first few.
@MainActor
final class ExplainToolbar {
    enum Action: Equatable {
        case stop, pause, pen, restart, discard
        /// Stop and start a new Ghost chat (nil: in the project open there).
        case newChat(ExplainGhost.Project?)
        /// The project menu is about to open.
        case choosingChat
    }

    @MainActor
    final class Model {
        var elapsed: TimeInterval = 0 { didSet { if elapsed != oldValue { onChange?() } } }
        var isPaused = false { didSet { if isPaused != oldValue { onChange?() } } }
        var isPenOn = false { didSet { if isPenOn != oldValue { onChange?() } } }
        var canDraw = true { didSet { if canDraw != oldValue { onChange?() } } }
        /// After stop, while the voice is turned into text.
        var isSaving = false { didSet { if isSaving != oldValue { onChange?() } } }
        /// The word beside the spinner.
        var savingLabel = "Saving" { didSet { if savingLabel != oldValue { onChange?() } } }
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
    /// Ghost's projects and the one a new chat lands in by default.
    var chatProjects: (() -> (all: [ExplainGhost.Project], current: ExplainGhost.Project?))?
    var windowNumber: Int? { panel?.windowNumber }
    /// Where the bar is on screen (Cocoa coordinates), nil while hidden.
    var frame: NSRect? {
        guard let panel, panel.isVisible, !isClosing else { return nil }
        return Self.bar(in: panel.frame)
    }
    let model = Model()

    /// The headless probe puts the bar below the desktop picture.
    static var probeLevel: NSWindow.Level?
    private static let bottomGap: CGFloat = 28
    private static let height: CGFloat = 48
    private static let inset: CGFloat = 6
    /// Clear room around the bar in its window, for the rise as it fades in.
    private static let margin: CGFloat = 12

    private static func bar(in window: NSRect) -> NSRect { window.insetBy(dx: margin, dy: margin) }

    private var panel: NSPanel?
    private var isClosing = false
    private var confirmTimer: Timer?
    private var stopButton: BarButton?
    private var chatButton: BarButton?
    private var pauseButton: BarButton?
    private var penButton: BarButton?
    private var restartButton: BarButton?
    private var discardButton: BarButton?
    private var buttons: [BarButton] {
        [stopButton, chatButton, pauseButton, penButton, restartButton, discardButton].compactMap { $0 }
    }
    private var widthLink: CADisplayLink?
    private var middle: CGFloat = 0

    init() {
        model.onChange = { [weak self] in self?.refresh() }
    }

    func show() {
        model.elapsed = 0
        model.isPaused = false
        model.isPenOn = false
        model.isSaving = false
        model.savingLabel = "Saving"
        model.remaining = nil
        model.confirming = nil
        let panel = self.panel ?? makePanel()
        self.panel = panel
        refresh()
        let size = Self.bar(in: panel.frame).size
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens.first
        if let visible = screen?.visibleFrame {
            place(panel, at: NSPoint(x: (visible.midX - size.width / 2).rounded(),
                                     y: visible.minY + Self.bottomGap))
        }
        isClosing = false
        panel.ignoresMouseEvents = false
        fade(panel, open: true)
        panel.orderFrontRegardless()
    }

    private func place(_ panel: NSPanel, at barOrigin: NSPoint) {
        panel.setFrameOrigin(NSPoint(x: barOrigin.x - Self.margin, y: barOrigin.y - Self.margin))
    }

    private static let rise: CGFloat = 8
    private static let blurName = "explainFocus"

    /// Fades the bar up into focus, or quicker back out: the glass fades and
    /// rises a few points while the buttons on it come out of a blur. The
    /// glass itself is never blurred, or it loses what it samples behind it.
    /// With Reduce Motion it only fades. Only layers move: the window is on
    /// screen at once, so the frames can leave it out.
    private func fade(_ panel: NSPanel, open: Bool, then done: (() -> Void)? = nil) {
        guard let layer = panel.contentView?.layer else { done?(); return }
        let row = panel.contentView.flatMap(Self.stack(in:))?.layer
        layer.removeAllAnimations()
        row?.removeAllAnimations()
        row?.filters = nil
        let duration: CFTimeInterval = open ? 0.32 : 0.18

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                // A filter left in place, even at no radius, keeps an extra render pass.
                if open, self?.isClosing == false { row?.filters = nil }
                done?()
            }
        }
        func animate(_ target: CALayer, _ keyPath: String, hidden: CGFloat, shown: CGFloat) {
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.fromValue = open ? hidden : shown
            animation.toValue = open ? shown : hidden
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(name: open ? .easeOut : .easeIn)
            animation.fillMode = .both
            animation.isRemovedOnCompletion = open
            target.add(animation, forKey: keyPath)
        }
        animate(layer, "opacity", hidden: 0, shown: 1)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            animate(layer, "transform.translation.y", hidden: -Self.rise, shown: 0)
            if let row, let blur = Self.makeBlur() {
                row.filters = [blur]
                animate(row, "filters.\(Self.blurName).inputRadius", hidden: 8, shown: 0)
            }
        }
        CATransaction.commit()
    }

    /// Core Animation's own blur, as the notch uses for arriving content.
    /// Without it the bar only fades and rises.
    private static func makeBlur() -> NSObject? {
        let make = NSSelectorFromString("filterWithType:")
        guard let type = NSClassFromString("CAFilter") as? NSObject.Type, type.responds(to: make),
              let filter = type.perform(make, with: "gaussianBlur")?.takeUnretainedValue() as? NSObject else { return nil }
        filter.setValue(blurName, forKey: "name")
        filter.setValue(0, forKey: "inputRadius")
        return filter
    }

    /// Moves the bar along when the pointer goes to another screen, to the
    /// same spot there. Waits while a button is held, so it never leaves
    /// during its own drag, a pen stroke or a window being carried over.
    func follow(pointer: NSPoint, buttonsHeld: Bool) {
        guard !buttonsHeld, let panel, let bar = frame else { return }
        let screens = NSScreen.screens
        let middle = NSPoint(x: bar.midX, y: bar.midY)
        guard let target = screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }),
              !NSMouseInRect(middle, target.frame, false) else { return }
        if let current = screens.first(where: { NSMouseInRect(middle, $0.frame, false) }) {
            place(panel, at: ExplainSupport.barOrigin(bar: bar, from: current.visibleFrame,
                                                      to: target.visibleFrame))
        } else {
            // Its screen was unplugged.
            let visible = target.visibleFrame
            place(panel, at: NSPoint(x: (visible.midX - bar.width / 2).rounded(),
                                     y: visible.minY + Self.bottomGap))
        }
    }

    func hide() {
        confirmTimer?.invalidate()
        confirmTimer = nil
        model.confirming = nil
        guard let panel, panel.isVisible, !isClosing else { return }
        isClosing = true
        panel.ignoresMouseEvents = true
        fade(panel, open: false) { [weak self] in
            MainActor.assumeIsolated {
                // Not when a new take brought it back meanwhile.
                guard let self, self.isClosing else { return }
                self.isClosing = false
                panel.orderOut(nil)
            }
        }
    }

    /// Right-click on the new chat button: pick the project it lands in.
    private func showChatMenu(from button: NSView) {
        guard let (projects, current) = chatProjects?(), !projects.isEmpty else { return }
        onAction?(.choosingChat)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(.sectionHeader(title: "New chat in"))
        for project in projects {
            let item = ActionItem(title: project.title) { [weak self] in self?.tapped(.newChat(project)) }
            item.state = project == current ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: menu.items.last, at: NSPoint(x: 0, y: button.bounds.maxY + 28), in: button)
    }

    private final class ActionItem: NSMenuItem {
        private let run: () -> Void
        init(title: String, run: @escaping () -> Void) {
            self.run = run
            super.init(title: title, action: #selector(fire), keyEquivalent: "")
            target = self
        }
        required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        @objc private func fire() { run() }
    }

    private func updateChatTip() {
        let place = chatProjects?().current.map { " in \($0.title)" } ?? ""
        chatButton?.toolTip = "Stop and send to a new Ghost chat\(place). Right-click to pick the project."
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
        stopButton?.title = model.isSaving ? model.savingLabel
            : model.remaining.map { Self.clock($0.rounded(.up)) + " left" } ?? Self.clock(model.elapsed)
        if !model.isSaving, model.remaining == nil, model.micWarning != nil {
            stopButton?.title = Self.clock(model.elapsed) + " · No mic sound"
        }
        stopButton?.toolTip = model.micWarning.map { "\($0) Stop and send (⌘⇧6)" } ?? "Stop and send (⌘⇧6)"
        stopButton?.dimmedTitle = model.isPaused || model.isSaving
        stopButton?.isBusy = model.isSaving
        stopButton?.isEnabled = !model.isSaving
        chatButton?.isEnabled = !model.isSaving
        // Grey until there is something to send, then blue, as in a chat box.
        chatButton?.style = model.elapsed >= 1 && !model.isSaving ? .selected : .plain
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

    /// Eases the buttons to the widths their labels need now ("10:00",
    /// "Delete"); the bar follows them around its middle. A change on the way
    /// carries on from the width and speed it had. At once while the bar is
    /// off screen or leaving, and with Reduce Motion.
    private func fitPanel() {
        guard let panel, let view = panel.contentView else { return }
        guard panel.isVisible, !isClosing, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            stopWidthLink()
            buttons.forEach { $0.settleWidth() }
            sizePanel(panel)
            return
        }
        guard widthLink == nil, buttons.contains(where: { !$0.isWidthSettled }) else { return }
        let link = view.displayLink(target: WidthTicker { [weak self] in self?.stepWidths(by: $0) },
                                    selector: #selector(WidthTicker.tick(_:)))
        link.add(to: .main, forMode: .common)
        widthLink = link
    }

    private func stepWidths(by interval: TimeInterval) {
        guard let panel else { return }
        // Windows sit on whole points: a point on each side at a time, so the
        // middle never wobbles.
        buttons.forEach { $0.stepWidth(by: interval, snap: 2) }
        sizePanel(panel)
        if buttons.allSatisfy(\.isWidthSettled) { stopWidthLink() }
    }

    private func stopWidthLink() {
        widthLink?.invalidate()
        widthLink = nil
    }

    private func sizePanel(_ panel: NSPanel) {
        guard let row = panel.contentView.flatMap(Self.stack(in:)) else { return }
        let width = row.fittingSize.width + Self.margin * 2
        guard abs(width - panel.frame.width) > 0.1 else { return }
        // Rounding would add up to a drift, so the exact middle is kept until
        // the bar is moved.
        if abs(middle - panel.frame.midX) > 0.5 { middle = panel.frame.midX }
        let frame = NSRect(x: (middle - width / 2).rounded(.down), y: panel.frame.minY,
                           width: width, height: panel.frame.height)
        panel.setFrame(frame, display: true)
    }

    /// The display link's target; the link keeps it alive.
    private final class WidthTicker: NSObject {
        private let step: (TimeInterval) -> Void
        init(step: @escaping (TimeInterval) -> Void) { self.step = step }
        @objc func tick(_ link: CADisplayLink) {
            step(min(max(link.targetTimestamp - link.timestamp, 1.0 / 240), 1.0 / 30))
        }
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
        let chat = BarButton(kind: .send, side: side) { [weak self] in self?.tapped(.newChat(nil)) }
        chat.onHover = { [weak self] in self?.updateChatTip() }
        chat.onRightClick = { [weak self, weak chat] in if let chat { self?.showChatMenu(from: chat) } }
        let pause = BarButton(kind: .icon("pause.fill"), side: side) { [weak self] in self?.tapped(.pause) }
        let pen = BarButton(kind: .icon("pencil.and.scribble"), side: side) { [weak self] in self?.tapped(.pen) }
        pen.toolTip = "Draw on the screen (\(ExplainPenKey.toggleShortcut), or hold the pen key)"
        let restart = BarButton(kind: .icon("arrow.counterclockwise"), side: side) { [weak self] in self?.tapped(.restart) }
        restart.toolTip = "Start over"
        let discard = BarButton(kind: .icon("trash"), side: side) { [weak self] in self?.tapped(.discard) }
        (stopButton, pauseButton, penButton, restartButton, discardButton) = (stop, pause, pen, restart, discard)
        chatButton = chat
        updateChatTip()

        let row = NSStackView(views: [stop, Divider(), pause, pen, Divider(), restart, discard, chat])
        row.wantsLayer = true
        row.orientation = .horizontal
        row.spacing = 2
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: Self.inset, left: Self.inset, bottom: Self.inset, right: Self.inset)
        row.translatesAutoresizingMaskIntoConstraints = false
        stop.title = Self.clock(0)
        stop.settleWidth()
        let width = row.fittingSize.width

        let window = NSRect(x: 0, y: 0, width: width + Self.margin * 2, height: Self.height + Self.margin * 2)
        let frame = Self.bar(in: window)
        let panel = BarPanel(contentRect: window, styleMask: [.borderless, .nonactivatingPanel],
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
            let content = NSView(frame: NSRect(origin: .zero, size: frame.size))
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
        background.autoresizingMask = [.width, .height]
        let container = NSView(frame: window)
        container.wantsLayer = true
        container.addSubview(background)
        panel.contentView = container
        panel.setContentSize(window.size)
        panel.onDragStart = { [weak self] in
            guard let self else { return }
            self.buttons.forEach { $0.cancelPress() }
        }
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

    /// Takes clicks without coming forward or taking the keyboard. A press
    /// anywhere that moves more than a few points drags the bar; one that
    /// doesn't is a click for the button under it.
    final class BarPanel: NSPanel {
        /// The probe's stand-in for the real pointer.
        static var pointer: () -> NSPoint = { NSEvent.mouseLocation }
        private static let threshold: CGFloat = 4

        var onDragStart: (() -> Void)?
        /// By the bar's middle, which stays put when its width changes.
        private var press: (pointer: NSPoint, midX: CGFloat, y: CGFloat)?
        private var isDragging = false

        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }

        override func sendEvent(_ event: NSEvent) {
            switch event.type {
            case .leftMouseDown:
                press = (Self.pointer(), frame.midX, frame.minY)
                isDragging = false
            case .leftMouseDragged:
                guard let press else { break }
                let now = Self.pointer()
                let moved = NSPoint(x: now.x - press.pointer.x, y: now.y - press.pointer.y)
                if !isDragging {
                    guard hypot(moved.x, moved.y) > Self.threshold else { return }
                    isDragging = true
                    onDragStart?()
                }
                setFrameOrigin(NSPoint(x: (press.midX + moved.x - frame.width / 2).rounded(.down), y: press.y + moved.y))
                return
            case .leftMouseUp:
                press = nil
                if isDragging {
                    isDragging = false
                    return
                }
            default:
                break
            }
            super.sendEvent(event)
        }
    }
}

/// One round button of the bar: an SF Symbol, or the red stop dot with the
/// running time, or the round send arrow. Hover and press fills as on Vorssaint's other panels.
private final class BarButton: NSView {
    enum Kind { case icon(String), stop, send }
    enum Style { case plain, selected, warning }

    var symbol: String = "" { didSet { if symbol != oldValue { needsDisplay = true } } }
    var title: String = "" {
        didSet {
            guard title != oldValue else { return }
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
    var onHover: (() -> Void)?
    var onRightClick: (() -> Void)?
    private var spinTimer: Timer?
    private var spin: CGFloat = 0

    private let kind: Kind
    private var isSend: Bool { if case .send = kind { return true } else { return false } }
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
        switch kind {
        case .icon(let name): symbol = name
        case .send: symbol = "arrow.up"
        case .stop: break
        }
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The width on screen now, on its way to `naturalWidth`.
    private lazy var shownWidth: CGFloat = naturalWidth
    private var exactWidth: CGFloat = 0
    private var widthSpeed: CGFloat = 0
    var isWidthSettled: Bool { shownWidth == naturalWidth }

    func settleWidth() {
        widthSpeed = 0
        show(width: naturalWidth)
    }

    /// One step of a spring that never overshoots, about a quarter second.
    func stepWidth(by interval: TimeInterval, snap: CGFloat) {
        let target = naturalWidth
        guard shownWidth != target else { return }
        if widthSpeed == 0 { exactWidth = shownWidth }
        let stiffness: CGFloat = 22
        let time = CGFloat(interval)
        let away = exactWidth - target
        let pull = widthSpeed + stiffness * away
        let decay = exp(-stiffness * time)
        exactWidth = target + (away + pull * time) * decay
        widthSpeed = (widthSpeed - pull * stiffness * time) * decay
        if abs(exactWidth - target) < 0.4, abs(widthSpeed) < 20 {
            settleWidth()
        } else {
            // Counted from the target, so the last step is a whole one too.
            let width = target + ((exactWidth - target) / snap).rounded(.awayFromZero) * snap
            show(width: widthSpeed > 0 ? max(width, shownWidth) : min(width, shownWidth))
        }
    }

    private func show(width: CGFloat) {
        guard width != shownWidth else { return }
        shownWidth = width
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize { NSSize(width: shownWidth, height: side) }

    /// The width the current label needs.
    private var naturalWidth: CGFloat {
        switch kind {
        case .icon:
            guard let label else { return side }
            let text = (label as NSString).size(withAttributes: [.font: Self.labelFont]).width
            return (12 + 16 + 5 + text + 14).rounded(.up)
        case .send:
            return side
        case .stop:
            // Hugs the time, whose digits are all as wide: the bar only grows
            // at 10:00 and for a longer title ("0:04 · No mic sound").
            let text = (title as NSString).size(withAttributes: [.font: Self.titleFont]).width
            return (6 + 24 + 7 + text + 12).rounded(.up)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        onHover?()
    }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressed = true
    }

    override func rightMouseDown(with event: NSEvent) {
        guard isEnabled, let onRightClick else { return }
        onRightClick()
    }

    /// The press turned into a drag of the whole bar.
    func cancelPress() { pressed = false }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled, pressed else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { action() }
    }

    override func draw(_ dirtyRect: NSRect) {
        // The send arrow's disc is smaller, with room around it.
        let area = isSend ? bounds.insetBy(dx: 3, dy: 3) : bounds
        let shape = NSBezierPath(roundedRect: area, xRadius: area.height / 2, yRadius: area.height / 2)
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let red = ExplainPointerHalo.ringColor
        switch style {
        case .selected:
            (isSend ? NSColor.systemBlue : NSColor.controlAccentColor).setFill()
            shape.fill()
        case .warning:
            red.setFill()
            shape.fill()
        case .plain:
            if isSend {
                (dark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.10)).setFill()
                shape.fill()
            }
        }
        if isEnabled, pressed || hovering {
            let amount: CGFloat = pressed ? (dark ? 0.24 : 0.16) : (dark ? 0.10 : 0.07)
            (dark ? NSColor.white : NSColor.black).withAlphaComponent(amount).setFill()
            shape.fill()
        }

        // A label shows as far as the button has grown for it.
        if !isWidthSettled { shape.addClip() }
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
        case .icon, .send:
            let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: isSend ? .bold : .medium)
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
            // From the button's own size: it holds still while "Delete" folds away.
            let origin = NSPoint(x: ((side - image.size.width) / 2).rounded(),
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
