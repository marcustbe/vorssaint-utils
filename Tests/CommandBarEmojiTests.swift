// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Carbon.HIToolbox
import Foundation

typealias EmojiQueryHabits = CommandBarQueryHabits

/// Catalog, action and learning bodies are extracted from production. Only
/// permissions, panel visibility, typing and the local key are replaced;
/// no keyboard events are sent and preferences live in a disposable domain.
enum CommandBarEmojiContract {
    enum UserDefaults { static var standard: Foundation.UserDefaults! }
    final class Permissions {
        static let shared = Permissions()
        var accessibility = true
    }
    struct CommandBarEntry {
        enum Icon { case symbol(String) }
        enum Trouble { case needsPermission }
        let id: String
        let title: String
        let subtitle: String
        let keywords: String
        let icon: Icon
        let trouble: Trouble?
        let matchTitle: String?
        let run: (Int?) -> Void
        var countsUsage = true
        var keepsBarOpen = false
    }
    enum Catalog {
        typealias CommandBarEntry = CommandBarEmojiContract.CommandBarEntry
        typealias UserDefaults = CommandBarEmojiContract.UserDefaults
        typealias Permissions = CommandBarEmojiContract.Permissions
        static var typed: [String] = []
        static func typeAtCursor(_ text: String) { typed.append(text) }
    }
    typealias CommandBarCatalog = Catalog
    enum CommandBarQueryHabits {
        typealias PreparationCache = EmojiQueryHabits.PreparationCache
        static let key = Data(repeating: 7, count: 32)
        static func prepare(_ query: String, key: Data,
                            cache: inout PreparationCache) -> EmojiQueryHabits.PreparedQuery {
            EmojiQueryHabits.prepare(query, key: key, cache: &cache)
        }
        static func encode(_ store: EmojiQueryHabits.Store) -> String? {
            EmojiQueryHabits.encode(store)
        }
    }
    final class Panel {
        enum Animation { case `default`, none }
        var animationBehavior = Animation.default
        var hasShadow = false
        var alphaValue = 1
        var isKey = false
        func orderFrontRegardless() {}
        func makeKey() { isKey = true }
    }
    final class Droplet {
        static let shared = Droplet()
        static var cancellations = 0
        func cancel() { Self.cancellations += 1 }
    }
    enum IslandSettings {
        static func isEnabled() -> Bool { NotchSupport.isEnabled(in: UserDefaults.standard) }
        static func commandBarStyle() -> NotchCommandBarStyle? {
            NotchMascotSupport.commandBarStyle(in: UserDefaults.standard)
        }
    }
    final class NotchService {
        static var instance: NotchService?
        static var shared: NotchService {
            if let instance { return instance }
            let service = NotchService()
            instance = service
            return service
        }
        var mascotInBar = true
        func setMascotInBar(_ away: Bool) { mascotInBar = away }
        func presentCommandBar() -> Panel? { nil }
        func commandBarDropSource() -> CGRect? { nil }
        var reactions: [NotchMascotReaction] = []
        func reactMascot(_ reaction: NotchMascotReaction, after delay: TimeInterval = 0) { reactions.append(reaction) }
    }
    final class Service {
        typealias NSPanel = Panel
        typealias CommandBarDroplet = Droplet
        typealias NotchSupport = IslandSettings
        typealias NotchMascotSupport = IslandSettings
        typealias NotchService = CommandBarEmojiContract.NotchService
        typealias CommandBarEntry = CommandBarEmojiContract.CommandBarEntry
        typealias UserDefaults = CommandBarEmojiContract.UserDefaults
        typealias CommandBarCatalog = CommandBarEmojiContract.Catalog
        typealias CommandBarQueryHabits = CommandBarEmojiContract.CommandBarQueryHabits
        enum Mode { case search, argument, actions }
        var mode = Mode.search
        var query = ":thumb"
        var savedQuery = ""
        var queryBeforeCompletion: String?
        var queryMemoryStep = 0
        var queryMemory = CommandBarQueryMemory()
        var queryHabitStore = CommandBarQueryHabitStoreCache()
        var preparedHabitQuery = CommandBarQueryHabits.PreparationCache()
        let habitKey = CommandBarQueryHabits.key
        var isVisible = true
        var dropSource: CGRect?
        var islandHost: Panel?
        var presentation = CommandBarPresentation.window
        var usageCache: [String: CommandBarUse] = [:]
        var queryWhenRun = ""
        var selectionWhenRun = ""
        var selectedText = ""
        var farewell = NotchMascotMood.idle
        init() {
            queryHabitStore.reload(UserDefaults.standard.string(forKey: DefaultsKey.commandBarQueryHabits))
        }
        func hide() { isVisible = false; query = ""; savedQuery = "" }
    }

