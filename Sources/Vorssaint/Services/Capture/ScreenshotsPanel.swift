// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// The Screenshots menu (⌘⇧1): Capture's recent pictures from its save
/// folder as a grid, newest first. A click (or Return) opens one in the
/// markup editor; Done saves over the file and copies the result. The
/// right-click menu copies, shows in Finder or moves to the Trash.
final class ScreenshotsPanel: ObservableObject {
    static let shared = ScreenshotsPanel()
    static let size = NSSize(width: 760, height: 520)
    static let limit = 60

    struct Shot: Identifiable, Equatable {
        let url: URL
        let date: Date
        var id: String { url.path }
    }

    @Published private(set) var shots: [Shot] = []
    @Published var selection: Shot.ID?
    /// Bumped when a picture changes on disk, so thumbnails redraw.
    @Published private(set) var revision = 0

    private var panel: NSPanel?
    private var keyMonitor: Any?
    private var localClickMonitor: Any?
    private var outsideClickMonitor: Any?
    let thumbnails = NSCache<NSString, NSImage>()

    var folder: URL { CaptureService.shared.saveFolder }

    func toggle() {
        if panel?.isVisible == true { hide() } else { show() }
    }

    func show() {
        reload()
        selection = shots.first?.id
        let panel = ensurePanel()
        let screen = NSScreen.pointerVisibleFrame
        let size = NSSize(width: min(Self.size.width, screen.width - 32), height: min(Self.size.height, screen.height - 32))
        panel.setFrame(NSRect(x: screen.midX - size.width / 2,
                              y: min(screen.maxY - size.height - 54, screen.midY - size.height / 2),
                              width: size.width, height: size.height), display: true)
        installMonitors(for: panel)
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    func hide() {
        removeMonitors()
        panel?.orderOut(nil)
    }

    func reload() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .creationDateKey, .isRegularFileKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                   options: [.skipsHiddenFiles])) ?? []
        let pictures = files.compactMap { url -> Shot? in
            guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return nil }
            return Shot(url: url, date: values.creationDate ?? values.contentModificationDate ?? .distantPast)
        }
        shots = Array(pictures.sorted { $0.date > $1.date }.prefix(Self.limit))
    }

    // MARK: - Actions

    func edit(_ shot: Shot) {
        hide()
        MarkupEditorController.open(shot.url) { [weak self] png in
            guard let self else { return }
            do {
                try png.write(to: shot.url, options: [.atomic])
            } catch {
                NSSound.beep()
                return
            }
            self.thumbnails.removeObject(forKey: shot.url.path as NSString)
            self.revision += 1
            CapturePasteboard.write(png: png, fileName: shot.url.lastPathComponent)
        }
    }

    func copy(_ shot: Shot) {
        guard let data = try? Data(contentsOf: shot.url) else { return }
        CapturePasteboard.write(png: data, fileName: shot.url.lastPathComponent)
    }

    func reveal(_ shot: Shot) {
        hide()
        NSWorkspace.shared.activateFileViewerSelecting([shot.url])
    }

    func trash(_ shot: Shot) {
        guard (try? FileManager.default.trashItem(at: shot.url, resultingItemURL: nil)) != nil else {
            NSSound.beep()
            return
        }
        let index = shots.firstIndex(of: shot)
        shots.removeAll { $0 == shot }
        if selection == shot.id, let index {
            selection = shots[safe: min(index, shots.count - 1)]?.id
        }
    }

    func openFolder() {
        hide()
        NSWorkspace.shared.open(folder)
    }

    // MARK: - Window

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = PinnedOverlayPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                                       styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
        panel.title = "Screenshots"
        panel.settingsFeature = .capture
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingController(rootView: ScreenshotsView(model: self))
        host.sizingOptions = []
        panel.contentViewController = host
        self.panel = panel
        return panel
    }

    private func installMonitors(for panel: NSPanel) {
        removeMonitors()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak panel] event in
            guard let self, let panel, event.window === panel else { return event }
            return self.handleKey(event) ? nil : event
        }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self, weak panel] event in
            guard let self, let panel, panel.isVisible else { return event }
            // A context menu's own window is not the panel; leave it be.
            if event.window !== panel, !(event.window?.className.contains("Menu") ?? false),
               !panel.frame.contains(NSEvent.mouseLocation) {
                self.hide()
            }
            return event
        }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self, weak panel] _ in
            guard let self, let panel, panel.isVisible, !panel.frame.contains(NSEvent.mouseLocation) else { return }
            self.hide()
        }
    }

    private func removeMonitors() {
        for monitor in [keyMonitor, localClickMonitor, outsideClickMonitor].compactMap({ $0 }) {
            NSEvent.removeMonitor(monitor)
        }
        keyMonitor = nil
        localClickMonitor = nil
        outsideClickMonitor = nil
    }

    static let columns = 4

    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let selected = shots.first { $0.id == selection }
        if flags == .command, event.keyCode == 51 { // ⌘⌫
            if let selected { trash(selected) }
            return true
        }
        if flags == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": if let selected { copy(selected) }; return true
            case "w": hide(); return true
            default: return false
            }
        }
        guard flags.isEmpty else { return false }
        switch event.keyCode {
        case 53: hide(); return true // Esc
        case 36, 76: if let selected { edit(selected) }; return true // Return
        case 123: move(by: -1); return true
        case 124: move(by: 1); return true
        case 125: move(by: Self.columns); return true
        case 126: move(by: -Self.columns); return true
        default: return false
        }
    }

    private func move(by step: Int) {
        guard !shots.isEmpty else { return }
        let index = shots.firstIndex { $0.id == selection } ?? 0
        selection = shots[min(max(index + step, 0), shots.count - 1)].id
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

struct ScreenshotsView: View {
    @ObservedObject var model: ScreenshotsPanel
    private let grid = Array(repeating: GridItem(.flexible(), spacing: 4), count: ScreenshotsPanel.columns)

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "photo.on.rectangle")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(.secondary)
                Text("Screenshots")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                Button {
                    model.openFolder()
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 14, weight: .regular))
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PanelHoverButtonStyle(cornerRadius: 7))
                .help("Open the screenshots folder")
            }
            .padding(.horizontal, 18)
            .frame(height: 54)

            if model.shots.isEmpty {
                Text("No screenshots yet. ⌘⇧4 takes one.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: grid, spacing: 4) {
                            ForEach(model.shots) { shot in
                                ScreenshotCell(model: model, shot: shot, selected: model.selection == shot.id)
                                    .id(shot.id)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 12)
                    }
                    .onChange(of: model.selection) { _, id in
                        guard let id else { return }
                        proxy.scrollTo(id)
                    }
                }
            }
        }
        .background(HUDBackdrop(cornerRadius: 26, contrast: .high))
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .ignoresSafeArea()
    }
}

