// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AltTab
import AppKit

/// Runs the embedded AltTab (Sources/AltTab) while the feature is on. AltTab
/// was written to own its process, so it starts once and is then only
/// suspended (shortcuts off, ⌘⇥ back to macOS) when turned off; a relaunch
/// drops it entirely.
final class AltTabService {
    static let shared = AltTabService()

    static let standaloneBundleID = "com.lwouis.alt-tab-macos"

    private var wanted: Bool {
        AppFeature.altTab.isAvailable && UserDefaults.standard.bool(forKey: DefaultsKey.altTabEnabled)
    }

    func syncWithPreferences() {
        guard wanted else {
            if AltTabHost.isStarted { AltTabHost.setSuspended(true) }
            return
        }
        AltTabHost.showSettingsHandler = {
            SettingsRouter.shared.request(FeatureSettingsDestination(.altTab))
            (NSApp.delegate as? AppDelegate)?.openSettingsWindow()
        }
        AltTabHost.quitHandler = {
            UserDefaults.standard.set(false, forKey: DefaultsKey.altTabEnabled)
            DispatchQueue.main.async { AltTabService.shared.syncWithPreferences() }
        }
        if AltTabHost.isStarted {
            AltTabHost.setSuspended(false)
        } else {
            AltTabHost.start()
        }
    }

    func stopForQuit() {
        AltTabHost.stop()
    }

    var standaloneIsRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.standaloneBundleID).isEmpty
    }

    func quitStandalone() {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.standaloneBundleID).forEach { $0.terminate() }
    }
}