    static func run(_ suite: TestSuite) {
        let domain = "com.vorssaint.tests.command-bar-emoji"
        let defaults = Foundation.UserDefaults(suiteName: domain)!
        defaults.removePersistentDomain(forName: domain)
        UserDefaults.standard = defaults
        defer {
            UserDefaults.standard = nil
            NotchService.instance = nil
            Droplet.cancellations = 0
            defaults.removePersistentDomain(forName: domain)
            Catalog.typed = []
        }
        let tones = CommandBarEmoji.SkinTone.allCases
        suite.expect(!CommandBarEmoji.acceptsSkinTone("👪")
                     && tones.allSatisfy { CommandBarEmoji.applying($0, to: "👪") == "👪" },
                     "family stays unchanged instead of offering unsupported skin tones")
        suite.expect(["👍", "☝️", "🤝", "👫", "👬", "👭", "💏", "💑"].allSatisfy {
            CommandBarEmoji.acceptsSkinTone($0)
        }, "excluding family preserves supported single-person and multi-person tones")

        // Exercise actual row construction, not just the helper used for IDs.
        let originalIDs = CommandBarEmoji.emoji.map { "emoji." + $0.identity }
        let thumbID = "emoji.👍"
        defaults.set(CommandBarPreferences.encodePins([thumbID]), forKey: DefaultsKey.commandBarPins)
        let pins = defaults.string(forKey: DefaultsKey.commandBarPins)
        for tone in tones {
            defaults.set(tone.rawValue, forKey: DefaultsKey.commandBarEmojiSkinTone)
            let rows = Catalog.emojiEntries(bar: .enUS)
            suite.expect(rows.map(\.id) == originalIDs,
                         "\(tone.rawValue) keeps every stored row identity")
            Catalog.typed = []
            rows.forEach { $0.run(nil) }
            suite.expect(zip(rows, Catalog.typed).allSatisfy { $0.title.hasPrefix($1 + "  ") },
                         "\(tone.rawValue) inserts exactly the emoji shown by each row")
            let family = rows.first { $0.id == "emoji.👪" }!
            suite.expect(Service().skinToneActions(for: family).isEmpty,
                         "family has no unsupported alternate actions")
            let thumb = rows.first { $0.id == thumbID }!
            let service = Service()
            let actions = service.skinToneActions(for: thumb)
            suite.expect(actions.count == 5 && Set(actions.map(\.title)).count == 5,
                         "each default offers the other five distinct tones")
            suite.expect(!actions.contains { $0.title == CommandBarEmoji.applying(tone, to: "👍") },
                         "the current default is not duplicated as an alternate")
            for action in actions {
                defaults.removeObject(forKey: DefaultsKey.commandBarUsage)
                defaults.removeObject(forKey: DefaultsKey.commandBarQueryHabits)
                service.queryHabitStore.forgetAll()
                service.mode = .actions
                service.savedQuery = ":thumb"
                service.query = ""
                service.isVisible = true
                action.run()
                let usage = CommandBarUsage.decode(defaults.string(forKey: DefaultsKey.commandBarUsage))
                suite.expect(usage[thumbID]?.count == 1 && usage.count == 1,
                             "a one-off tone records exactly one use under the original emoji")
                suite.expect(service.queryMemory.boost(query: "thumb", id: thumbID) > 0,
                             "a one-off tone learns the search saved before opening actions")
                suite.expect(EmojiQueryHabits.boost(
                    for: thumbID,
                    preparedQuery: EmojiQueryHabits.prepare("thumb", key: CommandBarQueryHabits.key),
                    store: service.queryHabitStore.store, now: Date().timeIntervalSince1970) > 0,
                             "a one-off tone learns searches in memory for the current session")
                suite.expect(EmojiQueryHabits.boost(
                    for: thumbID,
                    preparedQuery: EmojiQueryHabits.prepare("thumb", key: CommandBarQueryHabits.key),
                    store: Service().queryHabitStore.store, now: Date().timeIntervalSince1970) > 0,
                             "a new service restores the chosen emoji's search priority")
                suite.expect(!service.isVisible && Catalog.typed.last == action.title,
                             "the one-off action closes the bar and inserts the chosen tone")
                suite.expect(defaults.string(forKey: DefaultsKey.commandBarEmojiSkinTone) == tone.rawValue
                             && defaults.string(forKey: DefaultsKey.commandBarPins) == pins,
                             "one-off insertion preserves the default tone and stored pins")
            }
            // A different preference may change after the one-off insertion.
            defaults.set("emoji", forKey: DefaultsKey.commandBarDisabledSources)
            defaults.set("", forKey: DefaultsKey.commandBarDisabledSources)
            let reopened = Catalog.emojiEntries(bar: .enUS).first { $0.id == thumbID }!
            reopened.run(nil)
            suite.expect(Catalog.typed.last == CommandBarEmoji.applying(tone, to: "👍"),
                         "reopening after another preference change still uses the saved default")
        }

        defaults.removeObject(forKey: DefaultsKey.commandBarUsage)
        let row = Catalog.emojiEntries(bar: .enUS).first { $0.id == thumbID }!
        defaults.set(true, forKey: AppFeature.notch.availabilityKey)
        defaults.set(true, forKey: DefaultsKey.notchEnabled)
        let normal = Service()
        normal.dropSource = .zero
        normal.claimKeyboard(with: Panel())
        suite.expect(Droplet.cancellations == 1 && !NotchService.shared.mascotInBar,
                     "opening over a returning drop cancels the animation and brings the mascot home")
        NotchService.shared.reactions = []
        normal.finish(row, value: nil)
        suite.expect(CommandBarUsage.decode(defaults.string(forKey: DefaultsKey.commandBarUsage))[thumbID]?.count == 1
                     && normal.queryMemory.boost(query: "thumb", id: thumbID) == 1
                     && !normal.isVisible,
                     "normal insertion still records usage and learning once before closing")
        suite.expect(normal.farewell == .happy && NotchService.shared.reactions == [.celebrate],
                     "a command run from the bar sends the companion home smiling, to hop for it")
        let shortcut = Service()
        defaults.set(false, forKey: AppFeature.notch.availabilityKey)
        NotchService.instance = nil
        shortcut.isVisible = false
        shortcut.query = ""
        // An empty argument prompt can retain its completed query after close.
        // Running a different row from its shortcut must not teach that query.
        shortcut.queryBeforeCompletion = "vol"
        let habitsBeforeShortcut = shortcut.queryHabitStore.store
        shortcut.finish(row, value: nil)
        suite.expect(NotchService.instance == nil, "running a shortcut leaves an uninstalled island unloaded")
        suite.expect(shortcut.queryMemory == CommandBarQueryMemory()
                     && shortcut.queryHabitStore.store == habitsBeforeShortcut
                     && Service().queryHabitStore.store == habitsBeforeShortcut
                     && CommandBarUsage.decode(defaults.string(forKey: DefaultsKey.commandBarUsage))[thumbID]?.count == 2,
                     "a hidden shortcut counts usage without learning an unseen search")
        let argument = Service()
        let panel = Panel()
        argument.claimKeyboard(with: panel)
        suite.expect(panel.isKey && NotchService.instance == nil && Droplet.cancellations == 1,
                     "the bar takes the keyboard without reaching for an uninstalled island or its drop")
        argument.mode = .argument
        argument.savedQuery = "original"
        argument.query = "42"
        argument.finish(row, value: 42)
        suite.expect(NotchService.instance == nil, "finishing a visible command leaves an uninstalled island unloaded")
        suite.expect(argument.queryMemory.boost(query: "original", id: thumbID) == 1
                     && argument.queryMemory.boost(query: "42", id: thumbID) == 0,
                     "argument execution keeps learning from the saved search")
        var transient = row
        defaults.set(true, forKey: AppFeature.notch.availabilityKey)
        transient.countsUsage = false
        transient.keepsBarOpen = true
        let before = defaults.string(forKey: DefaultsKey.commandBarUsage)
        let open = Service()
        NotchService.shared.reactions = []
        open.finish(transient, value: nil)
        suite.expect(NotchService.shared.reactions.isEmpty,
                     "a command that keeps the bar open sends the companion nowhere")
        suite.expect(open.isVisible && open.queryMemoryStep == 0
                     && defaults.string(forKey: DefaultsKey.commandBarUsage) == before,
                     "non-learning rows and commands that keep the bar open retain their behavior")

        let payload = SettingsBackupSupport.payload(appVersion: "test", valueFor: defaults.object(forKey:))
        let restored = SettingsBackupSupport.sanitizedSettings(from: payload)
        suite.expect(restored?[DefaultsKey.commandBarEmojiSkinTone] as? String == "dark",
                     "the chosen tone survives backup export and restore validation")

        ShortcutRecordingDrainContract.run(suite)
    }
}

