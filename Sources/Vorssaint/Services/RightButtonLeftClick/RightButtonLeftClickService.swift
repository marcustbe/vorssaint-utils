// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import Darwin
import Foundation
import HIDEventSystem
import os

/// Remaps the Logitech Lift's buttons natively at the HID event tap stage:
/// - Wheel click -> right click (everywhere)
/// - Right button -> left click (except when an excluded app, Figma by default,
///   is in front)
///
/// The right button is set in the mouse itself (`LiftRightButtonRemap`): an
/// event renamed here leaves the system holding a right button, which breaks
/// drags. Renaming stays as the fallback until the mouse has the setting.
///
/// Matches only events whose HID sender is the Logitech Lift, so the trackpad
/// and other mice are never touched. Runs on the dedicated pointer thread so
/// clicks never wait on UI drawing. Requires Accessibility.
final class RightButtonLeftClickService: ObservableObject {
    static let shared = RightButtonLeftClickService()

    @Published private(set) var isRunning = false

    private static let log = Logger(subsystem: "com.vorssaint.utils", category: "rightButtonLeftClick")

    private static let eventMask: CGEventMask = [
        CGEventType.leftMouseDown,
        .rightMouseDown,
        .rightMouseDragged,
        .rightMouseUp,
        .otherMouseDown,
        .otherMouseDragged,
        .otherMouseUp,
    ].reduce(0) { $0 | (CGEventMask(1) << $1.rawValue) }

    /// Guards all state shared between the pointer tap thread and the main thread.
    private let lock = NSLock()
    private var state = RightButtonLeftClickSupport.State()
    private var frontmostBundleID: String?
    private var excludedNormalized = RightButtonLeftClickSupport.normalizedBundleIDs(
        RightButtonLeftClickSupport.defaultExcludedBundleIDs)
    private var doubleClickInterval: TimeInterval = 0.5
    private var liftSenderIDs: Set<UInt64> = []
    private var otherSenderIDs: Set<UInt64> = []
    private var isDraining = false
    private var restartAfterDrain = false
    /// The first presses of each button go to the log.
    private var loggedRemaps: [RightButtonLeftClickSupport.PhysicalButton: Int] = [:]

    /// Main-thread-only lifecycle handles.
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var hidManager: IOHIDManager?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var pendingWakeRefresh: DispatchWorkItem?
    private var mouseRemap: LiftRightButtonRemap?
    private var mouseRemapRetry = false

    private init() {
        SessionActivity.shared.onChange { [weak self] active in
            guard let self else { return }
            if active {
                self.syncWithPreferences()
            } else {
                self.tearDownTap()
            }
        }
    }

    func syncWithPreferences() {
        let defaults = UserDefaults.standard
        let excluded = defaults.stringArray(forKey: DefaultsKey.rightButtonLeftClickExceptions)
            ?? RightButtonLeftClickSupport.defaultExcludedBundleIDs
        let normalizedExcluded = RightButtonLeftClickSupport.normalizedBundleIDs(excluded)
        let interval = NSEvent.doubleClickInterval
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

        lock.withLock {
            excludedNormalized = normalizedExcluded
            doubleClickInterval = interval
            frontmostBundleID = front
        }

        let wanted = AppFeature.rightButtonLeftClick.isAvailable
            && defaults.bool(forKey: DefaultsKey.rightButtonLeftClickEnabled)
        let canOwnTap = SessionActivitySupport.tapShouldRun(
            featureWanted: true,
            accessibilityGranted: AXIsProcessTrusted(),
            sessionIsActive: SessionActivity.shared.isActive
        )
        guard canOwnTap else {
            tearDownTap()
            return
        }
        guard wanted else {
            stop()
            return
        }
        if let tap, !CGEvent.tapIsEnabled(tap: tap) {
            tearDownTap()
        }
        let currentlyDraining = lock.withLock { isDraining }
        if currentlyDraining, tap != nil {
            lock.withLock { restartAfterDrain = true }
            return
        }
        start()
    }

    func suspend() {
        tearDownTap()
    }

    // MARK: - Lifecycle