private struct ScreenshotCell: View {
    @ObservedObject var model: ScreenshotsPanel
    let shot: ScreenshotsPanel.Shot
    let selected: Bool
    @State private var image: NSImage?
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                }
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(16 / 10, contentMode: .fit)
            Text(Self.time(shot.date))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.leading, 2)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .glassFill(selected ? .pressed : hovering ? .hover : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            model.selection = shot.id
            model.edit(shot)
        }
        .onDrag { NSItemProvider(contentsOf: shot.url) ?? NSItemProvider() }
        .contextMenu {
            Button("Edit") { model.edit(shot) }
            Button("Copy") { model.copy(shot) }
            Button("Show in Finder") { model.reveal(shot) }
            Divider()
            Button("Move to Trash") { model.trash(shot) }
        }
        .help(shot.url.lastPathComponent)
        .task(id: "\(shot.id)#\(model.revision)") { await load() }
    }

    private func load() async {
        let key = shot.url.path as NSString
        if let cached = model.thumbnails.object(forKey: key) {
            image = cached
            return
        }
        let url = shot.url
        let thumbnail = await Task.detached(priority: .userInitiated) { () -> NSImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceThumbnailMaxPixelSize: 480,
                                            kCGImageSourceCreateThumbnailWithTransform: true]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }.value
        if let thumbnail { model.thumbnails.setObject(thumbnail, forKey: key) }
        image = thumbnail
    }

    private static func time(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(date) { return "Yesterday, " + date.formatted(date: .omitted, time: .shortened) }
        return date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
}
