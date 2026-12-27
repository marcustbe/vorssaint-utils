// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Combine
import SwiftUI


/// Downloads the audio of the copied video link as an MP3, with a small
/// progress pill at the top of the screen.
final class AudioDownloadService: ObservableObject {
    static let shared = AudioDownloadService()

    enum Phase: Equatable {
        case idle
        case starting
        case downloading(Double)
        case converting
        case finished(String)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var shortcutRegistrationFailed = false
    /// The kind of the running or last download, for the pill's wording.
    @Published private(set) var mode: AudioDownloadSupport.Mode = .audio

    private let hotkey = QuickToolHotkey(id: 301)
    private var process: Process?
    private var buffer = ""
    private var lastError: String?
    private var outputFile: String?
    private var dismissWork: DispatchWorkItem?
    private var panel: NSPanel?

    private init() {
        hotkey.onPress = { [weak self] in self?.downloadCopiedLink() }
    }

    var folder: String {
        let saved = UserDefaults.standard.string(forKey: DefaultsKey.audioDownloadFolder) ?? ""
        return ((saved.isEmpty ? AudioDownloadSupport.defaultFolder : saved) as NSString).expandingTildeInPath
    }

    var isRunning: Bool { process?.isRunning == true }

    func syncWithPreferences() {
        let enabled = AppFeature.audioDownload.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.audioDownloadShortcutEnabled)
        let shortcut = GlobalShortcut.saved(for: DefaultsKey.audioDownloadShortcut,
                                            fallback: .audioDownloadDefault)
        shortcutRegistrationFailed = !hotkey.sync(enabled: enabled, shortcut: shortcut,
                                                  storageKey: DefaultsKey.audioDownloadShortcut)
        if !AppFeature.audioDownload.isAvailable { cancel() }
    }

    func suspend() {
        hotkey.unregister()
    }

    private var strings: AudioDownloadStrings { FeatureStrings.audioDownload(L10n.shared.language) }

    func downloadCopiedLink() {
        guard AppFeature.audioDownload.isAvailable else { return }
        guard !isRunning else {
            showPanel()
            return
        }
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        guard let url = AudioDownloadSupport.videoURL(fromClipboard: text) else {
            return finish(.failed(strings.noURL))
        }
        guard let ytdlp = AudioDownloadSupport.tool("yt-dlp") else { return finish(.failed(strings.ytdlpMissing)) }
        guard let ffmpeg = AudioDownloadSupport.tool("ffmpeg") else { return finish(.failed(strings.ffmpegMissing)) }
        let folder = self.folder
        mode = AudioDownloadSupport.savedMode
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

        let task = Process()
        task.executableURL = URL(fileURLWithPath: ytdlp)
        task.arguments = AudioDownloadSupport.arguments(url: url, folder: folder, ffmpeg: ffmpeg,
                                                        mode: mode,
                                                        audioQuality: AudioDownloadSupport.savedAudioQuality,
                                                        videoQuality: AudioDownloadSupport.savedVideoQuality)
        task.currentDirectoryURL = URL(fileURLWithPath: folder)
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        environment["PYTHONUNBUFFERED"] = "1"
        task.environment = environment
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        task.standardInput = FileHandle.nullDevice
        buffer = ""
        lastError = nil
        outputFile = nil
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async { self?.consume(text) }
        }
        task.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            let reason = finished.terminationReason
            DispatchQueue.main.async { self?.ended(status: status, reason: reason) }
        }
        do {
            try task.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return finish(.failed(strings.failed(mode)))
        }
        process = task
        update(.starting)
    }

    func cancel() {
        guard let process, process.isRunning else {
            hidePanel()
            return
        }
        process.terminate()
        self.process = nil
        hidePanel()
    }

    func showInFinder() {
        guard case .finished(let path) = phase else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        hidePanel()
    }

    // MARK: Output

    private func consume(_ text: String) {
        buffer += text
        while let newline = buffer.firstIndex(where: { $0 == "\n" || $0 == "\r" }) {
            let line = String(buffer[..<newline])
            buffer.removeSubrange(...newline)
            handle(line)
        }
    }

    private func handle(_ line: String) {
        switch AudioDownloadSupport.parse(line) {
        case .progress(let value):
            guard process != nil else { return }
            update(value >= 1 ? .converting : .downloading(value))
        case .file(let path):
            outputFile = path
        case .error(let message):
            lastError = message
        case .other:
            break
        }
    }

    private func ended(status: Int32, reason: Process.TerminationReason) {
        guard process != nil else { return }  // cancelled
        if !buffer.isEmpty { handle(buffer); buffer = "" }
        process = nil
        if status == 0, let outputFile {
            finish(.finished(outputFile))
        } else if status == 0 {
            finish(.finished(folder))
        } else {
            finish(.failed(lastError.map { String($0.prefix(90)) } ?? strings.failed(mode)))
        }
    }

    private func finish(_ phase: Phase) {
        if case .failed = phase { NSSound.beep() }
        update(phase)
        dismissWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hidePanel() }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    private func update(_ phase: Phase) {
        self.phase = phase
        dismissWork?.cancel()
        dismissWork = nil
        showPanel()
    }

    // MARK: Pill

    private static let pillSize = NSSize(width: 340, height: 56)

    private func showPanel() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let frame = NSScreen.pointerVisibleFrame
        panel.setFrame(NSRect(x: frame.midX - Self.pillSize.width / 2,
                              y: frame.maxY - Self.pillSize.height - 12,
                              width: Self.pillSize.width, height: Self.pillSize.height),
                       display: true)
        panel.orderFrontRegardless()
    }

    private func hidePanel() {
        dismissWork?.cancel()
        dismissWork = nil
        panel?.orderOut(nil)
        if !isRunning { phase = .idle }
    }

    private func makePanel() -> NSPanel {
        let panel = OverlayPanel(contentRect: NSRect(origin: .zero, size: Self.pillSize),
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let host = NSHostingView(rootView: AudioDownloadPill(service: self))
        host.frame = NSRect(origin: .zero, size: Self.pillSize)
        panel.contentView = host
        return panel
    }
}

