// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

enum TeleprompterTests {
    static func run(_ suite: TestSuite) {
        typealias S = TeleprompterSupport
        suite.expect(S.sanitizedSpeed(3.2) == 3 && S.sanitizedSpeed(3.3) == 3.5, "speed snaps to half steps")
        suite.expect(S.sanitizedSpeed(0) == 0.5 && S.sanitizedSpeed(99) == 10, "speed stays in range")
        suite.expect(S.sanitizedSpeed(.nan) == S.defaultSpeed, "a broken speed falls back to the default")
        suite.expect(S.sanitizedTextSize(4) == 18 && S.sanitizedTextSize(500) == 96, "text size stays in range")
        let base = S.pointsPerSecond(speed: 3, textSize: 36)
        suite.expect(base > 20 && base < 30, "speed 3 at 36pt is about half a line a second")
        suite.expect(S.pointsPerSecond(speed: 6, textSize: 36) == base * 2, "double speed scrolls twice as fast")
        suite.expect(S.pointsPerSecond(speed: 3, textSize: 72) == base * 2, "bigger text scrolls faster in points")
        suite.expect(S.clock(65) == "1:05" && S.clock(0) == "0:00" && S.clock(3725) == "1:02:05", "clock format")
        suite.expect(S.clock(-4) == "0:00", "no negative time")
        suite.expect(S.readingTime(words: 150) == 60, "150 words read in a minute")
        suite.expect(S.timeLeft(remainingPoints: base * 10, speed: 3, textSize: 36) == 10, "time left follows the speed")
        suite.expect(S.timeLeft(remainingPoints: -5, speed: 3, textSize: 36) == 0, "nothing left past the end")
        suite.expect(S.promptText("Hey\n\n  \nSecond\n\t\nThird", skipsBlankLines: true) == "Hey\nSecond\nThird",
                     "empty and space-only lines are skipped in the prompt")
        suite.expect(S.promptText("Hey\n\nSecond", skipsBlankLines: false) == "Hey\n\nSecond",
                     "with the setting off the prompt keeps empty lines")
        suite.expect(S.speedLabel(3) == "3×" && S.speedLabel(2.5) == "2.5×", "speed label")
    }
}