/// A captured key keeps its repeat and release with the recording, on both
/// the event tap and the panel monitor fallback.
enum ShortcutRecordingDrainContract {
    static func run(_ suite: TestSuite) {
        suite.run("recording drain snapshot race") {
            // The real tap bodies run against a stub state: no tap, no
            // keyboard, no run loop. A captured key must stay drained after
            // its handler ends, until its repeat/release or a watchdog answer.
            func key(_ down: Bool, _ code: Int64) -> CGEvent {
                CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)!
            }
            let returnCode = Int64(kVK_Return)
            let escapeCode = Int64(kVK_Escape)

            let tap = ShortcutRecordingTapContract.Host()
            var capturedKeys: [Int64] = []
            tap.handler = { keyCode, _, _ in
                capturedKeys.append(keyCode)
                tap.end()
            }
            let escapeDown = key(true, escapeCode)
            let escapeUp = key(false, escapeCode)
            suite.expect(
                tap.handle(type: .keyDown, event: escapeDown) == nil
                    && capturedKeys == [escapeCode]
                    && tap.drainingKeyCode == escapeCode,
                "the capture handles Escape and keeps its held key inside the tap")
            let escapeRepeat = key(true, escapeCode)
            escapeRepeat.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
            suite.expect(
                tap.handle(type: .keyDown, event: escapeRepeat) == nil
                    && tap.drainingKeyCode == escapeCode
                    && tap.handle(type: .keyUp, event: escapeUp) == nil
                    && tap.drainingKeyCode == nil
                    && tap.tearDownCalls == 1,
                "the recorded key's repeat and release drain before the tap is removed")

            // A fresh held-key event invalidates the watchdog's in-flight
            // snapshot; a stale answer must not end the drain mid-hold.
            let racingTap = ShortcutRecordingTapContract.Host()
            racingTap.handler = { _, _, _ in racingTap.end() }
            racingTap.handle(type: .keyDown, event: key(true, returnCode))
            let asked = racingTap.drainGeneration
            let repeatDown = key(true, returnCode)
            repeatDown.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
            suite.expect(
                racingTap.handle(type: .keyDown, event: repeatDown) == nil
                    && racingTap.drainGeneration == asked + 1,
                "a repeat of the draining key re-earns the drain and invalidates a snapshot")
            racingTap.applyKeyboardSnapshot(
                keyIsDown: [returnCode: false], draining: returnCode,
                generation: asked)
            suite.expect(
                racingTap.drainingKeyCode == returnCode && racingTap.watchdogArms >= 2,
                "a stale answer cannot clear a key that was pressed again")
            racingTap.applyKeyboardSnapshot(
                keyIsDown: [returnCode: false], draining: returnCode,
                generation: asked + 1)
            suite.expect(
                racingTap.drainingKeyCode == nil && racingTap.tap == nil
                    && racingTap.drainGeneration == asked + 2,
                "the current snapshot clears the lost release and stands the tap down")

            // An unrelated key never changes the held key's snapshot.
            let bystander = ShortcutRecordingTapContract.Host()
            bystander.drainingKeyCode = returnCode
            let askedBystander = bystander.drainGeneration
            suite.expect(
                bystander.handle(type: .keyDown, event: key(true, Int64(kVK_ANSI_A))) != nil
                    && bystander.drainGeneration == askedBystander,
                "a press the drain does not owe passes through without changing its snapshot")
        }

