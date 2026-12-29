// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices

/// What Explain notes besides the pictures, read through Accessibility:
/// which app, window and web page are in front (checked twice a second, kept
/// once it has held for half a second) and what each click landed on. Needs
/// the Accessibility grant Vorssaint already has for pasting; without it
/// nothing is noted and the recording works as before.
final class ExplainContextTracker: @unchecked Sendable {
    /// Window titles that change all the time (a terminal) would flood the
    /// text; past this many changes only app switches are noted.
    private static let maximumChanges = 60

    private let clock: ExplainClock
    /// Notes each change and click to disk as it happens (crash recovery).
    var journal: ExplainJournal.Writer?
    private let queue = DispatchQueue(label: "com.vorssaint.explain.context", qos: .utility)
    /// Its own queue, so a click is read straight away, before a menu it
    /// opened covers the spot, and never waits behind a page search.
    private let clickQueue = DispatchQueue(label: "com.vorssaint.explain.clicks", qos: .userInitiated)
    private var timer: Timer?
    // Only touched on `clickQueue`.
    private var clicks: [ExplainSupport.ClickTarget] = []
    private var selections: [ExplainSupport.Selection] = []
    // Only touched on `queue`.
    private var places: [ExplainSupport.PlaceChange] = []
    private var candidate: ExplainSupport.PlaceChange?
    private var polling = false
    private var opened = Set<pid_t>()
    private var webAreas: [pid_t: (window: String?, element: AXUIElement)] = [:]

    init(clock: ExplainClock) {
        self.clock = clock
    }

    /// On the main thread.
    func start() {
        guard AXIsProcessTrusted() else { return }
        poll()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func click(at point: CGPoint, uptime: TimeInterval) {
        guard AXIsProcessTrusted(), let time = clock.time(at: uptime) else { return }
        clickQueue.async {
            guard let read = ExplainAccessibility.clickTarget(at: point) else { return }
            let target = ExplainSupport.ClickTarget(time: time, description: read.description, app: read.app)
            self.clicks.append(target)
            self.journal?.click(target)
        }
    }

    /// On the main thread, just after a drag or double click: the text the
    /// app says is selected. Google Docs says nothing; there the highlight is
    /// read off the picture afterwards (`ExplainScreenReader`).
    func selection(uptime: TimeInterval) {
        guard AXIsProcessTrusted(), let time = clock.time(at: uptime),
              let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let pid = app.processIdentifier
        clickQueue.async {
            guard ExplainAccessibility.canHoldHighlight(pid: pid),
                  let read = SelectedTextReader.read(processID: pid)?.text,
                  let text = ExplainSupport.selectedText(read) else { return }
            let selection = ExplainSupport.Selection(time: time, text: text)
            self.selections.append(selection)
            self.journal?.selection(selection)
        }
    }

    /// On the main thread.
    func stop() -> (places: [ExplainSupport.PlaceChange], clicks: [ExplainSupport.ClickTarget],
                    selections: [ExplainSupport.Selection]) {
        timer?.invalidate()
        timer = nil
        let (clicks, selections) = clickQueue.sync { (self.clicks, self.selections) }
        return queue.sync {
            if let candidate, candidate.place != places.last?.place { places.append(candidate) }
            return (places, clicks, selections)
        }
    }

    /// On the main thread: who is in front, then the slow part on the queue.
    private func poll() {
        guard let time = clock.time(at: ProcessInfo.processInfo.systemUptime),
              let app = NSWorkspace.shared.frontmostApplication else { return }
        let pid = app.processIdentifier
        let name = app.localizedName ?? app.bundleIdentifier ?? "App"
        let isBrowser = ExplainAccessibility.isBrowser(app)
        let wantsManual = isBrowser || ExplainPasteTarget.isElectron(app)
        queue.async {
            guard !self.polling else { return }
            self.polling = true
            defer { self.polling = false }
            if wantsManual, self.opened.insert(pid).inserted {
                ExplainAccessibility.openTree(of: pid)
            }
            let place = self.place(pid: pid, name: name, isBrowser: isBrowser)
            self.note(place, at: time)
        }
    }

    private func place(pid: pid_t, name: String, isBrowser: Bool) -> ExplainSupport.Place {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        guard let window = ExplainAccessibility.element(app, kAXFocusedWindowAttribute)
            ?? ExplainAccessibility.element(app, kAXMainWindowAttribute) else {
            return .init(app: name)
        }
        let title = ExplainAccessibility.text(window, kAXTitleAttribute).map { ExplainAccessibility.trimmed($0, to: 120) }
        var url: String?
        if isBrowser {
            // The focused page first: two tabs can share a title.
            if let area = ExplainAccessibility.focusedWebArea(in: app) {
                webAreas[pid] = (title, area)
                url = ExplainAccessibility.webURL(of: area)
            } else if let cached = webAreas[pid], cached.window == title,
                      let cachedURL = ExplainAccessibility.webURL(of: cached.element) {
                url = cachedURL
            } else if let area = ExplainAccessibility.webArea(in: window) {
                webAreas[pid] = (title, area)
                url = ExplainAccessibility.webURL(of: area)
            }
        }
        return .init(app: name, window: title, url: url)
    }

    /// Keeps a place once it has been in front for two checks in a row.
    private func note(_ place: ExplainSupport.Place, at time: Double) {
        guard place != places.last?.place else {
            candidate = nil
            return
        }
        guard let pending = candidate, pending.place == place else {
            candidate = .init(time: time, place: place)
            return
        }
        candidate = nil
        if places.count >= Self.maximumChanges, place.app == places.last?.place.app { return }
        places.append(pending)
        journal?.place(pending)
    }
}

/// Small Accessibility readers for Explain. All block, so they run off the
/// main thread.
enum ExplainAccessibility {
    private static let browserIDs: Set<String> = {
        let handlers = LSCopyAllHandlersForURLScheme("https" as CFString)?.takeRetainedValue() as? [String] ?? []
        return Set(handlers.map { $0.lowercased() })
    }()

