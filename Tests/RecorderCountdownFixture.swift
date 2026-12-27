// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// The recorder's countdown button on a simulated display and a manual clock.
enum RecorderCountdownFixture {
    static var usePanel = false
    final class Clock {
        static let main = Clock()
        var pending: [DispatchWorkItem] = []
        func asyncAfter(deadline: DispatchTime, execute work: DispatchWorkItem) { pending.append(work) }
        func advance() {
            let due = pending
            pending.removeAll()
            for work in due { work.perform() }
        }
    }

    static var screen = CGRect(x: -20000, y: -20000, width: 1200, height: 900)

    static func click(_ point: NSPoint, in panel: NSPanel) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: panel.windowNumber, context: nil,
                                           eventNumber: 1, clickCount: 1, pressure: 1)!
            if !panel.ignoresMouseEvents { panel.sendEvent(event) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        }
    }
}
