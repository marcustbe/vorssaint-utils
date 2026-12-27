// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

struct QuickToolsSettings: View {
    /// The tool picked in the sidebar. Each Quick Tools row is its own page,
    /// so only that tool's section shows; nil shows them all.
    var focus: SettingsSectionAnchor? = nil

    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var features = FeatureRuntime.shared
    @ObservedObject private var permissions = Permissions.shared
    @ObservedObject private var micMute = MicMuteService.shared
    @ObservedObject private var quickToggles = QuickTogglesService.shared
    @ObservedObject private var launcher = QuickLauncherService.shared
    @ObservedObject private var cameraPreview = CameraPreviewService.shared
    @ObservedObject private var trackpadToggle = TrackpadToggleService.shared
    @ObservedObject private var audioDownload = AudioDownloadService.shared
    @ObservedObject private var trackpadFlip = TrackpadFlipService.shared
    @AppStorage(DefaultsKey.trackpadFlipEnabled) private var trackpadFlipEnabled = true
    @AppStorage(DefaultsKey.trackpadToggleShortcutEnabled) private var trackpadShortcutEnabled = true
    @AppStorage(DefaultsKey.audioDownloadShortcutEnabled) private var audioShortcutEnabled = true
    @AppStorage(DefaultsKey.audioDownloadFolder) private var audioFolder = ""
    @AppStorage(DefaultsKey.audioDownloadMode) private var audioMode = AudioDownloadSupport.Mode.audio.rawValue
    @AppStorage(DefaultsKey.audioDownloadAudioQuality) private var audioQuality = AudioDownloadSupport.AudioQuality.best.rawValue
    @AppStorage(DefaultsKey.audioDownloadVideoQuality) private var videoQuality = AudioDownloadSupport.VideoQuality.p1080.rawValue
    @ObservedObject private var scratchpad = ScratchpadService.shared
    @ObservedObject private var emojiPicker = EmojiPickerService.shared
    @ObservedObject private var teleprompter = TeleprompterService.shared
    @ObservedObject private var brightness = BrightnessService.shared
    @AppStorage(DefaultsKey.quickLauncherShortcutEnabled) private var launcherShortcutEnabled = true
    @AppStorage(DefaultsKey.micMuteShortcutEnabled) private var micShortcutEnabled = false
    @AppStorage(DefaultsKey.micMuteFollowCallApps) private var micFollowCallApps = false
    @AppStorage(DefaultsKey.quitAppsShortcutEnabled) private var quitAllShortcutEnabled = false
    @AppStorage(DefaultsKey.quitAppsExceptFrontShortcutEnabled) private var quitOthersShortcutEnabled = false
    @AppStorage(DefaultsKey.cameraPreviewShortcutEnabled) private var cameraShortcutEnabled = false
    @AppStorage(DefaultsKey.scratchpadShortcutEnabled) private var scratchpadShortcutEnabled = false
    @AppStorage(DefaultsKey.emojiPickerShortcutEnabled) private var emojiPickerShortcutEnabled = true
    @AppStorage(DefaultsKey.teleprompterShortcutEnabled) private var teleprompterShortcutEnabled = true
    @AppStorage(DefaultsKey.teleprompterShowsWindowButtons) private var teleprompterShowsWindowButtons = true
    @AppStorage(DefaultsKey.teleprompterHideFromCapture) private var teleprompterHideFromCapture = true
    @AppStorage(DefaultsKey.teleprompterMirror) private var teleprompterMirror = false
    @AppStorage(DefaultsKey.teleprompterCountdown) private var teleprompterCountdown = true
    @AppStorage(DefaultsKey.teleprompterReadingLine) private var teleprompterReadingLine = true
    @AppStorage(DefaultsKey.teleprompterSkipBlankLines) private var teleprompterSkipBlankLines = true
    @AppStorage(DefaultsKey.teleprompterTextSize) private var teleprompterTextSize = TeleprompterSupport.defaultTextSize
    @AppStorage(DefaultsKey.teleprompterSpeed) private var teleprompterSpeed = TeleprompterSupport.defaultSpeed
    @AppStorage(DefaultsKey.teleprompterBackgroundOpacity) private var teleprompterBackgroundOpacity = TeleprompterSupport.defaultBackgroundOpacity
    @ObservedObject private var terminal = TerminalService.shared
    @AppStorage(DefaultsKey.terminalShortcutEnabled) private var terminalShortcutEnabled = true
    @AppStorage(DefaultsKey.terminalStyle) private var terminalStyle = TerminalSupport.Style.popup.rawValue
    @AppStorage(DefaultsKey.terminalShowsWindowButtons) private var terminalShowsWindowButtons = true
    @AppStorage(DefaultsKey.terminalHidesOnDeactivate) private var terminalHidesOnDeactivate = true
    @AppStorage(DefaultsKey.terminalFontSize) private var terminalFontSize = TerminalSupport.defaultFontSize
    @AppStorage(DefaultsKey.terminalBackgroundOpacity) private var terminalBackgroundOpacity = TerminalSupport.defaultBackgroundOpacity
    @AppStorage(DefaultsKey.scratchpadRetention) private var scratchpadRetention = ScratchpadRetention.never.rawValue
    @AppStorage(DefaultsKey.scratchpadCloseOnClickOutside) private var scratchpadCloseOnClickOutside = true
    @AppStorage(DefaultsKey.scratchpadShowsWindowButtons) private var scratchpadShowsWindowButtons = true
    @AppStorage(DefaultsKey.scratchpadSwipe) private var scratchpadSwipe = ScratchpadSwipe.twoFingers.rawValue
    @AppStorage(DefaultsKey.scratchpadBackgroundOpacity) private var scratchpadBackgroundOpacity = 0.0
    @AppStorage(DefaultsKey.scratchpadTextSize) private var scratchpadTextSize = ScratchpadSupport.defaultTextSize
    @AppStorage(DefaultsKey.micMuteMenuBarIndicator) private var micMenuBarIndicator = false
    @AppStorage(DefaultsKey.cleaningModeKeepScreenVisible) private var cleaningModeKeepScreenVisible = false

