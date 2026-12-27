// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// English only in this fork: the App Ring was added for one user.
struct AppRingStrings {
    let pageTitle = "App Ring"
    let hubDescription = "Hold a key to bring up a ring of your favourite apps around the pointer. Point at one and let go."
    let enableToggle = "Show the App Ring"
    let enableCaption = "Hold the key on its own, point at an app and release. Arrow keys pick too, Return opens, Esc closes. With Tab, a quick press still types a Tab."
    let triggerLabel = "Hold"
    let delayLabel = "Appears after"
    let delayInstant = "Instantly"
    let delayShort = "0.15 seconds"
    let delayMedium = "0.3 seconds"
    let appearanceLabel = "Appearance"
    let appearanceAutomatic = "Automatic"
    let appearanceLight = "Light"
    let appearanceDark = "Dark"
    let appsSection = "Apps"
    let appsCaption = "Up to 10 apps, placed clockwise from the top. Drag to reorder."
    let addButton = "Add App…"
    let removeHelp = "Remove from the ring"
    let emptyCaption = "No apps yet. Add the ones you switch to most."
    let limitReached = "The ring holds 10 apps."
    let permissionCaption = "The ring needs Accessibility to see the key and keep your typing in the app you’re in."
    let previewLabel = "Preview"

    func triggerName(_ trigger: AppRingTrigger) -> String {
        switch trigger {
        case .option: return "⌥ Option"
        case .rightOption: return "Right ⌥ Option"
        case .control: return "⌃ Control"
        case .rightCommand: return "Right ⌘ Command"
        case .fn: return "fn Function"
        case .tab: return "⇥ Tab"
        }
    }
}

extension FeatureStrings {
    static func appRing(_ language: AppLanguage) -> AppRingStrings { AppRingStrings() }
}
