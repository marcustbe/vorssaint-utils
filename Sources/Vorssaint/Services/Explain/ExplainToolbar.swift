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
/// records (after Loom's control bar): stop with the running time, a live
/// waveform of the recorded voice (behind the bar, and as a button that opens
/// the microphone menu), stop and
/// start a new Ghost chat with the recording, pause, pen, start over and throw away. It is left out of the frames, never takes
/// the keyboard or comes forward, so the paste at the end still lands in
/// the app you were in. Drag it from anywhere, its
/// buttons too. It fades up into focus and back out. Plain AppKit views: SwiftUI
/// buttons in a panel that is never key dropped clicks after the first few.
@MainActor
final class ExplainToolbar {
    enum Action: Equatable {
        case stop, pause, pen, text, restart, discard
        /// Stop and start a new Ghost chat (nil: in the project open there).
        case newChat(ExplainGhost.Project?)
        /// A menu (project or microphone) is about to open.
        case openingMenu
        /// Record from this mic (its UID) from now on; nil is automatic.
        case microphone(String?)
    }

    @MainActor
    final class Model {
        var elapsed: TimeInterval = 0 { didSet { if elapsed != oldValue { onChange?() } } }
        var isPaused = false { didSet { if isPaused != oldValue { onChange?() } } }
        var isPenOn = false { didSet { if isPenOn != oldValue { onChange?() } } }
        var isTextOn = false { didSet { if isTextOn != oldValue { onChange?() } } }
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
        /// The mic the voice comes from.
        var micName: String? { didSet { if micName != oldValue { onChange?() } } }
        /// The throw-away button waiting for its second click.
        var confirming: Action? { didSet { if confirming != oldValue { onChange?() } } }
        fileprivate var onChange: (() -> Void)?
    }

    var onAction: ((Action) -> Void)?
    /// Ghost's projects and the one a new chat lands in by default.
    var chatProjects: (() -> (all: [ExplainGhost.Project], current: ExplainGhost.Project?))?
    /// What the microphone menu lists.
    var microphones: (() -> (mics: [ExplainMic], picked: String?, automatic: String?))?
    /// The peaks (dB) recorded since it was last asked.
    var voiceLevels: (() -> [Float])?
    var windowNumber: Int? { panel?.windowNumber }
    /// Both the bar and its tooltip panel, so ScreenCaptureKit excludes both.
    var windowNumbers: [Int] { [panel?.windowNumber, tooltip.windowNumber].compactMap { $0 } }
    /// Where the bar is on screen (Cocoa coordinates), nil while hidden.
    var frame: NSRect? {
        guard let panel, panel.isVisible, !isClosing else { return nil }
        return Self.bar(in: panel.frame)
    }
    let model = Model()

    /// The headless probe puts the bar below the desktop picture.
    static var probeLevel: NSWindow.Level?
    /// Above the screen's bottom edge (or the Dock).
    private static let bottomGap: CGFloat = 16
    private static let height: CGFloat = 48
    private static let inset: CGFloat = 6
    /// Clear room around the bar in its window, for its shadow and the rise
    /// as it fades in.
    private static let margin: CGFloat = 24
    /// One above Wispr Flow's pill, which it overlaps.
    private static var level: NSWindow.Level {
        NSWindow.Level(rawValue: (probeLevel ?? .screenSaver).rawValue + 1)
    }
    private static var tooltipLevel: NSWindow.Level { NSWindow.Level(rawValue: level.rawValue + 1) }

    private static func bar(in window: NSRect) -> NSRect { window.insetBy(dx: margin, dy: margin) }

    private var panel: NSPanel?
    private let tooltip = PillTooltip()
    private var isClosing = false
    private var confirmTimer: Timer?
    private var stopButton: BarButton?
    private var voiceButton: BarButton?
    private var voiceWave: VoiceWave?
    private var voiceMeter = ExplainVoiceMeter()
    private var voiceMotion = ExplainVoiceWave()
    private var voiceLink: CADisplayLink?
    private var voiceTimer: Timer?
    private var chatButton: BarButton?
    private var pauseButton: BarButton?
    private var penButton: BarButton?
    private var textButton: BarButton?
    private var restartButton: BarButton?
    private var discardButton: BarButton?
    private var buttons: [BarButton] {
        [stopButton, voiceButton, chatButton, pauseButton, penButton, textButton, restartButton, discardButton].compactMap { $0 }
    }
    private var widthLink: CADisplayLink?
    private var middle: CGFloat = 0