    private func trackpadFlipStatus(_ text: TrackpadFlipStrings) -> String {
        guard let name = trackpadFlip.trackpadName else { return text.noTrackpad }
        guard trackpadFlipEnabled else { return text.found(name) }
        return trackpadFlip.flipFailed ? text.failed : text.flipped(name)
    }

    private func shows(_ anchor: SettingsSectionAnchor) -> Bool {
        focus == nil || focus == anchor
    }

    var body: some View {
        Form {
            if shows(.quickLauncher), AppFeature.quickLauncher.isAvailable {
                Section {
                    Button {
                        QuickLauncherService.shared.show()
                    } label: {
                        Label(l10n.s.launcherOpenNow, systemImage: "square.grid.2x2")
                    }
                    Text(l10n.s.launcherCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(l10n.s.launcherEditHint)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Toggle(l10n.s.quickToolShortcutToggle, isOn: $launcherShortcutEnabled)
                        .onChange(of: launcherShortcutEnabled) { _, _ in
                            QuickLauncherService.shared.syncWithPreferences()
                        }
                    ShortcutPreferenceRow(role: .quickLauncher,
                                          isEnabled: launcherShortcutEnabled) {
                        QuickLauncherService.shared.syncWithPreferences()
                    }
                    if launcherShortcutEnabled, launcher.shortcutRegistrationFailed {
                        Text(l10n.s.shortcutUnavailable)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text(l10n.s.launcherName)
                }
                .settingsFormSectionAnchor(.quickLauncher)
            }

            if shows(.quickToggles), AppFeature.quickToggles.isAvailable {
                Section {
                    Button {
                        QuickTogglesService.shared.toggleDarkMode()
                    } label: {
                        Label(colorScheme == .dark
                                ? FeatureStrings.quickToggles(l10n.language).darkModeToLight
                                : FeatureStrings.quickToggles(l10n.language).darkModeToDark,
                              systemImage: colorScheme == .dark ? "sun.max.fill" : "moon.fill")
                    }
                    if brightness.keyboardLightEnabled != nil {
                        Toggle(isOn: Binding(
                            get: { brightness.keyboardLightEnabled ?? false },
                            set: { brightness.setKeyboardLightEnabled($0) }
                        )) {
                            Label(FeatureStrings.brightness(l10n.language).keyboardLight,
                                  systemImage: "keyboard")
                        }
                        HStack(spacing: 8) {
                            Slider(value: Binding(
                                get: { Double(brightness.keyboardLightLevel ?? 0) },
                                set: { brightness.setKeyboardLightLevel(Float($0)) }
                            ), in: 0...1, onEditingChanged: brightness.keyboardLightDragChanged)
                            .accessibilityLabel(
                                FeatureStrings.brightness(l10n.language).keyboardLight)
                            Text("\(Int(((brightness.keyboardLightLevel ?? 0) * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 34, alignment: .trailing)
                        }
                    }
                    DiskExclusionsList()
                    Text(FeatureStrings.quickToggles(l10n.language).panelCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text(FeatureStrings.quickToggles(l10n.language).pageTitle)
                }
                .settingsFormSectionAnchor(.quickToggles)
                .onAppear { brightness.refreshKeyboardLight() }
            }

            if shows(.quitApps), AppFeature.quitApps.isAvailable {
                Section {
                    Button {
                        QuickTogglesService.shared.showQuitApps()
                    } label: {
                        Label(FeatureStrings.quickToggles(l10n.language).quitAllTitle,
                              systemImage: "xmark.app")
                    }
                    QuitAllExceptionsList()
                    Toggle("\(l10n.s.quickToolShortcutToggle): \(FeatureStrings.quickToggles(l10n.language).quitAllTitle)",
                           isOn: $quitAllShortcutEnabled)
                        .onChange(of: quitAllShortcutEnabled) { _, _ in
                            QuickTogglesService.shared.syncWithPreferences()
                        }
                    ShortcutPreferenceRow(role: .quitAll,
                                          isEnabled: quitAllShortcutEnabled) {
                        QuickTogglesService.shared.syncWithPreferences()
                    }
                    if quitAllShortcutEnabled, quickToggles.shortcutRegistrationFailed {
                        Text(l10n.s.shortcutUnavailable)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Toggle("\(l10n.s.quickToolShortcutToggle): \(FeatureStrings.quickToggles(l10n.language).quitOthersTitle)",
                           isOn: $quitOthersShortcutEnabled)
                        .onChange(of: quitOthersShortcutEnabled) { _, _ in
                            QuickTogglesService.shared.syncWithPreferences()
                        }
                    ShortcutPreferenceRow(role: .quitAllExceptFront,
                                          isEnabled: quitOthersShortcutEnabled) {
                        QuickTogglesService.shared.syncWithPreferences()
                    }
                    if quitOthersShortcutEnabled, quickToggles.othersShortcutRegistrationFailed {
                        Text(l10n.s.shortcutUnavailable)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Text(l10n.s.quitAppsCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text(l10n.s.quitAppsName)
                }
                .settingsFormSectionAnchor(.quitApps)
            }

            if shows(.micMute), AppFeature.micMute.isAvailable {
                Section {
                    Button {
                        MicMuteService.shared.toggle()
                    } label: {
                        Label(micMute.isMuted ? l10n.s.micUnmuteName : l10n.s.micMuteName,
                              systemImage: micMute.controlSymbol)
                    }
                    microphoneStatus
                    Text(l10n.s.micMuteCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle(l10n.s.micMuteFollowCallAppsToggle, isOn: $micFollowCallApps)
                        .onChange(of: micFollowCallApps) { _, _ in
                            micMute.syncWithPreferences()
                        }
                    Text(l10n.s.micMuteFollowCallAppsCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle(l10n.s.micMuteMenuBarToggle, isOn: $micMenuBarIndicator)
                    Text(l10n.s.micMuteMenuBarCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle(l10n.s.quickToolShortcutToggle, isOn: $micShortcutEnabled)
                        .onChange(of: micShortcutEnabled) { _, _ in
                            MicMuteService.shared.syncWithPreferences()
                        }
                    ShortcutPreferenceRow(role: .micMute,
                                          isEnabled: micShortcutEnabled) {
                        MicMuteService.shared.syncWithPreferences()
                    }
                    if micShortcutEnabled, micMute.shortcutRegistrationFailed {
                        Text(l10n.s.shortcutUnavailable)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text(l10n.s.micMuteName)
                }
                .settingsFormSectionAnchor(.micMute)
            } else if micMute.warning != nil {
                Section(l10n.s.micMuteName) { microphoneStatus }
                    .settingsFormSectionAnchor(.micMute)
            }

            if shows(.cameraPreview), AppFeature.cameraPreview.isAvailable {
                Section {
                    Button {
                        CameraPreviewService.shared.show()
                    } label: {
                        Label(FeatureStrings.cameraPreview(l10n.language).openButton,
                              systemImage: "web.camera")
                    }
                    Text(FeatureStrings.cameraPreview(l10n.language).panelCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle(l10n.s.quickToolShortcutToggle, isOn: $cameraShortcutEnabled)
                        .onChange(of: cameraShortcutEnabled) { _, _ in
                            CameraPreviewService.shared.syncWithPreferences()
                        }
                    ShortcutPreferenceRow(role: .cameraPreview,
                                          isEnabled: cameraShortcutEnabled) {
                        CameraPreviewService.shared.syncWithPreferences()
                    }
                    if cameraShortcutEnabled, cameraPreview.shortcutRegistrationFailed {
                        Text(l10n.s.shortcutUnavailable)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    if permissions.camera == .denied {
                        CameraPermissionRow()
                    }
                } header: {
                    Text(FeatureStrings.cameraPreview(l10n.language).pageTitle)
                }
                .settingsFormSectionAnchor(.cameraPreview)
            }

            if shows(.trackpadToggle), AppFeature.trackpadToggle.isAvailable {
                let text = FeatureStrings.trackpadToggle(l10n.language)
                Section {
                    Button {
                        TrackpadToggleService.shared.toggle()
                    } label: {
                        Label(trackpadToggle.isDisabled ? text.enableButton : text.toggleButton,
                              systemImage: trackpadToggle.isDisabled ? "hand.point.up.left" : "hand.raised.slash")
                    }
                    if trackpadToggle.isDisabled {
                        Text(text.statusOff)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Text(text.caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle(l10n.s.quickToolShortcutToggle, isOn: $trackpadShortcutEnabled)
                        .onChange(of: trackpadShortcutEnabled) { _, _ in
                            TrackpadToggleService.shared.syncWithPreferences()
                        }
                    ShortcutPreferenceRow(role: .trackpadToggle, isEnabled: trackpadShortcutEnabled) {
                        TrackpadToggleService.shared.syncWithPreferences()
                    }
                    if trackpadShortcutEnabled, trackpadToggle.shortcutRegistrationFailed {
                        Text(l10n.s.shortcutUnavailable)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text(text.pageTitle)
                }
                .settingsFormSectionAnchor(.trackpadToggle)
            }

            if shows(.trackpadFlip), AppFeature.trackpadFlip.isAvailable {
                let text = FeatureStrings.trackpadFlip(l10n.language)
                Section {
                    Toggle(text.toggle, isOn: $trackpadFlipEnabled)
                        .onChange(of: trackpadFlipEnabled) { _, _ in
                            TrackpadFlipService.shared.syncWithPreferences()
                        }
                    Text(trackpadFlipStatus(text))
                        .font(.caption)
                        .foregroundStyle(trackpadFlipEnabled && trackpadFlip.flipFailed ? Color.orange : Color.secondary)
                } header: {
                    Text(text.pageTitle)
                }
                .settingsFormSectionAnchor(.trackpadFlip)
                .onAppear { TrackpadFlipService.shared.syncWithPreferences() }
            }

            if shows(.audioDownload), AppFeature.audioDownload.isAvailable {
                let text = FeatureStrings.audioDownload(l10n.language)
                Section {
                    Button {
                        AudioDownloadService.shared.downloadCopiedLink()
                    } label: {
                        Label(text.downloadButton, systemImage: "arrow.down.circle")
                    }
                    Text(text.caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .id(audioMode)
                    Picker(text.modeLabel, selection: $audioMode) {
                        ForEach(AudioDownloadSupport.Mode.allCases) { mode in
                            Text(text.modeTitle(mode)).tag(mode.rawValue)
                        }
                    }
                    if audioMode == AudioDownloadSupport.Mode.video.rawValue {
                        Picker(text.videoQualityLabel, selection: $videoQuality) {
                            ForEach(AudioDownloadSupport.VideoQuality.allCases) { quality in
                                Text(text.videoQualityTitle(quality)).tag(quality.rawValue)
                            }
                        }
                        Text(text.videoQualityCaption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Picker(text.audioQualityLabel, selection: $audioQuality) {
                            ForEach(AudioDownloadSupport.AudioQuality.allCases) { quality in
                                Text(text.audioQualityTitle(quality)).tag(quality.rawValue)
                            }
                        }
                    }
                    LabeledContent(text.folderLabel) {
                        HStack(spacing: 8) {
                            Text((audioDownload.folder as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(.secondary)
                            Button(text.chooseFolder) { chooseAudioFolder() }
                        }
                    }
                    Toggle(l10n.s.quickToolShortcutToggle, isOn: $audioShortcutEnabled)
                        .onChange(of: audioShortcutEnabled) { _, _ in
                            AudioDownloadService.shared.syncWithPreferences()
                        }
                    ShortcutPreferenceRow(role: .audioDownload, isEnabled: audioShortcutEnabled) {
                        AudioDownloadService.shared.syncWithPreferences()
                    }
                    if audioShortcutEnabled, audioDownload.shortcutRegistrationFailed {
                        Text(l10n.s.shortcutUnavailable)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text(text.pageTitle)
                }
                .settingsFormSectionAnchor(.audioDownload)
            }

            if shows(.wallpaper), AppFeature.wallpaper.isAvailable {
                Section {
                    Toggle(FeatureStrings.wallpaper(l10n.language).applyAllDisplays,
                           isOn: Binding(
                            get: { WallpaperService.shared.applyAllDisplays },
                            set: { WallpaperService.shared.applyAllDisplays = $0 }
                           ))
                    Button {
                        WallpaperService.shared.openSystemWallpaperSettings()
                    } label: {
                        Label(FeatureStrings.wallpaper(l10n.language).openSystemSettings,
                              systemImage: "gearshape")
                    }
                } header: {
                    Text(FeatureStrings.wallpaper(l10n.language).pageTitle)
                }
                .settingsFormSectionAnchor(.wallpaper)
            }

            if shows(.scratchpad), AppFeature.scratchpad.isAvailable {
                Section {
                    Button {
                        ScratchpadService.shared.show()
                    } label: {
                        Label(FeatureStrings.scratchpad(l10n.language).openButton,
                              systemImage: "note.text")
                    }
                    Text(FeatureStrings.scratchpad(l10n.language).panelCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker(FeatureStrings.scratchpad(l10n.language).retentionTitle,
                           selection: $scratchpadRetention) {
                        Text(FeatureStrings.scratchpad(l10n.language).retentionNever)
                            .tag(ScratchpadRetention.never.rawValue)
                        Text(FeatureStrings.scratchpad(l10n.language).retentionDay)
                            .tag(ScratchpadRetention.day.rawValue)
                        Text(FeatureStrings.scratchpad(l10n.language).retentionWeek)
                            .tag(ScratchpadRetention.week.rawValue)
                        Text(FeatureStrings.scratchpad(l10n.language).retentionMonth)
                            .tag(ScratchpadRetention.month.rawValue)
                    }
                    Text(FeatureStrings.scratchpad(l10n.language).retentionCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle(FeatureStrings.scratchpad(l10n.language).closeOnClickOutside,
                           isOn: $scratchpadCloseOnClickOutside)
                        .onChange(of: scratchpadCloseOnClickOutside) { _, _ in
                            ScratchpadService.shared.outsideClickPreferenceDidChange()
                        }
                    Toggle(FeatureStrings.scratchpad(l10n.language).showWindowButtons,
                           isOn: $scratchpadShowsWindowButtons)
                        .onChange(of: scratchpadShowsWindowButtons) { _, _ in
                            ScratchpadService.shared.windowButtonsPreferenceDidChange()
                        }
                    Picker(selection: $scratchpadSwipe) {
                        ForEach(ScratchpadSwipe.allCases) { Text($0.title).tag($0.rawValue) }
                    } label: {
                        Text(ScratchpadSwipe.settingLabel)
                        Text(ScratchpadSwipe.settingCaption)
                    }
                    .onChange(of: scratchpadSwipe) { _, _ in
                        ScratchpadService.shared.swipePreferenceDidChange()
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(FeatureStrings.scratchpad(l10n.language).textSize)
                            Spacer()
                            Text("\(Int(ScratchpadSupport.sanitizedTextSize(scratchpadTextSize)))")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: scratchpadTextSizeBinding,
                               in: ScratchpadSupport.textSizeRange,
                               step: 1)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(FeatureStrings.scratchpad(l10n.language).backgroundOpacity)
                        Slider(value: scratchpadBackgroundOpacityBinding,
                               in: ScratchpadSupport.backgroundOpacityRange,
                               step: 0.05)
                        HStack {
                            Text(FeatureStrings.scratchpad(l10n.language).backgroundTranslucent)
                            Spacer()
                            Text(FeatureStrings.scratchpad(l10n.language).backgroundOpaque)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Toggle(l10n.s.quickToolShortcutToggle, isOn: $scratchpadShortcutEnabled)
                        .onChange(of: scratchpadShortcutEnabled) { _, _ in
                            ScratchpadService.shared.syncWithPreferences()
                        }
                    ShortcutPreferenceRow(role: .scratchpad,
                                          isEnabled: scratchpadShortcutEnabled) {
                        ScratchpadService.shared.syncWithPreferences()
                    }
                    if scratchpadShortcutEnabled, scratchpad.shortcutRegistrationFailed {
                        Text(l10n.s.shortcutUnavailable)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text(FeatureStrings.scratchpad(l10n.language).pageTitle)
                }
                .settingsFormSectionAnchor(.scratchpad)
            }

            if shows(.emojiPicker), AppFeature.emojiPicker.isAvailable {
                Section {
                    Button {
                        EmojiPickerService.shared.show()
                    } label: {
                        Label(FeatureStrings.emojiPicker(l10n.language).openButton,
                              systemImage: "face.smiling")
                    }
                    Text(FeatureStrings.emojiPicker(l10n.language).caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !permissions.accessibility {
                        Text(FeatureStrings.emojiPicker(l10n.language).permissionCaption)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Toggle(l10n.s.quickToolShortcutToggle, isOn: $emojiPickerShortcutEnabled)
                        .onChange(of: emojiPickerShortcutEnabled) { _, _ in
                            EmojiPickerService.shared.syncWithPreferences()
                        }
                    ShortcutPreferenceRow(role: .emojiPicker,
                                          isEnabled: emojiPickerShortcutEnabled) {
                        EmojiPickerService.shared.syncWithPreferences()
                    }
                    if emojiPickerShortcutEnabled, emojiPicker.shortcutRegistrationFailed {
                        Text(l10n.s.shortcutUnavailable)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text(FeatureStrings.emojiPicker(l10n.language).pageTitle)
                }
                .settingsFormSectionAnchor(.emojiPicker)
            }

            if shows(.teleprompter), AppFeature.teleprompter.isAvailable {
                let strings = FeatureStrings.teleprompter(l10n.language)
                Section {
                    Button {
                        TeleprompterService.shared.show()
                    } label: {
                        Label(strings.openButton, systemImage: "scroll")
                    }
                    Text(strings.caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle(strings.showWindowButtons, isOn: $teleprompterShowsWindowButtons)
                        .onChange(of: teleprompterShowsWindowButtons) { _, _ in
                            TeleprompterService.shared.windowPreferencesDidChange()
                        }
                    Toggle(isOn: $teleprompterHideFromCapture) {
                        Text(strings.hideFromCapture)
                        Text(strings.hideFromCaptureCaption)
                    }
                    .onChange(of: teleprompterHideFromCapture) { _, _ in
                        TeleprompterService.shared.windowPreferencesDidChange()
                    }
                    Toggle(strings.mirror, isOn: $teleprompterMirror)
                    Toggle(strings.countdown, isOn: $teleprompterCountdown)
                    Toggle(strings.readingLine, isOn: $teleprompterReadingLine)
                    Toggle(strings.skipBlankLines, isOn: $teleprompterSkipBlankLines)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(strings.promptTextSize)
                            Spacer()
                            Text("\(Int(TeleprompterSupport.sanitizedTextSize(teleprompterTextSize)))")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $teleprompterTextSize, in: TeleprompterSupport.textSizeRange, step: 2)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(strings.speed)
                            Spacer()
                            Text(TeleprompterSupport.speedLabel(teleprompterSpeed))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $teleprompterSpeed, in: TeleprompterSupport.speedRange,
                               step: TeleprompterSupport.speedStep)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(strings.backgroundOpacity)
                        Slider(value: $teleprompterBackgroundOpacity,
                               in: ScratchpadSupport.backgroundOpacityRange,
                               step: 0.05)
                        HStack {
                            Text(strings.backgroundTranslucent)
                            Spacer()
                            Text(strings.backgroundOpaque)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Toggle(l10n.s.quickToolShortcutToggle, isOn: $teleprompterShortcutEnabled)
                        .onChange(of: teleprompterShortcutEnabled) { _, _ in
                            TeleprompterService.shared.syncWithPreferences()
                        }
                    ShortcutPreferenceRow(role: .teleprompter,
                                          isEnabled: teleprompterShortcutEnabled) {
                        TeleprompterService.shared.syncWithPreferences()
                    }
                    if teleprompterShortcutEnabled, teleprompter.shortcutRegistrationFailed {
                        Text(l10n.s.shortcutUnavailable)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text(FeatureStrings.teleprompter(l10n.language).pageTitle)
                }
                .settingsFormSectionAnchor(.teleprompter)
            }

            if shows(.terminal), AppFeature.terminal.isAvailable {
                let strings = FeatureStrings.terminal(l10n.language)
                Section {
                    Picker(selection: $terminalStyle) {
                        Text(strings.stylePopup).tag(TerminalSupport.Style.popup.rawValue)
                        Text(strings.styleApp).tag(TerminalSupport.Style.app.rawValue)
                    } label: {
                        Text(strings.style)
                        Text(strings.styleCaption)
                    }
                    .onChange(of: terminalStyle) { _, _ in
                        TerminalService.shared.windowPreferencesDidChange()
                    }
                    Button {
                        TerminalService.shared.toggle()
                    } label: {
                        Label(strings.openButton, systemImage: "apple.terminal")
                    }
                    if TerminalSupport.Style.sanitized(terminalStyle) == .popup {
                        Text(strings.caption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Toggle(strings.showWindowButtons, isOn: $terminalShowsWindowButtons)
                            .onChange(of: terminalShowsWindowButtons) { _, _ in
                                TerminalService.shared.windowPreferencesDidChange()
                            }
                        Toggle(strings.hidesOnDeactivate, isOn: $terminalHidesOnDeactivate)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(strings.fontSize)
                                Spacer()
                                Text("\(Int(TerminalSupport.sanitizedFontSize(terminalFontSize)))")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            Slider(value: $terminalFontSize, in: TerminalSupport.fontSizeRange, step: 1)
                                .onChange(of: terminalFontSize) { _, _ in
                                    TerminalService.shared.windowPreferencesDidChange()
                                }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text(strings.backgroundOpacity)
                            Slider(value: $terminalBackgroundOpacity, in: 0.3...1, step: 0.05)
                                .onChange(of: terminalBackgroundOpacity) { _, _ in
                                    TerminalService.shared.windowPreferencesDidChange()
                                }
                            HStack {
                                Text(strings.backgroundTranslucent)
                                Spacer()
                                Text(strings.backgroundOpaque)
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Button(strings.restartShell) {
                            TerminalService.shared.restartShell()
                        }
                    }
                    Toggle(l10n.s.quickToolShortcutToggle, isOn: $terminalShortcutEnabled)
                        .onChange(of: terminalShortcutEnabled) { _, _ in
                            TerminalService.shared.syncWithPreferences()
                        }
                    ShortcutPreferenceRow(role: .terminal,
                                          isEnabled: terminalShortcutEnabled) {
                        TerminalService.shared.syncWithPreferences()
                    }
                    if terminalShortcutEnabled, terminal.shortcutRegistrationFailed {
                        Text(l10n.s.shortcutUnavailable)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text(strings.pageTitle)
                }
                .settingsFormSectionAnchor(.terminal)
            }

            if shows(.cleaningMode), AppFeature.cleaningMode.isAvailable {
                Section {
                    Button {
                        CleaningModeManager.shared.activate()
                    } label: {
                        Label(l10n.s.cleaningStartNow, systemImage: "bubbles.and.sparkles")
                    }
                    Text(l10n.s.cleaningPanelCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle(l10n.s.cleaningKeepScreenVisibleToggle, isOn: $cleaningModeKeepScreenVisible)
                    Text(l10n.s.cleaningKeepScreenVisibleCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text(l10n.s.cleaningMenuItem)
                }
                .settingsFormSectionAnchor(.cleaningMode)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var microphoneStatus: some View {
        if micMute.isMuted || micMute.warning != nil {
            Label(micMute.warning?.message ?? l10n.s.micMutedHUD,
                  systemImage: micMute.controlSymbol)
                .font(.caption)
                .foregroundStyle(.orange)
        }
        if micMute.warning == .manualRestore {
            Button(l10n.s.micManualRestoreChecked) { micMute.acknowledgeManualRestore() }
        }
    }

    private var scratchpadBackgroundOpacityBinding: Binding<Double> {
        Binding(
            get: { ScratchpadSupport.sanitizedBackgroundOpacity(scratchpadBackgroundOpacity) },
            set: { scratchpadBackgroundOpacity = ScratchpadSupport.sanitizedBackgroundOpacity($0) }
        )
    }

    private var scratchpadTextSizeBinding: Binding<Double> {
        Binding(
            get: { ScratchpadSupport.sanitizedTextSize(scratchpadTextSize) },
            set: { scratchpadTextSize = ScratchpadSupport.sanitizedTextSize($0) }
        )
    }

    private func chooseAudioFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: audioDownload.folder)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        audioFolder = (url.path as NSString).abbreviatingWithTildeInPath
    }
}

/// The camera state has no re-prompt once denied, so the row goes straight
/// to System Settings instead of offering a dead request button.
private struct CameraPermissionRow: View {
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
                Text(FeatureStrings.cameraPreview(l10n.language).permName)
                Spacer()
                Text(l10n.s.permissionMissing)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Button(l10n.s.permissionOpenSettings) {
                Permissions.shared.openCameraSettings()
            }
            .controlSize(.small)
        }
    }
}
