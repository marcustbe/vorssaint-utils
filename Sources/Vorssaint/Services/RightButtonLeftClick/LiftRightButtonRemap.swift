// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation
import os

/// Has the Logitech Lift itself send a left click for its right button, so
/// macOS sees one real left button for clicks, drags and held state alike.
///
/// The mouse forgets the setting when it turns off, and Logi Options+ may put
/// its own back; both are answered by sending it again.
final class LiftRightButtonRemap {
    private typealias Message = RightButtonLeftClickSupport.LiftMessage

    private let log: Logger
    private let queue = DispatchQueue(label: "com.vorssaint.liftRightButtonRemap", qos: .userInteractive)
    private var link: SideButtonMouseLink?

    /// Used on `queue` only.
    private var featureIndex: UInt8?
    private var asLeft = false

    init(log: Logger) {
        self.log = log
        link = SideButtonMouseLink(
            queue: queue, log: log,
            onMessage: { [weak self] in self?.read($0) },
            onLost: { [weak self] in self?.featureIndex = nil },
            accepts: { RightButtonLeftClickSupport.isLiftName($0) },
            onReady: { [weak self] in self?.link?.send(Message.findFeature) })
    }

    func set(asLeft: Bool) {
        queue.async { [self] in
            guard self.asLeft != asLeft else { return }
            self.asLeft = asLeft
            apply()
        }
    }

    /// Sends the setting again, for a mouse that still reports a right click.
    func reapply() {
        queue.async { [self] in apply() }
    }

    func refresh() { link?.refresh() }

    /// Gives the mouse its right button back. Synchronous, so it also gets out
    /// while the app is quitting.
    func cancel() {
        queue.sync {
            asLeft = false
            apply()
        }
        link?.cancel()
        link = nil
    }

    private func apply() {
        guard let featureIndex else { return }
        link?.send(Message.setRightButton(featureIndex: featureIndex, asLeft: asLeft))
    }

    private func read(_ message: [UInt8]) {
        if let index = Message.featureIndex(in: message) {
            featureIndex = index
            apply()
        } else if let featureIndex,
                  let change = Message.rightButtonChange(in: message, featureIndex: featureIndex) {
            log.notice("mouse right button sends \(change.asLeft ? "left" : "right", privacy: .public), set by \(change.isOurs ? "Vorssaint" : "another app", privacy: .public)")
            if !change.isOurs, change.asLeft != asLeft { apply() }
        }
    }
}