    init() {
        model.onChange = { [weak self] in self?.refresh() }
    }

    /// Creates the bar and tooltip windows off-screen and resets state so
    /// ScreenCaptureKit can exclude their `windowNumbers` before `show` runs.
    func prepare() {
        resetModel()
        if panel == nil { panel = makePanel() }
        tooltip.prepare(level: Self.tooltipLevel)
    }

    private func resetModel() {
        model.elapsed = 0
        model.isPaused = false
        model.isPenOn = false
        model.isTextOn = false
        model.isSaving = false
        model.savingLabel = "Saving"
        model.remaining = nil
        model.confirming = nil
    }

    func show(resetting: Bool = true) {
        if resetting { resetModel() }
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
        syncVoice()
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
        tooltip.hideNow()
        confirmTimer?.invalidate()
        confirmTimer = nil
        model.confirming = nil
        guard let panel, panel.isVisible, !isClosing else { return }
        isClosing = true
        syncVoice()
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
        tooltip.hideNow()
        guard let (projects, current) = chatProjects?(), !projects.isEmpty else { return }
        onAction?(.openingMenu)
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

    /// Click on the waveform button: pick the microphone.
    private func showMicMenu(from button: BarButton) {
        tooltip.hideNow()
        guard let (mics, picked, automatic) = microphones?() else { return }
        onAction?(.openingMenu)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(.sectionHeader(title: "Microphone"))
        func add(_ title: String, uid: String?) {
            let item = ActionItem(title: title) { [weak self] in self?.tapped(.microphone(uid)) }
            item.state = uid == picked ? .on : .off
            menu.addItem(item)
        }
        add(automatic.map { "Automatic (\($0))" } ?? "Automatic", uid: nil)
        mics.forEach { add($0.name, uid: $0.uid) }
        menu.addItem(.separator())
        let display = Self.voiceDisplay
        let behind = ActionItem(title: "Waveform behind the bar") { [weak self] in
            let changed = ExplainVoiceDisplay(background: !display.hasBackground, button: display.hasButton)
            UserDefaults.standard.set(changed.rawValue, forKey: DefaultsKey.captureExplainVoiceDisplay)
            self?.refresh()
        }
        behind.state = display.hasBackground ? .on : .off
        menu.addItem(behind)
        menu.addItem(ActionItem(title: "Sound Settings…") {
            guard let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension?input") else { return }
            NSWorkspace.shared.open(url)
        })
        menu.popUp(positioning: menu.items.last, at: NSPoint(x: 0, y: button.bounds.maxY + 28), in: button)
        button.syncHover()
    }

    /// Said above the waveform button for a few seconds ("Couldn’t switch…").
    func showMicNotice(_ text: String) {
        guard let voiceButton, !voiceButton.isHidden, frame != nil else { return }
        tooltip.showImmediately(for: voiceButton, content: .init(title: text, shortcut: nil), barFrame: frame)
        micNotice = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.micNotice == text else { return }
                self.micNotice = nil
                self.tooltip.unhover(button: voiceButton)
            }
        }
    }

    private var micNotice: String?

    private static var voiceDisplay: ExplainVoiceDisplay {
        .saved(UserDefaults.standard.string(forKey: DefaultsKey.captureExplainVoiceDisplay))
    }

    /// Runs the waveform while there is a voice to show, and only then: not
    /// while paused, saving, off screen or switched off.
    private func syncVoice() {
        let display = Self.voiceDisplay
        voiceWave?.isHidden = !display.hasBackground
        voiceButton?.isHidden = !display.hasButton
        let runs = display != .off && !model.isPaused && !model.isSaving && !isClosing && panel?.isVisible == true
        guard runs else {
            guard voiceTimer != nil else { return }
            voiceTimer?.invalidate()
            voiceTimer = nil
            // Leaving: it fades out as it stands. Else it sinks away.
            if isClosing {
                stopVoiceLink()
            } else {
                voiceMeter.clear()
                moveVoice()
            }
            return
        }
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let interval = still ? 0.2 : ExplainVoiceMeter.interval
        guard voiceTimer?.timeInterval != interval else { return }
        voiceTimer?.invalidate()
        voiceMeter.clear()
        voiceMotion = ExplainVoiceWave()
        drawVoice()
        // What was heard before is not news.
        _ = voiceLevels?()
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in self?.stepVoice(still: still) }
        }
        timer.tolerance = interval / 5
        RunLoop.main.add(timer, forMode: .common)
        voiceTimer = timer
    }

    private func stepVoice(still: Bool) {
        let heard = voiceLevels?() ?? []
        if still { voiceMeter.stepStill(heard) } else { voiceMeter.step(heard) }
        moveVoice()
    }

    /// Moves the wave with the screen for as long as there is something to
    /// move; silent, nothing runs but the 20 readings a second.
    private func moveVoice() {
        guard voiceLink == nil, !(voiceMotion.isFlat && voiceMeter.levels.allSatisfy { $0 == 0 }),
              let view = panel?.contentView else { return }
        let link = view.displayLink(target: FrameTicker { [weak self] in self?.tickVoice(by: $0) },
                                    selector: #selector(FrameTicker.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        voiceLink = link
    }

    private func tickVoice(by interval: TimeInterval) {
        voiceMotion.step(toward: voiceMeter.levels, by: interval,
                         still: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        drawVoice()
        if voiceMotion.isFlat { stopVoiceLink() }
    }

    private func stopVoiceLink() {
        voiceLink?.invalidate()
        voiceLink = nil
    }

    private func drawVoice() {
        if voiceWave?.isHidden == false { voiceWave?.show(voiceMotion) }
        if voiceButton?.isHidden == false { voiceButton?.wave?.show(voiceMotion) }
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

    private static var stopShortcut: String {
        GlobalShortcutRole.captureExplain.assignedShortcut()?.displayString ?? "⌘⇧6"
    }

    private static var penShortcut: String {
        let hold = ExplainPenKey.saved(UserDefaults.standard.string(forKey: DefaultsKey.captureExplainPenKey)).symbol
        return hold.map { "\(ExplainPenKey.toggleShortcut) · hold \($0)" } ?? ExplainPenKey.toggleShortcut
    }

    private func tip(for button: BarButton) -> PillTooltip.Content? {
        if button === stopButton {
            let label = model.micWarning.map { "\($0) Stop & copy" } ?? "Stop & copy"
            return .init(title: label, shortcut: Self.stopShortcut)
        }
        if button === voiceButton {
            return .init(title: micNotice ?? model.micName ?? "Microphone", shortcut: nil)
        }
        if button === pauseButton {
            return .init(title: model.isPaused ? "Resume" : "Pause", shortcut: ExplainPenKey.pauseShortcut)
        }
        if button === penButton {
            return .init(title: model.isPenOn ? "Stop drawing" : "Draw", shortcut: Self.penShortcut)
        }
        if button === textButton {
            return .init(title: model.isTextOn ? "Stop writing" : "Write text", shortcut: ExplainPenKey.textShortcut)
        }
        if button === restartButton {
            return .init(title: "Start over", shortcut: nil)
        }
        if button === discardButton {
            let confirming = model.confirming == .discard
            return .init(title: confirming ? "Click again to delete" : "Throw away", shortcut: nil)
        }
        if button === chatButton {
            let place = chatProjects?().current.map { " in \($0.title)" } ?? ""
            return .init(title: "New Ghost chat\(place)", shortcut: "Right-click for project")
        }
        return nil
    }

    private func syncTip(for button: BarButton?) {
        guard let button, let content = tip(for: button) else { return }
        // Keep accessibility description current; native NSView.toolTip doesn't
        // appear on non-activating panels when the app is inactive.
        button.accessibilityLabelText = content.accessibilityText
        tooltip.updateIfActive(for: button, content: content, barFrame: frame)
    }

    /// Throw away takes a second click within three seconds (the button
    /// turns into a red "Delete"), so one stray click never loses a recording.
    private func tapped(_ action: Action) {
        if action != .discard { tooltip.hideNow() }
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
        stopButton?.dimmedTitle = model.isPaused || model.isSaving
        stopButton?.isBusy = model.isSaving
        stopButton?.isEnabled = !model.isSaving
        voiceButton?.isEnabled = !model.isSaving
        syncVoice()
        chatButton?.isEnabled = !model.isSaving
        chatButton?.style = !model.isSaving ? .selected : .plain
        pauseButton?.isEnabled = !model.isSaving
        restartButton?.isEnabled = !model.isSaving
        discardButton?.isEnabled = !model.isSaving
        pauseButton?.symbol = model.isPaused ? "play.fill" : "pause.fill"
        penButton?.style = model.isPenOn ? .selected : .plain
        penButton?.isEnabled = model.canDraw && !model.isPaused && !model.isSaving
        textButton?.style = model.isTextOn ? .selected : .plain
        textButton?.isEnabled = model.canDraw && !model.isPaused && !model.isSaving
        let confirmingDiscard = model.confirming == .discard
        discardButton?.style = confirmingDiscard ? .warning : .plain
        discardButton?.label = confirmingDiscard ? "Delete" : nil
        if model.isSaving {
            tooltip.hideNow()
        } else {
            buttons.forEach { syncTip(for: $0) }
        }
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
        let link = view.displayLink(target: FrameTicker { [weak self] in self?.stepWidths(by: $0) },
                                    selector: #selector(FrameTicker.tick(_:)))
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
    private final class FrameTicker: NSObject {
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
        let chat = BarButton(kind: .send, side: side) { [weak self] in self?.tapped(.newChat(nil)) }
        chat.onRightClick = { [weak self, weak chat] in if let chat { self?.showChatMenu(from: chat) } }
        let voice = BarButton(kind: .voice, side: side) { [weak self] in
            if let self, let button = self.voiceButton { self.showMicMenu(from: button) }
        }
        let pause = BarButton(kind: .icon("pause.fill"), side: side) { [weak self] in self?.tapped(.pause) }
        let pen = BarButton(kind: .icon("pencil.and.scribble"), side: side) { [weak self] in self?.tapped(.pen) }
        let text = BarButton(kind: .icon("textformat"), side: side) { [weak self] in self?.tapped(.text) }
        let restart = BarButton(kind: .icon("arrow.counterclockwise"), side: side) { [weak self] in self?.tapped(.restart) }
        let discard = BarButton(kind: .icon("trash"), side: side) { [weak self] in self?.tapped(.discard) }
        (stopButton, pauseButton, penButton, restartButton, discardButton) = (stop, pause, pen, restart, discard)
        voiceButton = voice
        voice.isHidden = !Self.voiceDisplay.hasButton
        chatButton = chat
        textButton = text
        for button in buttons {
            button.onHover = { [weak self, weak button] in
                guard let self, let button, !self.model.isSaving, let content = self.tip(for: button) else { return }
                button.accessibilityLabelText = content.accessibilityText
                self.tooltip.hover(button: button, content: content, barFrame: self.frame)
            }
            button.onHoverEnd = { [weak self, weak button] in
                guard let self, let button else { return }
                self.tooltip.unhover(button: button)
            }
        }
        buttons.forEach { syncTip(for: $0) }

        let row = NSStackView(views: [stop, voice, Divider(), pause, pen, text, Divider(), restart, discard, chat])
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
        // The system's window shadow comes with a black line around the shape;
        // `PillShadow` draws a soft one without it.
        panel.hasShadow = false
        // Above the pen's ink panels, so it still takes clicks while drawing.
        panel.level = Self.level
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let wave = VoiceWave(look: .background, frame: NSRect(origin: .zero, size: frame.size))
        wave.autoresizingMask = [.width, .height]
        wave.isHidden = !Self.voiceDisplay.hasBackground
        voiceWave = wave
        let background: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: frame)
            glass.cornerRadius = Self.height / 2
            let content = NSView(frame: NSRect(origin: .zero, size: frame.size))
            glass.contentView = content
            content.addSubview(wave)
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
            effect.addSubview(wave)
            effect.addSubview(row)
            background = effect
            pin(row, to: effect)
        }
        background.autoresizingMask = [.width, .height]
        let container = NSView(frame: window)
        container.wantsLayer = true
        let shadow = PillShadow(frame: window, inset: Self.margin)
        shadow.autoresizingMask = [.width, .height]
        container.addSubview(shadow)
        container.addSubview(background)
        panel.contentView = container
        panel.setContentSize(window.size)
        panel.onDragStart = { [weak self] in
            guard let self else { return }
            self.tooltip.hideNow()
            self.buttons.forEach { $0.cancelPress() }
        }
        return panel
    }

    /// For the headless UI probe: shows the tooltip above button `index` immediately.
    func showTooltipForProbe(buttonIndex: Int) {
        guard buttons.indices.contains(buttonIndex) else { return }
        let button = buttons[buttonIndex]
        guard let content = tip(for: button) else { return }
        tooltip.prepare(level: Self.tooltipLevel)
        tooltip.showImmediately(for: button, content: content, barFrame: frame)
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

/// The soft shadow around the bar, only outside it: the glass would pick up
/// anything drawn behind it.
private final class PillShadow: NSView {
    private let inset: CGFloat
    /// Its own layer: AppKit clears a shadow set on a view's own one.
    private let cast = CALayer()
    private let outside = CAShapeLayer()

    init(frame: NSRect, inset: CGFloat) {
        self.inset = inset
        super.init(frame: frame)
        cast.shadowColor = NSColor.black.cgColor
        cast.shadowOpacity = 0.22
        cast.shadowRadius = 8
        cast.shadowOffset = CGSize(width: 0, height: -3)
        outside.fillRule = .evenOdd
        cast.mask = outside
        wantsLayer = true
        layer?.addSublayer(cast)
        shape()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        shape()
    }

    private func shape() {
        let bar = bounds.insetBy(dx: inset, dy: inset)
        guard bar.width >= bar.height, bar.height > 0 else { return }
        let pill = CGPath(roundedRect: bar, cornerWidth: bar.height / 2, cornerHeight: bar.height / 2, transform: nil)
        let around = CGMutablePath()
        around.addRect(bounds)
        around.addPath(pill)
        // At once, in step with the bar as its width eases.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cast.frame = bounds
        cast.shadowPath = pill
        outside.frame = bounds
        outside.path = around
        CATransaction.commit()
    }
}

/// The recorded voice, live. Behind the bar: one smooth, faint wave that fills
/// it from the bottom, higher the louder he speaks; silent, it sinks away. On
/// the button: five round bars, dots when silent. One shape layer each.
private final class VoiceWave: NSView {
    enum Look { case background, button }

    private let look: Look
    private let shape = CAShapeLayer()
    private var motion = ExplainVoiceWave()
    var isDimmed = false { didSet { if isDimmed != oldValue { colour() } } }

    init(look: Look, frame: NSRect) {
        self.look = look
        super.init(frame: frame)
        wantsLayer = true
        if look == .background {
            layer?.cornerRadius = frame.height / 2
            layer?.cornerCurve = .continuous
            layer?.masksToBounds = true
        }
        layer?.addSublayer(shape)
        colour()
        draw()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        draw()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        colour()
    }

    func show(_ motion: ExplainVoiceWave) {
        self.motion = motion
        draw()
    }

    private func colour() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let strength: CGFloat = look == .background ? (dark ? 0.07 : 0.06) : (isDimmed ? 0.3 : 0.85)
        shape.fillColor = (dark ? NSColor.white : NSColor.black).withAlphaComponent(strength).cgColor
        // Blended, as `GlassFill`: a plain grey would muddy the glass.
        if look == .background { shape.compositingFilter = dark ? "plusL" : "plusD" }
        CATransaction.commit()
    }

    private func draw() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = bounds
        shape.path = motion.isFlat && look == .background ? nil : look == .background ? swell() : marks()
        CATransaction.commit()
    }

    private func swell() -> CGPath {
        let path = CGMutablePath()
        let half = bounds.width / 2
        path.move(to: .zero)
        // Close enough together to read as a curve.
        for x in stride(from: 0, to: bounds.width + 3, by: 3) {
            path.addLine(to: CGPoint(x: x, y: motion.height(at: x - half, half: half) * bounds.height))
        }
        path.addLine(to: CGPoint(x: bounds.width + 3, y: 0))
        path.closeSubpath()
        return path
    }

    private func marks() -> CGPath {
        let path = CGMutablePath()
        let width: CGFloat = 2.5, pitch: CGFloat = 4.5, tallest: CGFloat = 18
        // The outer bars stay lower, so it reads as one small mark.
        let fall: [CGFloat] = [1, 0.8, 0.55]
        for place in -2...2 {
            let height = max(width, motion.marks[abs(place)] * tallest * fall[abs(place)])
            path.addRoundedRect(in: CGRect(x: bounds.midX + CGFloat(place) * pitch - width / 2,
                                           y: bounds.midY - height / 2, width: width, height: height),
                                cornerWidth: width / 2, cornerHeight: width / 2)
        }
        return path
    }
}

/// One round button of the bar: an SF Symbol, or the red stop dot with the
/// running time, or the round send arrow. Hover and press fills as on Vorssaint's other panels.
private final class BarButton: NSView {
    enum Kind { case icon(String), stop, send, voice }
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
    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            needsDisplay = true
            wave?.isDimmed = !isEnabled
        }
    }
    /// The voice button's picture.
    private(set) var wave: VoiceWave?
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
    var onHoverEnd: (() -> Void)?
    var onRightClick: (() -> Void)?
    var accessibilityLabelText: String?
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
        case .stop, .voice: break
        }
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        if case .voice = kind {
            let wave = VoiceWave(look: .button, frame: bounds)
            wave.autoresizingMask = [.width, .height]
            addSubview(wave)
            self.wave = wave
        }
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
        case .send, .voice:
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
    override func mouseExited(with event: NSEvent) {
        hovering = false
        onHoverEnd?()
    }

    /// After a menu, which keeps the pointer's leaving to itself.
    func syncHover() {
        guard let window else { return }
        hovering = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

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
            NSColor.systemBlue.setFill()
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
        case .voice:
            break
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
            guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: accessibilityLabelText)?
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

