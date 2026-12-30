// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// Draw on the screen while Explain records: toggle with `⇧D` (or the bar's pen
/// button), or hold the pen key (Option unless changed in Settings › Capture)
/// and drag. The lines show in the recorded frames (a frame is taken just after
/// each stroke) and fade a few seconds later. Lines drawn
/// with Shift down stick until Shift is let go, which clears every line; see
/// `ExplainInk`. Without the pen active every click goes to the app underneath
/// as usual. The text tool (`⇧T`) types words on the screen instead, where a
/// click lands (`ExplainTextBox`).
///
/// The ink panels never take the mouse: while the pen is on, an event tap
/// takes only left-button presses and drags (and draws them), so a
/// two-finger scroll still moves the page underneath. Without the
/// Accessibility grant the tap can't be made and the panels take the mouse
/// instead, scroll wheel included.
///
/// `⇧D` turns the pen on and off and `⇧S` pauses/resumes (`ExplainPenKeyTap`,
/// on its own thread), except while typing in a text box.
@MainActor
final class ExplainPen {
    static let inkColor = ExplainPointerHalo.ringColor

    /// Called just after a stroke ends, with where it ended (global, top-left
    /// origin) and whether lines were cleared since the stroke before it.
    var onStroke: ((CGPoint, Bool) -> Void)?
    /// Letting go of Shift cleared lines since the last stroke's picture.
    private var inkCleared = false
    /// Called when holding Option turns drawing on or off.
    var onArmed: ((Bool) -> Void)?

    /// The headless probe puts the ink below the desktop picture.
    static var probeLevel: NSWindow.Level?
    var panelNumbers: [Int] { panels.map(\.windowNumber) }

    private var panels: [NSPanel] = []
    private var modifierTimer: Timer?
    private var armed = false
    /// Whether the pen takes the next left-button press (for the click notes).
    var isArmed: Bool { armed || tool == .text }
    /// A press here goes through even with the pen on (the recording bar).
    var passesThrough: ((NSPoint) -> Bool)?
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    /// The tap took a press for the text tool, so it takes the release too.
    private var swallowsPress = false
    /// The box being typed in, and the kept ones still on screen.
    private var typingBox: ExplainTextBox?
    private var keptBoxes: [ExplainTextBox] = []
    /// Words were kept: what and where (global, top-left origin). They are on
    /// screen already.
    var onText: ((String, CGPoint) -> Void)?
    /// Esc on an empty box: he is done with the text tool.
    var onTextCancelled: (() -> Void)?
    /// The panel a tap-fed stroke is being drawn on.
    private var strokeView: InkView?
    private var penKey: NSEvent.ModifierFlags?
    /// On from the toolbar or a shortcut: draws or types without holding a key.
    var tool: ExplainTool? {
        didSet {
            guard tool != oldValue else { return }
            if tool != .text { typingBox?.finish() }
            checkModifier()
        }
    }
    /// Whether the pen is there at all (the toolbar's pen button works even
    /// with the hold key set to Off).
    var isAvailable: Bool { !panels.isEmpty }

    /// `⇧D`: called to turn the pen on or off.
    var onToggleKey: (() -> Void)?
    /// `⇧T`: called to turn the text tool on or off.
    var onTextKey: (() -> Void)?
    /// `⇧S`: called to pause or resume recording.
    var onPauseKey: (() -> Void)?
    /// Whether ⇧D and ⇧T turn their tool on and off (off while paused).
    var toggleKeyEnabled = false {
        didSet { keyTap?.setEnabled(toggleKeyEnabled) }
    }
    /// Whether ⇧S pauses or resumes recording (stays on while paused).
    var pauseKeyEnabled = false {
        didSet { keyTap?.setPauseEnabled(pauseKeyEnabled) }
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
            // Only when the tap couldn't be made and the panels take the mouse.
            view.onPress = { [weak self, weak panel] point in
                guard let self, let panel, self.tool == .text else { return false }
                self.pressText(at: panel.convertPoint(toScreen: point))
                return true
            }
            view.onStrokeEnded = { [weak self] in self?.strokeEnded() }
            view.onCleared = { [weak self] in self?.inkCleared = true }
            panel.contentView = view
            panel.setFrame(screen.frame, display: false)
            panel.orderFrontRegardless()
            panels.append(panel)
        }
        startTap()
        let keys = ExplainPenKeyTap(
            onToggle: { [weak self] in self?.onToggleKey?() },
            onText: { [weak self] in self?.onTextKey?() },
            onPause: { [weak self] in self?.onPauseKey?() }
        )
        if keys.start() {
            keys.setEnabled(toggleKeyEnabled)
            keys.setPauseEnabled(pauseKeyEnabled)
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
        pauseKeyEnabled = false
        stopTap()
        tool = nil
        keptBoxes.forEach { $0.close() }
        keptBoxes = []
        clearAllInk()
        inkCleared = false
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        if armed { onArmed?(false) }
        armed = false
    }