private struct AudioDownloadPill: View {
    @ObservedObject var service: AudioDownloadService

    private var strings: AudioDownloadStrings { FeatureStrings.audioDownload(L10n.shared.language) }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(symbolColor)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if case .downloading(let value) = service.phase {
                        Text("\(Int((value * 100).rounded()))%")
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                if showsBar {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                }
            }
            trailingButton
        }
        .padding(.horizontal, 16)
        .frame(width: 340, height: 56)
        .background(HUDBackdrop(cornerRadius: 28, contrast: .high))
        .clipShape(Capsule())
    }

    @ViewBuilder private var trailingButton: some View {
        switch service.phase {
        case .finished:
            Button { service.showInFinder() } label: { Image(systemName: "folder") }
                .buttonStyle(PanelHoverButtonStyle())
                .help(strings.showInFinder)
        case .failed, .idle:
            Button { service.cancel() } label: { Image(systemName: "xmark") }
                .buttonStyle(PanelHoverButtonStyle())
                .help(strings.dismiss)
        default:
            Button { service.cancel() } label: { Image(systemName: "xmark") }
                .buttonStyle(PanelHoverButtonStyle())
                .help(strings.cancel)
        }
    }

    private var title: String {
        switch service.phase {
        case .idle, .starting: return strings.starting
        case .downloading: return strings.downloading(service.mode)
        case .converting: return strings.converting(service.mode)
        case .finished(let path): return (path as NSString).lastPathComponent
        case .failed(let message): return message
        }
    }

    private var showsBar: Bool {
        switch service.phase {
        case .starting, .downloading, .converting: return true
        default: return false
        }
    }

    private var progress: Double? {
        if case .downloading(let value) = service.phase { return value }
        return nil
    }

    private var symbol: String {
        switch service.phase {
        case .finished: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .converting: return "waveform"
        default: return "arrow.down.circle"
        }
    }

    private var symbolColor: Color {
        switch service.phase {
        case .finished: return .green
        case .failed: return .orange
        default: return .accentColor
        }
    }
}
