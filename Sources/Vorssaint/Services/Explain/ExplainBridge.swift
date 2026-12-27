// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Lets another app on this Mac work with Explain, over distributed
/// notifications (Timeline, 2026-12-15: Marcus records his review notes with
/// Explain and Timeline posts each take as a comment at the playhead).
///
/// In (from the other app), userInfo strings:
/// - `toggle` {app}: start a take, or stop the one recording.
/// - `claim` {take, app}: that app takes the finished file itself, so it
///   isn't pasted into the text box in front (it is still copied).
/// - `note` {take, app, text}: a line put in the take at this moment, shown
///   as "<app>: <text>" in the Markdown (journaled, so crash recovery keeps it).
///
/// Out (from Vorssaint):
/// - `started` {take, requestedBy?, claimedBy?}: a take began (claimedBy is
///   kept over Start over).
/// - `stopped` {take}: the take is being saved.
/// - `ended` {take, outcome: saved | discarded | restarted | failed, file?, claimedBy?}.
enum ExplainBridge {
    static let toggle = Notification.Name("com.vorssaint.explain.toggle")
    static let claim = Notification.Name("com.vorssaint.explain.claim")
    static let note = Notification.Name("com.vorssaint.explain.note")
    static let started = Notification.Name("com.vorssaint.explain.started")
    static let stopped = Notification.Name("com.vorssaint.explain.stopped")
    static let ended = Notification.Name("com.vorssaint.explain.ended")

    /// Off in the headless probe, which must never reach Marcus's apps.
    nonisolated(unsafe) static var isEnabled = true
    nonisolated(unsafe) private static var observers: [NSObjectProtocol] = []

    static func post(_ name: Notification.Name, _ info: [String: String]) {
        guard isEnabled else { return }
        DistributedNotificationCenter.default().postNotificationName(
            name, object: nil, userInfo: info, deliverImmediately: true)
    }

    /// At launch.
    @MainActor static func listen() {
        guard isEnabled, observers.isEmpty else { return }
        let center = DistributedNotificationCenter.default()
        func observe(_ name: Notification.Name, _ handle: @escaping @MainActor ([String: String]) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { notification in
                let info = (notification.userInfo as? [String: String]) ?? [:]
                MainActor.assumeIsolated { handle(info) }
            })
        }
        observe(toggle) { info in ExplainRecorder.shared.toggle(from: info["app"]) }
        observe(claim) { info in
            guard let take = info["take"], let app = info["app"] else { return }
            ExplainRecorder.shared.claim(take: take, by: app)
        }
        observe(note) { info in
            guard let take = info["take"], let app = info["app"], let text = info["text"], !text.isEmpty else { return }
            ExplainRecorder.shared.addNote(take: take, app: app, text: String(text.prefix(500)))
        }
    }
}
