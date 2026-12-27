// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// The system's "Press 🌐 key to" setting (Keyboard settings), as HIToolbox
/// stores it in `AppleFnUsageType`.
enum GlobeKeyUsage: Int32 {
    case doNothing = 0
    case changeInputSource = 1
    case emojiAndSymbols = 2
    case dictation = 3
}

/// What the Globe key guard does with the system setting.
enum GlobeKeyStep: Equatable {
    /// Leave the setting as it is.
    case none
    /// Remember `saving`, then set the key to Do Nothing.
    case takeOver(saving: Int32)
    /// Put the remembered value back.
    case restore(Int32)
    /// The user changed the setting meanwhile: keep theirs, drop the memory.
    case forget
}

enum GlobeKeySupport {
    /// - Parameters:
    ///   - claimed: whether any Vorssaint binding currently owns fn on its own.
    ///   - current: the system's value right now.
    ///   - saved: the value Vorssaint replaced, if it replaced one.
    static func step(claimed: Bool, current: Int32, saved: Int32?) -> GlobeKeyStep {
        let off = GlobeKeyUsage.doNothing.rawValue
        if claimed {
            // Already Do Nothing: either ours or the user's own choice.
            guard current != off else { return .none }
            // A value other than ours appeared (the user picked one in System
            // Settings while Vorssaint held the key): that is now the one to restore.
            return GlobeKeyUsage(rawValue: current) == nil ? .none : .takeOver(saving: current)
        }
        guard let saved else { return .none }
        guard current == off else { return .forget }
        guard GlobeKeyUsage(rawValue: saved) != nil, saved != off else { return .forget }
        return .restore(saved)
    }
}
