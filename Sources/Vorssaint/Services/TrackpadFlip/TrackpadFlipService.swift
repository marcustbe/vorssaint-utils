// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import IOKit

/// Turns an external Magic Trackpad 180°, so it can be used the other way
/// round (MagicFlip). The pointer, scrolling and gestures all follow, because
/// the multitouch driver itself reads the surface upside down. The driver
/// forgets the setting when the trackpad reconnects or the Mac wakes, so the
/// flip is put back on both.
final class TrackpadFlipService: ObservableObject {
    static let shared = TrackpadFlipService()

    /// The external trackpad found, nil when none is connected.
    @Published private(set) var trackpadName: String?
    /// Whether the driver took the flip on every external trackpad found.
    @Published private(set) var isFlipped = false
    @Published private(set) var flipFailed = false

    private var running = false
    private var notifyPort: IONotificationPortRef?
    private var matchedIterator: io_iterator_t = 0
    private var terminatedIterator: io_iterator_t = 0
    private var wakeObserver: NSObjectProtocol?
    /// Multitouch device refs we opened, by registry entry id.
    private var devices: [UInt64: UnsafeMutableRawPointer] = [:]
    private var pendingRefresh: DispatchWorkItem?

    private init() {}

    var isActive: Bool {
        AppFeature.trackpadFlip.isAvailable && UserDefaults.standard.bool(forKey: DefaultsKey.trackpadFlipEnabled)
    }

    func syncWithPreferences() {
        if isActive {
            start()
        } else {
            stop()
            refreshName()
        }
    }

    /// Puts every trackpad back the normal way round (quit, uninstall).
    func suspend() {
        stop()
    }

    // MARK: - Lifecycle

