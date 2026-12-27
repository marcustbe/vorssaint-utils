// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation

/// The decisions behind ⌘ + side button scrolling, kept apart from the tap so
/// they can be tested without one.
///
/// Logi Options+ takes the side buttons of a Logitech mouse for itself and
/// types the key assigned to each, so no mouse button event ever reaches the
/// system. What does arrive is a key press posted by its agent, and the
/// process id on the event tells it apart from the same key on a keyboard.
enum SideButtonScrollSupport {
    static let agentExecutable = "logioptionsplus_agent"
    /// Return, assigned to the rear side button in Marcus's Logi Options+.
    static let rearKeyCode: Int64 = 36
    /// Delete, assigned to the front side button.
    static let frontKeyCode: Int64 = 51

    /// 1 scrolls up, -1 down, nil for every other key.
    static func direction(forKeyCode keyCode: Int64) -> Double? {
        switch keyCode {
        case frontKeyCode: return 1
        case rearKeyCode: return -1
        default: return nil
        }
    }

    static func isAgent(executablePath: String) -> Bool {
        (executablePath as NSString).lastPathComponent == agentExecutable
    }

    /// ⌘ alone. With another modifier the press is some other shortcut's.
    static func isCommandOnly(_ flags: CGEventFlags) -> Bool {
        flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl]) == .maskCommand
    }

    /// The side buttons as the mouse itself reports them. Logi Options+ types
    /// its key as one short tap however long the button is held, so only the
    /// mouse's own messages say when it is let go.
    ///
    /// Logitech's HID++ 2.0 long report: 0x11, device, feature index, event
    /// and sender (0 for the diverted buttons event), then up to four control
    /// ids that are down right now. The feature index differs per mouse and is
    /// learned from the first press.
    struct ButtonReports {
        static let reportID: UInt8 = 0x11
        static let length = 20
        private static let keyCodes: [UInt16: Int64] = [0x53: rearKeyCode, 0x56: frontKeyCode]

        private var featureIndex: UInt8?
        private var down: Set<Int64> = []

        /// Over Bluetooth the report id and device number are left out.
        static func report(fromBluetooth message: [UInt8]) -> [UInt8]? {
            switch message.count {
            case length - 2: return [reportID, 0xFF] + message
            case length - 1: return [reportID] + message
            case length: return message
            default: return nil
            }
        }

        /// The buttons that changed, as the key each one types.
        mutating func read(_ report: [UInt8]) -> [(keyCode: Int64, isDown: Bool)] {
            guard report.count == Self.length, report[0] == Self.reportID, report[3] == 0,
                  featureIndex == nil || featureIndex == report[2],
                  report[12...].allSatisfy({ $0 == 0 }) else { return [] }
            let controls = stride(from: 4, to: 12, by: 2)
                .map { UInt16(report[$0]) << 8 | UInt16(report[$0 + 1]) }
                .filter { $0 != 0 }
            let now = Set(controls.compactMap { Self.keyCodes[$0] })
            if featureIndex == nil {
                guard !now.isEmpty else { return [] }
                featureIndex = report[2]
            }
            let changes = down.subtracting(now).map { ($0, false) } + now.subtracting(down).map { ($0, true) }
            down = now
            return changes.map { (keyCode: $0.0, isDown: $0.1) }
        }
    }

    /// Which presses belong to scrolling. A press claimed with ⌘ down stays
    /// claimed until its release, so letting go of ⌘ first never types a
    /// Return or deletes anything.
    struct Custody {
        /// Repeats of a held button arrive far closer together than this, so
        /// an older claim is one whose release never came.
        static let staleAfter: TimeInterval = 1

        private struct Press {
            var claimed: Bool
            var seen: TimeInterval
        }

        private var presses: [Int64: Press] = [:]
        /// Buttons claimed from the mouse's own report, until `infinity` while
        /// held and shortly past the release: the key may be typed only then.
        private var buttonClaims: [Int64: TimeInterval] = [:]
        static let typedAfterRelease: TimeInterval = 0.5

        /// Whether this press scrolls.
        mutating func buttonDown(_ keyCode: Int64, command: Bool) -> Bool {
            buttonClaims[keyCode] = command ? .infinity : nil
            return command
        }

        mutating func buttonUp(_ keyCode: Int64, at now: TimeInterval) -> Bool {
            guard buttonClaims[keyCode] != nil else { return false }
            buttonClaims[keyCode] = now + Self.typedAfterRelease
            return true
        }

        private func isButtonClaimed(_ keyCode: Int64, at now: TimeInterval) -> Bool {
            buttonClaims[keyCode].map { now <= $0 } ?? false
        }

        enum Verdict: Equatable { case pass, begin, hold, end }

        mutating func keyDown(_ keyCode: Int64, command: Bool, at now: TimeInterval) -> Verdict {
            if isButtonClaimed(keyCode, at: now) { return .hold }
            // A held button keeps the answer its press got, so an app never
            // sees half of a key press.
            if let press = presses[keyCode], now - press.seen < Self.staleAfter {
                presses[keyCode]?.seen = now
                return press.claimed ? .hold : .pass
            }
            presses[keyCode] = Press(claimed: command, seen: now)
            return command ? .begin : .pass
        }

        mutating func keyUp(_ keyCode: Int64, at now: TimeInterval) -> Verdict {
            if isButtonClaimed(keyCode, at: now) {
                presses[keyCode] = nil
                return .hold
            }
            return presses.removeValue(forKey: keyCode)?.claimed == true ? .end : .pass
        }
    }

    /// The distance still to travel. It moves at speed from the press on and
    /// gets faster while held, with no first step to jump and no wait. A quick
    /// click is topped up to one step when it is let go.
    struct Motion {
        static let step = 120.0
        static let startSpeed = 2_000.0
        static let topSpeed = 4_000.0
        static let rampTime: TimeInterval = 0.8
        static let smoothing: TimeInterval = 0.04
        /// A driver that repeats a held key as full presses leaves no real
        /// gap between them; no finger clicks twice this fast.
        static let repeatGap: TimeInterval = 0.03

        private(set) var isHeld = false
        private var direction = 0.0
        private var pending = 0.0
        private var carry = 0.0
        /// Distance this press has asked for so far.
        private var asked = 0.0
        private var pressedAt: TimeInterval = 0
        private var releasedAt: TimeInterval = -.greatestFiniteMagnitude
        private var lastFrame: TimeInterval = 0

        var isActive: Bool { isHeld || pending != 0 }

        mutating func press(_ newDirection: Double, at now: TimeInterval) {
            if newDirection == direction, now - releasedAt < Self.repeatGap {
                isHeld = true
                return
            }
            if !isActive { lastFrame = now }
            if newDirection != direction {
                pending = 0
                carry = 0
            }
            direction = newDirection
            asked = 0
            pressedAt = now
            isHeld = true
        }

        mutating func release(at now: TimeInterval) {
            guard isHeld else { return }
            isHeld = false
            releasedAt = now
            if asked < Self.step {
                pending += direction * (Self.step - asked)
                asked = Self.step
            }
        }

        /// Whole pixels to scroll for the time since the last frame.
        mutating func advance(to now: TimeInterval) -> Int32 {
            let elapsed = min(max(now - lastFrame, 0), 0.05)
            lastFrame = now
            if isHeld {
                let ramp = min(max(now - pressedAt, 0) / Self.rampTime, 1)
                let distance = (Self.startSpeed + (Self.topSpeed - Self.startSpeed) * ramp) * elapsed
                pending += direction * distance
                asked += distance
            }
            var distance = pending * (1 - exp(-elapsed / Self.smoothing))
            if !isHeld, abs(pending - distance) < 0.5 { distance = pending }
            pending -= distance
            let total = distance + carry
            let whole = isActive ? total.rounded(.towardZero) : total.rounded()
            carry = isActive ? total - whole : 0
            return Int32(whole)
        }

        mutating func cancel() {
            isHeld = false
            pending = 0
            carry = 0
        }
    }
}
