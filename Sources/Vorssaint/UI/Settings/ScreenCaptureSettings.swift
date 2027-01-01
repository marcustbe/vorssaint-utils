// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// One Settings destination for every tool that starts from the screen.
/// Each sidebar row (Capture, Screen recorder, Color picker) opens only its own
/// tool, like the Energy page. Without a row's anchor (the page itself) it
/// shows Capture first, then the recorder and color picker behind a tool picker.
struct ScreenCaptureSettings: View {
    var focus: SettingsSectionAnchor? = nil
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var router = SettingsRouter.shared
    @ObservedObject private var features = FeatureRuntime.shared
    @State private var selectedTool = ScreenCaptureTool.recording

    private var strings: ScreenshotFeatureStrings {
        FeatureStrings.screenshot(l10n.language)
    }

    private var availableTools: [ScreenCaptureTool] {
        ScreenCaptureTool.available()
    }

    private var currentTool: ScreenCaptureTool {
        availableTools.contains(selectedTool) ? selectedTool : availableTools.first ?? .recording
    }

    /// The tool a sidebar row opened on its own, if it is still available.
    private var focusedTool: ScreenCaptureTool? {
        guard let tool = focus?.screenCaptureTool, availableTools.contains(tool) else { return nil }
        return tool
    }

    var body: some View {
        Form {
            if let tool = focusedTool {
                focusedToolSections(tool)
            } else if focus == .screenshot {
                if AppFeature.capture.isAvailable { CaptureSettingsSection() }
            } else {
                allToolSections
            }
        }
        .formStyle(.grouped)
        .onAppear { reconcileSelection(withDestination: true) }
        .onChange(of: features.revision) { _, _ in
            reconcileSelection(withDestination: false)
        }
        .onChange(of: router.requestID) { _, _ in
            reconcileSelection(withDestination: true)
        }
    }

    /// One tool alone: its options first, then its shortcut.
    @ViewBuilder
    private func focusedToolSections(_ tool: ScreenCaptureTool) -> some View {
        settings(for: tool)
        Section {
            ToolShortcutRows(tool: tool, keys: tool.dedicatedShortcut)
                .id(tool)
            if tool == .recording {
                RecentCapturesShortcutRows()
            }
        }
    }

    @ViewBuilder
    private var allToolSections: some View {
        if AppFeature.capture.isAvailable {
            CaptureSettingsSection()
        }

        if !availableTools.isEmpty {
            Section {
                if availableTools.count > 1 {
                    ScreenCaptureToolPicker(tools: availableTools,
                                            strings: l10n.s,
                                            language: l10n.language,
                                            selection: toolSelection)
                }
                ToolShortcutRows(tool: currentTool, keys: currentTool.dedicatedShortcut)
                    .id(currentTool)
                if AppFeature.screenRecorder.isAvailable {
                    RecentCapturesShortcutRows()
                }
            } header: {
                Text(strings.screenCaptureTitle)
            }
        }

        if !availableTools.isEmpty {
            settings(for: currentTool)
        }
    }

    @ViewBuilder
    private func settings(for tool: ScreenCaptureTool) -> some View {
        switch tool {
        case .recording: ScreenRecordingCaptureSettings()
        case .color: ColorCaptureSettings()
        }
    }

    private var toolSelection: Binding<ScreenCaptureTool> {
        Binding(get: { currentTool }, set: { tool in
            guard availableTools.contains(tool), tool != currentTool else { return }
            selectedTool = tool
        })
    }


    private func reconcileSelection(withDestination: Bool) {
        if withDestination {
            if let anchor = router.destination.sectionAnchor,
               let requestedTool = anchor.screenCaptureTool,
               availableTools.contains(requestedTool) {
                selectedTool = requestedTool
            } else if router.destination.sectionAnchor == nil,
                      let first = availableTools.first {
                selectedTool = first
            }
            return
        }
        if !availableTools.contains(selectedTool), let first = availableTools.first {
            selectedTool = first
        }
    }
}

/// Capture history belongs to screenshots and recordings together, so its
/// shortcut stays visible whichever of those tools is selected.
private struct RecentCapturesShortcutRows: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var service = RecentCaptureService.shared
    @AppStorage(DefaultsKey.recentCapturesShortcutEnabled) private var enabled = false

    var body: some View {
        let role = GlobalShortcutRole.recentCaptures
        Toggle(role.title(l10n.s), isOn: $enabled)
            .onChange(of: enabled) { _, _ in
                service.syncWithPreferences()
            }
        ShortcutPreferenceRow(role: role, isEnabled: enabled) {
            service.syncWithPreferences()
        }
        if enabled, service.shortcutRegistrationFailed {
            Text(l10n.s.shortcutUnavailable)
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }
}

private extension SettingsSectionAnchor {
    var screenCaptureTool: ScreenCaptureTool? {
        switch self {
        case .screenRecorder: return .recording
        case .colorPicker: return .color
        default: return nil
        }
    }
}

