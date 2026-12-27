// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// A panel that floats over other apps' windows, such as the Shelf. AppKit
/// describes a non-activating panel as a system dialog, which tiling window
/// managers then track and list on whichever space is current; the borderless
/// overlays they leave alone are undescribed windows. It stays an accessible
/// window for assistive technology.
class OverlayPanel: NSPanel {
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { .unknown }
}

/// An overlay panel that keeps the size and place Vorssaint gives it.
/// Window managers (Rectangle, Raycast, macOS tiling) move and resize the
/// window that holds the keyboard through Accessibility, and a nonactivating
/// panel can hold it while another app stays in front. This panel refuses
/// those requests; dragging its title bar still moves it.
class PinnedOverlayPanel: OverlayPanel {
    private static let fullScreen = NSAccessibility.Attribute(rawValue: "AXFullScreen")
    private static let pinned: Set<NSAccessibility.Attribute> = [.position, .size, .minimized, fullScreen]
    private static let blockedSelectors: Set<Selector> = [
        Selector(("setAccessibilityPosition:")),
        Selector(("setAccessibilitySize:")),
        #selector(setAccessibilityFrame(_:)),
        Selector(("setAccessibilityFullScreen:")),
        #selector(setAccessibilityMinimized(_:)),
    ]

    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        Self.blockedSelectors.contains(selector) ? false : super.isAccessibilitySelectorAllowed(selector)
    }

    override func setAccessibilityFrame(_ accessibilityFrame: NSRect) {}
    override func setAccessibilityMinimized(_ accessibilityMinimized: Bool) {}

    override func accessibilityIsAttributeSettable(_ attribute: NSAccessibility.Attribute) -> Bool {
        Self.pinned.contains(attribute) ? false : super.accessibilityIsAttributeSettable(attribute)
    }

    override func accessibilitySetValue(_ value: Any?, forAttribute attribute: NSAccessibility.Attribute) {
        guard !Self.pinned.contains(attribute) else { return }
        super.accessibilitySetValue(value, forAttribute: attribute)
    }
}
