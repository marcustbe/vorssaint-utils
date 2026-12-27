// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Carbon.HIToolbox
import Combine
import CoreAudio
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SwiftUI
import VMStatisticsCompat

enum ScreenshotFeatureTests {
    /// What is left of the shared capture surface once the screenshot and
    /// text tools moved to Capture: the recorder and the color picker.
    static func run(_ suite: TestSuite) {
        suite.expect(ScreenCaptureTool.allCases == [.recording, .color],
                     "the chooser holds only the recorder and the color picker")
        suite.expect(ScreenCaptureTool.allCases.map(\.shortcutKey) == ["1", "2"]
                && ScreenCaptureTool.matchingShortcut("1") == .recording
                && ScreenCaptureTool.matchingShortcut("2") == .color
                && ScreenCaptureTool.matchingShortcut("3") == nil,
                     "number keys select the same capture mode shown in the chooser")
        let recordingOnly: Set<AppFeature> = [.screenRecorder]
        suite.expect(ScreenCaptureTool.available(isAvailable: recordingOnly.contains) == [.recording],
                     "the capture chooser hides every uninstalled mode")
        suite.expect(ScreenshotSupport.captureRouteIsAuthorized(selected: .recording,
                                                                isAvailable: { $0 == .screenRecorder })
                && !ScreenshotSupport.captureRouteIsAuthorized(selected: .recording,
                                                               isAvailable: { _ in false }),
                     "a capture result is routed only while its selected feature remains installed")
        let recorderPolicy = ScreenshotSupport.unifiedCapturePolicy(
            for: .recording, screenshotFreeze: false, screenshotIncludePointer: true,
            screenshotHideVorssaintWindows: true)
        suite.expect(recorderPolicy == .init(freeze: true, includePointer: false,
                                             hideVorssaintWindows: false,
                                             keepsContentWindowsOut: true,
                                             usesGeometry: true),
                     "recording selects geometry over a frozen frame without the pointer")
        let colorPolicy = ScreenshotSupport.unifiedCapturePolicy(
            for: .color, screenshotFreeze: false, screenshotIncludePointer: true,
            screenshotHideVorssaintWindows: false)
        suite.expect(!colorPolicy.usesGeometry && colorPolicy.freeze && !colorPolicy.includePointer,
                     "color picking reads a frozen frame")
        suite.expect(!ScreenshotSupport.fullScreenCaptureControlIsAvailable(
                        selectedTool: .recording, standaloneScreenshot: false,
                        requiresDraggedRegion: false, scrollingCaptureEnabled: false),
                     "the chooser offers no screenshot-only full-screen action")
        suite.expect(GlobalShortcutRole.captureFeatures == [.capture, .screenRecorder, .colorPicker]
                && GlobalShortcutRole.captureRoles(in: GlobalShortcutRole.allCases).prefix(4)
                    == [.captureRegion, .captureWindow, .captureFullScreen, .captureText],
                     "Capture's four keys lead the Screen capture shortcut group")
        islandCaptureChecks(suite)
        RadialMenuProfileDeletionContract.run(suite)
    }

    /// The island follows "Show in screenshots and videos" in Vorssaint's own
    /// captures too, area selections included, except while it is the tool
    /// taking the picture.
    private static func islandCaptureChecks(_ suite: TestSuite) {
        let island: CGWindowID = 20, copy: CGWindowID = 21, editor: CGWindowID = 11, overlay: CGWindowID = 12
        let islandWindows: Set<CGWindowID> = [island, copy]
        let ownWindows: Set<CGWindowID> = [editor, overlay, island, copy]
        func shown(preference: Bool, tool: Bool) -> Set<CGWindowID> {
            ScreenshotCapturePolicy.islandCaptureWindowIDs(
                islandWindowIDs: islandWindows, mainWindowID: island,
                showsInCaptures: preference, showsCaptureTool: tool)
        }
        suite.expect(shown(preference: true, tool: false) == islandWindows,
                     "the island at rest, or open on a page, is in the picture when it shows in captures")
        suite.expect(shown(preference: true, tool: true) == [copy],
                     "the capture controls or a capture just taken stay out; copies on other displays stay in")
        suite.expect(shown(preference: false, tool: false).isEmpty && shown(preference: false, tool: true).isEmpty,
                     "the island stays out of every capture when it does not show in captures")

        for tool in [false, true] {
            let visible = shown(preference: true, tool: tool)
            // What NotchService protects: the island windows not shown.
            let protected = islandWindows.subtracting(visible).union([overlay])
            let hidden = ScreenshotCapturePolicy.excludedWindowIDs(
                hideVorssaintWindows: true, ownWindowIDs: ownWindows,
                protectedWindowIDs: protected, islandWindowIDs: visible)
            suite.expect(hidden == ownWindows.subtracting(visible),
                         "hiding Vorssaint windows leaves the shown island in (capture tool: \(tool))")
            let kept = ScreenshotCapturePolicy.excludedWindowIDs(
                hideVorssaintWindows: false, ownWindowIDs: ownWindows,
                protectedWindowIDs: protected, islandWindowIDs: visible)
            suite.expect(kept == protected,
                         "showing Vorssaint windows still keeps the capture interface out (capture tool: \(tool))")
        }
        // Watch reads an area and must never see the island, whatever the preference says.
        suite.expect(ScreenshotCapturePolicy.excludedWindowIDs(
            hideVorssaintWindows: true, ownWindowIDs: ownWindows,
            protectedWindowIDs: islandWindows.union([overlay]),
            islandWindowIDs: shown(preference: true, tool: false)) == ownWindows,
                     "a caller that protects the island keeps it out even when it shows in captures")
    }
}

/// Runs the production profile deletion from Settings with its view state
/// held by a plain fixture.
enum RadialMenuProfileDeletionContract {
    class Fixture {
        var profiles: [RadialMenuProfile] = []
        var selectedProfileID: UUID?
        var openSubmenuID: UUID?
        var dragging: RadialMenuItem?
        var persisted = 0
        func persist() { persisted += 1 }
    }

    static func run(_ suite: TestSuite) {
        let settings = Settings()
        let first = RadialMenuProfile(name: "First")
        let second = RadialMenuProfile(name: "Second")
        let third = RadialMenuProfile(name: "Third")
        settings.profiles = [first, second, third]
        settings.selectedProfileID = third.id
        settings.deleteProfile(id: first.id)
        suite.expect(settings.profiles.map(\.id) == [second.id, third.id] && settings.persisted == 1,
                     "the confirmed profile is deleted even after the selection moved to another one")
        settings.deleteProfile(id: first.id)
        suite.expect(settings.profiles.count == 2 && settings.persisted == 1,
                     "a confirmation for a profile that is already gone deletes nothing")
        settings.deleteProfile(id: second.id)
        settings.deleteProfile(id: third.id)
        suite.expect(settings.profiles.map(\.id) == [third.id] && settings.selectedProfileID == third.id,
                     "the last profile is never deleted and stays selected")
    }
}
