// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation

/// Pure logic for remapping the Logitech Lift's buttons:
/// - Wheel click (middle button, CG button 2) -> right click (CG button 1)
/// - Right button (CG button 1) -> left click (CG button 0), except when the
///   frontmost application is on the exception list (Figma by default).
enum RightButtonLeftClickSupport {
    /// Logitech vendor ID (`0x046D`) and Lift Bluetooth product ID (`0xB031`).
    static let liftVendorID = 1133
    static let liftProductID = 45105
    static let defaultExcludedBundleIDs = ["com.figma.Desktop"]

    static let leftButtonNumber: Int64 = 0
    static let rightButtonNumber: Int64 = 1
    static let wheelButtonNumber: Int64 = 2

    /// Maximum pointer travel (in points) between consecutive clicks that still
    /// count as a double or triple click, matching macOS's standard slop.
    static let doubleClickMaxDistance: CGFloat = 5.0

    enum PhysicalButton: Hashable {
        case right
        case wheel
    }

    enum TargetButton: Equatable, Hashable {
        case left
        case right

        var buttonNumber: Int64 {
            switch self {
            case .left: return RightButtonLeftClickSupport.leftButtonNumber
            case .right: return RightButtonLeftClickSupport.rightButtonNumber
            }
        }
    }

    enum Phase: Equatable {
        case down
        case dragged
        case up
    }

    enum Decision: Equatable {
        case passThrough
        case remap(to: TargetButton, phase: Phase, clickState: Int64?)
    }

    /// True when the HID service describes the Logitech Lift pointing device.
    static func isLogitechLift(vendorID: Int, productID: Int, usagePage: Int, usage: Int) -> Bool {
        vendorID == liftVendorID
            && productID == liftProductID
            && usagePage == 1
            && usage == 2
    }

    static func isLiftName(_ name: String?) -> Bool {
        name?.range(of: "lift", options: .caseInsensitive) != nil
    }

    /// Logitech HID++ 2.0 messages for the mouse's own button map (feature
    /// 0x1B04), as sent over Bluetooth: feature index, function and sender,
    /// then 16 bytes. The Lift does not list its right button (0x51) as
    /// remappable, but takes left (0x50) for it and reports it back.
    enum LiftMessage {
        /// Tells our own answers from those to Logi Options+.
        private static let sender: UInt8 = 0x0D
        private static let left: UInt8 = 0x50
        private static let right: UInt8 = 0x51

        private static func message(_ bytes: [UInt8]) -> [UInt8] {
            bytes + [UInt8](repeating: 0, count: 18 - bytes.count)
        }

        static let findFeature = message([0x00, sender, 0x1B, 0x04])

        static func setRightButton(featureIndex: UInt8, asLeft: Bool) -> [UInt8] {
            message([featureIndex, 0x30 | sender, 0x00, right, 0x00, 0x00, asLeft ? left : right])
        }

        static func featureIndex(in message: [UInt8]) -> UInt8? {
            guard message.count == 18, message[0] == 0, message[1] == sender, message[2] != 0 else { return nil }
            return message[2]
        }

        /// The mouse answers every app's change to all that listen.
        static func rightButtonChange(in message: [UInt8], featureIndex: UInt8) -> (asLeft: Bool, isOurs: Bool)? {
            guard message.count == 18, message[0] == featureIndex, message[1] >> 4 == 3,
                  message[2] == 0, message[3] == right, message[5] == 0,
                  message[6] == left || message[6] == right else { return nil }
            return (message[6] == left, message[1] & 0x0F == sender)
        }
    }

    /// Logi Options+ takes the wheel click from the mouse and posts its own
    /// middle click through the HID system: no sender and no process id. A
    /// real mouse always has a sender, and an app's own click a process id.
    static func isWheelClickFromLogiOptions(senderID: UInt64, processID: Int64,
                                            processIsAgent: Bool, liftConnected: Bool) -> Bool {
        liftConnected && senderID == 0 && (processID == 0 || processIsAgent)
    }

    /// Resolves a CoreGraphics event type and button number to a physical
    /// button and phase handled by this feature.
    static func input(for type: CGEventType, buttonNumber: Int64) -> (button: PhysicalButton, phase: Phase)? {
        switch type {
        case .rightMouseDown: return (.right, .down)
        case .rightMouseDragged: return (.right, .dragged)
        case .rightMouseUp: return (.right, .up)
        case .otherMouseDown where buttonNumber == wheelButtonNumber: return (.wheel, .down)
        case .otherMouseDragged where buttonNumber == wheelButtonNumber: return (.wheel, .dragged)
        case .otherMouseUp where buttonNumber == wheelButtonNumber: return (.wheel, .up)
        default: return nil
        }
    }

    /// Target CoreGraphics event type for a remapped button and phase.
    static func eventType(for target: TargetButton, phase: Phase) -> CGEventType {
        switch (target, phase) {
        case (.left, .down): return .leftMouseDown
        case (.left, .dragged): return .leftMouseDragged
        case (.left, .up): return .leftMouseUp
        case (.right, .down): return .rightMouseDown
        case (.right, .dragged): return .rightMouseDragged
        case (.right, .up): return .rightMouseUp
        }
    }

