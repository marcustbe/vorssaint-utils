// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

enum TerminalTests {
    static func run(_ suite: TestSuite) {
        typealias S = TerminalSupport
        suite.expect(S.sanitizedFontSize(4) == 9 && S.sanitizedFontSize(80) == 28, "text size stays in range")
        suite.expect(S.sanitizedFontSize(12.6) == 13, "text size rounds to whole points")
        suite.expect(S.sanitizedFontSize(.nan) == S.defaultFontSize, "a broken size falls back to the default")
        suite.expect(S.sanitizedOpacity(0) == 0.3 && S.sanitizedOpacity(2) == 1, "background stays readable")
        suite.expect(S.shellPath(environment: ["SHELL": "/opt/homebrew/bin/fish"], isExecutable: { _ in true })
                         == "/opt/homebrew/bin/fish", "the user's login shell is used")
        suite.expect(S.shellPath(environment: ["SHELL": "/missing/sh"], isExecutable: { _ in false }) == "/bin/zsh",
                     "a missing shell falls back to zsh")
        suite.expect(S.shellPath(environment: [:], isExecutable: { _ in true }) == "/bin/zsh",
                     "no $SHELL falls back to zsh")
        suite.expect(S.loginExecName(for: "/bin/zsh") == "-zsh", "the shell starts as a login shell")
        let env = S.environment(from: ["PATH": "/usr/bin", "TERM_PROGRAM": "Apple_Terminal",
                                       "XPC_SERVICE_NAME": "x"], home: "/Users/me")
        suite.expect(env.contains("TERM=xterm-256color") && env.contains("COLORTERM=truecolor"),
                     "the shell is told what the terminal can draw")
        suite.expect(env.contains("TERM_PROGRAM=Vorssaint") && !env.contains("XPC_SERVICE_NAME=x"),
                     "the app's own markers are not handed down")
        suite.expect(env.contains("HOME=/Users/me") && env.contains("PATH=/usr/bin"), "HOME is set and PATH kept")
        suite.expect(S.Style.sanitized("app") == .app && S.Style.sanitized("popup") == .popup,
                     "both shortcut styles are read back")
        suite.expect(S.Style.sanitized(nil) == .popup && S.Style.sanitized("other") == .popup,
                     "an unknown style falls back to the pop-up")
    }
}
