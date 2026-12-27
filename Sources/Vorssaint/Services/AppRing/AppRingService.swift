// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// Hold a key on its own and a ring of favourite apps appears around the
/// pointer; point at one and let go to switch to it.
///
/// The keyboard tap runs on a thread of its own, so the ring answers even when
/// the main thread is busy, and the ring's panel never becomes key: the app in
/// front keeps every keystroke the ring doesn't use itself.
final class AppRingService: ObservableObject {
    static let shared = AppRingService()

    @Published private(set) var apps: [AppRingApp] = []
    @Published private(set) var highlighted: Int?
    @Published private(set) var isShowing = false

    // MARK: Tap-thread state (guarded by `lock`)

    private enum Phase { case idle, armed, shown, suppressed }

    private let lock = NSLock()
    private var phase: Phase = .idle
    private var armToken = 0
    private var trigger: AppRingTrigger = .option
    private var swallowedKeyUps = Set<Int64>()
    private var swallowMouseUp = false
    /// Tab trigger: whether the held Tab's key-down already reached the app
    /// (so its key-up must too).
    private var tabDownDelivered = false
    /// Marks events the ring posts itself, so its own tap lets them through.
    private static let syntheticMarker: Int64 = 0x5652_494E_47 // "VRING"

    private var tap: CFMachPort?
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?
    private var retryTimer: Timer?

    // MARK: Main-thread session state

    private var panel: NSPanel?
    private var center: CGPoint = .zero
    private var keyboardAnchor: CGPoint?
    private var moveMonitors: [Any] = []

    private init() {}

    private var wanted: Bool {
        AppFeature.appRing.isAvailable && UserDefaults.standard.bool(forKey: DefaultsKey.appRingEnabled)
    }

    func syncWithPreferences() {
        let trigger = AppRingTrigger.sanitized(UserDefaults.standard.string(forKey: DefaultsKey.appRingTrigger))
        lock.withLock { self.trigger = trigger }
        // Holding fn for the ring must not also open the emoji picker.
        GlobeKeyGuard.shared.setClaim(.appRing, wanted && trigger == .fn)
        if wanted {
            startTap()
        } else {
            stopTap()
            dismiss()
        }
        panel?.appearance = AppRingAppearance.sanitized(
            UserDefaults.standard.string(forKey: DefaultsKey.appRingAppearance)).nsAppearance
    }

    func suspend() {
        stopTap()
        dismiss()
    }

    // MARK: Event tap

    private func startTap() {
        guard tapThread == nil else { return }
        guard AXIsProcessTrusted() else {
            scheduleRetry()
            return
        }
        retryTimer?.invalidate()
        retryTimer = nil
        let thread = Thread { [weak self] in self?.runTap() }
        thread.name = "Vorssaint App Ring tap"
        thread.qualityOfService = .userInteractive
        tapThread = thread
        thread.start()
    }

