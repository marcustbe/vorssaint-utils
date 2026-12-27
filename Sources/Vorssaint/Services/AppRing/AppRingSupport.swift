// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// The key held on its own to bring the ring up.
enum AppRingTrigger: String, CaseIterable, Identifiable {
    case option, rightOption, control, rightCommand, fn, tab

    /// Tab is an ordinary key, not a modifier: it is held through key events.
    var isKey: Bool { self == .tab }

    var id: String { rawValue }

    static func sanitized(_ raw: String?) -> AppRingTrigger {
        raw.flatMap(AppRingTrigger.init(rawValue:)) ?? .option
    }

    // Device-dependent bits in CGEventFlags (IOLLEvent.h, NX_DEVICE*KEYMASK).
    private static let leftControlBit: UInt64 = 0x0000_0001
    private static let leftCommandBit: UInt64 = 0x0000_0008
    private static let rightCommandBit: UInt64 = 0x0000_0010
    private static let leftOptionBit: UInt64 = 0x0000_0020
    private static let rightOptionBit: UInt64 = 0x0000_0040
    private static let rightControlBit: UInt64 = 0x0000_2000

    private static let modifierMask: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]

    private var modifier: CGEventFlags {
        switch self {
        case .option, .rightOption: return .maskAlternate
        case .control: return .maskControl
        case .rightCommand: return .maskCommand
        case .fn, .tab: return []
        }
    }

    /// True while this key, and no other modifier, is down.
    func isHeldAlone(_ flags: CGEventFlags) -> Bool {
        guard !isKey else { return false }
        let held = flags.intersection(Self.modifierMask)
        guard held == modifier else { return false }
        let raw = flags.rawValue
        switch self {
        case .option, .control: return true
        case .fn: return flags.contains(.maskSecondaryFn)
        case .tab: return false
        case .rightOption: return raw & Self.rightOptionBit != 0 && raw & Self.leftOptionBit == 0
        case .rightCommand: return raw & Self.rightCommandBit != 0 && raw & Self.leftCommandBit == 0
        }
    }

    /// True while this key is down at all, alone or not.
    func isHeld(_ flags: CGEventFlags) -> Bool {
        let raw = flags.rawValue
        switch self {
        case .option: return flags.contains(.maskAlternate)
        case .control: return flags.contains(.maskControl)
        case .rightOption: return raw & Self.rightOptionBit != 0
        case .rightCommand: return raw & Self.rightCommandBit != 0
        case .fn: return flags.contains(.maskSecondaryFn)
        case .tab: return false
        }
    }
}

enum AppRingDelay: String, CaseIterable, Identifiable {
    case instant, short, medium
    var id: String { rawValue }
    var seconds: TimeInterval {
        switch self {
        case .instant: return 0
        case .short: return 0.15
        case .medium: return 0.3
        }
    }
    static func sanitized(_ raw: String?) -> AppRingDelay {
        raw.flatMap(AppRingDelay.init(rawValue:)) ?? .short
    }
}

enum AppRingAppearance: String, CaseIterable, Identifiable {
    case automatic, light, dark
    var id: String { rawValue }
    var nsAppearance: NSAppearance? {
        switch self {
        case .automatic: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
    static func sanitized(_ raw: String?) -> AppRingAppearance {
        raw.flatMap(AppRingAppearance.init(rawValue:)) ?? .automatic
    }
}

struct AppRingApp: Identifiable, Equatable {
    let bundleID: String
    let name: String
    let url: URL
    let icon: NSImage
    var isRunning: Bool
    var id: String { bundleID }

    static func == (lhs: AppRingApp, rhs: AppRingApp) -> Bool {
        lhs.bundleID == rhs.bundleID && lhs.isRunning == rhs.isRunning && lhs.url == rhs.url
    }
}

/// Pure geometry and storage helpers, kept free of UI so they can be tested.
enum AppRingSupport {
    static let maxApps = 10
    static let iconSize: CGFloat = 54
    /// The hovered icon grows like a magnified Dock icon.
    static let magnification: CGFloat = 1.22
    static let panelSize: CGFloat = 380
    /// Half the width of the Dock-like band the icons sit on.
    static let bandHalfWidth: CGFloat = 40
    /// Inside this distance from the centre the pointer picks nothing. Kept
    /// tiny so a small nudge toward an app picks it.
    static let deadZone: CGFloat = 6

    static let defaultApps = [
        "com.apple.finder", "com.apple.Safari", "com.apple.mail", "com.apple.MobileSMS",
        "com.apple.iCal", "com.apple.Notes", "com.apple.Music", "com.apple.systempreferences",
    ]
    static var defaultStorage: String { defaultApps.joined(separator: ",") }

    static func decode(_ storage: String?) -> [String] {
        var seen = Set<String>()
        return (storage ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(maxApps)
            .map { $0 }
    }

    static func encode(_ ids: [String]) -> String {
        decode(ids.joined(separator: ",")).joined(separator: ",")
    }

    /// Radius of the circle the icon centres sit on.
    static func radius(for count: Int) -> CGFloat {
        count <= 6 ? 88 : 106
    }

    /// The glass runs in to the dead zone, so what you see is where the
    /// pointer picks: a slice lights up as soon as it is pointed at.
    static func innerRadius(for count: Int) -> CGFloat { deadZone }
    /// Where the band's inner edge sat before it ran in to the middle; the
    /// running dots still sit just inside it, under their icons.
    static func iconBandInnerRadius(for count: Int) -> CGFloat { radius(for: count) - bandHalfWidth }
    static func outerRadius(for count: Int) -> CGFloat { radius(for: count) + bandHalfWidth }

    static func discDiameter(for count: Int) -> CGFloat {
        outerRadius(for: count) * 2
    }

    /// Angle of slot `index`, clockwise from the top, in radians.
    static func angle(of index: Int, count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return CGFloat(index) * 2 * .pi / CGFloat(count)
    }

    /// Offset of slot `index` from the centre in view coordinates (y down).
    static func offset(of index: Int, count: Int) -> CGSize {
        let a = angle(of: index, count: count)
        let r = radius(for: count)
        return CGSize(width: r * sin(a), height: -r * cos(a))
    }

    /// The slot the pointer points at, from its offset to the centre in
    /// screen coordinates (y up). The whole slice counts, out past the ring's
    /// edge too; only the small dead zone in the middle picks nothing.
    static func index(dx: CGFloat, dy: CGFloat, count: Int) -> Int? {
        guard count > 0, hypot(dx, dy) >= deadZone else { return nil }
        var a = atan2(dx, dy)
        if a < 0 { a += 2 * .pi }
        let step = 2 * .pi / CGFloat(count)
        return Int((a / step).rounded()) % count
    }

    /// Centre the ring on the pointer, nudged inward so the disc stays on screen.
    static func clampedCenter(_ point: CGPoint, in frame: NSRect, count: Int) -> CGPoint {
        let half = discDiameter(for: count) / 2 + 6
        let x = min(max(point.x, frame.minX + half), frame.maxX - half)
        let y = min(max(point.y, frame.minY + half), frame.maxY - half)
        return CGPoint(x: x, y: y)
    }

    static func resolve(_ ids: [String]) -> [AppRingApp] {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return ids.compactMap { id in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
            let name = FileManager.default.displayName(atPath: url.path)
                .replacingOccurrences(of: ".app", with: "")
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 128, height: 128)
            return AppRingApp(bundleID: id, name: name, url: url, icon: icon,
                              isRunning: running.contains(id))
        }
    }
}
