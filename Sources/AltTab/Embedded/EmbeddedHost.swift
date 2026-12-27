import Cocoa

/// The host app's side of the embedding: Vorssaint sets these before `AltTabHost.start()`.
public enum AltTabHost {
    /// Asked when AltTab would relaunch itself (e.g. after a language change). The host restarts or ignores it.
    public static var restartHandler: () -> Void = {}
    /// Asked when AltTab would quit itself (e.g. "Quit" in its permission window): the host turns the tool off.
    public static var quitHandler: () -> Void = {}
    /// AltTab's settings live in the host's own settings window; AltTab asks for them through this.
    public static var showSettingsHandler: (() -> Void)?

    public static var isStarted: Bool { App.didStart }
    public static func start() { App.start() }
    public static func setSuspended(_ suspended: Bool) { App.setSuspended(suspended) }
    public static func stop() { App.stop() }
    public static func showSettings() { App.showSettingsWindow() }
    static func requestRestart() { restartHandler() }

    /// The standalone app's domain, read once to carry the user's AltTab setup over.
    public static let standaloneDomain = "com.lwouis.alt-tab-macos"

    /// On the very first start only (the embedded domain is still empty): copies the standalone AltTab's
    /// settings, minus what belonged to that app alone (updater, crash reporter, window frames), and makes
    /// Stage Manager order the default for every shortcut. Returns whether settings were imported.
    @discardableResult
    static func prepareSettingsOnFirstStart() -> Bool {
        let store = AltTabDefaults.store
        guard store.persistentDomain(forName: App.bundleIdentifier)?.isEmpty ?? true else { return false }
        let source = UserDefaults.standard.persistentDomain(forName: standaloneDomain) ?? [:]
        let skippedPrefixes = ["MSAppCenter", "SU", "NSWindow Frame", "NSNav", "NSOSP", "NSStatusItem", "NSSplitView"]
        var imported = source.filter { key, _ in !skippedPrefixes.contains { key.hasPrefix($0) } }
        let stageOrder = WindowOrderPreference.stageManager.indexAsString
        for i in 0...Preferences.maxShortcutCount {
            imported[Preferences.indexToName("windowOrder", i)] = stageOrder
        }
        store.setPersistentDomain(imported, forName: App.bundleIdentifier)
        return !source.isEmpty
    }
}

/// AltTab's bundled resources (images, l10n) live in `AltTab.bundle` inside the host's Resources.
enum AltTabResources {
    static let version = "11.9.2"
    static let bundle: Bundle = {
        if let url = Bundle.main.url(forResource: "AltTab", withExtension: "bundle"), let b = Bundle(url: url) { return b }
        return Bundle.main
    }()
}

/// Sparkle is not embedded: the host ships updates. Keeps AltTab's update UI code compiling as a no-op.
final class EmbeddedUpdater {
    final class Updater {
        var automaticallyDownloadsUpdates = false
        var automaticallyChecksForUpdates = false
    }
    let updater = Updater()
    func startUpdater() {}
    func checkForUpdates(_ sender: Any?) {}
}

extension App {
    static var updaterController: EmbeddedUpdater? { nil }
}

/// AltTab's own defaults domain (`<host bundle id>.alttab`), separate from the host's settings.
enum AltTabDefaults {
    static let store = UserDefaults(suiteName: App.bundleIdentifier)!
}

final class AltTabQuitTarget: NSObject {
    static let shared = AltTabQuitTarget()
    @objc func quit(_ sender: Any?) { AltTabHost.quitHandler() }
}

/// Shadows Foundation's: AltTab's strings live in `AltTab.bundle`, not in the host's Localizable.strings.
func NSLocalizedString(_ key: String, tableName: String? = nil, bundle: Bundle = AltTabResources.bundle,
                       value: String = "", comment: String) -> String {
    bundle.localizedString(forKey: key, value: value.isEmpty ? key : value, table: tableName)
}

extension AltTabResources {
    /// AltTab draws its status glyphs with a bundled SF Pro Text subset (the app's Info.plist did this via
    /// ATSApplicationFontsPath). Registered for this process only.
    static func registerFonts() {
        guard let url = bundle.url(forResource: "SF-Pro-Text-Regular", withExtension: "otf") else { return }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }
}