    // MARK: - Text

    /// Keeps the words being typed, if there are any (before a pause or the end).
    func finishTyping() { typingBox?.finish() }

    /// A press with the text tool on: a new box there, or the end of the one
    /// being typed in. An empty one moves.
    private func pressText(at point: NSPoint) {
        if let box = typingBox {
            let hadWords = !box.words.isEmpty
            box.onEnd = hadWords ? box.onEnd : nil
            box.finish()
            if hadWords { return }
            typingEnded()
        }
        guard let screen = panels.first(where: { $0.frame.contains(point) }) else { return }
        openBox(at: point, on: screen)
    }

    private func openBox(at point: NSPoint, on screen: NSPanel) {
        let box = ExplainTextBox(at: point, on: screen.frame, level: screen.level)
        box.onEnd = { [weak self, weak box] end in
            guard let self, let box else { return }
            self.typingEnded()
            switch end {
            case .kept(let words):
                self.keptBoxes.append(box)
                self.onText?(words, Self.cocoaPoint(CGPoint(x: box.frame.midX, y: box.frame.midY)))
            case .dropped: break
            case .droppedEmpty: self.onTextCancelled?()
            }
        }
        box.onGone = { [weak self, weak box] in self?.keptBoxes.removeAll { $0 === box } }
        typingBox = box
        keyTap?.setTypingOnScreen(true)
        box.open()
    }

    private func typingEnded() {
        typingBox = nil
        keyTap?.setTypingOnScreen(false)
    }

    var typingBoxForProbe: ExplainTextBox? { typingBox }
    /// For the headless probe: types on the screen without the real mouse.
    func pressTextForProbe(at point: NSPoint) { pressText(at: point) }

    private func clearAllInk() {
        for panel in panels {
            (panel.contentView as? InkView)?.clear()
        }
    }

