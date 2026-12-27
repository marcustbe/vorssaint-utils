// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Combine


/// Switches the built-in trackpad off and on from a global shortcut.
final class TrackpadToggleService: ObservableObject {
    static let shared = TrackpadToggleService()

    @Published private(set) var isDisabled = false
    @Published private(set) var shortcutRegistrationFailed = false

    private let hotkey = QuickToolHotkey(id: 300)
    private let fileManager = FileManager.default

    private static let appleDomain = "com.apple.AppleMultitouchTrackpad" as CFString
    private static let bluetoothDomain = "com.apple.driver.AppleBluetoothMultitouch.trackpad" as CFString
    private static let mouseStopsTrackpad = "USBMouseStopsTrackpad" as CFString

    private var configURL: URL {
        fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".config/karabiner/karabiner.json")
    }

    private var stateURL: URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser
        let bundle = Bundle.main.bundleIdentifier ?? "com.vorssaint.utils"
        return base.appendingPathComponent(bundle).appendingPathComponent("TrackpadToggle.json")
    }

    private init() {
        hotkey.onPress = { [weak self] in self?.toggle() }
        isDisabled = loadSaved() != nil
    }

    func syncWithPreferences() {
        let enabled = AppFeature.trackpadToggle.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.trackpadToggleShortcutEnabled)
        let shortcut = GlobalShortcut.saved(for: DefaultsKey.trackpadToggleShortcut,
                                            fallback: .trackpadToggleDefault)
        shortcutRegistrationFailed = !hotkey.sync(enabled: enabled, shortcut: shortcut,
                                                  storageKey: DefaultsKey.trackpadToggleShortcut)
        // Uninstalling the tool never leaves the trackpad dead.
        if !AppFeature.trackpadToggle.isAvailable, isDisabled { enable() }
    }

    func suspend() {
        hotkey.unregister()
    }

    func toggle() {
        isDisabled ? enable() : disable()
    }

    private var strings: TrackpadToggleStrings { FeatureStrings.trackpadToggle(L10n.shared.language) }

    private func disable() {
        guard fileManager.fileExists(atPath: configURL.path) else {
            return fail(strings.karabinerMissing)
        }
        guard let config = readConfig(), let index = TrackpadToggleSupport.selectedProfileIndex(config),
              let change = TrackpadToggleSupport.disabling(config, profileIndex: index),
              let original = try? JSONSerialization.data(withJSONObject: change.original)
        else { return fail(strings.karabinerUnreadable) }
        let profiles = config["profiles"] as? [[String: Any]] ?? []
        let saved = TrackpadToggleSupport.Saved(
            profileName: profiles[index]["name"] as? String ?? "",
            profileIndex: index,
            originalEntries: original,
            devicesKeyExisted: change.devicesKeyExisted,
            applePref: readPref(Self.appleDomain),
            bluetoothPref: readPref(Self.bluetoothDomain))
        guard store(saved) else { return fail(strings.karabinerWriteFailed) }
        guard writeConfig(change.config) else {
            try? fileManager.removeItem(at: stateURL)
            return fail(strings.karabinerWriteFailed)
        }
        writePref(Self.appleDomain, true)
        writePref(Self.bluetoothDomain, true)
        isDisabled = true
        QuickToolHUD.show(icon: "hand.raised.slash", message: strings.disabledHUD)
    }

    private func enable() {
        guard let saved = loadSaved() else {
            isDisabled = false
            return
        }
        guard let config = readConfig() else { return fail(strings.karabinerUnreadable) }
        let index = TrackpadToggleSupport.profileIndex(named: saved.profileName, in: config) ?? saved.profileIndex
        let original = (try? JSONSerialization.jsonObject(with: saved.originalEntries)) as? [[String: Any]] ?? []
        guard let restored = TrackpadToggleSupport.restoring(config, profileIndex: index, original: original,
                                                             devicesKeyExisted: saved.devicesKeyExisted),
              writeConfig(restored)
        else { return fail(strings.karabinerWriteFailed) }
        writePref(Self.appleDomain, saved.applePref)
        writePref(Self.bluetoothDomain, saved.bluetoothPref)
        try? fileManager.removeItem(at: stateURL)
        isDisabled = false
        QuickToolHUD.show(icon: "hand.point.up.left", message: strings.enabledHUD)
    }

    private func fail(_ message: String) {
        NSSound.beep()
        QuickToolHUD.show(icon: "exclamationmark.triangle", message: message)
    }

    // MARK: Files

    private func readConfig() -> [String: Any]? {
        guard let data = try? Data(contentsOf: configURL) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Written beside the original and moved over it, so Karabiner never
    /// reads half a file.
    private func writeConfig(_ config: [String: Any]) -> Bool {
        guard config["profiles"] is [Any],
              let data = try? JSONSerialization.data(withJSONObject: config,
                                                     options: [.prettyPrinted, .withoutEscapingSlashes])
        else { return false }
        let temp = configURL.deletingLastPathComponent()
            .appendingPathComponent(".karabiner.json.vorssaint-\(UUID().uuidString)")
        do {
            try data.write(to: temp)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
            _ = try fileManager.replaceItemAt(configURL, withItemAt: temp)
            return true
        } catch {
            try? fileManager.removeItem(at: temp)
            return false
        }
    }

    private func loadSaved() -> TrackpadToggleSupport.Saved? {
        guard let data = try? Data(contentsOf: stateURL) else { return nil }
        return try? JSONDecoder().decode(TrackpadToggleSupport.Saved.self, from: data)
    }

    private func store(_ saved: TrackpadToggleSupport.Saved) -> Bool {
        guard let data = try? JSONEncoder().encode(saved) else { return false }
        do {
            try fileManager.createDirectory(at: stateURL.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
            try data.write(to: stateURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    // MARK: Trackpad preferences

    private func readPref(_ domain: CFString) -> Bool? {
        CFPreferencesCopyAppValue(Self.mouseStopsTrackpad, domain).flatMap { ($0 as? NSNumber)?.boolValue }
    }

    private func writePref(_ domain: CFString, _ value: Bool?) {
        CFPreferencesSetAppValue(Self.mouseStopsTrackpad, value.map { ($0 ? kCFBooleanTrue : kCFBooleanFalse) as CFPropertyList }, domain)
        CFPreferencesAppSynchronize(domain)
    }
}
