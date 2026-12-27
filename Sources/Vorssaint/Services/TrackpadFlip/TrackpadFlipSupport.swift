// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Pure rules for Trackpad Flip, kept apart from IOKit so they can be tested.
enum TrackpadFlipSupport {
    /// MultitouchSupport's surface orientations: 0 is the normal way round,
    /// 2 turns the surface 180° (what MagicFlip sets).
    static let normalOrientation: Int32 = 0
    static let flippedOrientation: Int32 = 2

    /// The registry class a Magic Trackpad's multitouch device hangs under. A
    /// Magic Mouse sits under the mouse driver instead.
    static let trackpadDriverClass = "AppleMultitouchTrackpadHIDEventDriver"

    /// An external trackpad: not the MacBook's own, and either named as a
    /// trackpad or driven by the trackpad driver. A Magic Trackpad on
    /// Bluetooth can report an empty product name, so the name alone misses it.
    static func isExternalTrackpad(builtIn: Bool?, product: String?, underTrackpadDriver: Bool) -> Bool {
        if builtIn == true { return false }
        if let product, product.localizedCaseInsensitiveContains("trackpad") { return true }
        return underTrackpadDriver
    }

    /// The Bluetooth name carries the owner ("name@example.com – Magic
    /// Trackpad"); only the part after the last dash names the device.
    static func displayName(product: String?) -> String {
        var name = product?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        for separator in [" – ", " — ", " - "] {
            if let range = name.range(of: separator, options: .backwards) {
                name = String(name[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        return name.isEmpty ? "Magic Trackpad" : name
    }
}
