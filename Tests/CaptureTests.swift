// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Capture (Marcus's standalone app, carried over): the screencapture
/// arguments per mode, file names, the save folder, and the shortcut wiring.
enum CaptureTests {
    static func run(_ suite: TestSuite) {
        let out = "/tmp/x.png"
        suite.expect(CaptureSupport.screencaptureArguments(for: .region, playSound: true, output: out)
                        == ["-i", "-s", out], "region capture is an interactive selection")
        suite.expect(CaptureSupport.screencaptureArguments(for: .text, playSound: true, output: out)
                        == ["-i", "-s", out], "text capture selects a region the same way")
        suite.expect(CaptureSupport.screencaptureArguments(for: .window, playSound: false, output: out)
                        == ["-x", "-i", "-w", out], "window capture picks a window, silenced without the shutter")
        suite.expect(CaptureSupport.screencaptureArguments(for: .display, playSound: true, output: out)
                        == ["-m", out], "full screen captures the main display without a selection")

        var components = DateComponents()
        components.year = 2026; components.month = 11; components.day = 12
        components.hour = 18; components.minute = 5; components.second = 9
        let date = Calendar(identifier: .gregorian).date(from: components)!
        suite.expect(CaptureSupport.fileName(for: date).hasPrefix("Capture 2026-11-12 at 18.05.09."),
                     "files keep Capture's naming")

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        suite.expect(CaptureSupport.saveFolder(saved: "").path == home + "/Pictures/Skærmbilleder",
                     "an empty folder setting saves to Capture's own folder")
        suite.expect(CaptureSupport.saveFolder(saved: "~/Desktop").path == home + "/Desktop",
                     "a chosen folder is expanded from ~")

        let roles = CaptureMode.allCases.map(\.shortcutRole)
        suite.expect(Set(roles.map(\.storageKey)).count == CaptureMode.allCases.count, "each capture mode has its own shortcut")
        suite.expect(Set(CaptureMode.allCases.map(\.hotkeyID)).count == CaptureMode.allCases.count, "each capture mode has its own hotkey id")
        suite.expect(roles.allSatisfy { $0.feature == .capture }, "every capture shortcut belongs to Capture")
        suite.expect(GlobalShortcutRole.captureScreenshots.defaultShortcut.displayString.hasSuffix("1"),
                     "the screenshots menu defaults to ⌘⇧1")
        suite.expect(GlobalShortcutRole.captureText.defaultShortcut.displayString.hasSuffix("2"),
                     "text capture defaults to ⌘⇧2")
        suite.expect(GlobalShortcutRole.captureExplain.defaultShortcut.displayString.hasSuffix("6"),
                     "explain recording defaults to ⌘⇧6")
        ExplainTests.run(suite)
        ExplainJournalTests.run(suite)
    }
}
