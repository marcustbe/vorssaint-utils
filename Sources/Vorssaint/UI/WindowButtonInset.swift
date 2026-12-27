// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// Holds a titled window's traffic lights further in than AppKit's 28pt
/// title bar puts them. The scratchpad and teleprompter draw 26pt corners, and
/// AppKit's spot (7pt in) sits right in the curve. AppKit lays the buttons out
/// again on resizes and focus changes, so every move of theirs is answered.
final class WindowButtonInset: NSObject {
    private weak var window: NSWindow?
    /// The close button sits this far from the left edge, and `top` from
    /// the top edge (the same unless given).
    private let inset: CGFloat
    private let top: CGFloat
    private var spacing: CGFloat = 20
    private var observers: [NSObjectProtocol] = []
    private var applying = false
    /// Extra distance from the left edge, read on every placement (the
    /// scratchpad keeps the buttons over its text while a sidebar is open).
    var leadingOffset: () -> CGFloat = { 0 }

    private static let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

    init(window: NSWindow, inset: CGFloat, top: CGFloat? = nil) {
        self.window = window
        self.inset = inset
        self.top = top ?? inset
        super.init()
        // AppKit's own gap between the buttons, read before anything moves.
        if let close = window.standardWindowButton(.closeButton),
           let mini = window.standardWindowButton(.miniaturizeButton) {
            spacing = mini.frame.minX - close.frame.minX
        }
        let center = NotificationCenter.default
        for kind in Self.kinds {
            guard let button = window.standardWindowButton(kind) else { continue }
            button.postsFrameChangedNotifications = true
            observers.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: button,
                                                queue: .main) { [weak self] _ in self?.apply() })
        }
        for name in [NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didResignKeyNotification, NSWindow.didExitFullScreenNotification] {
            observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                self?.apply()
            })
        }
        apply()
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func apply() {
        guard !applying, let window, let bar = window.standardWindowButton(.closeButton)?.superview else { return }
        applying = true
        defer { applying = false }
        for (index, kind) in Self.kinds.enumerated() {
            guard let button = window.standardWindowButton(kind) else { continue }
            let height = button.frame.height
            let top = self.top
            let origin = NSPoint(x: leadingOffset() + inset + CGFloat(index) * spacing,
                                 y: bar.isFlipped ? top : bar.bounds.height - top - height)
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
        }
    }
}
