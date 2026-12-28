// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// Keeps a running Explain take (paused, saving and sending too) from being
/// cut off by a rebuild. While it is on, a file is held open that
/// `build.sh --install` looks for (`lsof`); the system lets go of it when the
/// app ends, however it ends, so a crash never blocks an install. A quit
/// asked for by a script and a plain `kill` are turned down meanwhile.
@MainActor
enum ExplainTakeGuard {
    static let fileName = "explain-take-running"
    private static var handle: FileHandle?

    static var isOn: Bool { handle != nil }

    static func set(_ on: Bool) {
        guard on != isOn else { return }
        guard on else {
            try? handle?.close()
            handle = nil
            signal(SIGTERM, SIG_DFL)
            return
        }
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let bundleID = Bundle.main.bundleIdentifier else { return }
        let folder = support.appendingPathComponent(bundleID, isDirectory: true)
        let file = folder.appendingPathComponent(fileName)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: file)
        // Not SIG_IGN: the tools started for a take would inherit that.
        if handle != nil { signal(SIGTERM) { _ in } }
    }

    /// A quit sent by a script or another app during a take. His own Quit in
    /// the menu, and logging out or shutting down, go through; the next
    /// launch then recovers the take.
    static var refusesQuit: Bool {
        guard isOn, let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == AEEventID(kAEQuitApplication) else { return false }
        let isLoggingOut = event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
        return !isLoggingOut
    }
}
