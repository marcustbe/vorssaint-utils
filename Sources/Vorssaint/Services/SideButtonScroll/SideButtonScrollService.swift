// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import ApplicationServices
import Combine
import CoreGraphics
import Darwin
import Foundation
import os

/// Scrolls up and down with the side buttons of a Logitech mouse while ⌘ is
/// held. Without ⌘ the buttons keep whatever Logi Options+ makes them do.
///
/// The tap runs on the shared pointer thread: it sees every key typed, and
/// typing must never wait for this app's drawing. Nothing is installed while
/// the feature is off. Requires Accessibility.
final class SideButtonScrollService: ObservableObject {
    static let shared = SideButtonScrollService()

    @Published private(set) var isRunning = false

    /// One line per press of a side button, never for the keyboard.
    private static let log = Logger(subsystem: "com.vorssaint.utils", category: "sideButtonScroll")

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    /// Guards everything below, shared by the tap callback and the frames.
    private let lock = NSLock()
    private var custody = SideButtonScrollSupport.Custody()
    private var motion = SideButtonScrollSupport.Motion()
    private var reports = SideButtonScrollSupport.ButtonReports()
    /// The first messages heard with ⌘ down go to the log, for a mouse that
    /// turns out to report differently.
    private var loggedMessages = 0
    private var frames: DispatchSourceTimer?
    private let frameQueue = DispatchQueue(label: "com.vorssaint.sideButtonScroll", qos: .userInteractive)

    /// Listens to the mouse itself, for how long a button is held. Without it
    /// a press still scrolls one step.
    private var mouse: SideButtonMouseLink?

    private init() {
        SessionActivity.shared.onChange { [weak self] _ in self?.syncWithPreferences() }
    }

    func syncWithPreferences() {
        let wanted = AppFeature.sideButtonScroll.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.sideButtonScrollEnabled)
        if SessionActivitySupport.tapShouldRun(featureWanted: wanted,
                                               accessibilityGranted: AXIsProcessTrusted(),
                                               sessionIsActive: SessionActivity.shared.isActive) {
            start()
        } else {
            stop()
        }
    }

    func suspend() { stop() }

    private func start() {
        if let tap {
            if CGEvent.tapIsEnabled(tap: tap) { return }
            stop()
        }
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.keyUp.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let service = Unmanaged<SideButtonScrollService>.fromOpaque(userInfo).takeUnretainedValue()
                return service.handle(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            isRunning = false
            return
        }
        self.tap = tap
        runLoopSource = source
        PointerTapRunLoop.add(source)
        CGEvent.tapEnable(tap: tap, enable: true)
        startListeningToMouse()
        isRunning = true
    }

    private func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let runLoopSource { PointerTapRunLoop.remove(runLoopSource, invalidating: tap) }
        tap = nil
        runLoopSource = nil
        stopListeningToMouse()
        lock.withLock {
            custody = .init()
            reports = .init()
            motion.cancel()
            stopFrames()
        }
        if isRunning { isRunning = false }
    }

    /// Runs on the pointer thread.
    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.withLock { motion.release(at: Self.now) }
            // Rebuilt from the preferences: a session switched away or a
            // revoked grant must not switch the tap back on.
            DispatchQueue.main.async { [weak self] in self?.syncWithPreferences() }
            return Unmanaged.passUnretained(event)
        }
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard let direction = SideButtonScrollSupport.direction(forKeyCode: keyCode),
              Self.isFromLogiAgent(event) else {
            return Unmanaged.passUnretained(event)
        }
        let now = Self.now
        return lock.withLock {
            switch type == .keyDown
                ? custody.keyDown(keyCode, command: Self.commandIsHeld, at: now)
                : custody.keyUp(keyCode, at: now) {
            case .pass:
                return Unmanaged.passUnretained(event)
            case .begin:
                Self.log.notice("scroll begins, direction \(direction, privacy: .public)")
                motion.press(direction, at: now)
                startFrames()
                // Its own message should have come first: a mouse not heard yet.
                DispatchQueue.main.async { [weak self] in self?.mouse?.refresh() }
            case .hold:
                break
            case .end:
                Self.log.notice("scroll button released")
                motion.release(at: now)
            }
            return nil
        }
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Read from the keyboard itself: the agent sets its own flags on what it
    /// types, and they need not include a ⌘ held on another device.
    private static var commandIsHeld: Bool {
        SideButtonScrollSupport.isCommandOnly(CGEventSource.flagsState(.hidSystemState))
    }

    private static func isFromLogiAgent(_ event: CGEvent) -> Bool {
        guard let pid = pid_t(exactly: event.getIntegerValueField(.eventSourceUnixProcessID)), pid > 0 else {
            return false
        }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
        return SideButtonScrollSupport.isAgent(executablePath: String(cString: path))
    }

    // MARK: - The mouse's own reports

    private func startListeningToMouse() {
        guard mouse == nil else { return }
        mouse = SideButtonMouseLink(queue: frameQueue, log: Self.log, onMessage: { [weak self] message in
            guard let report = SideButtonScrollSupport.ButtonReports.report(fromBluetooth: message) else { return }
            self?.handleReport(report)
        }, onLost: { [weak self] in
            guard let self else { return }
            lock.withLock {
                self.reports = .init()
                self.motion.release(at: Self.now)
            }
        })
    }

    private func stopListeningToMouse() {
        mouse?.cancel()
        mouse = nil
    }

    private func handleReport(_ report: [UInt8]) {
        let now = Self.now
        lock.withLock {
            if loggedMessages < 40, Self.commandIsHeld {
                loggedMessages += 1
                Self.log.notice("message \(report.map { String(format: "%02x", $0) }.joined(separator: " "), privacy: .public)")
            }
            for change in reports.read(report) {
                guard let direction = SideButtonScrollSupport.direction(forKeyCode: change.keyCode) else { continue }
                if change.isDown, custody.buttonDown(change.keyCode, command: Self.commandIsHeld) {
                    Self.log.notice("button held, direction \(direction, privacy: .public)")
                    motion.press(direction, at: now)
                    startFrames()
                } else if !change.isDown, custody.buttonUp(change.keyCode, at: now) {
                    Self.log.notice("button let go")
                    motion.release(at: now)
                }
            }
        }
    }

    // MARK: - Frames

    /// Call with the lock held.
    private func startFrames() {
        guard frames == nil else { return }
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: frameQueue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 120.0, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.emitFrame() }
        frames = timer
        timer.resume()
    }

    /// Call with the lock held.
    private func stopFrames() {
        frames?.cancel()
        frames = nil
    }

    private func emitFrame() {
        let pixels: Int32 = lock.withLock {
            guard frames != nil else { return 0 }
            // Letting go of ⌘ ends the scroll even with the button still down.
            if motion.isHeld, !Self.commandIsHeld { motion.release(at: Self.now) }
            let pixels = motion.advance(to: Self.now)
            if !motion.isActive { stopFrames() }
            return pixels
        }
        guard pixels != 0,
              let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                  wheel1: pixels, wheel2: 0, wheel3: 0) else { return }
        // ⌘ is down, and apps such as Figma zoom on ⌘-scroll: send it plain.
        event.flags = []
        // Keeps Vorssaint's own wheel features off it.
        event.setIntegerValueField(.eventSourceUserData, value: ScrollWheelSupport.syntheticTag)
        event.post(tap: .cgSessionEventTap)
    }
}
