// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AltTab
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// AltTab's settings, all of them, on Vorssaint's own page. Values are read
/// from and written to AltTab through `AltTabSettingsBridge`, so AltTab
/// reacts as it did to its own settings window.
struct AltTabSettings: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var permissions = Permissions.shared
    @StateObject private var model = AltTabSettingsModel()
    @AppStorage(DefaultsKey.altTabEnabled) private var enabled = false
    @AppStorage(DefaultsKey.switcherEnabled) private var switcherEnabled = false
    @State private var standaloneRunning = false
    @State private var exceptions: [AltTabSettingsBridge.Exception] = []

    private var text: AltTabStrings { FeatureStrings.altTab(l10n.language) }
    private typealias Bridge = AltTabSettingsBridge

    var body: some View {
        Form {
            Section(text.pageTitle) {
                Toggle(isOn: $enabled) {
                    Text(text.enableToggle)
                    Text(text.enableCaption)
                }
                .onChange(of: enabled) { _, value in
                    AltTabService.shared.syncWithPreferences()
                    guard value, !permissions.accessibility else { return }
                    permissions.requestAccessibility()
                    permissions.openAccessibilitySettings()
                }
            }

            if enabled, !permissions.accessibility {
                Section(l10n.s.permissionRequired) {
                    Text(text.permissionCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    PermissionRow(kind: .accessibility)
                }
            }

            if enabled, standaloneRunning {
                Section {
                    HStack {
                        Text(text.standaloneRunning)
                        Spacer()
                        Button(text.quitStandalone) {
                            AltTabService.shared.quitStandalone()
                            refreshStandalone(after: 1)
                        }
                    }
                }
            }

            if enabled, switcherEnabled, AppFeature.switcher.isAvailable {
                Section { Text(text.switcherConflict) }
            }

            if enabled {
                shortcutSections
                gestureSection
                appearanceSection
                whileOpenSection
                exceptionsSection
                generalSection
            }

            Section {
                HStack {
                    Text(text.credit)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(text.supportProject) {
                        NSWorkspace.shared.open(URL(string: "https://alt-tab.app/support")!)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            refreshStandalone(after: 0)
            exceptions = Bridge.exceptions
        }
    }

    // MARK: Shortcuts

    @ViewBuilder
    private var shortcutSections: some View {
        let count = model.shortcutCount
        ForEach(0..<count, id: \.self) { index in
            Section(text.shortcutTitle(index + 1)) {
                HStack(spacing: 8) {
                    Text(text.trigger)
                    Spacer()
                    Text(text.hold).foregroundStyle(.secondary)
                    AltTabRecorderField(key: Bridge.key("holdShortcut", index), clearable: false,
                                        label: text.hold, revision: model.revision)
                        .frame(width: 100, height: 22)
                    Text(text.andPress).foregroundStyle(.secondary)
                    AltTabRecorderField(key: Bridge.key("nextWindowShortcut", index), clearable: true,
                                        label: text.trigger, revision: model.revision)
                        .frame(width: 100, height: 22)
                }
                VStack(alignment: .leading, spacing: 4) {
                    picker(text.orderWindowsBy, Bridge.key("windowOrder", index))
                    Text(text.stageManagerCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                DisclosureGroup(text.windowsShown) {
                    picker(text.fromApps, Bridge.key("appsToShow", index))
                    picker(text.fromSpaces, Bridge.key("spacesToShow", index))
                    picker(text.fromScreens, Bridge.key("screensToShow", index))
                    picker(text.minimized, Bridge.key("showMinimizedWindows", index))
                    picker(text.hidden, Bridge.key("showHiddenWindows", index))
                    picker(text.fullscreen, Bridge.key("showFullscreenWindows", index))
                    picker(text.windowless, Bridge.key("showWindowlessApps", index))
                    picker(text.groupApps, Bridge.key("showAppsOrWindows", index))
                    picker(text.groupTabs, Bridge.key("showTabsAsWindows", index))
                }
                DisclosureGroup(text.shortcutAppearance) {
                    overridePicker(text.style, "appearanceStyleOverride", index)
                    overridePicker(text.size, "appearanceSizeOverride", index)
                    overridePicker(text.theme, "appearanceThemeOverride", index)
                    overridePicker(text.afterRelease, "shortcutStyleOverride", index)
                    overrideToggle(text.previewWindow, "previewFocusedWindowOverride", index)
                }
                if count > 1 {
                    Button(text.removeShortcut, role: .destructive) { Bridge.removeShortcut(index) }
                }
            }
        }
        if count < Bridge.maxShortcutCount {
            Section {
                Button(text.addShortcut) { Bridge.addShortcut() }
            }
        }
    }

    private var gestureSection: some View {
        Section(text.gestureSection) {
            picker(text.gesture, "nextWindowGesture")
            Text(text.gestureCaption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Appearance

    private var appearanceSection: some View {
        let style = model.string("appearanceStyle")
        return Section(text.appearanceSection) {
            picker(text.style, "appearanceStyle")
            picker(text.size, "appearanceSize")
            picker(text.theme, "appearanceTheme")
            picker(text.showOn, "showOnScreen")
            picker(text.afterRelease, "shortcutStyle")
            Toggle(text.previewWindow, isOn: model.bool("previewFocusedWindow"))
            if style != "1" {
                picker(text.showTitles, "showTitles")
            }
            picker(text.titleTruncation, "titleTruncation")
            if style != "1" {
                Toggle(isOn: model.bool("hideStatusIcons")) {
                    Text(text.hideStatusIcons)
                    Text(text.hideStatusIconsCaption)
                }
                Toggle(text.hideSpaceLabels, isOn: model.bool("hideSpaceNumberLabels"))
            }
            if style == "0" {
                Toggle(text.hideColoredCircles, isOn: model.bool("hideColoredCircles"))
            }
            LabeledContent(text.appearsAfter) {
                HStack {
                    Slider(value: model.number("windowDisplayDelay"), in: 0...900, step: 10)
                        .frame(width: 180)
                    Text(text.milliseconds(Int(model.string("windowDisplayDelay")) ?? 0))
                        .monospacedDigit()
                        .frame(width: 52, alignment: .trailing)
                }
            }
            Toggle(text.fadeOut, isOn: model.bool("fadeOutAnimation"))
            Toggle(text.fadeInPreview, isOn: model.bool("previewFadeInAnimation"))
        }
    }

    // MARK: While open

    private var whileOpenSection: some View {
        Section(text.whileOpenSection) {
            Toggle(text.arrowKeys, isOn: model.bool("arrowKeysEnabled"))
            Toggle(text.vimKeys, isOn: model.bool("vimKeysEnabled"))
            Toggle(text.mouseHover, isOn: model.bool("mouseHoverEnabled"))
            picker(text.cursorFollows, "cursorFollowFocus")
            Toggle(text.haptics, isOn: model.bool("trackpadHapticFeedbackEnabled"))
            Toggle(text.searchHint, isOn: model.bool("showSearchHint"))
            DisclosureGroup(text.whileOpenShortcuts) {
                ForEach(Bridge.whileOpenShortcuts, id: \.key) { item in
                    LabeledContent(item.label) {
                        AltTabRecorderField(key: item.key, clearable: true, label: item.label, revision: model.revision)
                            .frame(width: 100, height: 22)
                    }
                }
            }
        }
    }

    // MARK: Exceptions

    private var exceptionsSection: some View {
        Section {
            Text(text.exceptionsCaption)
                .font(.caption)
                .foregroundStyle(.secondary)
            if !exceptions.isEmpty {
                HStack {
                    Spacer()
                    Text(text.hideWindows).frame(width: 200, alignment: .leading)
                    Text(text.ignoreShortcuts).frame(width: 150, alignment: .leading)
                    Color.clear.frame(width: 3, height: 1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                // Pop-up buttons inset their title; line the headings up with it.
                .padding(.leading, 13)
            }
            ForEach($exceptions) { $item in
                VStack(alignment: .trailing, spacing: 6) {
                    HStack(spacing: 8) {
                        AltTabAppLabel(bundleIdentifier: item.bundleIdentifier)
                        Spacer(minLength: 8)
                        Picker(text.hideWindows, selection: $item.hide) {
                            ForEach(Bridge.exceptionHideChoices, id: \.value) { Text($0.title).tag($0.value) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .frame(width: 200, alignment: .leading)
                        Picker(text.ignoreShortcuts, selection: $item.ignore) {
                            ForEach(Bridge.exceptionIgnoreChoices, id: \.value) { Text($0.title).tag($0.value) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .frame(width: 150, alignment: .leading)
                        Button {
                            exceptions.removeAll { $0.id == item.id }
                        } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(text.removeHelp)
                    }
                    if item.hide == Bridge.windowTitleContainsValue {
                        TextField(text.titleContains, text: $item.windowTitleContains, prompt: Text(text.titleContainsPrompt))
                            .labelsHidden()
                            .frame(width: 350)
                            .padding(.trailing, 24)
                    }
                }
            }
            HStack {
                Spacer()
                Button(text.addApp) { addException() }
            }
        } header: {
            Text(text.exceptionsSection)
        }
        .onChange(of: exceptions) { _, value in Bridge.setExceptions(value) }
    }

    private func addException() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let ids = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
            .filter { id in !exceptions.contains { $0.bundleIdentifier == id } }
        exceptions += ids.map { AltTabSettingsBridge.Exception(bundleIdentifier: $0) }
    }

    // MARK: General

    private var generalSection: some View {
        Section(text.generalSection) {
            Toggle(isOn: model.bool("captureWindowsInBackground")) {
                Text(text.captureInBackground)
                Text(text.captureCaption)
            }
            HStack {
                Spacer()
                Button(text.exportSettings) { exportSettings() }
                Button(text.importSettings) { importSettings() }
                Button(text.resetSettings) { resetSettings() }
            }
        }
    }

    private func exportSettings() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = text.settingsFile + ".plist"
        panel.allowedContentTypes = [.propertyList]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        _ = Bridge.exportSettings(to: url)
    }

    private func importSettings() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.propertyList]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard Bridge.importSettings(from: url) else {
            let alert = NSAlert()
            alert.messageText = text.importFailed
            alert.runModal()
            return
        }
        askToRestart(text.importedMessage)
    }

    private func resetSettings() {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = text.restartTitle
        alert.informativeText = text.resetMessage
        alert.addButton(withTitle: text.cancel).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: text.reset).hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        Bridge.resetSettings()
        askToRestart(text.resetMessage)
    }

    private func askToRestart(_ message: String) {
        let alert = NSAlert()
        alert.messageText = text.restartTitle
        alert.informativeText = message
        alert.addButton(withTitle: text.restartNow)
        alert.addButton(withTitle: text.later).keyEquivalent = "\u{1b}"
        if alert.runModal() == .alertFirstButtonReturn { FeatureRuntime.shared.relaunchApp() }
    }

    // MARK: Controls

    private func picker(_ title: String, _ key: String) -> some View {
        Picker(title, selection: model.binding(key)) {
            ForEach(Bridge.choices(key), id: \.value) { Text($0.title).tag($0.value) }
        }
    }

    /// "Same as Appearance" removes the shortcut's override; any other pick sets one.
    private func overridePicker(_ title: String, _ base: String, _ index: Int) -> some View {
        Picker(title, selection: model.overrideBinding(base, index)) {
            Text(text.sameAsAppearance).tag("")
            Divider()
            ForEach(Bridge.choices(base), id: \.value) { Text($0.title).tag($0.value) }
        }
    }

    private func overrideToggle(_ title: String, _ base: String, _ index: Int) -> some View {
        Picker(title, selection: model.overrideBinding(base, index)) {
            Text(text.sameAsAppearance).tag("")
            Divider()
            Text(text.on).tag("true")
            Text(text.off).tag("false")
        }
    }

    private func refreshStandalone(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            standaloneRunning = AltTabService.shared.standaloneIsRunning
        }
    }
}

/// Re-renders the page when AltTab's settings change, from here or from AltTab itself.
final class AltTabSettingsModel: ObservableObject {
    @Published private(set) var revision = 0
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(forName: AltTabSettingsBridge.didChange,
                                                          object: nil, queue: .main) { [weak self] _ in
            self?.revision += 1
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    var shortcutCount: Int {
        _ = revision
        return AltTabSettingsBridge.shortcutCount
    }

    func string(_ key: String) -> String {
        _ = revision
        return AltTabSettingsBridge.string(key)
    }

    func binding(_ key: String) -> Binding<String> {
        Binding(get: { self.string(key) }, set: { AltTabSettingsBridge.set(key, $0) })
    }

    func bool(_ key: String) -> Binding<Bool> {
        Binding(get: { _ = self.revision; return AltTabSettingsBridge.bool(key) },
                set: { AltTabSettingsBridge.setBool(key, $0) })
    }

    func number(_ key: String) -> Binding<Double> {
        Binding(get: { Double(self.string(key)) ?? 0 },
                set: { AltTabSettingsBridge.set(key, String(Int($0.rounded()))) })
    }

    func overrideBinding(_ base: String, _ index: Int) -> Binding<String> {
        Binding(get: {
            _ = self.revision
            guard AltTabSettingsBridge.hasOverride(base, index) else { return "" }
            return AltTabSettingsBridge.string(AltTabSettingsBridge.key(base, index))
        }, set: { value in
            if value.isEmpty { AltTabSettingsBridge.removeOverride(base, index) }
            else { AltTabSettingsBridge.setOverride(base, index, value) }
        })
    }
}

/// AltTab's own shortcut recorder, so hold-only triggers, ⌘⇥ and the
/// hold/press modifier pairing record exactly as in AltTab.
struct AltTabRecorderField: NSViewRepresentable {
    let key: String
    let clearable: Bool
    let label: String
    let revision: Int

    func makeNSView(context: Context) -> NSControl {
        AltTabSettingsBridge.makeRecorder(key, clearable: clearable, label: label)
    }

    func updateNSView(_ control: NSControl, context: Context) {
        AltTabSettingsBridge.refreshRecorder(control, key)
    }
}

struct AltTabAppLabel: View {
    let bundleIdentifier: String

    var body: some View {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
        HStack(spacing: 8) {
            Image(nsImage: url.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage(named: NSImage.applicationIconName)!)
                .resizable()
                .frame(width: 20, height: 20)
            Text(url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? bundleIdentifier)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}
