// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Pure pieces of Capture, kept apart so tests can call them directly.
enum CaptureSupport {
    static let defaultFolder = "~/Pictures/Skærmbilleder"

    static func saveFolder(saved: String?) -> URL {
        let path = (saved?.isEmpty == false ? saved! : defaultFolder) as NSString
        return URL(fileURLWithPath: path.expandingTildeInPath, isDirectory: true)
    }

    static func fileName(for date: Date) -> String {
        "Capture \(fileNameFormatter.string(from: date)).png"
    }

    static func screencaptureArguments(for mode: CaptureMode, playSound: Bool, output: String) -> [String] {
        var arguments = playSound ? [] : ["-x"]
        switch mode {
        case .region, .text: arguments += ["-i", "-s"]
        case .window: arguments += ["-i", "-w"]
        case .display: arguments += ["-m"]
        case .explain, .screenshots: return []
        }
        return arguments + [output]
    }

    private static let fileNameFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss.SSS"
        return formatter
    }()
}

enum CaptureMode: String, CaseIterable, Identifiable {
    case region, window, display, text, explain, screenshots

    var id: String { rawValue }

    var title: String {
        switch self {
        case .region: return "Region"
        case .window: return "Window"
        case .display: return "Full Screen"
        case .text: return "Text"
        case .explain: return "Explain"
        case .screenshots: return "Screenshots"
        }
    }

    var symbolName: String {
        switch self {
        case .region: return "crop"
        case .window: return "macwindow"
        case .display: return "display"
        case .text: return "text.viewfinder"
        case .explain: return "record.circle"
        case .screenshots: return "photo.on.rectangle"
        }
    }

    var hotkeyID: UInt32 {
        switch self {
        case .region: return 302
        case .window: return 303
        case .display: return 304
        case .text: return 305
        case .explain: return 306
        case .screenshots: return 307
        }
    }

    var shortcutRole: GlobalShortcutRole {
        switch self {
        case .region: return .captureRegion
        case .window: return .captureWindow
        case .display: return .captureFullScreen
        case .text: return .captureText
        case .explain: return .captureExplain
        case .screenshots: return .captureScreenshots
        }
    }
}
