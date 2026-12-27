// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Recording a combination another Vorssaint shortcut already holds moves it
/// to the row being recorded instead of refusing it. The old owner gets the
/// row's previous combination (built-in shortcuts always keep one) or, for a
/// window layout action, simply loses its shortcut.
struct ShortcutHandOver {
    enum Owner: Equatable {
        case role(GlobalShortcutRole)
        case windowAction(WindowLayoutAction)
        case windowDirectional
    }

    enum Outcome {
        /// Nothing else in Vorssaint answers to the combination.
        case free
        /// Apply this before saving the row, then show its notice.
        case handOver(ShortcutHandOver)
        /// The holder can't give it up (a radial wheel, or no free combination
        /// to hand back); the row keeps refusing, named after the holder.
        case blocked(String)
    }

    let owner: Owner
    let ownerTitle: String
    let replacement: GlobalShortcut?

    /// Works out the move without writing anything, so a row can still show
    /// the macOS take-over offer first and only move on accept.
    static func plan(for shortcut: GlobalShortcut,
                     recordingFor recorder: Owner,
                     previous: GlobalShortcut?,
                     previousIsTakenOver: Bool,
                     includeInactiveRoles: Bool) -> Outcome {
        let excludedRole: GlobalShortcutRole? = {
            if case .role(let role) = recorder { return role }
            return nil
        }()
        let excludedAction: WindowLayoutAction? = {
            if case .windowAction(let action) = recorder { return action }
            return nil
        }()

        let holder: Owner
        if let role = GlobalShortcutRole.conflict(for: shortcut, excluding: excludedRole,
                                                  includeInactive: includeInactiveRoles) {
            // Every wheel registers its own key; the role key is only a seed.
            if role == .radialMenu { return .blocked(role.title(L10n.shared.s)) }
            holder = .role(role)
        } else if let layout = windowLayoutOwner(of: shortcut, excluding: excludedAction) {
            if recorder == .windowDirectional, layout == .directional { return .free }
            switch layout {
            case .directional: holder = .windowDirectional
            case .action(let action): holder = .windowAction(action)
            }
        } else {
            return .free
        }

        let title = holder.title
        switch holder {
        case .windowAction:
            return .handOver(ShortcutHandOver(owner: holder, ownerTitle: title, replacement: nil))
        case .role(let role):
            // A previous key that is a taken-over macOS combination stays
            // with the recorder's opt-in; hand back the default instead.
            let candidates = [previousIsTakenOver ? nil : previous, role.defaultShortcut]
            guard let replacement = candidates.compactMap({ $0 }).first(where: {
                $0 != shortcut
                    && isFree($0, besides: [holder, recorder])
                    && (role.supportsTakeOver || !$0.conflictsWithSystemShortcut(for: role))
            }) else { return .blocked(title) }
            return .handOver(ShortcutHandOver(owner: holder, ownerTitle: title, replacement: replacement))
        case .windowDirectional:
            guard !previousIsTakenOver, let previous, previous != shortcut,
                  isFree(previous, besides: [holder, recorder]),
                  !previous.conflictsWithSystemShortcut(for: nil)
            else { return .blocked(title) }
            return .handOver(ShortcutHandOver(owner: holder, ownerTitle: title, replacement: previous))
        }
    }

    /// Writes the old owner's new value and re-registers it, so the key is
    /// free before the recording row registers it.
    func apply() {
        switch owner {
        case .role(let role):
            guard let replacement else { return }
            SystemShortcutTakeover.setTakeOver(role.storageKey, false)
            UserDefaults.standard.set(replacement.storageValue, forKey: role.storageKey)
            role.syncRuntime()
        case .windowAction(let action):
            SystemShortcutTakeover.setTakeOver(action.shortcutKey, false)
            UserDefaults.standard.set(WindowLayoutAction.clearedShortcutStorageValue,
                                      forKey: action.shortcutKey)
            if AppFeature.windowLayout.isAvailable { WindowLayoutService.shared.syncWithPreferences() }
        case .windowDirectional:
            guard let replacement else { return }
            UserDefaults.standard.set(replacement.storageValue, forKey: DefaultsKey.windowDirectionalShortcut)
            if AppFeature.windowLayout.isAvailable { WindowLayoutService.shared.syncWithPreferences() }
        }
    }