    static func isBrowser(_ app: NSRunningApplication) -> Bool {
        guard let id = app.bundleIdentifier?.lowercased() else { return false }
        return browserIDs.contains(id) && !ExplainPasteTarget.isElectron(app)
    }

    /// Chromium and Electron build their accessibility tree only when asked.
    static func openTree(of pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    // MARK: - Web pages

    /// The web area of the page with focus, up from the focused element. The
    /// outermost one with an address: a frame inside the page is a web area
    /// too, and Google Docs keeps focus in one at about:blank.
    static func focusedWebArea(in app: AXUIElement) -> AXUIElement? {
        var current = element(app, kAXFocusedUIElementAttribute)
        var found: AXUIElement?
        var steps = 0
        while let node = current, steps < 60 {
            if text(node, kAXRoleAttribute) == "AXWebArea", webURL(of: node) != nil { found = node }
            current = element(node, kAXParentAttribute)
            steps += 1
        }
        return found
    }

    /// The page's web area when focus is elsewhere: a bounded search down the window.
    static func webArea(in window: AXUIElement) -> AXUIElement? {
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var visited = 0
        while !queue.isEmpty, visited < 300 {
            let (node, depth) = queue.removeFirst()
            visited += 1
            if text(node, kAXRoleAttribute) == "AXWebArea", webURL(of: node) != nil { return node }
            guard depth < 12, let children = elements(node, kAXChildrenAttribute) else { continue }
            queue += children.map { ($0, depth + 1) }
        }
        return nil
    }

    static func webURL(of area: AXUIElement) -> String? {
        guard let url = text(area, kAXURLAttribute), url.hasPrefix("http") else { return nil }
        // Google Docs changes the part after "#" with every heading the caret passes.
        let page = url.contains("//docs.google.com/") ? String(url.prefix { $0 != "#" }) : url
        return trimmed(page, to: 300)
    }

    // MARK: - Selected text

    /// Not in a one-line field: an address bar selects itself on a click, and
    /// a password box is one too.
    static func canHoldHighlight(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        guard let focused = element(app, kAXFocusedUIElementAttribute) else { return false }
        return ![kAXTextFieldRole, kAXComboBoxRole, "AXSearchField"].contains(text(focused, kAXRoleAttribute) ?? "")
            && text(focused, kAXSubroleAttribute) != kAXSecureTextFieldSubrole
    }

    // MARK: - Clicks

    private static let roleNames: [String: String] = [
        kAXButtonRole: "button", "AXLink": "link", kAXMenuItemRole: "menu item",
        kAXMenuBarItemRole: "menu", kAXCheckBoxRole: "checkbox", kAXRadioButtonRole: "option",
        kAXPopUpButtonRole: "pop-up menu", kAXMenuButtonRole: "menu button", kAXTextFieldRole: "text field",
        kAXTextAreaRole: "text area", kAXComboBoxRole: "combo box", "AXSearchField": "search field",
        kAXSliderRole: "slider", kAXImageRole: "image", kAXStaticTextRole: "text", kAXRowRole: "row",
        kAXCellRole: "cell", kAXTabGroupRole: "tab bar", "AXDockItem": "Dock item",
        kAXDisclosureTriangleRole: "disclosure triangle", kAXIncrementorRole: "stepper",
        "AXHeading": "heading", kAXColorWellRole: "colour well", kAXOutlineRole: "list",
    ]

    /// Roles a click is meant for; a click on text inside one of them names the control.
    private static let controls: Set<String> = [
        kAXButtonRole, "AXLink", kAXMenuItemRole, kAXMenuBarItemRole, kAXCheckBoxRole,
        kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole, kAXTextFieldRole, kAXTextAreaRole,
        kAXComboBoxRole, "AXSearchField", kAXSliderRole, "AXDockItem", kAXDisclosureTriangleRole,
        kAXIncrementorRole, kAXRowRole, kAXCellRole,
    ]

    /// What sits at `point` (global, top-left origin), as "button “Send”".
    static func clickTarget(at point: CGPoint) -> (description: String, app: String?)? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              let hit else { return nil }
        AXUIElementSetMessagingTimeout(hit, 0.3)

        var pid: pid_t = 0
        AXUIElementGetPid(hit, &pid)
        // The pointer ring is click-through; never report Vorssaint itself.
        guard pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        let app = NSRunningApplication(processIdentifier: pid)?.localizedName

        // Up to the control the click was meant for.
        var target = hit
        var node: AXUIElement? = hit
        for _ in 0..<5 {
            guard let current = node else { break }
            if let role = text(current, kAXRoleAttribute), controls.contains(role) {
                target = current
                break
            }
            node = element(current, kAXParentAttribute)
        }

        let role = text(target, kAXRoleAttribute) ?? ""
        let roleName = roleNames[role] ?? "element"
        let name = label(of: target) ?? label(of: hit) ?? childText(of: target)
        var description = roleName
        if let name { description += " “\(trimmed(name, to: 80))”" }
        if role == "AXLink", let url = text(target, kAXURLAttribute), url.hasPrefix("http") {
            description += " (\(trimmed(url, to: 200)))"
        }
        // "group" or the whole page says nothing about what was clicked.
        guard role != "AXWebArea", name != nil || roleNames[role] != nil else { return nil }
        return (description, app)
    }

