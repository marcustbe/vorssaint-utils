// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// Takes `⇧D` for the Explain pen. It runs on its own thread, not the main
/// one: while the main thread is busy (frames, speech) a main-thread tap is
/// late or gets switched off by macOS, and then ⇧D reaches the app in front
/// and types there.
final class ExplainPenKeyTap: @unchecked Sendable {
    /// Called on the main thread when ⇧D turns the pen on or off.
    private let onToggle: @MainActor () -> Void
    private let lock = NSLock()
    private var enabled = false
    private var textBoxFocused = false
    private var lastTyped: TimeInterval = -.infinity
    /// Whether the last ⇧D press was taken, so its key repeats go the same way.
    private var tookLastToggle = false
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?

    init(onToggle: @escaping @MainActor () -> Void) {
        self.onToggle = onToggle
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
        thread.name = "Explain pen key"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return made
    }

    func stop() {
        let (tap, loop) = lock.withLock {
            defer { self.tap = nil; self.runLoop = nil; enabled = false }
            return (self.tap, self.runLoop)
        }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let loop { CFRunLoopStop(loop) }
    }

    /// Off while paused: then ⇧D is an ordinary key.
    func setEnabled(_ value: Bool) { lock.withLock { enabled = value } }

    func setTextBoxFocused(_ value: Bool) { lock.withLock { textBoxFocused = value } }

    private enum Outcome { case pass, swallow, toggle }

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
            let typing = ExplainPenKey.isTyping(textBoxFocused: textBoxFocused, sinceLastKey: now - lastTyped)
            switch ExplainPenKey.action(code: code, flags: flags, isRepeat: isRepeat, typing: typing) {
            case .toggle:
                tookLastToggle = enabled
                if enabled { return .toggle }
            // Holding ⇧D doesn't flicker the pen.
            case .repeatLast:
                if tookLastToggle { return .swallow }
            case .pass:
                break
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
        }
    }
}
