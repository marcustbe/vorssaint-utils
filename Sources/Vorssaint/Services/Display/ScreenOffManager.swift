// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import CoreGraphics
import IOKit.pwr_mgt

/// "Turn off the display" without sleeping it, so the Mac keeps working and
/// never locks: the built-in panel and the keyboard backlight go to 0 and a
/// black panel covers every screen. Display sleep is what locks the Mac
/// (`pmset displaysleepnow` did), so it is held off while dark, together with
/// idle system sleep. Any key or click brings back the saved levels; pointer
/// movement does not. Ported from the standalone Blackout app.
final class ScreenOffManager: ObservableObject {
    static let shared = ScreenOffManager()

    @Published private(set) var isActive = false

    /// The click or Return that started it must not end it.
    private static let wakeGrace: TimeInterval = 0.5

    private var covers: [NSPanel] = []
    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var timer: Timer?
    private var signalSources: [DispatchSourceSignal] = []
    private var assertions: [IOPMAssertionID] = []
    private var savedDisplays: [CGDirectDisplayID: Float] = [:]
    private var savedKeyboards: [(id: UInt64, brightness: Float, auto: Bool)] = []
    /// External monitors put in DDC power-off, so their backlight goes out too.
    private var poweredOffMonitors: [CGDirectDisplayID] = []
    private var previousApp: NSRunningApplication?
    private var startedAt = Date.distantPast
    private lazy var keyboard = ScreenOffKeyboardBacklight()

    private init() {
        // A switched-away session can't take keys, so leaving it ends the dark.
        SessionActivity.shared.onChange { [weak self] active in
            if !active { self?.stop() }
        }
        // A locked Mac sends the keys to the lock screen, so they would never
        // wake the dark and the password field would stay unseen.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(screenLocked),
            name: Notification.Name("com.apple.screenIsLocked"), object: nil,
            suspensionBehavior: .deliverImmediately)
    }

    @objc private func screenLocked() {
        DispatchQueue.main.async { [weak self] in self?.stop() }
    }

    func toggle() { isActive ? stop() : start() }

    func start() {
        guard !isActive else { return }
        isActive = true
        startedAt = Date()

        for type in [kIOPMAssertionTypePreventUserIdleDisplaySleep, kIOPMAssertionTypePreventUserIdleSystemSleep] {
            var id = IOPMAssertionID(0)
            if IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                           "Vorssaint keeps the Mac awake while the display is off" as CFString,
                                           &id) == kIOReturnSuccess {
                assertions.append(id)
            }
        }

        savedDisplays = [:]
        for display in Self.builtInDisplays() {
            var value: Float = 0
            if let get = BrightnessBridge.getBrightness, get(display, &value) == 0 {
                savedDisplays[display] = value
            }
        }
        savedKeyboards = keyboard.ids.compactMap { id in
            guard let brightness = keyboard.brightness(id) else { return nil }
            return (id, brightness, keyboard.isAutoBrightnessEnabled(id))
        }
        // Auto brightness would turn the keyboard light back on.
        for saved in savedKeyboards where saved.auto {
            keyboard.setAutoBrightness(false, id: saved.id)
        }
        applyDarkness()

        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == NSRunningApplication.current.processIdentifier ? nil : front
        showCovers()
        poweredOffMonitors = BrightnessService.shared.ddcDisplayIDs
        BrightnessService.shared.setDDCPower(false, for: poweredOffMonitors)
        // Keys only reach a key window of the active app.
        NSApp.activate(ignoringOtherApps: true)
        covers.first?.makeKey()
        NSCursor.hide()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isActive else { return event }
            self.wake()
            return nil
        }
        // Another app taking focus while dark would get the keys, so take it back.
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.isActive else { return }
            NSApp.activate(ignoringOtherApps: true)
            self.covers.first?.makeKeyAndOrderFront(nil)
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.isActive else { return }
            self.showCovers()
            self.covers.first?.makeKey()
        }
        // Ambient light and the brightness keys can bring the levels back up.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.applyDarkness()
        }
        // A kill skips applicationWillTerminate and would leave the screen at
        // 0: restore first, then die from the same signal as before.
        signalSources = [SIGTERM, SIGINT, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                self?.stop()
                signal(number, SIG_DFL)
                raise(number)
            }
            source.resume()
            return source
        }
    }

    /// Ends the dark from a key or click, after the starting input has passed.
    func wake() {
        guard Date().timeIntervalSince(startedAt) > Self.wakeGrace else { return }
        stop()
    }

    func stop() {
        guard isActive else { return }
        isActive = false

        timer?.invalidate()
        timer = nil
        signalSources.forEach { $0.cancel() }
        for number in [SIGTERM, SIGINT, SIGHUP] { signal(number, SIG_DFL) }
        signalSources = []
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        for observer in [resignObserver, screenObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
        resignObserver = nil
        screenObserver = nil
        covers.forEach { $0.orderOut(nil) }
        covers = []
        NSCursor.unhide()

        for (display, value) in savedDisplays {
            _ = BrightnessBridge.setBrightness?(display, value)
        }
        for saved in savedKeyboards {
            keyboard.setBrightness(saved.brightness, id: saved.id)
            if saved.auto { keyboard.setAutoBrightness(true, id: saved.id) }
        }
        savedDisplays = [:]
        savedKeyboards = []
        // Waits, so a quit or a kill right after can't leave a monitor off.
        BrightnessService.shared.setDDCPower(true, for: poweredOffMonitors, wait: true)
        poweredOffMonitors = []
        assertions.forEach { IOPMAssertionRelease($0) }
        assertions = []

        // Vorssaint has no window left to focus; hand the keys back.
        if let app = previousApp, !app.isTerminated {
            ActivationHandoff.yield(to: app)
            if !app.activate(from: NSRunningApplication.current, options: []) {
                app.activate(options: [])
            }
        }
        previousApp = nil
    }

    private func applyDarkness() {
        for display in savedDisplays.keys {
            _ = BrightnessBridge.setBrightness?(display, 0)
        }
        for saved in savedKeyboards {
            keyboard.setBrightness(0, id: saved.id)
        }
    }

    private func showCovers() {
        covers.forEach { $0.orderOut(nil) }
        covers = NSScreen.screens.map { screen in
            let cover = ScreenOffCover(frame: screen.frame)
            cover.orderFrontRegardless()
            return cover
        }
    }

    private static func builtInDisplays() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).filter { CGDisplayIsBuiltin($0) != 0 }
    }
}

