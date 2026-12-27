// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AppRingSettings: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var permissions = Permissions.shared
    @AppStorage(DefaultsKey.appRingEnabled) private var enabled = false
    @AppStorage(DefaultsKey.appRingTrigger) private var triggerRaw = AppRingTrigger.option.rawValue
    @AppStorage(DefaultsKey.appRingDelay) private var delayRaw = AppRingDelay.short.rawValue
    @AppStorage(DefaultsKey.appRingAppearance) private var appearanceRaw = AppRingAppearance.automatic.rawValue
    @AppStorage(DefaultsKey.appRingApps) private var appsStorage = AppRingSupport.defaultStorage

    @State private var apps: [AppRingApp] = []
    @State private var dragging: String?

    private var text: AppRingStrings { FeatureStrings.appRing(l10n.language) }

    var body: some View {
        Form {
            Section(text.pageTitle) {
                Toggle(isOn: $enabled) {
                    Text(text.enableToggle)
                    Text(text.enableCaption)
                }
                .onChange(of: enabled) { _, value in
                    AppRingService.shared.syncWithPreferences()
                    guard value, !permissions.accessibility else { return }
                    permissions.requestAccessibility()
                    permissions.openAccessibilitySettings()
                }
                Picker(text.triggerLabel, selection: $triggerRaw) {
                    ForEach(AppRingTrigger.allCases) { Text(text.triggerName($0)).tag($0.rawValue) }
                }
                .onChange(of: triggerRaw) { _, _ in AppRingService.shared.syncWithPreferences() }
                Picker(text.delayLabel, selection: $delayRaw) {
                    Text(text.delayInstant).tag(AppRingDelay.instant.rawValue)
                    Text(text.delayShort).tag(AppRingDelay.short.rawValue)
                    Text(text.delayMedium).tag(AppRingDelay.medium.rawValue)
                }
                Picker(text.appearanceLabel, selection: $appearanceRaw) {
                    Text(text.appearanceAutomatic).tag(AppRingAppearance.automatic.rawValue)
                    Text(text.appearanceLight).tag(AppRingAppearance.light.rawValue)
                    Text(text.appearanceDark).tag(AppRingAppearance.dark.rawValue)
                }
                .onChange(of: appearanceRaw) { _, _ in AppRingService.shared.syncWithPreferences() }
            }

            if enabled, !permissions.accessibility {
                Section(l10n.s.permissionRequired) {
                    Text(text.permissionCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    PermissionRow(kind: .accessibility)
                }
            }

            Section {
                if apps.isEmpty {
                    Text(text.emptyCaption)
                        .foregroundStyle(.secondary)
                }
                ForEach(apps) { app in
                    HStack(spacing: 10) {
                        Image(systemName: "line.3.horizontal")
                            .foregroundStyle(.tertiary)
                        Image(nsImage: app.icon)
                            .resizable()
                            .frame(width: 24, height: 24)
                        Text(app.name)
                        Spacer()
                        Button {
                            remove(app.bundleID)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(text.removeHelp)
                    }
                    // A Form isn't a List, so .onMove never fires here: rows
                    // drag and drop themselves, like the Radial Menu's actions.
                    .opacity(dragging == app.bundleID ? 0.45 : 1)
                    .contentShape(Rectangle())
                    .onDrag {
                        dragging = app.bundleID
                        return NSItemProvider(object: app.bundleID as NSString)
                    }
                    .onDrop(of: [UTType.text], delegate: AppRingRowDropDelegate(
                        target: app.bundleID, dragging: $dragging, move: move))
                }
                HStack {
                    Button(text.addButton, action: addApps)
                        .disabled(apps.count >= AppRingSupport.maxApps)
                    if apps.count >= AppRingSupport.maxApps {
                        Text(text.limitReached)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(text.appsSection)
            } footer: {
                Text(text.appsCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !apps.isEmpty {
                Section(text.previewLabel) {
                    AppRingDisc(apps: apps, highlighted: 0)
                        .padding(.vertical, 16)
                        .frame(maxWidth: .infinity)
                        .environment(\.colorScheme, previewScheme)
                }
            }
        }
        .formStyle(.grouped)
        .onDrop(of: [UTType.text], delegate: AppRingDragEndDelegate(dragging: $dragging))
        .onAppear(perform: reload)
        .onChange(of: appsStorage) { _, _ in reload() }
    }

    @Environment(\.colorScheme) private var systemScheme

    private var previewScheme: ColorScheme {
        switch AppRingAppearance.sanitized(appearanceRaw) {
        case .automatic: return systemScheme
        case .light: return .light
        case .dark: return .dark
        }
    }

    private func reload() {
        let resolved = AppRingSupport.resolve(AppRingSupport.decode(appsStorage))
        if resolved != apps { apps = resolved }
    }

    private func save(_ ids: [String]) {
        appsStorage = AppRingSupport.encode(ids)
    }

    private func remove(_ id: String) {
        save(AppRingSupport.decode(appsStorage).filter { $0 != id })
    }

    /// Puts the dragged app where `target` is, as the pointer passes over it.
    private func move(_ id: String, onto target: String) {
        var ids = apps.map(\.bundleID)
        guard let from = ids.firstIndex(of: id), let to = ids.firstIndex(of: target), from != to else { return }
        ids.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        withAnimation(.easeInOut(duration: 0.12)) {
            apps = ids.compactMap { bundleID in apps.first { $0.bundleID == bundleID } }
        }
        // Keep any listed app that isn't installed right now, at the end.
        let missing = AppRingSupport.decode(appsStorage).filter { !ids.contains($0) }
        save(ids + missing)
    }

    private func addApps() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = text.addButton.replacingOccurrences(of: "…", with: "")
        guard panel.runModal() == .OK else { return }
        let added = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        save(AppRingSupport.decode(appsStorage) + added)
    }
}

private struct AppRingRowDropDelegate: DropDelegate {
    let target: String
    @Binding var dragging: String?
    let move: (String, String) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != target else { return }
        move(dragging, target)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}

/// A drop between rows still ends the drag, so the row's dimming clears.
private struct AppRingDragEndDelegate: DropDelegate {
    @Binding var dragging: String?

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}
