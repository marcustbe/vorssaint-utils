// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// The teleprompter's arithmetic, kept free of AppKit so it can be tested.
enum TeleprompterSupport {
    static let speedRange: ClosedRange<Double> = 0.5...10
    static let speedStep: Double = 0.5
    static let defaultSpeed: Double = 3
    static let textSizeRange: ClosedRange<Double> = 18...96
    static let defaultTextSize: Double = 36
    static let defaultBackgroundOpacity: Double = 0.6
    /// The script while editing, stepped with ⌘+ and ⌘− like the scratchpad.
    static let editTextSizeRange: ClosedRange<Double> = 10...28
    static let defaultEditTextSize: Double = 15
    /// Spoken English runs at about 150 words a minute.
    static let wordsPerMinute: Double = 150
    static let countdownSeconds = 3

    static func sanitizedSpeed(_ value: Double) -> Double {
        guard value.isFinite else { return defaultSpeed }
        let stepped = (value / speedStep).rounded() * speedStep
        return min(max(stepped, speedRange.lowerBound), speedRange.upperBound)
    }

    static func sanitizedTextSize(_ value: Double) -> Double {
        guard value.isFinite else { return defaultTextSize }
        return min(max(value.rounded(), textSizeRange.lowerBound), textSizeRange.upperBound)
    }

    static func sanitizedEditTextSize(_ value: Double) -> Double {
        guard value.isFinite else { return defaultEditTextSize }
        return min(max(value.rounded(), editTextSizeRange.lowerBound), editTextSizeRange.upperBound)
    }

    /// The script as the prompt shows it: with `skipsBlankLines`, lines
    /// holding nothing but spaces are left out, so the next line follows
    /// straight on instead of scrolling past an empty gap.
    static func promptText(_ text: String, skipsBlankLines: Bool) -> String {
        guard skipsBlankLines else { return text }
        return text.components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .joined(separator: "\n")
    }

    /// How far the text moves each second. Tied to the text size so a speed
    /// reads the same at any size: at 36pt, speed 3 moves about half a line a
    /// second, a comfortable talking pace for a window about 520pt wide.
    static func pointsPerSecond(speed: Double, textSize: Double) -> Double {
        sanitizedSpeed(speed) * sanitizedTextSize(textSize) * 0.22
    }

    /// "1:05", or "12:00" past ten minutes; hours only when it gets there.
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600, minutes = (total % 3600) / 60, rest = total % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, rest) }
        return String(format: "%d:%02d", minutes, rest)
    }

    /// How long reading `words` aloud takes, for the edit view's footer.
    static func readingTime(words: Int) -> Double {
        Double(max(0, words)) / wordsPerMinute * 60
    }

    /// Time left at the current speed, from the distance still to scroll.
    static func timeLeft(remainingPoints: Double, speed: Double, textSize: Double) -> Double {
        let rate = pointsPerSecond(speed: speed, textSize: textSize)
        guard rate > 0, remainingPoints > 0 else { return 0 }
        return remainingPoints / rate
    }

    /// Speed label: whole numbers without a decimal ("3×"), halves with one.
    static func speedLabel(_ speed: Double) -> String {
        let value = sanitizedSpeed(speed)
        return value == value.rounded() ? "\(Int(value))×" : String(format: "%.1f×", locale: nil, value)
    }
}