    private func start() {
        guard tap == nil else {
            isRunning = true
            updateMouseRemap()
            return
        }
        guard AXIsProcessTrusted() else {
            isRunning = false
            return
        }
        guard HIDEventSender.available else {
            Self.log.error("HID sender bridge unavailable")
            isRunning = false
            return
        }
        refreshSenderIDs()
        guard let created = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: Self.eventMask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let service = Unmanaged<RightButtonLeftClickService>.fromOpaque(userInfo).takeUnretainedValue()
                return service.handle(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0) else {
            isRunning = false
            return
        }
        tap = created
        runLoopSource = source
        lock.withLock {
            isDraining = false
            restartAfterDrain = false
            loggedRemaps = [:]
        }
        installObservers()
        startDeviceObservation()
        PointerTapRunLoop.add(source)
        CGEvent.tapEnable(tap: created, enable: true)
        isRunning = true
        mouseRemap = LiftRightButtonRemap(log: Self.log)
        updateMouseRemap()
        Self.log.notice("started; Lift sender count=\(self.lock.withLock { self.liftSenderIDs.count }, privacy: .public)")
    }

    private func stop() {
        let shouldDrain = lock.withLock { () -> Bool in
            restartAfterDrain = false
            if state.hasActiveRemaps, tap != nil {
                isDraining = true
                return true
            }
            return false
        }
        if shouldDrain {
            if isRunning { isRunning = false }
            return
        }
        tearDownTap()
    }

    private func tearDownTap() {
        removeObservers()
        stopDeviceObservation()
        mouseRemap?.cancel()
        mouseRemap = nil
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let runLoopSource {
            PointerTapRunLoop.remove(runLoopSource, invalidating: tap)
        } else if let tap {
            CFMachPortInvalidate(tap)
        }
        tap = nil
        runLoopSource = nil
        lock.withLock {
            state.reset()
            isDraining = false
            restartAfterDrain = false
        }
        if isRunning { isRunning = false }
    }