/// The shortcut that opens the chooser straight on one tool, shown in the
/// page's top section under the tool's own name while that tool is selected.
private struct ToolShortcutRows: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var service = ScreenCaptureService.shared
    @AppStorage private var enabled: Bool
    @AppStorage private var showsCaptureMenu: Bool

    private let tool: ScreenCaptureTool
    private let keys: ScreenCaptureTool.DedicatedShortcut

    init(tool: ScreenCaptureTool, keys: ScreenCaptureTool.DedicatedShortcut) {
        self.tool = tool
        self.keys = keys
        _enabled = AppStorage(wrappedValue: false, keys.enabledKey)
        _showsCaptureMenu = AppStorage(wrappedValue: true, tool.showCaptureMenuOnShortcutKey)
    }

    var body: some View {
        Toggle(keys.role.title(l10n.s), isOn: $enabled)
            .onChange(of: enabled) { _, _ in
                service.syncWithPreferences()
            }
        ShortcutPreferenceRow(role: keys.role, isEnabled: enabled) {
            service.syncWithPreferences()
        }
        Toggle(FeatureStrings.screenshot(l10n.language).showCaptureMenuOnShortcut,
               isOn: $showsCaptureMenu)
            .disabled(!enabled)
        if enabled, service.toolShortcutRegistrationFailures.contains(tool) {
            Text(l10n.s.shortcutUnavailable)
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }
}

private struct ColorCaptureSettings: View {
    @ObservedObject private var l10n = L10n.shared
    @AppStorage(DefaultsKey.colorPickerFormat) private var format = "hex"
    @AppStorage(DefaultsKey.colorPickerBareHex) private var usesBareHex = false

    var body: some View {
        Section {
            Button {
                ColorSamplerService.shared.pick()
            } label: {
                Label(l10n.s.colorPickerPickNow, systemImage: "eyedropper")
            }
            Text(l10n.s.colorPickerCaption)
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker(l10n.s.colorPickerFormatLabel, selection: $format) {
                ForEach(ColorCopyFormat.allCases) { format in
                    Text(format.label).tag(format.rawValue)
                }
            }
            .pickerStyle(.segmented)
            if format == ColorCopyFormat.hex.rawValue {
                Toggle(l10n.s.colorPickerBareHexToggle, isOn: $usesBareHex)
            }
        } header: {
            Text(l10n.s.colorPickerName)
        }
        .settingsFormSectionAnchor(.colorPicker)
    }
}

/// Capture (the standalone Capture app, carried over): the four shortcuts,
/// where pictures are saved, and the shutter sound.
private struct CaptureSettingsSection: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var service = CaptureService.shared
    @ObservedObject private var permissions = Permissions.shared
    @AppStorage(DefaultsKey.captureShortcutsEnabled) private var shortcutsEnabled = true
    @AppStorage(DefaultsKey.captureSaveFolder) private var folder = ""
    @AppStorage(DefaultsKey.captureShutterSound) private var shutterSound = true
    @AppStorage(DefaultsKey.captureExplainLanguage) private var explainLanguage = ExplainLanguage.english.rawValue
    @AppStorage(DefaultsKey.captureExplainPenKey) private var explainPenKey = ExplainPenKey.control.rawValue
    @AppStorage(DefaultsKey.captureExplainMutesSound) private var explainMutesSound = true
    @AppStorage(DefaultsKey.captureExplainVoiceDisplay) private var explainVoiceDisplay = ExplainVoiceDisplay.both.rawValue
    @AppStorage(DefaultsKey.captureExplainWords) private var explainWords = ""
    @State private var editsExplainWords = false

    var body: some View {
        Section {
            HStack(spacing: 8) {
                ForEach(CaptureMode.allCases) { mode in
                    Button {
                        service.capture(mode)
                    } label: {
                        Label(mode.title, systemImage: mode.symbolName)
                    }
                }
            }
            Text(CaptureStrings.caption)
                .font(.caption)
                .foregroundStyle(.secondary)
            LabeledContent(CaptureStrings.folderLabel) {
                HStack(spacing: 8) {
                    Text((service.saveFolder.path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Button(CaptureStrings.chooseFolder) { chooseFolder() }
                }
            }
            Toggle(CaptureStrings.shutterSound, isOn: $shutterSound)
            Picker(CaptureStrings.explainLanguage, selection: $explainLanguage) {
                ForEach(ExplainLanguage.allCases) { Text($0.title).tag($0.rawValue) }
            }
            LabeledContent(CaptureStrings.explainWords) {
                Button(CaptureStrings.explainWordsEdit) { editsExplainWords = true }
                    .popover(isPresented: $editsExplainWords, arrowEdge: .bottom) {
                        TextField(CaptureStrings.explainWordsHint, text: $explainWords, axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .lineLimit(4...10)
                            .frame(width: 320)
                            .padding(12)
                    }
            }
            Picker(CaptureStrings.explainPenKey, selection: $explainPenKey) {
                ForEach(ExplainPenKey.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Text(CaptureStrings.explainPenToggleCaption)
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker(CaptureStrings.explainVoiceDisplay, selection: $explainVoiceDisplay) {
                ForEach(ExplainVoiceDisplay.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Toggle(CaptureStrings.explainMutesSound, isOn: $explainMutesSound)
            Toggle(CaptureStrings.shortcutsToggle, isOn: $shortcutsEnabled)
                .onChange(of: shortcutsEnabled) { _, _ in service.syncWithPreferences() }
            ForEach(CaptureMode.allCases) { mode in
                ShortcutPreferenceRow(role: mode.shortcutRole, isEnabled: shortcutsEnabled,
                                      label: mode.title, symbolName: mode.symbolName) {
                    service.syncWithPreferences()
                }
            }
            if shortcutsEnabled, !service.shortcutRegistrationFailures.isEmpty {
                Text(l10n.s.shortcutUnavailable)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if !permissions.screenRecording {
                PermissionRow(kind: .screenRecording)
            }
        } header: {
            Text(CaptureStrings.pageTitle)
        }
        .settingsFormSectionAnchor(.screenshot)
        .onAppear { service.syncWithPreferences() }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = service.saveFolder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = (url.path as NSString).abbreviatingWithTildeInPath
    }
}
