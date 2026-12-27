// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// English only in this fork: the Teleprompter was added for one user.
struct TeleprompterStrings {
    let pageTitle = "Teleprompter"
    let hubDescription = "A floating window that scrolls your script at reading speed, built like the scratchpad."
    let openButton = "Open Teleprompter"
    let caption = "Write or paste a script, then press Play (⌘↩). Space pauses, ↑ and ↓ change the speed, ← and → jump a line, Esc goes back to editing."
    let scriptName = "Script"
    let placeholder = "Paste or write your script…"
    let actions = "Script actions"
    let browseScripts = "Scripts"
    let newScript = "New script"
    let searchScripts = "Search scripts"
    let noScriptsFound = "No scripts found"
    let renameScript = "Rename script"
    let saveName = "Save"
    let cancel = "Cancel"
    let closeScript = "Delete script"
    let deleteScriptMessageFormat = "“%@” and its text will be deleted."
    let copyAll = "Copy all"
    let copied = "Copied"
    let exportAction = "Save as file…"
    let exportFailed = "Couldn’t save the file"
    let clearAction = "Clear"
    let loadFailed = "Couldn’t open your scripts"
    let saveFailed = "Couldn’t save. Your text is kept while the window is open."
    let startPrompting = "Start"
    let play = "Play"
    let pause = "Pause"
    let edit = "Edit script"
    let restart = "Back to the start"
    let slower = "Slower"
    let faster = "Faster"
    let speed = "Speed"
    let mirror = "Mirror text"
    let countdown = "Count down before starting"
    let readingLine = "Show reading line"
    let skipBlankLines = "Skip empty lines while prompting"
    let hideFromCapture = "Hide from screen sharing and recordings"
    let hideFromCaptureCaption = "Apps that capture the screen skip the window. Some recorders may still show it."
    let showWindowButtons = "Show window buttons"
    let promptTextSize = "Prompt text size"
    let backgroundOpacity = "Background"
    let backgroundTranslucent = "Translucent"
    let backgroundOpaque = "Opaque"
    let wordCountOne = "1 word"
    let wordCountFormat = "%d words"
    let readTimeFormat = "about %@"
    let leftFormat = "%@ left"
}

extension FeatureStrings {
    static func teleprompter(_ language: AppLanguage) -> TeleprompterStrings { TeleprompterStrings() }
}