    /// Main thread. Waits while a button is held: a click that brings Figma
    /// forward must be let go as the button it was pressed as.
    private func updateMouseRemap() {
        guard let mouseRemap else { return }
        if CGEventSource.buttonState(.hidSystemState, button: .left)
            || CGEventSource.buttonState(.hidSystemState, button: .right) {
            guard !mouseRemapRetry else { return }
            mouseRemapRetry = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                self?.mouseRemapRetry = false
                self?.updateMouseRemap()
            }
            return
        }
        mouseRemap.set(asLeft: lock.withLock {
            !RightButtonLeftClickSupport.isExcluded(frontmostBundleID: frontmostBundleID,
                                                    excludedNormalized: excludedNormalized)
        })
    }

    // MARK: - Observers & HID device matching

    private func installObservers() {
        guard workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                               object: nil, queue: .main) { [weak self] notification in
                guard let self else { return }
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let id = app?.bundleIdentifier
                self.lock.withLock {
                    self.frontmostBundleID = id
                }
                self.updateMouseRemap()
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification,
                               object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.refreshSenderIDs()
                self.pendingWakeRefresh?.cancel()
                let work = DispatchWorkItem { [weak self] in self?.refreshSenderIDs() }
                self.pendingWakeRefresh = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
            },
        ]
    }

    private func removeObservers() {
        pendingWakeRefresh?.cancel()
        pendingWakeRefresh = nil
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers { center.removeObserver(observer) }
        workspaceObservers.removeAll()
    }

    private func startDeviceObservation() {
        guard hidManager == nil else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [String: Any] = [
            kIOHIDDeviceUsagePageKey as String: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey as String: kHIDUsage_GD_Mouse,
        ]
        IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, Self.deviceChanged, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, Self.deviceChanged, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        if IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess {
            hidManager = manager
        } else {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        }
    }

    private func stopDeviceObservation() {
        guard let manager = hidManager else { return }
        hidManager = nil
        IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    private static let deviceChanged: IOHIDDeviceCallback = { context, _, _, _ in
        guard let context else { return }
        let service = Unmanaged<RightButtonLeftClickService>.fromOpaque(context).takeUnretainedValue()
        service.refreshSenderIDs()
        service.mouseRemap?.refresh()
    }

    /// Scans current HID event services for the Logitech Lift and caches all
    /// known sender registry IDs so the pointer callback does O(1) lookups.
    @discardableResult
    private func refreshSenderIDs(unseenSenderID: UInt64 = 0) -> Bool {
        let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        let services = (IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient]) ?? []
        var foundLift: Set<UInt64> = []
        var foundOther: Set<UInt64> = []
        for service in services {
            guard let regID = (IOHIDServiceClientGetRegistryID(service) as? NSNumber)?.uint64Value,
                  regID != 0 else { continue }
            let vid = (IOHIDServiceClientCopyProperty(service, kIOHIDVendorIDKey as CFString) as? NSNumber)?.intValue ?? 0
            let pid = (IOHIDServiceClientCopyProperty(service, kIOHIDProductIDKey as CFString) as? NSNumber)?.intValue ?? 0
            let page = (IOHIDServiceClientCopyProperty(service, kIOHIDPrimaryUsagePageKey as CFString) as? NSNumber)?.intValue ?? 0
            let usage = (IOHIDServiceClientCopyProperty(service, kIOHIDPrimaryUsageKey as CFString) as? NSNumber)?.intValue ?? 0
            if RightButtonLeftClickSupport.isLogitechLift(vendorID: vid, productID: pid,
                                                          usagePage: page, usage: usage) {
                foundLift.insert(regID)
            } else {
                foundOther.insert(regID)
            }
        }
        if unseenSenderID != 0, !foundLift.contains(unseenSenderID) {
            foundOther.insert(unseenSenderID)
        }
        return lock.withLock {
            liftSenderIDs = foundLift
            otherSenderIDs = foundOther
            return unseenSenderID != 0 && foundLift.contains(unseenSenderID)
        }
    }

    private func isFromLogitechLift(_ event: CGEvent) -> Bool {
        let senderID = HIDEventSender.senderID(of: event)
        guard senderID != 0 else { return false }
        let cached: Bool? = lock.withLock {
            if liftSenderIDs.contains(senderID) { return true }
            if otherSenderIDs.contains(senderID) { return false }
            return nil
        }
        if let cached { return cached }
        return refreshSenderIDs(unseenSenderID: senderID)
    }

    private func isWheelClickFromLogiOptions(_ event: CGEvent) -> Bool {
        let processID = event.getIntegerValueField(.eventSourceUnixProcessID)
        return RightButtonLeftClickSupport.isWheelClickFromLogiOptions(
            senderID: HIDEventSender.senderID(of: event),
            processID: processID,
            processIsAgent: Self.isLogiAgent(processID),
            liftConnected: lock.withLock { !liftSenderIDs.isEmpty })
    }

    private static func isLogiAgent(_ processID: Int64) -> Bool {
        guard let pid = pid_t(exactly: processID), pid > 0 else { return false }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
        return SideButtonScrollSupport.isAgent(executablePath: String(cString: path))
    }

    // MARK: - Event tap callback (pointer thread)

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let rightHeld = CGEventSource.buttonState(.hidSystemState, button: .right)
            let wheelHeld = CGEventSource.buttonState(.hidSystemState, button: .center)
            lock.withLock {
                state.pruneReleased(rightHeld: rightHeld, wheelHeld: wheelHeld)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let hasActive = self.lock.withLock { self.state.hasActiveRemaps }
                let wanted = AppFeature.rightButtonLeftClick.isAvailable
                    && UserDefaults.standard.bool(forKey: DefaultsKey.rightButtonLeftClickEnabled)
                let shouldRun = SessionActivitySupport.tapShouldRun(
                    featureWanted: wanted || hasActive,
                    accessibilityGranted: AXIsProcessTrusted(),
                    sessionIsActive: SessionActivity.shared.isActive
                )
                if shouldRun, let tap = self.tap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                } else {
                    self.tearDownTap()
                    self.syncWithPreferences()
                }
            }
            return Unmanaged.passUnretained(event)
        }

        // Physical left click is never modified; we only note it so alternating
        // physical left + remapped right counts as a double-click.
        if type == .leftMouseDown {
            let location = event.location
            let now = ProcessInfo.processInfo.systemUptime
            let incomingClicks = event.getIntegerValueField(.mouseEventClickState)
            lock.withLock {
                state.recordPhysicalLeftDown(at: location,
                                             uptime: now,
                                             doubleClickInterval: doubleClickInterval,
                                             incomingClickState: incomingClicks)
            }
            return Unmanaged.passUnretained(event)
        }

        let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)
        guard let input = RightButtonLeftClickSupport.input(for: type, buttonNumber: buttonNumber) else {
            return Unmanaged.passUnretained(event)
        }
        guard isFromLogitechLift(event)
                || (input.button == .wheel && isWheelClickFromLogiOptions(event)) else {
            if input.button == .wheel, input.phase == .down {
                let pid = event.getIntegerValueField(.eventSourceUnixProcessID)
                Self.log.notice("wheel click left alone; sender \(HIDEventSender.senderID(of: event), privacy: .public), pid \(pid, privacy: .public)")
            }
            return Unmanaged.passUnretained(event)
        }

        let location = event.location
        let now = ProcessInfo.processInfo.systemUptime
        let incomingClicks = event.getIntegerValueField(.mouseEventClickState)

        let (decision, finishedDraining, shouldRestart, shouldLog): (RightButtonLeftClickSupport.Decision, Bool, Bool, Bool) =
            lock.withLock {
                let decision = state.handle(
                    button: input.button,
                    phase: input.phase,
                    location: location,
                    uptime: now,
                    doubleClickInterval: doubleClickInterval,
                    incomingClickState: incomingClicks,
                    frontmostBundleID: frontmostBundleID,
                    excludedNormalized: excludedNormalized,
                    isDraining: isDraining
                )
                let finished = isDraining && !state.hasActiveRemaps
                let restart = restartAfterDrain
                var logThis = false
                if case .remap(_, .down, _) = decision,
                   loggedRemaps[input.button, default: 0] < 10 {
                    loggedRemaps[input.button, default: 0] += 1
                    logThis = true
                }
                return (decision, finished, restart, logThis)
            }

        if finishedDraining {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let stillDone = self.lock.withLock { self.isDraining && !self.state.hasActiveRemaps }
                guard stillDone else { return }
                self.tearDownTap()
                if shouldRestart {
                    self.syncWithPreferences()
                }
            }
        }

        guard case let .remap(target, phase, clickState) = decision else {
            return Unmanaged.passUnretained(event)
        }

        event.type = RightButtonLeftClickSupport.eventType(for: target, phase: phase)
        event.setIntegerValueField(.mouseEventButtonNumber, value: target.buttonNumber)
        if let clickState {
            event.setIntegerValueField(.mouseEventClickState, value: clickState)
        }
        if input.button == .right, phase == .up {
            DispatchQueue.main.async { [weak self] in self?.mouseRemap?.reapply() }
        }
        if shouldLog {
            Self.log.notice("remapped \(String(describing: input.button), privacy: .public) -> \(String(describing: target), privacy: .public)")
        }
        return Unmanaged.passUnretained(event)
    }
}

