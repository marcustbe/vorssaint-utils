// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import CoreGraphics
import IOKit
import IOKit.pwr_mgt
import os

private let log = Logger(subsystem: "com.vorssaint.utils", category: "screen-off")

/// "Turn off the display" as a small app of its own, so quitting, rebuilding
/// or updating Vorssaint never brings the screens back. Vorssaint only opens
/// it; it goes dark at launch and quits when a key or click wakes it.
///
/// The display never sleeps, so the Mac keeps working and never locks: the
/// built-in panel and the keyboard backlight go to 0, external monitors are
/// powered off over DDC and a black panel covers every screen. Display sleep
/// is what locks the Mac (`pmset displaysleepnow` did), so it is held off
/// while dark, together with idle system sleep. Pointer movement does not wake.
final class ScreenOff {
    static let shared = ScreenOff()

    private(set) var isActive = false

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
    /// External monitors, put in DDC power-off so their backlight goes out too.
    private var monitors: [ExternalMonitors.Monitor] = []
    private let monitorQueue = DispatchQueue(label: "screen-off.ddc")
    private var previousApp: NSRunningApplication?
    private var startedAt = Date.distantPast
    private lazy var keyboard = ScreenOffKeyboardBacklight()

    private init() {
        // A switched-away session can't take keys, so leaving it ends the dark.
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(screenLocked),
            name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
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

    func start(previousApp: NSRunningApplication?) {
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
            if let get = DisplayBridge.getBrightness, get(display, &value) == 0 {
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

        self.previousApp = previousApp
        showCovers()
        monitors = ExternalMonitors.all()
        monitorQueue.async { [monitors] in ExternalMonitors.setPower(false, monitors) }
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
        // 0: restore first, which also ends the app.
        signalSources = [SIGTERM, SIGINT, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in self?.stop() }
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
            _ = DisplayBridge.setBrightness?(display, value)
        }
        for saved in savedKeyboards {
            keyboard.setBrightness(saved.brightness, id: saved.id)
            if saved.auto { keyboard.setAutoBrightness(true, id: saved.id) }
        }
        savedDisplays = [:]
        savedKeyboards = []
        // Waits, so ending right after can't leave a monitor off. Looked up
        // again too: a monitor may have come back on another connection.
        let known = monitors
        monitorQueue.sync { ExternalMonitors.setPower(true, known + ExternalMonitors.all()) }
        monitors = []
        assertions.forEach { IOPMAssertionRelease($0) }
        assertions = []

        // There is no window left to focus; hand the keys back.
        if let app = previousApp, !app.isTerminated {
            ActivationHandoff.yield(to: app)
            if !app.activate(from: NSRunningApplication.current, options: []) {
                app.activate(options: [])
            }
        }
        previousApp = nil
        // Vorssaint leaves the monitors alone while dark; now it may look again.
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(ScreenOffHelperApp.endedNotification), object: nil,
            userInfo: nil, deliverImmediately: true)
        // Lets the monitors and the hand-back settle, then this app is done.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { exit(0) }
    }

    private func applyDarkness() {
        for display in savedDisplays.keys {
            _ = DisplayBridge.setBrightness?(display, 0)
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

/// The private calls this needs, each doing nothing where it is missing.
private enum DisplayBridge {
    typealias GetBrightness = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    typealias SetBrightness = @convention(c) (UInt32, Float) -> Int32
    typealias CreateService = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    typealias WriteI2C = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    private static let displayServices = dlopen(
        "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let coreDisplay = dlopen(
        "/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY)

    static let getBrightness: GetBrightness? = symbol(displayServices, "DisplayServicesGetBrightness")
    static let setBrightness: SetBrightness? = symbol(displayServices, "DisplayServicesSetBrightness")
    static let createService: CreateService? = symbol(coreDisplay, "IOAVServiceCreateWithService")
    static let writeI2C: WriteI2C? = symbol(coreDisplay, "IOAVServiceWriteI2C")

    private static func symbol<T>(_ handle: UnsafeMutableRawPointer?, _ name: String) -> T? {
        guard let handle, let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }
}

/// External monitors' power over DDC (VCP 0xD6: 1 on, 4 off). The bytes and
/// timings are `BrightnessSupport`'s, which belongs to the full app.
private enum ExternalMonitors {
    private static let dataAddress: UInt32 = 0x51

    private static func powerPacket(on: Bool) -> [UInt8] {
        let bytes: [UInt8] = [0x84, 0x03, 0xD6, 0x00, on ? 1 : 4]
        return bytes + [bytes.reduce(UInt8(0x6E) ^ UInt8(dataAddress)) { $0 ^ $1 }]
    }

    struct Monitor {
        let service: CFTypeRef
        let chip: UInt32
    }

    static func all() -> [Monitor] {
        guard let create = DisplayBridge.createService else { return [] }
        var iterator = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"),
                                           &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var monitors: [Monitor] = []
        while case let entry = IOIteratorNext(iterator), entry != IO_OBJECT_NULL {
            defer { IOObjectRelease(entry) }
            // The built-in panel's is "Embedded".
            guard IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? String == "External",
                  let service = create(kCFAllocatorDefault, entry)?.takeRetainedValue() else { continue }
            let provider = IORegistryEntrySearchCFProperty(
                entry, kIOServicePlane, "EPICProviderClass" as CFString, kCFAllocatorDefault,
                IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? String
            monitors.append(Monitor(service: service,
                                    // Behind Apple's HDMI converter DDC has its own address.
                                    chip: provider == "AppleDCPMCDP29XX" ? 0xB7 : 0x37))
        }
        return monitors
    }

    static func setPower(_ on: Bool, _ monitors: [Monitor]) {
        guard let write = DisplayBridge.writeI2C else { return }
        for monitor in monitors {
            var packet = powerPacket(on: on)
            var sent = false
            for _ in 0...4 where !sent {
                for _ in 0..<2 {
                    usleep(10_000)
                    sent = write(monitor.service, monitor.chip, dataAddress,
                                 &packet, UInt32(packet.count)) == KERN_SUCCESS || sent
                }
                if !sent { usleep(20_000) }
            }
            log.log("monitor power \(on ? "on" : "off", privacy: .public), sent \(sent)")
        }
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
    override func mouseDown(with event: NSEvent) { ScreenOff.shared.wake() }
    override func rightMouseDown(with event: NSEvent) { ScreenOff.shared.wake() }
    override func otherMouseDown(with event: NSEvent) { ScreenOff.shared.wake() }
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

private final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let previous = CommandLine.arguments.dropFirst().first.flatMap(Int32.init)
            .flatMap(NSRunningApplication.init(processIdentifier:))
        ScreenOff.shared.start(previousApp: previous)
    }

    // Logging out or a quit from outside gives the screens back first.
    func applicationWillTerminate(_ notification: Notification) { ScreenOff.shared.stop() }
}

let app = NSApplication.shared
private let delegate = Delegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
