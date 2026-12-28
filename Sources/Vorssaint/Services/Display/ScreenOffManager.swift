// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// "Turn off the display": opens the helper app in `Contents/Helpers`
/// (`Sources/ScreenOffHelper`), which keeps the screens dark on its own until
/// a key or click. Vorssaint can quit, crash or be reinstalled meanwhile.
final class ScreenOffManager {
    static let shared = ScreenOffManager()

    private static let helperURL = Bundle.main.bundleURL
        .appendingPathComponent("Contents/Helpers/\(ScreenOffHelperApp.bundleName)")
    private static let helperID = (Bundle.main.bundleIdentifier ?? "com.vorssaint.utils") + ".screen-off"

    /// Asked of the system, so a Vorssaint started during the dark knows too.
    static var isDark: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: helperID).isEmpty
    }

    private init() {}

    /// Monitors are left alone while dark (asking them anything could wake
    /// them), so they are looked up again once the screens are back.
    func startListening() {
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(ScreenOffHelperApp.endedNotification), object: nil, queue: .main
        ) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard AppFeature.brightness.isAvailable else { return }
                BrightnessService.shared.refresh(force: true)
            }
        }
    }

    func start() {
        guard !Self.isDark else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        // Keys only reach the active app; the one in front gets it back after.
        configuration.activates = true
        if let front = NSWorkspace.shared.frontmostApplication, front != .current {
            configuration.arguments = [String(front.processIdentifier)]
        }
        NSWorkspace.shared.openApplication(at: Self.helperURL, configuration: configuration) { _, error in
            if let error { NSLog("Vorssaint: the screens could not be turned off: %@", "\(error)") }
        }
    }
}