/// Dynamic bridge to `CGEventCopyIOHIDEvent` and `IOHIDEventGetSenderID` so
/// each hardware mouse event can be matched to its HID service registry ID.
private enum HIDEventSender {
    private typealias CopyHIDEventFn = @convention(c) (CGEvent) -> UnsafeMutableRawPointer?
    private typealias GetSenderIDFn = @convention(c) (UnsafeMutableRawPointer) -> UInt64

    private static let copyHIDEvent: CopyHIDEventFn? = {
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
              let sym = dlsym(handle, "CGEventCopyIOHIDEvent") else { return nil }
        return unsafeBitCast(sym, to: CopyHIDEventFn.self)
    }()

    private static let getSenderID: GetSenderIDFn? = {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let sym = dlsym(handle, "IOHIDEventGetSenderID") else { return nil }
        return unsafeBitCast(sym, to: GetSenderIDFn.self)
    }()

    static var available: Bool { copyHIDEvent != nil && getSenderID != nil }

    static func senderID(of event: CGEvent) -> UInt64 {
        guard let copyHIDEvent, let getSenderID,
              let hid = copyHIDEvent(event) else { return 0 }
        let id = getSenderID(hid)
        Unmanaged<AnyObject>.fromOpaque(hid).release()
        return id
    }
}
