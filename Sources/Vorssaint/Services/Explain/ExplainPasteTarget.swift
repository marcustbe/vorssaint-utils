// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices

/// Whether the app in front has a text box with the caret in it, asked
/// through Accessibility. Explain pastes only then; otherwise the text just
/// stays on the clipboard.
enum ExplainPasteTarget {
    private static let textRoles: Set<String> = [
        kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField",
    ]

    /// Blocking, so callers run it off the main thread.
    static func hasFocusedTextInput(processID: pid_t, isElectron: Bool) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let app = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(app, 0.35)
        if let focused = focusedElement(app), isTextInput(focused) { return true }
        // Electron builds its accessibility tree only when asked to, so the
        // first question about a chat app's composer comes back empty.
        guard isElectron else { return false }
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        Thread.sleep(forTimeInterval: 0.15)
        guard let focused = focusedElement(app) else { return false }
        return isTextInput(focused)
    }

    static func isElectron(_ app: NSRunningApplication) -> Bool {
        guard let bundle = app.bundleURL else { return false }
        let framework = bundle.appendingPathComponent("Contents/Frameworks/Electron Framework.framework")
        return FileManager.default.fileExists(atPath: framework.path)
    }

    private static func focusedElement(_ app: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.35)
        return element
    }

    private static func isTextInput(_ element: AXUIElement) -> Bool {
        var role: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success,
           let role = role as? String, textRoles.contains(role) {
            return true
        }
        // Web text boxes (contenteditable) don't always say so in their role,
        // but they take a selected range and a typed value.
        var settable = DarwinBoolean(false)
        var range: CFTypeRef?
        return AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success
            && settable.boolValue
            && AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range) == .success
    }
}
