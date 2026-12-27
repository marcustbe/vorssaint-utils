// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// English only in this fork: AltTab was added for one user. Choice names
/// (the pop-up menus) come from AltTab's own strings.
struct AltTabStrings {
    let pageTitle = "AltTab"
    let hubDescription = "AltTab’s window switcher, built in. Hold ⌘ and press Tab to see every window, in the order Stage Manager shows them."
    let enableToggle = "Use AltTab"
    let enableCaption = "Replaces the system ⌘⇥ switcher while it’s on. Turning it off gives ⌘⇥ back to macOS."
    let standaloneRunning = "The AltTab app is still running and will fight over ⌘⇥. Quit it and turn off its Start at login."
    let quitStandalone = "Quit AltTab App"
    let switcherConflict = "Vorssaint’s own App Switcher is on too. Turn one of them off so only one takes ⌘⇥."
    let permissionCaption = "AltTab needs Accessibility to see shortcuts and windows. Screen Recording is only needed for window thumbnails."

    // Shortcuts
    func shortcutTitle(_ number: Int) -> String { "Shortcut \(number)" }
    let trigger = "Trigger"
    let hold = "Hold"
    let andPress = "and press"
    let orderWindowsBy = "Order windows by"
    let stageManagerCaption = "Stage Manager Order lists the stage in the middle first, then the recent apps strip from top to bottom, starting on the display you’re using."
    let windowsShown = "Windows shown"
    let fromApps = "Apps"
    let fromSpaces = "Spaces"
    let fromScreens = "Screens"
    let minimized = "Minimized windows"
    let hidden = "Hidden windows"
    let fullscreen = "Fullscreen windows"
    let windowless = "Apps with no open window"
    let groupApps = "Group apps"
    let groupTabs = "Group tabs"
    let shortcutAppearance = "Appearance for this shortcut"
    let sameAsAppearance = "Same as Appearance"
    let on = "On"
    let off = "Off"
    let removeShortcut = "Remove This Shortcut"
    let addShortcut = "Add Shortcut"
    let gestureSection = "Trackpad gesture"
    let gesture = "Swipe"
    let gestureCaption = "You may need to turn off a conflicting system gesture in Trackpad settings."

    // Appearance
    let appearanceSection = "Appearance"
    let style = "Style"
    let size = "Size"
    let theme = "Theme"
    let showOn = "Show on"
    let afterRelease = "After keys are released"
    let previewWindow = "Preview selected window"
    let showTitles = "Show titles"
    let titleTruncation = "Title truncation"
    let hideStatusIcons = "Hide status icons"
    let hideStatusIconsCaption = "Status icons show when a window is minimized or fullscreen."
    let hideSpaceLabels = "Hide Space number labels"
    let hideColoredCircles = "Hide colored circles on mouse hover"
    let appearsAfter = "Appears after"
    func milliseconds(_ value: Int) -> String { "\(value) ms" }
    let fadeOut = "Fade out the switcher"
    let fadeInPreview = "Fade in the preview"

    // While open
    let whileOpenSection = "While the switcher is open"
    let arrowKeys = "Select windows with the arrow keys"
    let vimKeys = "Select windows with vim keys (h j k l)"
    let mouseHover = "Select windows on mouse hover"
    let cursorFollows = "Pointer follows focus"
    let haptics = "Trackpad haptic feedback"
    let searchHint = "Show the search hint"
    let whileOpenShortcuts = "Keys while open"

    // Exceptions
    let exceptionsSection = "Exceptions"
    let exceptionsCaption = "Hide an app’s windows from the switcher, or let an app keep the AltTab shortcuts for itself."
    let hideWindows = "Hide windows"
    let ignoreShortcuts = "Ignore shortcuts"
    let titleContains = "Title contains"
    let titleContainsPrompt = "Comma-separated words"
    let addApp = "Add App…"
    let removeHelp = "Remove this exception"

    // General
    let generalSection = "General"
    let captureInBackground = "Capture windows in the background"
    let captureCaption = "When off, avoids the purple screen-recording indicator and flicker in DRM video. Thumbnails are less up to date."
    let exportSettings = "Export…"
    let importSettings = "Import…"
    let resetSettings = "Reset…"
    let settingsFile = "AltTab settings"
    let restartTitle = "Restart Vorssaint to apply?"
    let importedMessage = "The imported AltTab settings apply after Vorssaint restarts."
    let resetMessage = "AltTab’s settings go back to their defaults after Vorssaint restarts. You can’t undo this."
    let restartNow = "Restart Now"
    let later = "Later"
    let cancel = "Cancel"
    let reset = "Reset"
    let importFailed = "That file isn’t an AltTab settings file."

    let credit = "Based on AltTab by Louis Pontoise (GPL-3.0)."
    let supportProject = "Support AltTab"
}

extension FeatureStrings {
    static func altTab(_ language: AppLanguage) -> AltTabStrings { AltTabStrings() }
}
