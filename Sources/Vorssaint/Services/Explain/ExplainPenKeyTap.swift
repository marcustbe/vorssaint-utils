// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// Takes `⇧D` (pen), `⇧T` (text) and `⇧S` (pause/resume) while Explain records. Runs on its
/// own thread, not the main one: while the main thread is busy (frames, speech)
/// a main-thread tap is late or gets switched off by macOS, and then the key
/// reaches the app in front and types there.
final class ExplainPenKeyTap: @unchecked Sendable {
    /// Called on the main thread when ⇧D turns the pen on or off.
    private let onToggle: @MainActor () -> Void
    /// Called on the main thread when ⇧T turns the text tool on or off.
    private let onText: @MainActor () -> Void
    /// Called on the main thread when ⇧S pauses or resumes recording.
    private let onPause: @MainActor () -> Void
    private let lock = NSLock()
    private var penEnabled = false
    private var pauseEnabled = false
    private var textBoxFocused = false
    private var typingOnScreen = false
    private var lastTyped: TimeInterval = -.infinity
    /// The key code of the last shortcut press taken, so its key repeats are swallowed too.
    private var tookLastCode: Int64?
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?

    init(onToggle: @escaping @MainActor () -> Void, onText: @escaping @MainActor () -> Void = {},
         onPause: @escaping @MainActor () -> Void = {}) {
        self.onToggle = onToggle
        self.onText = onText
        self.onPause = onPause
    }

    /// Starts the tap; false without the Accessibility grant.
    func start() -> Bool {
        let ready = DispatchSemaphore(value: 0)
        var made = false
        let thread = Thread { [self] in
            let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
            let callback: CGEventTapCallBack = { _, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                let keys = Unmanaged<ExplainPenKeyTap>.fromOpaque(info).takeUnretainedValue()
                return keys.handle(type: type, event: event) ? nil : Unmanaged.passUnretained(event)
            }
            guard let created = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                                  options: .defaultTap, eventsOfInterest: mask,
                                                  callback: callback,
                                                  userInfo: Unmanaged.passUnretained(self).toOpaque())
            else { ready.signal(); return }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
            let loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(loop, source, .commonModes)
            CGEvent.tapEnable(tap: created, enable: true)
            lock.withLock {
                tap = created
                runLoop = loop
            }
            made = true
            ready.signal()
            CFRunLoopRun()
            CFRunLoopRemoveSource(loop, source, .commonModes)
        }
        thread.name = "Explain keys"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return made
    }

    func stop() {
        let (tap, loop) = lock.withLock {
            defer { self.tap = nil; self.runLoop = nil; penEnabled = false; pauseEnabled = false }
            return (self.tap, self.runLoop)
        }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let loop { CFRunLoopStop(loop) }
    }

    /// Off while paused: then ⇧D and ⇧T are ordinary keys.
    func setEnabled(_ value: Bool) { lock.withLock { penEnabled = value } }

    /// Stays on while paused so ⇧S can resume.
    func setPauseEnabled(_ value: Bool) { lock.withLock { pauseEnabled = value } }

    func setTextBoxFocused(_ value: Bool) { lock.withLock { textBoxFocused = value } }

    /// Every key types while words are written on the screen (`ExplainTextBox`).
    func setTypingOnScreen(_ value: Bool) { lock.withLock { typingOnScreen = value } }

    private enum Outcome { case pass, swallow, toggle, text, pause }

    /// True swallows the key.
    private func handle(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = lock.withLock({ tap }) { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard type == .keyDown else { return false }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let now = ProcessInfo.processInfo.systemUptime
        let outcome: Outcome = lock.withLock {
            let typing = typingOnScreen || ExplainPenKey.isTyping(textBoxFocused: textBoxFocused, sinceLastKey: now - lastTyped)
            switch ExplainPenKey.action(code: code, flags: flags, isRepeat: isRepeat, typing: typing) {
            case .toggle:
                tookLastCode = penEnabled ? code : nil
                if penEnabled { return .toggle }
            case .text:
                tookLastCode = penEnabled ? code : nil
                if penEnabled { return .text }
            case .pause:
                tookLastCode = pauseEnabled ? code : nil
                if pauseEnabled { return .pause }
            // Holding a shortcut doesn't flicker.
            case .repeatLast:
                if tookLastCode == code { return .swallow }
            case .pass:
                tookLastCode = nil
            }
            if ExplainPenKey.countsAsTyping(flags: flags) { lastTyped = now }
            return .pass
        }
        switch outcome {
        case .pass: return false
        case .swallow: return true
        case .toggle:
            DispatchQueue.main.async { [onToggle] in MainActor.assumeIsolated { onToggle() } }
            return true
        case .text:
            DispatchQueue.main.async { [onText] in MainActor.assumeIsolated { onText() } }
            return true
        case .pause:
            DispatchQueue.main.async { [onPause] in MainActor.assumeIsolated { onPause() } }
            return true
        }
    }
}