/// Non-activating glass tooltip for the Explain bottom pill.
///
/// `ExplainToolbar`'s `BarPanel` never becomes key and sits at `.screenSaver`
/// level while another app is active, so AppKit's native `NSView.toolTip`
/// never appears over it (and wouldn't be excluded from ScreenCaptureKit).
/// This panel floats right above the bar, is excluded alongside it, shows
/// after 0.3 s, and swaps immediately when moving between pill buttons.
@MainActor
private final class PillTooltip {
    struct Content: Equatable {
        var title: String
        var shortcut: String?

        var accessibilityText: String {
            shortcut.map { "\(title) (\($0))" } ?? title
        }
    }

    private static let showDelay: TimeInterval = 0.3
    private static let switchGrace: TimeInterval = 0.06
    private static let gap: CGFloat = 8
    private static let horizontalPadding: CGFloat = 10
    private static let verticalPadding: CGFloat = 5
    private static let shortcutGap: CGFloat = 7
    private static let titleFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    private static let shortcutFont = NSFont.systemFont(ofSize: 12, weight: .medium)

    var windowNumber: Int? { panel?.windowNumber }

    private var panel: NSPanel?
    private var glassBackground: NSView?
    private var contentView: ContentView?
    private var level: NSWindow.Level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
    private weak var activeButton: NSView?
    private var pendingShow: DispatchWorkItem?
    private var pendingHide: DispatchWorkItem?