/// A nonactivating panel: Stage Manager keeps a regular window off a screen
/// whose stage belongs to another app.
private final class ScreenOffCover: NSPanel {
    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        setFrame(frame, display: false)
        backgroundColor = .black
        isOpaque = true
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        animationBehavior = .none
        isReleasedWhenClosed = false
        contentView = ScreenOffClickView()
    }

    override var canBecomeKey: Bool { true }
}

private final class ScreenOffClickView: NSView {
    // A click wakes it even while another app is active.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { ScreenOffManager.shared.wake() }
    override func rightMouseDown(with event: NSEvent) { ScreenOffManager.shared.wake() }
    override func otherMouseDown(with event: NSEvent) { ScreenOffManager.shared.wake() }
}

/// Every keyboard backlight, auto brightness included, through CoreBrightness's
/// private `KeyboardBrightnessClient`. Missing methods make it do nothing.
private final class ScreenOffKeyboardBacklight {
    private typealias FloatGetter = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias BoolGetter = @convention(c) (AnyObject, Selector, UInt64) -> Bool
    private typealias FloatSetter = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
    private typealias BoolSetter = @convention(c) (AnyObject, Selector, Bool, UInt64) -> Bool

    private let client: NSObject?
    let ids: [UInt64]

    init() {
        _ = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        let client = (NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type)?.init()
        self.client = client
        let copyIDs = NSSelectorFromString("copyKeyboardBacklightIDs")
        if let client, client.responds(to: copyIDs),
           let ids = client.perform(copyIDs)?.takeRetainedValue() as? [NSNumber] {
            self.ids = ids.map(\.uint64Value)
        } else {
            self.ids = []
        }
    }

    func brightness(_ id: UInt64) -> Float? {
        let selector = NSSelectorFromString("brightnessForKeyboard:")
        guard let (client, method) = method(selector) else { return nil }
        return unsafeBitCast(method, to: FloatGetter.self)(client, selector, id)
    }

    func isAutoBrightnessEnabled(_ id: UInt64) -> Bool {
        let selector = NSSelectorFromString("isAutoBrightnessEnabledForKeyboard:")
        guard let (client, method) = method(selector) else { return false }
        return unsafeBitCast(method, to: BoolGetter.self)(client, selector, id)
    }

    func setBrightness(_ value: Float, id: UInt64) {
        let selector = NSSelectorFromString("setBrightness:forKeyboard:")
        guard let (client, method) = method(selector) else { return }
        _ = unsafeBitCast(method, to: FloatSetter.self)(client, selector, value, id)
    }

    func setAutoBrightness(_ enabled: Bool, id: UInt64) {
        let selector = NSSelectorFromString("enableAutoBrightness:forKeyboard:")
        guard let (client, method) = method(selector) else { return }
        _ = unsafeBitCast(method, to: BoolSetter.self)(client, selector, enabled, id)
    }

    private func method(_ selector: Selector) -> (NSObject, IMP)? {
        guard let client, client.responds(to: selector) else { return nil }
        return (client, client.method(for: selector))
    }
}
