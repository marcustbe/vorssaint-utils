import Cocoa
import ShortcutRecorder

/// What the host's own settings page needs to show and edit AltTab's settings. Every write goes through
/// `Preferences`, so AltTab reacts exactly as it does to its own controls (hotkeys re-register, the
/// switcher rebuilds).
public enum AltTabSettingsBridge {
    public struct Choice: Hashable {
        public let value: String
        public let title: String
    }

    public struct Exception: Hashable, Identifiable {
        public var id = UUID()
        public var bundleIdentifier: String
        /// `ExceptionHidePreference` raw value.
        public var hide: String
        /// `ExceptionIgnorePreference` raw value.
        public var ignore: String
        /// Comma-separated; only used when `hide` is "window title contains".
        public var windowTitleContains: String

        public init(bundleIdentifier: String, hide: String = "1", ignore: String = "0", windowTitleContains: String = "") {
            self.bundleIdentifier = bundleIdentifier
            self.hide = hide
            self.ignore = ignore
            self.windowTitleContains = windowTitleContains
        }
    }

    /// Posted after every write made through the bridge.
    public static let didChange = Notification.Name("AltTabSettingsBridge.didChange")
    public static let maxShortcutCount = Preferences.maxShortcutCount
    public static let windowTitleContainsValue = ExceptionHidePreference.windowTitleContains.rawValue

    private static var prepared = false

    /// Settings can be read before AltTab ever started (the tool is off): import and register defaults once.
    public static func prepare() {
        guard !prepared else { return }
        prepared = true
        guard !AltTabHost.isStarted else { return }
        AltTabHost.prepareSettingsOnFirstStart()
        Preferences.initialize()
    }

    public static func key(_ base: String, _ index: Int) -> String { Preferences.indexToName(base, index) }

    public static func string(_ key: String) -> String {
        prepare()
        if let value = AltTabDefaults.store.object(forKey: key) { return "\(value)" }
        return "\(Preferences.defaultValues[key] ?? "")"
    }

    public static func bool(_ key: String) -> Bool { string(key) == "true" || string(key) == "1" }

    public static func set(_ key: String, _ value: String) {
        prepare()
        guard string(key) != value else { return }
        Preferences.set(key, value)
        changed()
    }

    public static func setBool(_ key: String, _ value: Bool) { set(key, value ? "true" : "false") }

    public static func choices(_ key: String) -> [Choice] {
        let base = key.replacingOccurrences(of: "[0-9]+$", with: "", options: .regularExpression)
        switch base {
        case "appsToShow": return make(AppsToShowPreference.allCases)
        case "spacesToShow": return make(SpacesToShowPreference.allCases)
        case "screensToShow": return make(ScreensToShowPreference.allCases)
        case "showMinimizedWindows", "showHiddenWindows", "showFullscreenWindows", "showWindowlessApps":
            return make(ShowHowPreference.allCases)
        case "windowOrder": return make(WindowOrderPreference.allCases)
        case "shortcutStyle", "shortcutStyleOverride": return make(ShortcutStylePreference.allCases)
        case "showAppsOrWindows": return make(GroupAppsPreference.allCases)
        case "showTabsAsWindows": return make(GroupTabsPreference.allCases)
        case "nextWindowGesture": return make(GesturePreference.allCases)
        case "appearanceStyle", "appearanceStyleOverride": return make(AppearanceStylePreference.allCases)
        case "appearanceSize", "appearanceSizeOverride": return make(AppearanceSizePreference.allCases)
        case "appearanceTheme", "appearanceThemeOverride": return make(AppearanceThemePreference.allCases)
        case "showOnScreen": return make(ShowOnScreenPreference.allCases)
        case "titleTruncation": return make(TitleTruncationPreference.allCases)
        case "showTitles": return make(ShowTitlesPreference.allCases)
        case "cursorFollowFocus": return make(CursorFollowFocus.allCases)
        default: return []
        }
    }

    public static var exceptionHideChoices: [Choice] {
        ExceptionHidePreference.allCases.map { Choice(value: $0.rawValue, title: $0 == .none ? NSLocalizedString("Never", comment: "") : $0.localizedString) }
    }

    public static var exceptionIgnoreChoices: [Choice] {
        ExceptionIgnorePreference.allCases.map { Choice(value: $0.rawValue, title: $0 == .none ? NSLocalizedString("Never", comment: "") : $0.localizedString) }
    }

    /// Text from AltTab's own strings.
    public static func text(_ english: String) -> String { NSLocalizedString(english, comment: "") }

    // MARK: Per-shortcut overrides of the global appearance

    public static func hasOverride(_ base: String, _ index: Int) -> Bool {
        prepare()
        return Preferences.hasOverride(base, index)
    }

    public static func removeOverride(_ base: String, _ index: Int) {
        guard hasOverride(base, index) else { return }
        Preferences.removeOverride(base, index)
        changed()
    }

    public static func setOverride(_ base: String, _ index: Int, _ value: String) {
        prepare()
        Preferences.set(key(base, index), value)
        changed()
    }

    // MARK: Shortcut slots

    public static var shortcutCount: Int {
        prepare()
        return Preferences.shortcutCount
    }

