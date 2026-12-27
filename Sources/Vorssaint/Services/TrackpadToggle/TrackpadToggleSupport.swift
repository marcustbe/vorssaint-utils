// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Pure edits to Karabiner-Elements' configuration that switch the built-in
/// trackpad off and back. Karabiner drops the device's movement, scrolling and
/// clicks; Vorssaint only writes the entry and remembers what was there.
enum TrackpadToggleSupport {
    /// Matches Karabiner's entry for the built-in trackpad: vendor and product
    /// zero, a built-in pointing device that is nothing else.
    static func isBuiltInTrackpad(_ device: [String: Any]) -> Bool {
        let id = device["identifiers"] as? [String: Any] ?? [:]
        func int(_ key: String) -> Int { (id[key] as? NSNumber)?.intValue ?? 0 }
        func bool(_ key: String) -> Bool { (id[key] as? NSNumber)?.boolValue ?? false }
        return int("vendor_id") == 0 && int("product_id") == 0
            && !bool("is_keyboard") && bool("is_pointing_device") && bool("is_built_in_pointing_device")
            && !bool("is_game_pad") && !bool("is_consumer") && !bool("is_virtual_device")
    }

    static var disabledEntry: [String: Any] {
        let none: (String) -> [String: Any] = { button in
            ["from": ["pointing_button": button], "to": [["key_code": "vk_none"]]]
        }
        return [
            "identifiers": [
                "is_built_in_pointing_device": true,
                "is_keyboard": false,
                "is_pointing_device": true,
                "product_id": 0,
                "vendor_id": 0,
            ],
            "ignore": false,
            "mouse_discard_horizontal_wheel": true,
            "mouse_discard_vertical_wheel": true,
            "mouse_discard_x": true,
            "mouse_discard_y": true,
            "simple_modifications": ["button1", "button2", "button3"].map(none),
        ]
    }

    /// What has to be remembered to put the configuration back exactly.
    struct Saved: Codable, Equatable {
        var profileName: String
        var profileIndex: Int
        var originalEntries: Data
        var devicesKeyExisted: Bool
        var applePref: Bool?
        var bluetoothPref: Bool?
    }

    static func selectedProfileIndex(_ config: [String: Any]) -> Int? {
        guard let profiles = config["profiles"] as? [[String: Any]], !profiles.isEmpty else { return nil }
        return profiles.firstIndex { ($0["selected"] as? NSNumber)?.boolValue == true } ?? 0
    }

    /// The configuration with the trackpad switched off in `profileIndex`,
    /// plus the entries it replaced.
    static func disabling(_ config: [String: Any], profileIndex: Int)
        -> (config: [String: Any], original: [[String: Any]], devicesKeyExisted: Bool)? {
        guard var profiles = config["profiles"] as? [[String: Any]],
              profiles.indices.contains(profileIndex) else { return nil }
        var profile = profiles[profileIndex]
        let devices = profile["devices"] as? [[String: Any]] ?? []
        let existed = profile["devices"] != nil
        let original = devices.filter(isBuiltInTrackpad)
        profile["devices"] = devices.filter { !isBuiltInTrackpad($0) } + [disabledEntry]
        profiles[profileIndex] = profile
        var next = config
        next["profiles"] = profiles
        return (next, original, existed)
    }

    /// The configuration with the trackpad entries put back as they were.
    static func restoring(_ config: [String: Any], profileIndex: Int,
                          original: [[String: Any]], devicesKeyExisted: Bool) -> [String: Any]? {
        guard var profiles = config["profiles"] as? [[String: Any]],
              profiles.indices.contains(profileIndex) else { return nil }
        var profile = profiles[profileIndex]
        if devicesKeyExisted {
            let devices = profile["devices"] as? [[String: Any]] ?? []
            profile["devices"] = devices.filter { !isBuiltInTrackpad($0) } + original
        } else {
            profile.removeValue(forKey: "devices")
        }
        profiles[profileIndex] = profile
        var next = config
        next["profiles"] = profiles
        return next
    }

    static func profileIndex(named name: String, in config: [String: Any]) -> Int? {
        (config["profiles"] as? [[String: Any]])?.firstIndex { ($0["name"] as? String) == name }
    }
}
