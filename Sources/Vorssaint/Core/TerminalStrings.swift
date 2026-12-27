// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// English only in this fork: the Terminal was added for one user.
struct TerminalStrings {
    let pageTitle = "Terminal"
    let hubDescription = "A pop-up terminal on a shortcut. Your shell keeps running while the window is hidden."
    let openButton = "Open Terminal"
    let caption = "Hyper+T shows and hides it. The shell keeps running in the background, so commands carry on while it is hidden. ⌘K clears, ⌘T closes everything running in it and starts a new shell, ⌘+ and ⌘− change the text size."
    let style = "Shortcut opens"
    let stylePopup = "Pop-up terminal"
    let styleApp = "Terminal app"
    let styleCaption = "The pop-up floats over everything and keeps running while hidden. Terminal app brings macOS’s Terminal forward, or hides it when it is already in front."
    let fontSize = "Text size"
    let backgroundOpacity = "Background"
    let backgroundTranslucent = "Translucent"
    let backgroundOpaque = "Opaque"
    let hidesOnDeactivate = "Close when clicking outside"
    let showWindowButtons = "Show window buttons"
    let restartShell = "Restart shell"
    let shellEnded = "The shell ended. Press Return to start a new one."
}

extension FeatureStrings {
    static func terminal(_ language: AppLanguage) -> TerminalStrings { TerminalStrings() }
}