    /// One quiet line under the row saying where the shortcut came from.
    var notice: String {
        if let replacement {
            return "Moved from \(ownerTitle), which now uses \(replacement.displayString)."
        }
        return "Moved from \(ownerTitle), which now has no shortcut."
    }

    private static func windowLayoutOwner(of shortcut: GlobalShortcut,
                                          excluding action: WindowLayoutAction?) -> WindowLayoutShortcutConflict? {
        guard AppFeature.windowLayout.isAvailable else { return nil }
        return WindowLayoutService.shared.shortcutOwner(shortcut, excluding: action)
    }

    /// Nothing but the two shortcuts trading places holds the combination.
    private static func isFree(_ shortcut: GlobalShortcut, besides owners: [Owner]) -> Bool {
        let roleTaken = GlobalShortcutRole.allCases.contains { role in
            !owners.contains(.role(role)) && role != .radialMenu && role.savedShortcut == shortcut
        }
        if roleTaken { return false }
        if RadialMenuSupport.profileShortcuts().contains(shortcut) { return false }
        guard AppFeature.windowLayout.isAvailable else { return true }
        let excludedAction = owners.lazy.compactMap { owner -> WindowLayoutAction? in
            if case .windowAction(let action) = owner { return action }
            return nil
        }.first
        switch WindowLayoutService.shared.shortcutOwner(shortcut, excluding: excludedAction) {
        case nil: return true
        case .directional: return owners.contains(.windowDirectional)
        case .action(let action): return owners.contains(.windowAction(action))
        }
    }
}

extension ShortcutHandOver.Owner {
    var title: String {
        switch self {
        case .role(let role): return role.title(L10n.shared.s)
        case .windowAction(let action): return action.title(FeatureStrings.windowLayout(L10n.shared.language))
        case .windowDirectional: return WindowDirectionalStrings.localized(L10n.shared.language).title
        }
    }
}

extension GlobalShortcutRole {
    /// Re-registers this shortcut with the service that owns it, the same call
    /// its own settings row makes. Skipped for tools that are not installed so
    /// their singletons never come to life.
    func syncRuntime() {
        guard isAvailable(using: { $0.isAvailable }) else { return }
        switch self {
        case .keepAwake: HotkeyManager.shared.syncWithPreferences()
        case .shelf: ShelfService.shared.syncHotkey()
        case .switcher, .switcherWindow, .switcherAllWindows: AppSwitcher.shared.syncWithPreferences()
        case .clipboard: ClipboardHistoryService.shared.syncHotkey()
        case .soundOutputSwitcher: SoundOutputSwitcher.shared.syncWithPreferences()
        case .pastePlain: PastePlainService.shared.syncWithPreferences()
        case .finderRename: FinderRenameService.shared.syncWithPreferences()
        case .colorPicker, .screenRecorder: ScreenCaptureService.shared.syncWithPreferences()
        case .captureRegion, .captureWindow, .captureFullScreen, .captureText, .captureExplain,
             .captureScreenshots:
            CaptureService.shared.syncWithPreferences()
        case .micMute: MicMuteService.shared.syncWithPreferences()
        case .quitAll, .quitAllExceptFront: QuickTogglesService.shared.syncWithPreferences()
        case .quickLauncher: QuickLauncherService.shared.syncWithPreferences()
        case .recentCaptures: RecentCaptureService.shared.syncWithPreferences()
        case .cameraPreview: CameraPreviewService.shared.syncWithPreferences()
        case .trackpadToggle: TrackpadToggleService.shared.syncWithPreferences()
        case .audioDownload: AudioDownloadService.shared.syncWithPreferences()
        case .radialMenu: RadialMenuService.shared.syncWithPreferences()
        case .scratchpad: ScratchpadService.shared.syncWithPreferences()
        case .emojiPicker: EmojiPickerService.shared.syncWithPreferences()
        case .teleprompter: TeleprompterService.shared.syncWithPreferences()
        case .terminal: TerminalService.shared.syncWithPreferences()
        case .snippetLibrary: SnippetLibraryService.shared.syncWithPreferences()
        case .commandBar: CommandBarService.shared.syncWithPreferences()
        case .displayBrightnessDecrease, .displayBrightnessIncrease,
             .keyboardBrightnessDecrease, .keyboardBrightnessIncrease:
            BrightnessService.shared.syncWithPreferences()
        case .pointerNextDisplay: PointerDisplayService.shared.syncWithPreferences()
        case .notch: NotchService.shared.syncWithPreferences()
        }
    }
}