    /// Normalized bundle-identifier lookup (case-insensitive).
    static func normalizedBundleIDs(_ raw: [String]) -> Set<String> {
        Set(raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty })
    }

    static func isExcluded(frontmostBundleID: String?, excludedNormalized: Set<String>) -> Bool {
        guard let id = frontmostBundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !id.isEmpty else { return false }
        return excludedNormalized.contains(id)
    }

    /// Tracks consecutive clicks per logical button so double- and triple-clicks
    /// keep working when the physical button changes or alternates with the real
    /// left button.
    struct ClickCounter {
        private struct LastClick {
            var uptime: TimeInterval
            var location: CGPoint
            var count: Int64
        }

        private var lastByTarget: [TargetButton: LastClick] = [:]

        mutating func recordPhysicalLeftDown(at location: CGPoint,
                                             uptime: TimeInterval,
                                             doubleClickInterval: TimeInterval,
                                             incomingClickState: Int64) {
            _ = nextClickState(for: .left,
                               at: location,
                               uptime: uptime,
                               doubleClickInterval: doubleClickInterval,
                               incomingClickState: incomingClickState)
        }

        mutating func nextClickState(for target: TargetButton,
                                     at location: CGPoint,
                                     uptime: TimeInterval,
                                     doubleClickInterval: TimeInterval,
                                     incomingClickState: Int64) -> Int64 {
            let interval = max(0.15, doubleClickInterval)
            let tracked: Int64
            if let last = lastByTarget[target],
               uptime >= last.uptime,
               uptime - last.uptime <= interval,
               hypot(location.x - last.location.x, location.y - last.location.y) <= doubleClickMaxDistance {
                tracked = last.count + 1
            } else {
                tracked = 1
            }
            let resolved = max(1, max(incomingClickState, tracked))
            lastByTarget[target] = LastClick(uptime: uptime, location: location, count: resolved)
            return resolved
        }

        mutating func reset() {
            lastByTarget.removeAll()
        }
    }

    /// Tracks active press custody so Dragged and Up always follow their Down,
    /// even if the frontmost app changes or the feature is toggled off mid-click.
    struct State {
        private struct ActiveRemap {
            let target: TargetButton
            let clickState: Int64
        }

        private var activeRemaps: [PhysicalButton: ActiveRemap] = [:]
        private var clickCounter = ClickCounter()

        var hasActiveRemaps: Bool { !activeRemaps.isEmpty }

        mutating func reset() {
            activeRemaps.removeAll()
            clickCounter.reset()
        }

        /// After a tap timeout, drop custody for any button no longer physically held.
        mutating func pruneReleased(rightHeld: Bool, wheelHeld: Bool) {
            if !rightHeld { activeRemaps.removeValue(forKey: .right) }
            if !wheelHeld { activeRemaps.removeValue(forKey: .wheel) }
        }

        mutating func recordPhysicalLeftDown(at location: CGPoint,
                                             uptime: TimeInterval,
                                             doubleClickInterval: TimeInterval,
                                             incomingClickState: Int64) {
            clickCounter.recordPhysicalLeftDown(at: location,
                                                uptime: uptime,
                                                doubleClickInterval: doubleClickInterval,
                                                incomingClickState: incomingClickState)
        }

        mutating func handle(button: PhysicalButton,
                             phase: Phase,
                             location: CGPoint,
                             uptime: TimeInterval,
                             doubleClickInterval: TimeInterval,
                             incomingClickState: Int64,
                             frontmostBundleID: String?,
                             excludedNormalized: Set<String>,
                             isDraining: Bool) -> Decision {
            switch phase {
            case .down:
                guard !isDraining else { return .passThrough }
                let target: TargetButton
                switch button {
                case .wheel:
                    target = .right
                case .right:
                    if RightButtonLeftClickSupport.isExcluded(frontmostBundleID: frontmostBundleID,
                                                              excludedNormalized: excludedNormalized) {
                        activeRemaps.removeValue(forKey: .right)
                        return .passThrough
                    }
                    target = .left
                }
                let clicks = clickCounter.nextClickState(for: target,
                                                         at: location,
                                                         uptime: uptime,
                                                         doubleClickInterval: doubleClickInterval,
                                                         incomingClickState: incomingClickState)
                activeRemaps[button] = ActiveRemap(target: target, clickState: clicks)
                return .remap(to: target, phase: .down, clickState: clicks)

            case .dragged:
                guard let active = activeRemaps[button] else { return .passThrough }
                return .remap(to: active.target, phase: .dragged, clickState: nil)

            case .up:
                guard let active = activeRemaps.removeValue(forKey: button) else { return .passThrough }
                return .remap(to: active.target, phase: .up, clickState: active.clickState)
            }
        }
    }
}
