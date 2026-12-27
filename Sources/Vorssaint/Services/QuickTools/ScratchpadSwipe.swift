// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Which trackpad swipe moves between scratchpads. English only in this
/// fork, like the other tools added for one user.
enum ScratchpadSwipe: String, CaseIterable, Identifiable {
    case off, twoFingers, threeFingers

    var id: String { rawValue }

    static func sanitized(_ raw: String?) -> ScratchpadSwipe {
        raw.flatMap(ScratchpadSwipe.init(rawValue:)) ?? .twoFingers
    }

    static let settingLabel = "Swipe between scratchpads"
    static let settingCaption = "Swipe sideways on the trackpad to go to the next or previous scratchpad."

    var title: String {
        switch self {
        case .off: return "Off"
        case .twoFingers: return "Two fingers"
        case .threeFingers: return "Three fingers"
        }
    }

    /// Fingers sideways this far (points) switch once per gesture.
    static let threshold: CGFloat = 60
    /// Three fingers this far across the trackpad (share of its width) switch.
    static let touchThreshold: CGFloat = 0.12

    /// The pad a swipe lands on: fingers to the right go back a pad, to the
    /// left forward. Nil at either end (no wrapping).
    static func target(from index: Int, count: Int, fingersRight: Bool) -> Int? {
        let next = index + (fingersRight ? -1 : 1)
        return (0..<count).contains(next) ? next : nil
    }
}
