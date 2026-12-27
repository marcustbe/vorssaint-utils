// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Reads three-finger swipes straight off the trackpad (MultitouchSupport,
/// as Middle Click reads it) while the floating scratchpad shows. AppKit
/// never handed the editor its touches, and with the system's three-finger
/// swipe turned off there is no swipe event either. One switch per gesture:
/// the fingers must lift before the next one counts.
enum ScratchpadTouchWatch {
    private static let lock = NSLock()
    private static var devices: CFArray?
    private static var listening = false
    private static var onSwipe: ((Bool) -> Void)?
    private static var startX: Float?
    private static var fired = false

    /// `onSwipe(true)` when the fingers moved right. Called on the main queue.
    static func start(onSwipe handler: @escaping (Bool) -> Void) {
        lock.lock()
        onSwipe = handler
        startX = nil
        fired = false
        let alreadyListening = listening
        lock.unlock()
        guard !alreadyListening else { return }
        // The device list is made once and kept: the devices stay started,
        // only the callback comes and goes with the pad.
        if devices == nil { devices = TouchBridge.deviceList() }
        guard let devices else { return }
        for index in 0..<CFArrayGetCount(devices) {
            guard let device = CFArrayGetValueAtIndex(devices, index) else { continue }
            let pointer = UnsafeMutableRawPointer(mutating: device)
            TouchBridge.register(pointer, scratchpadContactCallback)
            TouchBridge.start(pointer)
        }
        lock.lock()
        listening = true
        lock.unlock()
    }

    static func stop() {
        lock.lock()
        let wasListening = listening
        listening = false
        onSwipe = nil
        lock.unlock()
        guard wasListening, let devices else { return }
        for index in 0..<CFArrayGetCount(devices) {
            guard let device = CFArrayGetValueAtIndex(devices, index) else { continue }
            TouchBridge.unregister(UnsafeMutableRawPointer(mutating: device), scratchpadContactCallback)
        }
    }

    /// Multitouch callback thread.
    fileprivate static func contactFrame(count: Int, touches: UnsafeMutableRawPointer?) {
        lock.lock()
        defer { lock.unlock() }
        guard listening else { return }
        if count == 0 {
            startX = nil
            fired = false
            return
        }
        guard count == 3, let x = TouchBridge.centerX(touches: touches, count: count) else {
            startX = nil
            return
        }
        guard let start = startX else {
            startX = x
            return
        }
        let travel = x - start
        guard !fired, abs(travel) >= Float(ScratchpadSwipe.touchThreshold), let handler = onSwipe else { return }
        fired = true
        DispatchQueue.main.async { handler(travel > 0) }
    }
}

private func scratchpadContactCallback(_ device: UnsafeMutableRawPointer?,
                                       _ touches: UnsafeMutableRawPointer?,
                                       _ count: Int32,
                                       _ timestamp: Double,
                                       _ frame: Int32) -> Int32 {
    ScratchpadTouchWatch.contactFrame(count: Int(count), touches: touches)
    return 0
}

/// The few MultitouchSupport calls the swipe needs, through dlopen/dlsym so a
/// macOS without them only leaves the swipe off.
private enum TouchBridge {
    typealias ContactCallback = @convention(c) (
        UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32
    ) -> Int32
    private typealias CreateListFn = @convention(c) () -> Unmanaged<CFArray>?
    private typealias RegisterFn = @convention(c) (UnsafeMutableRawPointer, ContactCallback?) -> Void
    private typealias StartFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void

    private static let handle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)
    private static let createListFn: CreateListFn? = symbol("MTDeviceCreateList")
    private static let registerFn: RegisterFn? = symbol("MTRegisterContactFrameCallback")
    private static let unregisterFn: RegisterFn? = symbol("MTUnregisterContactFrameCallback")
    private static let startFn: StartFn? = symbol("MTDeviceStart")

    static func deviceList() -> CFArray? {
        guard let list = createListFn?()?.takeRetainedValue(), CFArrayGetCount(list) > 0 else { return nil }
        return list
    }

    static func register(_ device: UnsafeMutableRawPointer, _ callback: ContactCallback) {
        registerFn?(device, callback)
    }

    /// Removes this callback only; any other listener on the device stays.
    static func unregister(_ device: UnsafeMutableRawPointer, _ callback: ContactCallback) {
        unregisterFn?(device, callback)
    }

    static func start(_ device: UnsafeMutableRawPointer) {
        startFn?(device, 0)
    }

    /// Mean normalized x of the touches (record layout as in Middle Click:
    /// 96-byte stride, x at offset 32). Nil when a value is out of range,
    /// which means the layout moved.
    static func centerX(touches: UnsafeMutableRawPointer?, count: Int) -> Float? {
        guard let touches, count > 0 else { return nil }
        var sum: Float = 0
        for index in 0..<count {
            let x = touches.advanced(by: index * 96).loadUnaligned(fromByteOffset: 32, as: Float.self)
            guard x.isFinite, x >= -0.2, x <= 1.2 else { return nil }
            sum += x
        }
        return sum / Float(count)
    }

    private static func symbol<T>(_ name: String) -> T? {
        guard let handle, let raw = dlsym(handle, name) else { return nil }
        return unsafeBitCast(raw, to: T.self)
    }
}