    func prepare(level: NSWindow.Level) {
        self.level = level
        let panel = ensurePanel()
        panel.level = level
    }

    func hover(button: NSView, content: Content, barFrame: NSRect?) {
        cancelTimers()
        activeButton = button
        if panel?.isVisible == true {
            show(content: content, over: button, barFrame: barFrame)
            return
        }
        let work = DispatchWorkItem { [weak self, weak button] in
            MainActor.assumeIsolated {
                guard let self, let button, self.activeButton === button,
                      button.window?.isVisible == true else { return }
                self.show(content: content, over: button, barFrame: barFrame)
            }
        }
        pendingShow = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.showDelay, execute: work)
    }

    func unhover(button: NSView) {
        guard activeButton === button else { return }
        pendingShow?.cancel()
        pendingShow = nil
        guard panel?.isVisible == true else {
            activeButton = nil
            return
        }
        let work = DispatchWorkItem { [weak self, weak button] in
            MainActor.assumeIsolated {
                guard let self, self.activeButton === button else { return }
                self.hideNow()
            }
        }
        pendingHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.switchGrace, execute: work)
    }

    func updateIfActive(for button: NSView, content: Content, barFrame: NSRect?) {
        guard activeButton === button else { return }
        if panel?.isVisible == true {
            show(content: content, over: button, barFrame: barFrame)
        } else if pendingShow != nil {
            hover(button: button, content: content, barFrame: barFrame)
        }
    }

    func showImmediately(for button: NSView, content: Content, barFrame: NSRect?) {
        cancelTimers()
        activeButton = button
        show(content: content, over: button, barFrame: barFrame)
    }

    func hideNow() {
        cancelTimers()
        activeButton = nil
        panel?.orderOut(nil)
    }

    private func cancelTimers() {
        pendingShow?.cancel()
        pendingShow = nil
        pendingHide?.cancel()
        pendingHide = nil
    }

    private func show(content: Content, over button: NSView, barFrame: NSRect?) {
        guard let ownerWindow = button.window else { return }
        let panel = ensurePanel()
        panel.level = level
        guard let contentView else { return }

        contentView.content = content
        let size = contentView.fittingSize
        contentView.frame = NSRect(origin: .zero, size: size)
        if #available(macOS 26.0, *), let glass = glassBackground as? NSGlassEffectView {
            glass.frame = NSRect(origin: .zero, size: size)
            glass.cornerRadius = size.height / 2
        } else if let effect = glassBackground {
            effect.frame = NSRect(origin: .zero, size: size)
            effect.layer?.cornerRadius = size.height / 2
        }

        let buttonScreen = ownerWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let anchorBar = barFrame ?? ownerWindow.frame
        let screen = ownerWindow.screen?.visibleFrame
            ?? NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: buttonScreen.midX, y: buttonScreen.midY)) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1920, height: 1080)

        var x = (buttonScreen.midX - size.width / 2).rounded()
        var y = (anchorBar.maxY + Self.gap).rounded()
        if y + size.height > screen.maxY - 4 {
            y = (anchorBar.minY - Self.gap - size.height).rounded()
        }
        x = min(max(screen.minX + 8, x), max(screen.minX + 8, screen.maxX - 8 - size.width))
        y = min(max(screen.minY + 4, y), max(screen.minY + 4, screen.maxY - 4 - size.height))

        panel.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
        panel.orderFrontRegardless()
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let initial = NSRect(x: -10_000, y: -10_000, width: 120, height: 28)
        let panel = TooltipPanel(contentRect: initial, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // No system shadow: its black line, as on the bar.
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = level
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let view = ContentView(frame: NSRect(origin: .zero, size: initial.size))
        let background: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: initial.size))
            glass.cornerRadius = initial.height / 2
            glass.contentView = view
            background = glass
        } else {
            let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: initial.size))
            effect.material = .toolTip
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = initial.height / 2
            effect.layer?.cornerCurve = .continuous
            effect.layer?.masksToBounds = true
            effect.addSubview(view)
            background = effect
        }
        background.autoresizingMask = [.width, .height]
        panel.contentView = background
        self.panel = panel
        self.glassBackground = background
        self.contentView = view
        return panel
    }

    private final class TooltipPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private final class ContentView: NSView {
        var content = Content(title: "", shortcut: nil) {
            didSet {
                if content != oldValue { needsDisplay = true }
            }
        }

        override var isFlipped: Bool { false }

        override var fittingSize: NSSize {
            let titleSize = (content.title as NSString).size(withAttributes: [.font: PillTooltip.titleFont])
            var width = PillTooltip.horizontalPadding * 2 + ceil(titleSize.width)
            var height = ceil(titleSize.height)
            if let shortcut = content.shortcut, !shortcut.isEmpty {
                let keySize = (shortcut as NSString).size(withAttributes: [.font: PillTooltip.shortcutFont])
                width += PillTooltip.shortcutGap + ceil(keySize.width)
                height = max(height, ceil(keySize.height))
            }
            return NSSize(width: width, height: height + PillTooltip.verticalPadding * 2)
        }

        override func draw(_ dirtyRect: NSRect) {
            let titleAttributes: [NSAttributedString.Key: Any] = [
                .font: PillTooltip.titleFont,
                .foregroundColor: NSColor.labelColor,
            ]
            let titleString = content.title as NSString
            let titleSize = titleString.size(withAttributes: titleAttributes)
            let x = PillTooltip.horizontalPadding
            let titleY = ((bounds.height - titleSize.height) / 2).rounded()
            titleString.draw(at: NSPoint(x: x, y: titleY), withAttributes: titleAttributes)

            if let shortcut = content.shortcut, !shortcut.isEmpty {
                let keyAttributes: [NSAttributedString.Key: Any] = [
                    .font: PillTooltip.shortcutFont,
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
                let keyString = shortcut as NSString
                let keySize = keyString.size(withAttributes: keyAttributes)
                let keyX = x + ceil(titleSize.width) + PillTooltip.shortcutGap
                let keyY = ((bounds.height - keySize.height) / 2).rounded()
                keyString.draw(at: NSPoint(x: keyX, y: keyY), withAttributes: keyAttributes)
            }
        }
    }
}