    /// Accessibility can be granted at any time; look again now and then
    /// while the ring is switched on but can't listen yet.
    private func scheduleRetry() {
        guard retryTimer == nil else { return }
        retryTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard self.wanted else {
                self.retryTimer?.invalidate()
                self.retryTimer = nil
                return
            }
            if AXIsProcessTrusted() { self.startTap() }
        }
    }

    private func runTap() {
        let types: [CGEventType] = [.flagsChanged, .keyDown, .keyUp,
                                    .leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                return Unmanaged<AppRingService>.fromOpaque(info).takeUnretainedValue()
                    .handle(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            DispatchQueue.main.async { [weak self] in
                self?.tapThread = nil
                self?.scheduleRetry()
            }
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        let runLoop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(runLoop, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        lock.withLock {
            self.tap = tap
            self.tapRunLoop = runLoop
        }
        CFRunLoopRun()
        CGEvent.tapEnable(tap: tap, enable: false)
        CFRunLoopRemoveSource(runLoop, source, .commonModes)
        CFMachPortInvalidate(tap)
    }

    private func stopTap() {
        retryTimer?.invalidate()
        retryTimer = nil
        let runLoop: CFRunLoop? = lock.withLock {
            let loop = tapRunLoop
            tap = nil
            tapRunLoop = nil
            phase = .idle
            swallowedKeyUps.removeAll()
            swallowMouseUp = false
            tabDownDelivered = false
            return loop
        }
        if let runLoop { CFRunLoopStop(runLoop) }
        tapThread = nil
    }

    private static let arrowLeft: Int64 = 123, arrowRight: Int64 = 124
    private static let arrowDown: Int64 = 125, arrowUp: Int64 = 126
    private static let escape: Int64 = 53, returnKey: Int64 = 36, enter: Int64 = 76, tab: Int64 = 48
    /// Number row 1…9, then 0, as physical key codes (not sequential).
    private static let digitKeys: [Int64] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]

    /// Runs on the tap thread: decide quickly, hand the work to the main thread.
    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = lock.withLock({ self.tap }) { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticMarker { return pass }
        lock.lock()
        defer { lock.unlock() }
        if trigger.isKey, let result = handleTabTrigger(type: type, event: event) {
            return result
        }
        switch type {
        case .flagsChanged where trigger.isKey:
            return pass
        case .flagsChanged:
            let flags = event.flags
            if trigger.isHeldAlone(flags) {
                if phase == .idle {
                    phase = .armed
                    armToken &+= 1
                    let token = armToken
                    DispatchQueue.main.async { [weak self] in self?.armed(token: token) }
                }
            } else if !trigger.isHeld(flags) {
                // The key was let go.
                switch phase {
                case .shown:
                    phase = .idle
                    DispatchQueue.main.async { [weak self] in self?.commit() }
                    // fn's release would also run the system's Globe action (emoji, dictation…).
                    if trigger == .fn { return nil }
                case .armed, .suppressed:
                    phase = .idle
                case .idle: break
                }
            } else {
                // Another modifier joined: this is a shortcut, not the ring.
                switch phase {
                case .armed: phase = .suppressed
                case .shown:
                    phase = .suppressed
                    DispatchQueue.main.async { [weak self] in self?.dismiss() }
                default: break
                }
            }
            return pass

        case .keyDown:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            switch phase {
            case .armed:
                // ⌥ plus a letter types a character; the ring stays away.
                phase = .suppressed
                return pass
            case .shown:
                let ringKeys: Set<Int64> = [Self.arrowLeft, Self.arrowRight, Self.arrowUp, Self.arrowDown,
                                            Self.escape, Self.returnKey, Self.enter, Self.tab]
                if ringKeys.contains(code) || Self.digitKeys.contains(code) {
                    swallowedKeyUps.insert(code)
                    let shift = event.flags.contains(.maskShift)
                    DispatchQueue.main.async { [weak self] in self?.handleKey(code, shift: shift) }
                    return nil
                }
                // Any other key closes the ring and still reaches the app.
                phase = .suppressed
                DispatchQueue.main.async { [weak self] in self?.dismiss() }
                return pass
            default:
                return pass
            }

        case .keyUp:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            return swallowedKeyUps.remove(code) != nil ? nil : pass

        case .leftMouseDown:
            switch phase {
            case .armed:
                phase = .suppressed // ⌥-click belongs to the app under the pointer.
                return pass
            case .shown:
                phase = .suppressed
                swallowMouseUp = true
                DispatchQueue.main.async { [weak self] in self?.commit() }
                return nil
            default: return pass
            }

        case .leftMouseUp:
            if swallowMouseUp {
                swallowMouseUp = false
                return nil
            }
            return pass

        case .rightMouseDown, .otherMouseDown:
            switch phase {
            case .armed:
                phase = .suppressed
                return pass
            case .shown:
                phase = .suppressed
                DispatchQueue.main.async { [weak self] in self?.dismiss() }
                return nil
            default: return pass
            }

        default:
            return pass
        }
    }

    private static let shortcutModifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]

    /// Hold-Tab handling, under `lock` on the tap thread. Tab's key-down is
    /// held back until it's clear what it is: let go before the ring shows
    /// and it is replayed as a normal Tab; another key or a click first, and
    /// Tab is replayed ahead of it. Returns nil to fall through to the
    /// shared handling (`.some(nil)` swallows the event).
    private func handleTabTrigger(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>?? {
        let pass = Unmanaged.passUnretained(event)
        let code = type == .keyDown || type == .keyUp
            ? event.getIntegerValueField(.keyboardEventKeycode) : -1
        let isRepeat = type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        if code == Self.tab, type == .keyDown {
            switch phase {
            case .idle:
                guard !isRepeat, event.flags.intersection(Self.shortcutModifiers).isEmpty else { return .some(pass) }
                phase = .armed
                tabDownDelivered = false
                armToken &+= 1
                let token = armToken
                DispatchQueue.main.async { [weak self] in self?.armed(token: token) }
                return .some(nil)
            case .armed, .shown:
                return .some(nil) // auto-repeat while held
            case .suppressed:
                return .some(tabDownDelivered ? pass : nil)
            }
        }
        if code == Self.tab, type == .keyUp {
            switch phase {
            case .armed:
                phase = .idle
                Self.postTab(down: true)
                Self.postTab(down: false)
                return .some(nil)
            case .shown:
                phase = .idle
                DispatchQueue.main.async { [weak self] in self?.commit() }
                return .some(nil)
            case .suppressed:
                phase = .idle
                return .some(tabDownDelivered ? pass : nil)
            case .idle:
                return .some(pass)
            }
        }
        guard phase == .armed else { return nil }
        switch type {
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown:
            // Typing fast or Tab-clicking: Tab goes first, then this event.
            phase = .suppressed
            tabDownDelivered = true
            Self.postTab(down: true)
            if let copy = event.copy() {
                copy.setIntegerValueField(.eventSourceUserData, value: Self.syntheticMarker)
                copy.post(tap: .cgSessionEventTap)
                return .some(nil)
            }
            return .some(pass)
        default:
            return nil
        }
    }

    private static func postTab(down: Bool) {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(tab), keyDown: down) else { return }
        event.flags = []
        event.setIntegerValueField(.eventSourceUserData, value: syntheticMarker)
        event.post(tap: .cgSessionEventTap)
    }

    // MARK: Session (main thread)

    private func armed(token: Int) {
        var delay = AppRingDelay.sanitized(UserDefaults.standard.string(forKey: DefaultsKey.appRingDelay)).seconds
        // A held Tab needs a moment, or every Tab press would flash the ring.
        if lock.withLock({ trigger.isKey }) { delay = max(delay, 0.2) }
        if delay <= 0 {
            show(token: token)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.show(token: token) }
        }
    }

    private func show(token: Int) {
        let ids = AppRingSupport.decode(UserDefaults.standard.string(forKey: DefaultsKey.appRingApps))
        let resolved = AppRingSupport.resolve(ids)
        let proceed: Bool = lock.withLock {
            guard phase == .armed, armToken == token else { return false }
            phase = resolved.isEmpty ? .suppressed : .shown
            return !resolved.isEmpty
        }
        guard proceed else { return }

        apps = resolved
        highlighted = nil
        keyboardAnchor = nil
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        let frame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        center = AppRingSupport.clampedCenter(pointer, in: frame, count: resolved.count)

        let panel = ensurePanel()
        panel.appearance = AppRingAppearance.sanitized(
            UserDefaults.standard.string(forKey: DefaultsKey.appRingAppearance)).nsAppearance
        let size = AppRingSupport.panelSize
        panel.setFrame(NSRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size),
                       display: false)
        isShowing = true
        panel.orderFrontRegardless()
        installMoveMonitors()
        pointerMoved()
    }

    private func handleKey(_ code: Int64, shift: Bool) {
        guard isShowing, !apps.isEmpty else { return }
        switch code {
        case Self.escape:
            setPhaseAfterSession()
            dismiss()
        case Self.returnKey, Self.enter:
            setPhaseAfterSession()
            commit()
        case Self.arrowRight, Self.arrowDown:
            step(by: 1)
        case Self.arrowLeft, Self.arrowUp:
            step(by: -1)
        case Self.tab:
            step(by: shift ? -1 : 1)
        default:
            if let index = Self.digitKeys.firstIndex(of: code), index < apps.count {
                highlighted = index
                setPhaseAfterSession()
                commit()
            }
        }
    }

    /// After a choice made while the key is still down, its release must not
    /// bring the ring straight back.
    private func setPhaseAfterSession() {
        lock.withLock { if phase == .shown { phase = .suppressed } }
    }

    private func step(by delta: Int) {
        let count = apps.count
        if let current = highlighted {
            highlighted = ((current + delta) % count + count) % count
        } else {
            highlighted = delta > 0 ? 0 : count - 1
        }
        // Keyboard picks hold until the pointer really moves.
        keyboardAnchor = NSEvent.mouseLocation
        announceHighlight()
    }

    private func pointerMoved() {
        guard isShowing else { return }
        let point = NSEvent.mouseLocation
        if let anchor = keyboardAnchor {
            if hypot(point.x - anchor.x, point.y - anchor.y) < 6 { return }
            keyboardAnchor = nil
        }
        let index = AppRingSupport.index(dx: point.x - center.x, dy: point.y - center.y, count: apps.count)
        if index != highlighted {
            highlighted = index
            announceHighlight()
        }
    }

    private func announceHighlight() {
        guard NSWorkspace.shared.isVoiceOverEnabled, let index = highlighted, apps.indices.contains(index) else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: apps[index].name,
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private func commit() {
        guard isShowing else { return }
        let choice = highlighted.flatMap { apps.indices.contains($0) ? apps[$0] : nil }
        dismiss()
        guard let choice else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        // Launches it if it isn't running, brings it forward if it is.
        NSWorkspace.shared.openApplication(at: choice.url, configuration: configuration) { _, error in
            guard error != nil else { return }
            DispatchQueue.main.async { NSWorkspace.shared.open(choice.url) }
        }
    }

    private func dismiss() {
        removeMoveMonitors()
        guard isShowing else { return }
        isShowing = false
        highlighted = nil
        panel?.orderOut(nil)
    }

    private func installMoveMonitors() {
        removeMoveMonitors()
        let types: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: types, handler: { [weak self] _ in
            self?.pointerMoved()
        }) {
            moveMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: types, handler: { [weak self] event in
            self?.pointerMoved()
            return event
        }) {
            moveMonitors.append(local)
        }
    }

    private func removeMoveMonitors() {
        moveMonitors.forEach(NSEvent.removeMonitor)
        moveMonitors.removeAll()
    }

    private final class RingPanel: OverlayPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let size = AppRingSupport.panelSize
        let panel = RingPanel(contentRect: NSRect(x: 0, y: 0, width: size, height: size),
                              styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        panel.title = "App Ring"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let host = NSHostingView(rootView: AppRingView())
        host.sizingOptions = []
        panel.contentView = host
        self.panel = panel
        return panel
    }

    /// Headless checks only: shows the ring with a given highlight without a key press.
    func debugShow(at point: CGPoint, highlighted: Int?) {
        apps = AppRingSupport.resolve(AppRingSupport.decode(
            UserDefaults.standard.string(forKey: DefaultsKey.appRingApps)))
        center = point
        let panel = ensurePanel()
        let size = AppRingSupport.panelSize
        panel.setFrame(NSRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size),
                       display: false)
        isShowing = true
        self.highlighted = highlighted
        panel.orderFrontRegardless()
    }

    var debugPanel: NSPanel? { panel }
}
