// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// fn bound in Vorssaint takes the 🌐 key's system action over, and gives the
/// user's own choice back afterwards.
enum GlobeKeyTests {
    static func run(_ suite: TestSuite) {
        let off = GlobeKeyUsage.doNothing.rawValue
        let emoji = GlobeKeyUsage.emojiAndSymbols.rawValue
        let input = GlobeKeyUsage.changeInputSource.rawValue
        let dictation = GlobeKeyUsage.dictation.rawValue

        suite.expect(GlobeKeySupport.step(claimed: true, current: emoji, saved: nil) == .takeOver(saving: emoji),
                     "binding fn saves the emoji setting and turns the Globe action off")
        suite.expect(GlobeKeySupport.step(claimed: true, current: dictation, saved: nil) == .takeOver(saving: dictation),
                     "dictation on the Globe key is taken over too")
        suite.expect(GlobeKeySupport.step(claimed: true, current: off, saved: emoji) == .none,
                     "an fn binding that already holds the key changes nothing")
        suite.expect(GlobeKeySupport.step(claimed: true, current: off, saved: nil) == .none,
                     "a Globe key already set to Do Nothing is left alone, with nothing to restore")
        suite.expect(GlobeKeySupport.step(claimed: true, current: input, saved: emoji) == .takeOver(saving: input),
                     "a choice made in System Settings meanwhile becomes the one to restore")
        suite.expect(GlobeKeySupport.step(claimed: true, current: 9, saved: nil) == .none,
                     "an unknown system value is never overwritten")

        suite.expect(GlobeKeySupport.step(claimed: false, current: off, saved: emoji) == .restore(emoji),
                     "unbinding fn gives the emoji setting back")
        suite.expect(GlobeKeySupport.step(claimed: false, current: off, saved: dictation) == .restore(dictation),
                     "unbinding fn gives dictation back")
        suite.expect(GlobeKeySupport.step(claimed: false, current: input, saved: emoji) == .forget,
                     "a setting the user changed since is kept, not overwritten")
        suite.expect(GlobeKeySupport.step(claimed: false, current: off, saved: nil) == .none,
                     "without a saved value nothing is restored")
        suite.expect(GlobeKeySupport.step(claimed: false, current: emoji, saved: nil) == .none,
                     "with no fn binding the user's setting is never touched")
        suite.expect(GlobeKeySupport.step(claimed: false, current: off, saved: 7) == .forget,
                     "a corrupt saved value is dropped, not written to the system")
    }
}
