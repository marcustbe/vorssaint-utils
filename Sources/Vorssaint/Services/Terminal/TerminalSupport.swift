// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// The terminal's settings and shell launch details, kept free of AppKit and
/// SwiftTerm so they can be tested.
enum TerminalSupport {
    static let fontSizeRange: ClosedRange<Double> = 9...28
    static let defaultFontSize: Double = 13
    static let defaultBackgroundOpacity: Double = 0.85

    /// What the shortcut opens: the pop-up terminal or macOS's Terminal app.
    enum Style: String, CaseIterable {
        case popup
        case app

        static func sanitized(_ raw: String?) -> Style { raw.flatMap(Style.init(rawValue:)) ?? .popup }
        static var saved: Style { sanitized(UserDefaults.standard.string(forKey: DefaultsKey.terminalStyle)) }
    }

    static func sanitizedFontSize(_ value: Double) -> Double {
        guard value.isFinite else { return defaultFontSize }
        return min(max(value.rounded(), fontSizeRange.lowerBound), fontSizeRange.upperBound)
    }

    static func sanitizedOpacity(_ value: Double) -> Double {
        guard value.isFinite else { return defaultBackgroundOpacity }
        return min(max(value, 0.3), 1)
    }

    /// The user's login shell, falling back to zsh when $SHELL is missing or
    /// not an executable path.
    static func shellPath(environment: [String: String],
                          isExecutable: (String) -> Bool) -> String {
        if let shell = environment["SHELL"], shell.hasPrefix("/"), isExecutable(shell) {
            return shell
        }
        return "/bin/zsh"
    }

    /// argv[0] with a leading dash makes the shell a login shell, as
    /// Terminal.app starts it, so ~/.zprofile and friends are read.
    static func loginExecName(for shellPath: String) -> String {
        "-" + (shellPath.split(separator: "/").last.map(String.init) ?? "zsh")
    }

    /// The app's own environment, minus what would confuse a shell started
    /// from a menu bar app, plus what a terminal is expected to set.
    static func environment(from base: [String: String], home: String) -> [String] {
        var env = base
        for key in ["TERM_PROGRAM", "TERM_PROGRAM_VERSION", "TERM_SESSION_ID", "ITERM_SESSION_ID",
                    "XPC_SERVICE_NAME", "__CFBundleIdentifier", "NSUnbufferedIO"] {
            env.removeValue(forKey: key)
        }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Vorssaint"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["HOME"] = env["HOME"] ?? home
        return env.keys.sorted().map { "\($0)=\(env[$0]!)" }
    }
}
