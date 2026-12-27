// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// Draw on the screen while Explain records: hold the pen key (Option unless
/// changed in Settings › Capture) and drag. The
/// lines show in the recorded frames (a frame is taken just after each
/// stroke) and fade a few seconds later. Without Option every click goes
/// to the app underneath as usual.
///
/// The ink panels never take the mouse: while the pen is on, an event tap
/// takes only left-button presses and drags (and draws them), so a
/// two-finger scroll still moves the page underneath. Without the
/// Accessibility grant the tap can't be made and the panels take the mouse
/// instead, scroll wheel included.
///
/// `⇧D` turns the pen on and off (`ExplainPenKeyTap`, on its own thread),
/// except while he is typing in a text box, where it just types a "D".
@MainActor
final class ExplainPen {
    static let inkColor = ExplainPointerHalo.ringColor
    /// How long a finished stroke stays before it fades.
    private static let holdTime: TimeInterval = 3
    private static let fadeTime: TimeInterval = 0.5

    /// Called just after a stroke ends, with where it ended (global, top-left origin).
    var onStroke: ((CGPoint) -> Void)?
    /// Called when holding Option turns drawing on or off.
    var onArmed: ((Bool) -> Void)?

    /// The headless probe puts the ink below the desktop picture.
    static var probeLevel: NSWindow.Level?
    var panelNumbers: [Int] { panels.map(\.windowNumber) }

    private var panels: [NSPanel] = []
    private var modifierTimer: Timer?
    private var armed = false
    /// Whether the pen takes the next left-button press (for the click notes).
    var isArmed: Bool { armed }
    /// A press here goes through even with the pen on (the recording bar).
    var passesThrough: ((NSPoint) -> Bool)?
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    /// The panel a tap-fed stroke is being drawn on.
    private var strokeView: InkView?
    private var penKey: NSEvent.ModifierFlags?
    /// On from the toolbar's pen button: draws without holding a key.
    var isLatched = false {
        didSet { checkModifier() }
    }
    /// Whether the pen is there at all (the toolbar's pen button works even
    /// with the hold key set to Off).
    var isAvailable: Bool { !panels.isEmpty }

    /// `⇧D`: called to turn the pen on or off.
    var onToggleKey: (() -> Void)?
    /// Whether ⇧D turns the pen on and off (off while paused).
    var toggleKeyEnabled = false {
        didSet { keyTap?.setEnabled(toggleKeyEnabled) }
    }
    private var keyTap: ExplainPenKeyTap?
    /// Whether the front app's caret is in a text box, so ⇧D can type there.
    /// Asked through Accessibility off the main thread, every 0.25 s and
    /// just after each click.
    private var focusTimer: Timer?
    private var focusCheckRunning = false
    private var electronApps: [pid_t: Bool] = [:]
    private let focusQueue = DispatchQueue(label: "com.vorssaint.explain.pen-focus", qos: .userInitiated)

