// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Combine

/// Marcus's Capture app, carried over as a Vorssaint tool. Region, window and
/// full-screen captures go through macOS's own screenshot tool
/// (`/usr/sbin/screencapture`), are saved to a folder and copied to the
/// clipboard. Text capture picks a region the same way, reads it via macOS
/// Live Text (`CaptureOCR`, falling back to Vision) and copies the plain text.
/// Capture runs in the background, so a failed capture beeps instead of
/// failing silently.
final class CaptureService: ObservableObject {
    static let shared = CaptureService()

    @Published private(set) var lastError: String?
    @Published private(set) var shortcutRegistrationFailures: Set<CaptureMode> = []

    private var hotkeys: [CaptureMode: QuickToolHotkey] = [:]
    /// screencapture allows one interactive session; a second press while one
    /// is open would fail at once and look like a broken capture. Only held
    /// while screencapture itself is running, never across OCR.
    private var isCapturing = false
    /// Monotonic counter so a slower earlier text capture never overwrites the
    /// clipboard after a newer capture has started.
    private var textCaptureGeneration: UInt64 = 0

    private init() {
        for mode in CaptureMode.allCases {
            let hotkey = QuickToolHotkey(id: mode.hotkeyID)
            hotkey.onPress = { [weak self] in self?.capture(mode) }
            hotkeys[mode] = hotkey
        }
    }

    var saveFolder: URL {
        CaptureSupport.saveFolder(saved: UserDefaults.standard.string(forKey: DefaultsKey.captureSaveFolder))
    }

    func syncWithPreferences() {
        let enabled = AppFeature.capture.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.captureShortcutsEnabled)
        var failures: Set<CaptureMode> = []
        for mode in CaptureMode.allCases {
            let role = mode.shortcutRole
            let shortcut = GlobalShortcut.saved(for: role.storageKey, fallback: role.defaultShortcut)
            let registered = hotkeys[mode]?.sync(enabled: enabled, shortcut: shortcut,
                                                 storageKey: role.storageKey) ?? false
            if !registered { failures.insert(mode) }
        }
        if failures != shortcutRegistrationFailures { shortcutRegistrationFailures = failures }
        if AppFeature.capture.isAvailable { scheduleWarmUp() }
    }

    private var warmedUp = false

    /// Once per launch, a little after the app settles (see `CaptureOCR.warmUp`).
    private func scheduleWarmUp() {
        guard !warmedUp else { return }
        warmedUp = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
            guard AppFeature.capture.isAvailable else { return }
            CaptureOCR.warmUp()
        }
    }

    func suspend() {
        hotkeys.values.forEach { $0.unregister() }
    }

    func capture(_ mode: CaptureMode) {
        guard AppFeature.capture.isAvailable else { return }
        if mode == .explain {
            Task { @MainActor in ExplainRecorder.shared.toggle() }
            return
        }
        if mode == .screenshots {
            ScreenshotsPanel.shared.toggle()
            return
        }
        guard !isCapturing else {
            if mode == .text { CaptureLog.write("ignored: a capture is already running") }
            return
        }
        isCapturing = true
        lastError = nil
        Task { @MainActor in
            do {
                if mode == .text {
                    try await captureText()
                } else {
                    defer { isCapturing = false }
                    try await captureImage(mode)
                }
            } catch {
                report(error.localizedDescription)
            }
        }
    }

    @MainActor
    private func captureImage(_ mode: CaptureMode) async throws {
        let folder = saveFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(CaptureSupport.fileName(for: .now))
        // Escape in the interactive capture returns no file. That is a normal
        // cancel, not an error.
        guard try await runScreencapture(mode, to: url) else { return }

        let data = try Data(contentsOf: url)
        CapturePasteboard.write(png: data, fileName: url.lastPathComponent)
    }

    /// Region-select → OCR → plain text on the clipboard. The PNG is discarded.
    @MainActor
    private func captureText() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vorssaint-capture-text-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }

        let captured: Bool
        do {
            // Interactive selection is done as soon as screencapture exits;
            // allow another capture right away instead of blocking during OCR.
            defer { isCapturing = false }
            captured = try await runScreencapture(.text, to: url)
        }
        guard captured else { return }

        textCaptureGeneration &+= 1
        let generation = textCaptureGeneration

        let started = Date()
        let text: String
        do {
            text = try await CaptureOCR.recognize(from: url)
        } catch {
            guard generation == textCaptureGeneration else { return }
            CaptureLog.write("OCR error: \(error)", keeping: url)
            throw error
        }
        guard generation == textCaptureGeneration else {
            CaptureLog.write("discarded stale OCR result")
            return
        }
        let elapsed = Date().timeIntervalSince(started)
        guard !text.isEmpty else {
            CaptureLog.write(String(format: "no text found (%.2f s)", locale: nil, elapsed), keeping: url)
            NSSound.beep()
            return
        }
        CaptureLog.write(String(format: "ok: %d characters (%.2f s)", locale: nil, text.count, elapsed))

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.declareVorssaintSource()
        guard pasteboard.setString(text, forType: .string) else {
            report("Couldn’t write the text to the clipboard.")
            return
        }
    }

    @MainActor
    private func report(_ message: String) {
        NSLog("Vorssaint Capture: %@", message)
        NSSound.beep()
        lastError = message
    }

    /// Selection and capture are left entirely to macOS's screenshot tool.
    /// Returns false when nothing was captured.
    private func runScreencapture(_ mode: CaptureMode, to url: URL) async throws -> Bool {
        let arguments = CaptureSupport.screencaptureArguments(
            for: mode,
            playSound: UserDefaults.standard.bool(forKey: DefaultsKey.captureShutterSound),
            output: url.path)
        let status = try await Self.run("/usr/sbin/screencapture", arguments: arguments)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if mode == .text { CaptureLog.write("screencapture exit \(status), \(size) bytes") }
        return status == 0 && size > 0
    }

    private static func run(_ path: String, arguments: [String]) async throws -> Int32 {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}
