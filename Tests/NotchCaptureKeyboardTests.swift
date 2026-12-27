// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation
import Carbon.HIToolbox

/// Production monitor bodies run against plain value doubles. No windows are
/// shown, no native monitors are installed and no keyboard input is generated.
enum NotchCaptureKeyboardContract {
    class NSPanel {
        var isVisible = true
        var attachedSheet: NSPanel?
        var firstResponder: Any?
    }
    final class NSText {}
    final class ScreenshotOverlayPanel: NSPanel {
        var overlayView = Overlay()
        let screenFrame = CGRect(x: 0, y: 0, width: 100, height: 100)
    }
    final class Overlay { var isDragging = false }
    enum ShortcutCapture { static var isCapturing = false }
    struct NSEvent {
        static let mouseLocation = CGPoint(x: 23, y: 61)
        struct ModifierFlags: OptionSet {
            let rawValue: Int
            static let command = Self(rawValue: 1)
            static let control = Self(rawValue: 2)
            static let option = Self(rawValue: 4)
            static let shift = Self(rawValue: 8)
            static let capsLock = Self(rawValue: 16)
            static let deviceIndependentFlagsMask = Self(rawValue: 31)
        }
        struct EventTypeMask: OptionSet {
            let rawValue: Int
            static let keyDown = Self(rawValue: 1)
            static let keyUp = Self(rawValue: 2)
        }
        enum EventType { case keyDown, keyUp }
        let window: NSPanel?
        let keyCode: UInt16
        var modifierFlags: ModifierFlags = []
        var type: EventType = .keyDown
        var charactersIgnoringModifiers: String?
        static var handler: ((Self) -> Self?)?
        static func addLocalMonitorForEvents(matching: EventTypeMask, handler: @escaping (Self) -> Self?) -> Any? {
            self.handler = handler
            return 1
        }
        static func addGlobalMonitorForEvents(matching: EventTypeMask, handler: @escaping (Self) -> Void) -> Any? { nil }
    }
}

enum NotchCaptureKeyboardTests {
    private typealias Contract = NotchCaptureKeyboardContract
    private typealias Event = Contract.NSEvent

    static func run(_ suite: TestSuite) {
        defer {
            Event.handler = nil
            Contract.ShortcutCapture.isCapturing = false
            Contract.NotchService.shared = Contract.NotchService()
        }
        chooser(suite)
    }

    private static func chooser(_ suite: TestSuite) {
        let selection = Contract.Selection()
        let notch = Contract.NotchService()
        Contract.NotchService.shared = notch
        let panel = notch.presentationWindow!
        selection.attach()
        for focused in [false, true] {
            selection.screenCaptureOptions?.hasFocusedControl = focused
            for key in [kVK_Tab, kVK_Space, kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow] {
                for phase in [Event.EventType.keyDown, .keyUp] {
                    let event = Event(window: panel, keyCode: UInt16(key), type: phase)
                    suite.expect(Event.handler?(event) != nil, "unhandled navigation and activation keys reach native controls")
                }
            }
        }
        let enter = Event(window: panel, keyCode: UInt16(kVK_Return))
        suite.expect(Event.handler?(enter) != nil && selection.actions.isEmpty,
               "Return activates the focused control instead of taking an unexpected full-screen capture")
        selection.screenCaptureOptions?.hasFocusedControl = false
        suite.expect(Event.handler?(enter) == nil && selection.actions == ["fullDisplay"],
               "Return still captures the display when no control owns it")
        selection.actions = []
        for focused in [false, true] {
            selection.screenCaptureOptions?.hasFocusedControl = focused
            let dragging = Contract.ScreenshotOverlayPanel()
            dragging.overlayView.isDragging = true
            selection.draggingPanel = dragging
            suite.expect(Event.handler?(Event(window: panel, keyCode: UInt16(kVK_Space))) == nil && selection.spaceIsDown,
                   "Space still moves a selection even while a chooser control has focus")
            dragging.overlayView.isDragging = false
            suite.expect(Event.handler?(Event(window: panel, keyCode: UInt16(kVK_Space), type: .keyUp)) == nil && !selection.spaceIsDown,
                   "releasing Space clears movement after the drag has ended")
        }
        suite.expect(Event.handler?(Event(window: panel, keyCode: UInt16(kVK_Escape))) == nil && selection.actions == ["cancel"],
               "Escape retains chooser cancellation while controls are focused")
        selection.actions = []
        selection.screenCaptureOptions?.hasFocusedControl = false
        panel.firstResponder = Contract.NSText()
        suite.expect(Event.handler?(enter) != nil && selection.actions.isEmpty, "a chooser text editor retains Return")
        panel.firstResponder = nil
        let unrelated = Contract.NSPanel()
        suite.expect(Event.handler?(Event(window: unrelated, keyCode: UInt16(kVK_Return))) != nil,
               "capture selection leaves unrelated windows alone")
        let overlay = Contract.ScreenshotOverlayPanel()
        for destination in [panel, overlay] {
            for flags in 0..<16 {
                for (character, key, matches) in [("r", kVK_ANSI_X, true),
                                                   ("R", kVK_ANSI_X, true),
                                                   ("x", kVK_ANSI_R, true),
                                                   ("x", kVK_ANSI_X, false)] {
                    selection.actions = []
                    let accepts = matches && flags & 7 == 0
                    let event = Event(window: destination, keyCode: UInt16(key),
                                      modifierFlags: .init(rawValue: flags),
                                      charactersIgnoringModifiers: character)
                    suite.expect((Event.handler?(event) == nil) == accepts
                           && selection.actions == (accepts ? ["repeat"] : []),
                           "repeat follows the typed letter or physical key, but never command, control or option")
                }
            }
        }
        selection.actions = []
        selection.screenCaptureOptions?.controlsInNotch = false
        for key in [kVK_Return, kVK_ANSI_KeypadEnter] {
            selection.actions = []
            suite.expect(Event.handler?(Event(window: overlay, keyCode: UInt16(key))) == nil
                         && selection.actions == ["fullDisplay"],
                   "Return and keypad Enter keep full-display capture in the floating chooser")
        }
        selection.isPickingColor = true
        selection.draggingPanel = overlay
        selection.panels = [overlay]
        for key in [kVK_Return, kVK_ANSI_KeypadEnter] {
            selection.actions = []
            suite.expect(Event.handler?(Event(window: overlay, keyCode: UInt16(key))) == nil
                         && selection.actions == ["color"],
                   "Return and keypad Enter confirm the color instead of capturing the display")
        }
    }
}