    func show() {
        hide()
        penKey = ExplainPenKey.saved(UserDefaults.standard.string(forKey: DefaultsKey.captureExplainPenKey)).flags
        for screen in NSScreen.screens {
            let panel = InkPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.level = Self.probeLevel ?? NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
            panel.animationBehavior = .none
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let view = InkView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.onStrokeEnded = { [weak self] in self?.strokeEnded() }
            panel.contentView = view
            panel.setFrame(screen.frame, display: false)
            panel.orderFrontRegardless()
            panels.append(panel)
        }
        startTap()
        let keys = ExplainPenKeyTap { [weak self] in self?.onToggleKey?() }
        if keys.start() {
            keys.setEnabled(toggleKeyEnabled)
            keyTap = keys
        }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in self?.checkModifier() }
        }
        RunLoop.main.add(timer, forMode: .common)
        modifierTimer = timer
        if keyTap != nil {
            checkFocus()
            let focus = Timer(timeInterval: 0.25, repeats: true) { _ in
                MainActor.assumeIsolated { [weak self] in self?.checkFocus() }
            }
            RunLoop.main.add(focus, forMode: .common)
            focusTimer = focus
        }
    }

    func hide() {
        modifierTimer?.invalidate()
        modifierTimer = nil
        focusTimer?.invalidate()
        focusTimer = nil
        keyTap?.stop()
        keyTap = nil
        toggleKeyEnabled = false
        stopTap()
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        if armed { onArmed?(false) }
        armed = false
        isLatched = false
    }

    /// The pen key alone (no other modifier) turns the pen on. A stroke
    /// already under way finishes even if it is let go.
    private func checkModifier() {
        let flags = NSEvent.modifierFlags.intersection([.option, .command, .control, .shift])
        let wantsPen = isLatched || (penKey.map { flags == $0 } ?? false)
        let drawing = panels.contains { ($0.contentView as? InkView)?.isDrawing == true }
        let shouldArm = wantsPen || drawing
        guard shouldArm != armed else { return }
        armed = shouldArm
        if tap == nil { panels.forEach { $0.ignoresMouseEvents = !shouldArm } }
        onArmed?(shouldArm)
    }

    // MARK: - Event tap

    private func startTap() {
        let mask = CGEventMask(1 << CGEventType.leftMouseDown.rawValue)
            | CGEventMask(1 << CGEventType.leftMouseDragged.rawValue)
            | CGEventMask(1 << CGEventType.leftMouseUp.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let pen = Unmanaged<ExplainPen>.fromOpaque(info).takeUnretainedValue()
            // The tap's source is on the main run loop.
            let swallow = MainActor.assumeIsolated { pen.handleTap(type: type, location: event.location) }
            return swallow ? nil : Unmanaged.passUnretained(event)
        }
        guard let created = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                              options: .defaultTap, eventsOfInterest: mask,
                                              callback: callback,
                                              userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)
        tap = created
        tapSource = source
    }

    private func stopTap() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        tap = nil
        tapSource = nil
        strokeView = nil
    }

    /// Draws left-button strokes while armed; true swallows the event.
    /// `location` is global with a top-left origin, like every CGEvent.
    func handleTap(type: CGEventType, location: CGPoint) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            // The release may have been lost while the tap was off.
            if let view = strokeView { strokeView = nil; view.endStroke() }
            return false
        case .leftMouseDown:
            checkModifier()
            // A click may have put the caret in a text box (or taken it out).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in self?.checkFocus() }
            let point = Self.cocoaPoint(location)
            guard armed, passesThrough?(point) != true,
                  let panel = panels.first(where: { $0.frame.contains(point) }),
                  let view = panel.contentView as? InkView else { return false }
            strokeView = view
            view.beginStroke(at: view.convert(panel.convertPoint(fromScreen: point), from: nil))
            checkModifier()
            return true
        case .leftMouseDragged, .leftMouseUp:
            guard let view = strokeView, let panel = view.window else { return false }
            let point = view.convert(panel.convertPoint(fromScreen: Self.cocoaPoint(location)), from: nil)
            if type == .leftMouseUp {
                strokeView = nil
                view.extendStroke(to: point)
                view.endStroke()
                checkModifier()
            } else {
                view.extendStroke(to: point)
            }
            return true
        default:
            return false
        }
    }

    private func checkFocus() {
        guard !focusCheckRunning, let app = NSWorkspace.shared.frontmostApplication else { return }
        let pid = app.processIdentifier
        let electron = electronApps[pid] ?? ExplainPasteTarget.isElectron(app)
        electronApps[pid] = electron
        focusCheckRunning = true
        focusQueue.async {
            let typing = ExplainPasteTarget.hasFocusedTextInput(processID: pid, isElectron: electron)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    self?.keyTap?.setTextBoxFocused(typing)
                    self?.focusCheckRunning = false
                }
            }
        }
    }

    private static func cocoaPoint(_ location: CGPoint) -> NSPoint {
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? 0
        return NSPoint(x: location.x, y: primaryHeight - location.y)
    }

    private func strokeEnded() {
        let point = CGEvent(source: nil)?.location ?? .zero
        // Let the window server put the last of the line on screen first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.onStroke?(point)
        }
    }

    /// Takes the mouse without coming forward or taking the keyboard.
    private final class InkPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private final class InkView: NSView {
        struct Stroke {
            var points: [NSPoint]
            var ended: Date?
        }

        var onStrokeEnded: (() -> Void)?
        private(set) var isDrawing = false
        private var strokes: [Stroke] = []
        private var fadeTimer: Timer?

        override var isFlipped: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            beginStroke(at: convert(event.locationInWindow, from: nil))
        }

        override func mouseDragged(with event: NSEvent) {
            extendStroke(to: convert(event.locationInWindow, from: nil))
        }

        override func mouseUp(with event: NSEvent) {
            endStroke()
        }

        func beginStroke(at point: NSPoint) {
            isDrawing = true
            strokes.append(Stroke(points: [point]))
            needsDisplay = true
        }

        func extendStroke(to point: NSPoint) {
            guard isDrawing, !strokes.isEmpty else { return }
            strokes[strokes.count - 1].points.append(point)
            needsDisplay = true
        }

        func endStroke() {
            guard isDrawing, !strokes.isEmpty else { return }
            isDrawing = false
            strokes[strokes.count - 1].ended = Date()
            needsDisplay = true
            startFading()
            onStrokeEnded?()
        }

        private func startFading() {
            guard fadeTimer == nil else { return }
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            fadeTimer = timer
        }

        private func tick() {
            let now = Date()
            strokes.removeAll { stroke in
                guard let ended = stroke.ended else { return false }
                return now.timeIntervalSince(ended) > ExplainPen.holdTime + ExplainPen.fadeTime
            }
            needsDisplay = true
            if strokes.isEmpty {
                fadeTimer?.invalidate()
                fadeTimer = nil
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            let now = Date()
            for stroke in strokes {
                var alpha: CGFloat = 1
                if let ended = stroke.ended {
                    let fading = now.timeIntervalSince(ended) - ExplainPen.holdTime
                    if fading > 0 { alpha = max(0, 1 - CGFloat(fading / ExplainPen.fadeTime)) }
                }
                guard alpha > 0, let first = stroke.points.first else { continue }
                let path = NSBezierPath()
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                path.move(to: first)
                if stroke.points.count == 1 {
                    path.line(to: NSPoint(x: first.x + 0.1, y: first.y))
                } else {
                    // Midpoint curves smooth out the jitter of a hand-drawn line.
                    for index in 1..<stroke.points.count {
                        let previous = stroke.points[index - 1]
                        let point = stroke.points[index]
                        let middle = NSPoint(x: (previous.x + point.x) / 2, y: (previous.y + point.y) / 2)
                        path.curve(to: middle, controlPoint1: previous, controlPoint2: previous)
                    }
                    path.line(to: stroke.points[stroke.points.count - 1])
                }
                // A white edge under the red, like the pointer ring, so the
                // line reads on any background.
                NSColor.white.withAlphaComponent(0.9 * alpha).setStroke()
                path.lineWidth = 7
                path.stroke()
                ExplainPen.inkColor.withAlphaComponent(alpha).setStroke()
                path.lineWidth = 4
                path.stroke()
            }
        }
    }
}