    public static func addShortcut() {
        let count = shortcutCount
        guard count < Preferences.maxShortcutCount else { return }
        ControlsTab.resetShortcutPreferences(count)
        ControlsTab.setAddedShortcutTriggerDefaults(count)
        Preferences.set("shortcutCount", String(count + 1))
        ControlsTab.initializeShortcutRecorderState(count)
        changed()
    }

    public static func removeShortcut(_ index: Int) {
        let count = shortcutCount
        guard count > Preferences.minShortcutCount, index < count else { return }
        if index < count - 1 {
            for i in index..<(count - 1) { ControlsTab.copyShortcutPreferences(i + 1, i) }
        }
        ControlsTab.resetShortcutPreferences(count - 1)
        Preferences.set("shortcutCount", String(count - 1))
        (0..<(count - 1)).forEach { ControlsTab.initializeShortcutRecorderState($0) }
        changed()
    }

    // MARK: Shortcut recorders

    /// AltTab's own recorder for `key` (e.g. "holdShortcut2", "focusWindowShortcut"), wired like its
    /// settings window wires it: the value is saved, the hotkey re-registered, and the hold/next pair
    /// keep restricting each other's modifiers.
    public static func makeRecorder(_ key: String, clearable: Bool, label: String) -> NSControl {
        prepare()
        let recorder = EmbeddedRecorderControl(Preferences.shortcut(key), clearable, key)
        recorder.onAction = { _ in
            LabelAndControl.controlWasChanged(recorder, nil)
            if AltTabHost.isStarted && !App.isSuspended { ControlsTab.shortcutChangedCallback(recorder) }
            changed()
        }
        ControlsTab.shortcutControls[key] = (recorder, label)
        if AltTabHost.isStarted && !App.isSuspended { ControlsTab.shortcutChangedCallback(recorder) }
        return recorder
    }

    public static func refreshRecorder(_ control: NSControl, _ key: String) {
        guard let recorder = control as? CustomRecorderControl else { return }
        let stored = Preferences.shortcut(key)
        if recorder.objectValue?.isEqual(stored) != true && !(recorder.objectValue == nil && stored == nil) {
            recorder.objectValue = stored
        }
        ControlsTab.shortcutControls[key] = (recorder, ControlsTab.shortcutControls[key]?.1 ?? "")
    }

    /// The shortcuts that act while the switcher is open, with AltTab's names for them.
    public static var whileOpenShortcuts: [(key: String, label: String)] {
        Preferences.staticShortcutKeys.map { ($0, ControlsTab.staticShortcutLabels[$0] ?? $0) }
    }

    public static func shortcutSummary(_ index: Int) -> String {
        let hold = Preferences.shortcut(key("holdShortcut", index))?.keyEquivalent ?? ""
        let next = Preferences.shortcut(key("nextWindowShortcut", index))?.keyEquivalent ?? ""
        return next.isEmpty ? hold : hold + " + " + next
    }

    // MARK: Exceptions

    public static var exceptions: [Exception] {
        prepare()
        return Preferences.exceptions.map {
            Exception(bundleIdentifier: $0.bundleIdentifier, hide: $0.hide.rawValue, ignore: $0.ignore.rawValue,
                      windowTitleContains: ($0.windowTitleContains ?? []).joined(separator: ", "))
        }
    }

    public static func setExceptions(_ list: [Exception]) {
        let entries = list.map { item -> ExceptionEntry in
            let patterns = item.windowTitleContains.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return ExceptionEntry(bundleIdentifier: item.bundleIdentifier,
                                  hide: ExceptionHidePreference(rawValue: item.hide) ?? .none,
                                  ignore: ExceptionIgnorePreference(rawValue: item.ignore) ?? .none,
                                  windowTitleContains: patterns.isEmpty ? nil : patterns)
        }
        Preferences.set("exceptions", entries)
        changed()
    }

    // MARK: Whole settings

    public static func exportSettings(to url: URL) -> Bool {
        prepare()
        return NSDictionary(dictionary: Preferences.all).write(to: url, atomically: true)
    }

    /// Takes effect after the host restarts (as in AltTab, which restarted itself).
    public static func importSettings(from url: URL) -> Bool {
        guard let dict = NSDictionary(contentsOf: url) as? [String: Any] else { return false }
        let filtered = dict.filter { Preferences.ownedKeys.contains($0.key) }
        AltTabDefaults.store.setPersistentDomain(filtered, forName: App.bundleIdentifier)
        CachedUserDefaults.cache.withLock { $0.removeAll() }
        Preferences.invalidateAllCache()
        changed()
        return true
    }

    /// Takes effect after the host restarts.
    public static func resetSettings() {
        Preferences.resetAll()
        changed()
    }

    private static func make<C: Collection>(_ cases: C) -> [Choice] where C.Element: MacroPreference {
        cases.enumerated().map { Choice(value: String($0.offset), title: $0.element.localizedString) }
    }

    private static func changed() {
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

/// In the host's settings page the recorder must never be picked as the window's first key view: it would
/// start recording on its own and take the next key pressed (an Esc was recorded as a shortcut that way).
/// A click still starts recording.
final class EmbeddedRecorderControl: CustomRecorderControl {
    override var canBecomeKeyView: Bool { false }
}
