// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Keeps the 🌐/fn key for Vorssaint while one of its bindings uses fn on its
/// own: the system's "Press 🌐 key to" action (emoji picker, input source
/// switch, dictation) is set to Do Nothing, and the user's own choice comes
/// back when no binding needs fn any more or Vorssaint quits.
///
/// Swallowing fn in an event tap is not enough: the Globe action is decided
/// outside the event stream Vorssaint can filter. HIToolbox's own setter is
/// used rather than writing `AppleFnUsageType` directly, because only the
/// setter tells running processes the setting changed (a bare preference
/// write is ignored until logout).
final class GlobeKeyGuard {
    static let shared = GlobeKeyGuard()

    /// Features that can bind fn on its own. Add a case for each new one and
    /// call `setClaim` from its preference sync.
    enum Owner: String {
        case appRing
    }

    /// The value Vorssaint replaced, kept across launches so a crash or a
    /// forced quit still gets it back. Machine state, never in backups.
    static let savedUsageKey = "globeKeySavedUsage"

    private var owners = Set<Owner>()
    private let defaults: UserDefaults

    private typealias GetUsage = @convention(c) () -> Int32
    private typealias SetUsage = @convention(c) (Int32) -> Void
    private let getUsage: GetUsage?
    private let setUsage: SetUsage?

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let handle = dlopen("/System/Library/Frameworks/Carbon.framework/Frameworks/HIToolbox.framework/HIToolbox",
                            RTLD_NOW)
        getUsage = dlsym(handle, "TISGetFnUsageType").map { unsafeBitCast($0, to: GetUsage.self) }
        setUsage = dlsym(handle, "TISUpdateFnUsageType").map { unsafeBitCast($0, to: SetUsage.self) }
    }

    /// Whether this Mac's HIToolbox offers the setting at all.
    var isSupported: Bool { getUsage != nil && setUsage != nil }

    /// Main thread. `active` is true while the owner's binding uses fn alone.
    func setClaim(_ owner: Owner, _ active: Bool) {
        if active { owners.insert(owner) } else { owners.remove(owner) }
        apply(claimed: !owners.isEmpty)
    }

    /// Launch: put the user's setting back if Vorssaint last quit without
    /// doing so and nothing claims fn now.
    func settle() {
        apply(claimed: !owners.isEmpty)
    }

    /// Quit: hand the key back. The next launch takes it again if needed.
    func releaseForQuit() {
        apply(claimed: false)
    }

    private func apply(claimed: Bool) {
        guard let getUsage, let setUsage else { return }
        let saved = (defaults.object(forKey: Self.savedUsageKey) as? NSNumber)?.int32Value
        switch GlobeKeySupport.step(claimed: claimed, current: getUsage(), saved: saved) {
        case .none:
            break
        case .takeOver(let value):
            defaults.set(Int(value), forKey: Self.savedUsageKey)
            setUsage(GlobeKeyUsage.doNothing.rawValue)
        case .restore(let value):
            setUsage(value)
            defaults.removeObject(forKey: Self.savedUsageKey)
        case .forget:
            defaults.removeObject(forKey: Self.savedUsageKey)
        }
    }
}