    private func start() {
        if !running {
            running = true
            observeDevices()
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                // The driver comes back a moment after wake and resets itself.
                self?.scheduleRefresh(after: 1.5)
            }
        }
        refresh()
    }

    private func stop() {
        pendingRefresh?.cancel()
        pendingRefresh = nil
        guard running else { return }
        running = false
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        for service in externalTrackpads() {
            defer { IOObjectRelease(service.object) }
            if let device = devices[service.id] {
                _ = Multitouch.setOrientation(device, TrackpadFlipSupport.normalOrientation)
            }
        }
        releaseDevices()
        if matchedIterator != 0 { IOObjectRelease(matchedIterator); matchedIterator = 0 }
        if terminatedIterator != 0 { IOObjectRelease(terminatedIterator); terminatedIterator = 0 }
        if let notifyPort { IONotificationPortDestroy(notifyPort) }
        notifyPort = nil
        isFlipped = false
        flipFailed = false
    }

    /// Device refs are never released, as in MagicFlip: whether the private
    /// create call hands back an owned CF object isn't documented, and a wrong
    /// release would crash. One small ref per trackpad connection.
    private func releaseDevices() {
        devices.removeAll()
    }

    // MARK: - Devices

    private struct FoundTrackpad {
        let object: io_service_t
        let id: UInt64
        let name: String
    }

    /// External trackpads currently attached. The caller releases each object.
    private func externalTrackpads() -> [FoundTrackpad] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleMultitouchDevice"),
                                           &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var found: [FoundTrackpad] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            if let trackpad = Self.trackpad(service) {
                found.append(trackpad)
            } else {
                IOObjectRelease(service)
            }
        }
        return found
    }

    private static func trackpad(_ service: io_service_t) -> FoundTrackpad? {
        let builtIn = property(service, "MT Built-In") as? Bool
        let product = property(service, "Product") as? String
        var parent: io_registry_entry_t = 0
        var underDriver = false
        if IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent) == KERN_SUCCESS {
            underDriver = IOObjectConformsTo(parent, TrackpadFlipSupport.trackpadDriverClass) != 0
            IOObjectRelease(parent)
        }
        guard TrackpadFlipSupport.isExternalTrackpad(builtIn: builtIn, product: product,
                                                     underTrackpadDriver: underDriver) else { return nil }
        var id: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(service, &id)
        return FoundTrackpad(object: service, id: id, name: TrackpadFlipSupport.displayName(product: product))
    }

    private static func property(_ service: io_service_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private func refreshName() {
        let found = externalTrackpads()
        trackpadName = found.first?.name
        found.forEach { IOObjectRelease($0.object) }
    }

    /// Flips every external trackpad that is attached now.
    private func refresh() {
        guard running else { return }
        let found = externalTrackpads()
        defer { found.forEach { IOObjectRelease($0.object) } }
        trackpadName = found.first?.name

        // Drop refs to trackpads that went away.
        let present = Set(found.map(\.id))
        for id in devices.keys where !present.contains(id) {
            devices[id] = nil
        }

        guard Multitouch.available else {
            isFlipped = false
            flipFailed = !found.isEmpty
            return
        }
        var allFlipped = !found.isEmpty
        for trackpad in found {
            let device: UnsafeMutableRawPointer
            if let existing = devices[trackpad.id] {
                device = existing
            } else if let created = Multitouch.create(trackpad.object) {
                devices[trackpad.id] = created
                device = created
            } else {
                allFlipped = false
                continue
            }
            if !Multitouch.isRunning(device) { Multitouch.start(device) }
            if !Multitouch.setOrientation(device, TrackpadFlipSupport.flippedOrientation) { allFlipped = false }
        }
        isFlipped = allFlipped
        flipFailed = !found.isEmpty && !allFlipped
    }

    private func scheduleRefresh(after delay: TimeInterval) {
        pendingRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        pendingRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Hears trackpads connect and disconnect.
    private func observeDevices() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        IONotificationPortSetDispatchQueue(port, .main)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { refcon, iterator in
            // Drain the iterator to re-arm the notification.
            while case let service = IOIteratorNext(iterator), service != 0 { IOObjectRelease(service) }
            guard let refcon else { return }
            let service = Unmanaged<TrackpadFlipService>.fromOpaque(refcon).takeUnretainedValue()
            // A trackpad that just connected isn't ready to take the flip yet.
            service.scheduleRefresh(after: 1.0)
        }
        if IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, IOServiceMatching("AppleMultitouchDevice"),
                                            callback, context, &matchedIterator) == KERN_SUCCESS {
            while case let service = IOIteratorNext(matchedIterator), service != 0 { IOObjectRelease(service) }
        }
        if IOServiceAddMatchingNotification(port, kIOTerminatedNotification, IOServiceMatching("AppleMultitouchDevice"),
                                            callback, context, &terminatedIterator) == KERN_SUCCESS {
            while case let service = IOIteratorNext(terminatedIterator), service != 0 { IOObjectRelease(service) }
        }
    }
}

/// dlopen/dlsym bridge to the MultitouchSupport calls MagicFlip uses. A macOS
/// without them makes `available` false and the flip reports it failed.
private enum Multitouch {
    private typealias CreateFn = @convention(c) (io_service_t) -> UnsafeMutableRawPointer?
    private typealias IsRunningFn = @convention(c) (UnsafeMutableRawPointer) -> Bool
    private typealias StartFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
    private typealias OrientationFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32

    private static let handle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)

    private static let createFn: CreateFn? = symbol("MTDeviceCreateFromService")
    private static let isRunningFn: IsRunningFn? = symbol("MTDeviceIsRunning")
    private static let startFn: StartFn? = symbol("MTDeviceStart")
    private static let orientationFn: OrientationFn? = symbol("MTDeviceSetSurfaceOrientation")

    static var available: Bool {
        createFn != nil && isRunningFn != nil && startFn != nil && orientationFn != nil
    }

    static func create(_ service: io_service_t) -> UnsafeMutableRawPointer? { createFn?(service) }
    static func isRunning(_ device: UnsafeMutableRawPointer) -> Bool { isRunningFn?(device) ?? false }
    static func start(_ device: UnsafeMutableRawPointer) { _ = startFn?(device, 0) }

    /// True when the driver took the orientation.
    static func setOrientation(_ device: UnsafeMutableRawPointer, _ orientation: Int32) -> Bool {
        orientationFn?(device, orientation) == 0
    }

    private static func symbol<T>(_ name: String) -> T? {
        guard let handle, let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }
}