    /// The pen key alone, or with Shift (lines that stick), turns the pen on.
    /// A stroke already under way finishes even if it is let go.
    /// Letting go of Shift clears the lines if any of them stuck.
    private func checkModifier() {
        let flags = NSEvent.modifierFlags.intersection([.option, .command, .control, .shift])
        if !flags.contains(.shift) {
            let views = panels.compactMap { $0.contentView as? InkView }
            if views.contains(where: \.hasStuckInk) { views.forEach { $0.letGo() } }
        }
        // Not while typing: ⌥ is part of some letters.
        let holdsKey = typingBox == nil && (penKey.map { flags.subtracting(.shift) == $0 } ?? false)
        let wantsPen = tool == .pen || holdsKey
        let drawing = panels.contains { ($0.contentView as? InkView)?.isDrawing == true }
        let shouldArm = wantsPen || drawing
        if tap == nil {
            let takesMouse = shouldArm || tool == .text
            panels.forEach { if $0.ignoresMouseEvents == takesMouse { $0.ignoresMouseEvents = !takesMouse } }
        }
        guard shouldArm != armed else { return }
        armed = shouldArm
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
            let swallow = MainActor.assumeIsolated { 
                pen.handleTap(type: type, location: event.location, shift: event.flags.contains(.maskShift))
            }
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
    func handleTap(type: CGEventType, location: CGPoint, shift: Bool = false) -> Bool {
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
            swallowsPress = false
            if !armed, tool == .text {
                // The box itself takes clicks: they move the caret.
                guard passesThrough?(point) != true, typingBox?.frame.contains(point) != true else { return false }
                pressText(at: point)
                swallowsPress = true
                return true
            }
            guard armed, passesThrough?(point) != true,
                  let panel = panels.first(where: { $0.frame.contains(point) }),
                  let view = panel.contentView as? InkView else { return false }
            strokeView = view
            view.beginStroke(at: view.convert(panel.convertPoint(fromScreen: point), from: nil), sticks: shift)
            checkModifier()
            return true
        case .leftMouseDragged, .leftMouseUp:
            if swallowsPress {
                if type == .leftMouseUp { swallowsPress = false }
                return true
            }
            guard let view = strokeView, let panel = view.window else { return false }
            let point = view.convert(panel.convertPoint(fromScreen: Self.cocoaPoint(location)), from: nil)
            if type == .leftMouseUp {
                strokeView = nil
                view.extendStroke(to: point, sticks: shift)
                view.endStroke()
                checkModifier()
            } else {
                view.extendStroke(to: point, sticks: shift)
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
            guard let self else { return }
            let cleared = self.inkCleared
            self.inkCleared = false
            self.onStroke?(point, cleared)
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
            var ink = ExplainInk()
        }

        var onStrokeEnded: (() -> Void)?
        /// True when the press was for the text tool.
        var onPress: ((NSPoint) -> Bool)?
        /// Lines started to go because Shift was let go.
        var onCleared: (() -> Void)?
        var hasStuckInk: Bool { strokes.contains { $0.ink.isStuck } }
        private(set) var isDrawing = false
        private var strokes: [Stroke] = []
        private var fadeTimer: Timer?

        override var isFlipped: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if onPress?(event.locationInWindow) == true { return }
            beginStroke(at: convert(event.locationInWindow, from: nil),
                        sticks: event.modifierFlags.contains(.shift))
        }

        override func mouseDragged(with event: NSEvent) {
            extendStroke(to: convert(event.locationInWindow, from: nil),
                        sticks: event.modifierFlags.contains(.shift))
        }

        override func mouseUp(with event: NSEvent) {
            endStroke()
        }

        func beginStroke(at point: NSPoint, sticks: Bool) {
            isDrawing = true
            strokes.append(Stroke(points: [point], ink: ExplainInk(sticks: sticks)))
            needsDisplay = true
        }

        func extendStroke(to point: NSPoint, sticks: Bool) {
            guard isDrawing, !strokes.isEmpty else { return }
            strokes[strokes.count - 1].points.append(point)
            if sticks { strokes[strokes.count - 1].ink.stick() }
            needsDisplay = true
        }

        func endStroke() {
            guard isDrawing, !strokes.isEmpty else { return }
            isDrawing = false
            strokes[strokes.count - 1].ink.ended = ProcessInfo.processInfo.systemUptime
            needsDisplay = true
            startFading()
            onStrokeEnded?()
        }

        /// Shift was let go: every line goes.
        func letGo() {
            let now = ProcessInfo.processInfo.systemUptime
            for index in strokes.indices { strokes[index].ink.letGo(at: now) }
            startFading()
        }

        private func startFading() {
            guard fadeTimer == nil, strokes.contains(where: { $0.ink.fadeStart != nil }) else { return }
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            fadeTimer = timer
        }

        private func tick() {
            let now = ProcessInfo.processInfo.systemUptime
            if strokes.contains(where: { $0.ink.alpha(at: now) < 1 }) { needsDisplay = true }
            if strokes.contains(where: { $0.ink.isLetGo && $0.ink.alpha(at: now) < 1 }) { onCleared?() }
            strokes.removeAll { $0.ink.alpha(at: now) <= 0 }
            if !strokes.contains(where: { $0.ink.fadeStart != nil }) { stopFading() }
        }

        private func stopFading() {
            fadeTimer?.invalidate()
            fadeTimer = nil
        }

        func clear() {
            isDrawing = false
            stopFading()
            guard !strokes.isEmpty else { return }
            strokes.removeAll()
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            let now = ProcessInfo.processInfo.systemUptime
            for stroke in strokes {
                let alpha = CGFloat(stroke.ink.alpha(at: now))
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