        suite.run("recording fallback drain") {
            // The panel-monitor twin of the tap drain, used when Accessibility
            // does not allow the event tap to exist.
            let returnCode = Int64(kVK_Return)
            var router = CommandBarRowShortcuts.FallbackKeyRouter()
            suite.expect(
                router.routeDown(keyCode: returnCode, captureIsActive: true,
                                 isRepeat: false) == .record && !router.isEmpty,
                "the capture handles a fresh press and records its held-key debt")
            suite.expect(
                router.routeDown(keyCode: returnCode, captureIsActive: false,
                                 isRepeat: true) == .swallow,
                "a held key's repeat stays suppressed after capture ends")
            suite.expect(
                router.swallowsUp(returnCode) && router.isEmpty,
                "the held key's release is swallowed and settles its debt")

            // The debt crosses a second capture if the key is still held.
            var carried = CommandBarRowShortcuts.FallbackKeyRouter()
            carried.routeDown(keyCode: returnCode, captureIsActive: true, isRepeat: false)
            suite.expect(
                carried.routeDown(keyCode: returnCode, captureIsActive: true,
                                  isRepeat: true) == .swallow
                    && carried.swallowsUp(returnCode) && carried.isEmpty,
                "the repeat and release remain paired across a new capture")
            suite.expect(
                carried.routeDown(keyCode: returnCode, captureIsActive: true,
                                  isRepeat: false) == .record,
                "a fresh press after the release belongs to the new capture")

            // If a keyUp was lost, a new press is fresh and clears only its
            // stale debt rather than being swallowed.
            var lost = CommandBarRowShortcuts.FallbackKeyRouter()
            lost.routeDown(keyCode: returnCode, captureIsActive: true, isRepeat: false)
            suite.expect(
                lost.routeDown(keyCode: returnCode, captureIsActive: false,
                               isRepeat: false) == .record && lost.isEmpty,
                "a fresh press steps aside from a stale held-key debt")

            var twoHeld = CommandBarRowShortcuts.FallbackKeyRouter()
            let leftCode = Int64(kVK_LeftArrow)
            twoHeld.routeDown(keyCode: returnCode, captureIsActive: true, isRepeat: false)
            twoHeld.routeDown(keyCode: leftCode, captureIsActive: true, isRepeat: false)
            suite.expect(
                twoHeld.swallowsUp(returnCode) && !twoHeld.isEmpty
                    && twoHeld.swallowsUp(leftCode) && twoHeld.isEmpty,
                "each release settles only its own captured key")
        }
    }
}
