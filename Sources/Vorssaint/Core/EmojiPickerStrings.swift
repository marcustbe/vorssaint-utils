// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// English only in this fork: the Emoji Picker was added for one user.
struct EmojiPickerStrings {
    let pageTitle = "Emoji Picker"
    let hubDescription = "Search every emoji or SF Symbol in a grid, like Raycast, and paste it where you’re typing."
    let openButton = "Open Emoji Picker"
    let caption = "Type to search, arrows to move, Return or a click pastes into the app you’re in, ⌘C copies. Tab switches between emoji and SF Symbols (a symbol pastes as a vector in Figma and as its name elsewhere; ⌘C copies the symbol itself for text set in SF Pro, ⇧⌘C its name, ⌥⌘C its SVG; right-click a symbol for all of these); it opens on the one you used last. Esc clears the search, then closes."
    let searchPlaceholder = "Search emoji"
    let symbolSearchPlaceholder = "Search SF Symbols"
    let modeEmoji = "Emoji"
    let modeSymbols = "SF Symbols"
    let fill = "Filled or outline"
    let fillAll = "Filled and outline"
    let fillOutline = "Outline only"
    let fillFilled = "Filled only"
    let otherSymbols = "Other"
    let noSymbols = "No symbols found"
    let pasteName = "Paste Name"
    let copyName = "Copy Name"
    let pasteVector = "Paste Vector"
    let copySVG = "Copy SVG"
    let copySymbol = "Copy Symbol"
    let recentlyUsed = "Recently used"
    let results = "Results"
    let noResults = "No emoji found"
    let paste = "Paste"
    let copy = "Copy"
    let skinTone = "Skin tone"
    let clearRecents = "Clear recently used"
    let copied = "Copied"
    let permissionCaption = "Pasting needs Accessibility. Without it, Return copies the emoji instead."
}

extension FeatureStrings {
    static func emojiPicker(_ language: AppLanguage) -> EmojiPickerStrings { EmojiPickerStrings() }
}
