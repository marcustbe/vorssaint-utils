// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

extension NSScreen {
    /// The screen under the mouse pointer, where summoned panels (switcher,
    /// shelf, cut HUD) belong. Falls back to the main screen. Returns nil only
    /// in the rare window where the app has no active display at all, e.g. a
    /// headless Mac at login, an external-only rig whose display is asleep or
    /// waking, or a display reconfiguration in flight during launch. Callers
    /// must treat nil as "there is nothing to show onto" and skip, never force
    /// a screen: reading `screens[0]` in that state traps the whole app.
    static var withMouse: NSScreen? {
        // The pointer on a screen's top row reports y == frame.maxY, which
        // `contains` excludes and NSMouseInRect keeps.
        let mouse = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? main
    }

    /// The screen being worked on: the one showing most of the front app's
    /// front window, else the pointer's. Read off the window server's list,
    /// so it needs no Accessibility or Screen Recording. A click on an empty
    /// desktop leaves the file manager in front with no window there, and
    /// then the pointer decides. While this app is in front, its key window
    /// (Settings) decides.
    static var withFocus: NSScreen? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return withMouse }
        if pid == ProcessInfo.processInfo.processIdentifier {
            return NSApp.keyWindow?.screen ?? withMouse
        }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                 kCGNullWindowID) as? [[String: Any]] ?? []
        let screens = screens
        let bounds = screens.map { CGDisplayBounds($0.displayID) }
        for window in windows {
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  let frame = WindowServerSupport.bounds(from: window),
                  frame.width >= 40, frame.height >= 40 else { continue }
            if let index = SwitcherSupport.displayIndex(showingMostOf: frame, displayBounds: bounds) {
                return screens[index]
            }
        }
        return withMouse
    }

    /// Whether this display is still plugged in. Compared by display id rather
    /// than by object identity: AppKit is free to hand out fresh NSScreen
    /// objects after a display reconfiguration, and this app sees those in
    /// bursts, so identity would report a display gone while it is still there.
    var isStillAttached: Bool {
        let id = displayID
        guard id != 0 else { return false }
        return NSScreen.screens.contains { $0.displayID == id }
    }

    /// The display that owns the menu bar, which is the one at the coordinate
    /// origin. Anything anchored to the bar belongs here, and `main` is the
    /// wrong answer for it: `main` follows the key window, so on a second
    /// display it points at a screen with no menu bar on it.
    static var withMenuBar: NSScreen? {
        screens.first { $0.frame.origin == .zero } ?? screens.first
    }

    /// A visible frame to lay a summoned panel out against, guaranteed non-nil.
    /// Prefers the screen under the pointer, then any attached screen, then a
    /// sane default, so window-placement math can never trap when there is
    /// momentarily no display. Nothing renders in the no-display case anyway,
    /// so the exact fallback rectangle is immaterial.
    static var pointerVisibleFrame: CGRect {
        (withMouse ?? screens.first)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }

    /// The whole screen under the pointer, menu bar and Dock included, for a
    /// surface that opens over them.
    static var pointerFrame: CGRect {
        (withMouse ?? screens.first)?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }
}

extension NSWindow {
    private static let featurePrefix = "vorssaint.tool."

    /// The tool this window belongs to, so Command-comma in it opens that
    /// tool's Settings page. Kept in the window's identifier.
    var settingsFeature: AppFeature? {
        get {
            guard let raw = identifier?.rawValue, raw.hasPrefix(Self.featurePrefix) else { return nil }
            return AppFeature(rawValue: String(raw.dropFirst(Self.featurePrefix.count)))
        }
        set {
            identifier = newValue.map { NSUserInterfaceItemIdentifier(Self.featurePrefix + $0.rawValue) }
        }
    }
}
