// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// AppKit describes a non-activating panel as a system dialog, which tiling
/// window managers track and list on whichever space is current. The shared
/// panel class is compiled here and created deferred, so no window is shown;
/// each floating surface's own file is read for the class it builds.
enum OverlayPanelTests {
    static func run(_ suite: TestSuite) {
        // The Clipboard History window keeps a title bar strip to drag it by.
        for style: NSWindow.StyleMask in [[.borderless, .nonactivatingPanel],
                                          [.titled, .closable, .fullSizeContentView, .nonactivatingPanel]] {
            let overlay = OverlayPanel(contentRect: CGRect(x: 0, y: 0, width: 200, height: 40),
                                       styleMask: style, backing: .buffered, defer: true)
            suite.expect(overlay.accessibilitySubrole() == .unknown,
                         "a floating overlay describes itself as an undescribed window, so window managers skip it")
            suite.expect(overlay.accessibilityRole() == .window && overlay.isAccessibilityElement(),
                         "a floating overlay stays an accessible window for assistive technology")
        }

        // The clipboard list and the screenshots menu ignore window snapping
        // (Rectangle, Raycast): their frame can't be set through Accessibility.
        let pinned = PinnedOverlayPanel(contentRect: CGRect(x: 100, y: 100, width: 300, height: 200),
                                        styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                                        backing: .buffered, defer: true)
        let pinnedFrame = pinned.frame
        pinned.setAccessibilityFrame(CGRect(x: 0, y: 0, width: 900, height: 900))
        suite.expect(pinned.frame == pinnedFrame
                     && !pinned.accessibilityIsAttributeSettable(.position)
                     && !pinned.accessibilityIsAttributeSettable(.size)
                     && !pinned.isAccessibilitySelectorAllowed(Selector(("setAccessibilityPosition:"))),
                     "a pinned overlay refuses to be moved or resized by window managers")

        // HUDs, previews, pickers and the menu's positioning helper: none is a
        // document window, and each floats over other apps' windows.
        let surfaces = [
            "Sources/Vorssaint/App/AppDelegate.swift",
            "Sources/Vorssaint/UI/PermissionGuideOverlay.swift",
            "Sources/Vorssaint/UI/QuitProtection/QuitProtectionHUD.swift",
            "Sources/Vorssaint/Services/QuickTools/QuickToolHUD.swift",
            "Sources/Vorssaint/Services/QuickTools/CaptureRegionGuide.swift",
            "Sources/Vorssaint/Services/QuickTools/QuickLauncherService.swift",
            "Sources/Vorssaint/Services/QuickTools/CameraPreviewService.swift",
            "Sources/Vorssaint/Services/QuickTools/RecentCaptureService.swift",
            "Sources/Vorssaint/Services/QuickTools/ScreenshotSelectionController.swift",
            "Sources/Vorssaint/Services/QuickTools/ScratchpadService.swift",
            "Sources/Vorssaint/Services/Snippets/SnippetLibraryService.swift",
            "Sources/Vorssaint/Services/Clipboard/ClipboardHistoryService.swift",
            "Sources/Vorssaint/Services/Capture/ScreenshotsPanel.swift",
            "Sources/Vorssaint/Services/CommandBar/CommandBarService.swift",
            "Sources/Vorssaint/Services/Switcher/AppSwitcher.swift",
            "Sources/Vorssaint/Services/RadialMenu/RadialMenuService.swift",
            "Sources/Vorssaint/Services/RadialMenu/RadialNowPlayingService.swift",
            "Sources/Vorssaint/Services/DockPreview/DockPreviewService.swift",
            "Sources/Vorssaint/Services/WindowLayout/WindowLayoutService.swift",
            "Sources/Vorssaint/Services/DiskImageInstaller/DiskImageInstallerService.swift",
            "Sources/Vorssaint/Services/Finder/FinderCutPaste.swift",
            "Sources/Vorssaint/Services/Display/BrightnessOSD.swift",
            "Sources/Vorssaint/Services/CleaningMode/CleaningModeManager.swift",
            "Sources/Vorssaint/Services/Recorder/RecorderIndicator.swift",
        ]
        for path in surfaces {
            let source = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            suite.expect(source.range(of: #"\b(Pinned)?OverlayPanel\(contentRect|:\s*(Pinned)?OverlayPanel\b"#,
                                      options: .regularExpression) != nil
                         && !source.contains("NSPanel(contentRect")
                         && source.range(of: #"class \w+:\s*NSPanel\b"#, options: .regularExpression) == nil,
                         "\(path) builds its floating panels as overlays, which window managers do not list")
        }
    }
}