    /// The words a control shows or is announced by. Never the contents of
    /// a password box, nor what was typed into a text box.
    private static func label(of element: AXUIElement) -> String? {
        let role = text(element, kAXRoleAttribute) ?? ""
        let subrole = text(element, kAXSubroleAttribute) ?? ""
        var keys = [kAXTitleAttribute, kAXDescriptionAttribute]
        let typedInto: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"]
        if typedInto.contains(role) || subrole == kAXSecureTextFieldSubrole {
            keys.append(kAXPlaceholderValueAttribute)
        } else {
            keys.append(kAXValueAttribute)
        }
        keys.append(kAXHelpAttribute)
        for key in keys {
            if let value = text(element, key)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        if let titled = self.element(element, kAXTitleUIElementAttribute),
           let value = text(titled, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty {
            return value
        }
        return nil
    }

    /// A button in a web page or Electron app often names itself only through
    /// the text inside it.
    private static func childText(of element: AXUIElement) -> String? {
        var queue: [(AXUIElement, Int)] = [(element, 0)]
        var visited = 0
        while !queue.isEmpty, visited < 30 {
            let (node, depth) = queue.removeFirst()
            visited += 1
            if depth > 0, text(node, kAXRoleAttribute) == kAXStaticTextRole,
               let value = text(node, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                return value
            }
            guard depth < 3, let children = elements(node, kAXChildrenAttribute) else { continue }
            queue += children.map { ($0, depth + 1) }
        }
        return nil
    }

    // MARK: - Reading

    static func trimmed(_ value: String, to length: Int) -> String {
        let flat = value.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return flat.count > length ? String(flat.prefix(length - 1)) + "…" : flat
    }

    static func text(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let value else {
            return nil
        }
        if let string = value as? String { return string }
        if let url = value as? URL { return url.absoluteString }
        return nil
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let found = value as! AXUIElement
        AXUIElementSetMessagingTimeout(found, 0.3)
        return found
    }

    static func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let list = value as? [AXUIElement] else { return nil }
        list.forEach { AXUIElementSetMessagingTimeout($0, 0.3) }
        return list
    }
}
