// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

/// The teleprompter: the scratchpad's floating window with scripts instead of
/// notes, and a prompt mode that scrolls the script at reading speed. Unlike
/// the scratchpad it stays up while other apps are used (a recorder, a call),
/// so only Esc, the shortcut or the close button put it away.
final class TeleprompterService: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = TeleprompterService()

    @Published private(set) var shortcutRegistrationFailed = false
    /// Prompt mode: the script large and scrolling instead of the editor.
    @Published private(set) var isPrompting = false
    @Published private(set) var isPlaying = false
    /// 3, 2, 1 before the scroll starts; nil when no count is running.
    @Published private(set) var countdown: Int?
    /// How far the prompt still has to scroll, for the time left.
    @Published private(set) var remainingPoints: Double = 0
    @Published private(set) var isBrowsing = false
    @Published var browseQuery = "" {
        didSet { keepBrowseSelectionVisible() }
    }
    @Published private(set) var browseSelection: UUID?
    /// The traffic lights and the footer show only while the pointer is over
    /// the window, as on the scratchpad.
    @Published private(set) var showsChrome = true
    @Published private(set) var pads: [ScratchpadPad] = []
    @Published private(set) var selectedPadID: UUID?
    @Published private(set) var saveFailed = false
    @Published private(set) var keyboardCloseSelectedPadSerial = 0
    @Published var text = "" {
        didSet {
            guard hasLoaded, !isReplacingText, var document else { return }
            document.updateSelectedText(text, modifiedAt: Date())
            self.document = document
            pads = document.pads
            scheduleSave()
        }
    }

    private let hotkey = QuickToolHotkey(id: 91)
    private var panel: NSPanel?
    private var buttonInset: WindowButtonInset?
    private var keyMonitor: Any?
    private var hoverTimer: Timer?
    private var countdownTimer: Timer?
    private weak var textView: NSTextView?
    private weak var prompter: TeleprompterScrollView?
    private var pendingSave: DispatchWorkItem?
    private var document: ScratchpadDocument?
    private var store = TeleprompterStore(directoryURL: PrivateFileStore.containerURL)
    private var hasLoaded = false
    private var isReplacingText = false
    private(set) var modalInteractionActive = false

    private var strings: TeleprompterStrings { FeatureStrings.teleprompter(L10n.shared.language) }

    private override init() {
        super.init()
        hotkey.onPress = { [weak self] in self?.toggle() }
    }

    func syncWithPreferences() {
        let available = AppFeature.teleprompter.isAvailable
        let enabled = available
            && UserDefaults.standard.bool(forKey: DefaultsKey.teleprompterShortcutEnabled)
        let shortcut = GlobalShortcut.saved(for: DefaultsKey.teleprompterShortcut,
                                            fallback: .teleprompterDefault)
        shortcutRegistrationFailed = !hotkey.sync(enabled: enabled, shortcut: shortcut,
                                                  storageKey: DefaultsKey.teleprompterShortcut)
        if !available {
            hide()
            panel = nil
        }
    }

    func suspend() {
        hotkey.unregister()
        hide()
    }

    var isVisible: Bool { panel?.isVisible == true }

    /// Visible but not key, the shortcut brings it forward instead of closing.
    func toggle() {
        guard !modalInteractionActive else { return }
        if isVisible, panel?.isKeyWindow == true {
            hide()
        } else {
            show()
        }
    }

    func show() {
        guard AppFeature.teleprompter.isAvailable, !modalInteractionActive else { return }
        if isVisible {
            panel?.makeKey()
            if !isPrompting { focusText() }
            return
        }
        isBrowsing = false
        browseQuery = ""
        guard load() else {
            QuickToolHUD.show(icon: "exclamationmark.triangle", message: strings.loadFailed)
            return
        }
        let panel = ensurePanel()
        installMonitors(for: panel)
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame) }) {
            placeUnderCamera(panel)
        }
        panel.alphaValue = 1
        setChromeVisible(Self.mouseIsInside(panel), animated: false)
        startHoverWatch()
        panel.orderFrontRegardless()
        panel.makeKey()
        if !isPrompting { focusText() }
    }

    func hide() {
        guard panel != nil else { return }
        pause()
        flushSave()
        if saveFailed {
            QuickToolHUD.show(icon: "exclamationmark.triangle", message: strings.saveFailed)
        }
        removeMonitors()
        hoverTimer?.invalidate()
        hoverTimer = nil
        panel?.orderOut(nil)
        isBrowsing = false
        browseQuery = ""
        modalInteractionActive = false
    }

    // MARK: - Document

    @discardableResult
    private func load() -> Bool {
        if hasLoaded, document != nil { return true }
        do {
            apply(try store.load(defaultName: strings.scriptName))
            hasLoaded = true
            return true
        } catch {
            hasLoaded = false
            return false
        }
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flushSave() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    private func flushSave() {
        pendingSave?.cancel()
        pendingSave = nil
        guard hasLoaded, let document else { return }
        _ = save(document)
    }

    private func save(_ next: ScratchpadDocument) -> Bool {
        saveFailed = !store.save(next)
        return !saveFailed
    }

    private func apply(_ document: ScratchpadDocument, focus: Bool = false) {
        self.document = document
        pads = document.pads
        selectedPadID = document.selectedID
        isReplacingText = true
        text = document.pads.first(where: { $0.id == document.selectedID })?.text ?? ""
        isReplacingText = false
        if text.isEmpty, isPrompting { stopPrompting() }
        if focus, !isBrowsing, !isPrompting { focusText() }
    }

    var canClosePad: Bool { pads.count > 1 }
    var selectedPadName: String {
        pads.first(where: { $0.id == selectedPadID })?.name ?? strings.scriptName
    }

    func createPad() {
        guard let next = document?.addingPad(defaultName: strings.scriptName), save(next) else { return }
        stopPrompting()
        apply(next, focus: true)
    }

    func selectPad(_ id: UUID) {
        guard id != selectedPadID, let document, let next = document.selecting(id), save(next) else { return }
        apply(next, focus: true)
    }

    func renamePad(_ id: UUID, to name: String) {
        guard let document, let next = document.renaming(id, to: name), save(next) else { return }
        apply(next)
    }

    @discardableResult
    func closePad(_ id: UUID) -> Bool {
        guard let document, let next = document.removing(id), save(next) else { return false }
        apply(next, focus: true)
        return true
    }

    func setModalInteractionActive(_ active: Bool) {
        modalInteractionActive = active
    }

    // MARK: - Actions

    func copyAll() {
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.declareVorssaintSource()
        pasteboard.setString(text, forType: .string)
    }

    /// Through the text view, so one Cmd+Z brings the script back.
    func clear() {
        guard !text.isEmpty else { return }
        stopPrompting()
        if let textView, textView.window === panel {
            if textView.hasMarkedText() { textView.unmarkText() }
            let full = NSRange(location: 0, length: (textView.string as NSString).length)
            if textView.shouldChangeText(in: full, replacementString: "") {
                textView.replaceCharacters(in: full, with: "")
                textView.didChangeText()
            }
        } else {
            text = ""
        }
        flushSave()
    }

    func exportText() {
        guard !text.isEmpty, !modalInteractionActive, let panel, panel.isVisible else { return }
        modalInteractionActive = true
        flushSave()
        let content = text
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.plainText]
        savePanel.canCreateDirectories = true
        savePanel.isExtensionHidden = false
        savePanel.nameFieldStringValue = ScratchpadSupport.exportFileName(title: selectedPadName, date: Date())
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self] in
            let response = savePanel.runModal()
            self?.modalInteractionActive = false
            if response == .OK, let url = savePanel.url {
                do {
                    try content.write(to: url, atomically: true, encoding: .utf8)
                } catch {
                    QuickToolHUD.show(icon: "exclamationmark.triangle",
                                      message: FeatureStrings.teleprompter(L10n.shared.language).exportFailed)
                }
            }
            if panel.isVisible { panel.makeKey() }
        }
    }

    // MARK: - Prompting

    /// Prompt mode with the scroll at the start, after the countdown if on.
    func startPrompting() {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        endBrowsing()
        flushSave()
        if let textView, textView.window === panel {
            Self.hideFindBar(in: textView)
        }
        isPrompting = true
        panel?.makeFirstResponder(nil)
        // The prompter view is made by this change; it starts at the top.
        DispatchQueue.main.async { [weak self] in
            self?.prompter?.scrollToStart()
            self?.play()
        }
    }

    func stopPrompting() {
        guard isPrompting else { return }
        pause()
        isPrompting = false
        focusText()
    }

    func togglePrompting() {
        isPrompting ? stopPrompting() : startPrompting()
    }

    func togglePlaying() {
        guard isPrompting else { startPrompting(); return }
        (isPlaying || countdown != nil) ? pause() : play()
    }

    func play() {
        guard isPrompting, !isPlaying, countdown == nil else { return }
        if prompter?.isAtEnd == true { prompter?.scrollToStart() }
        let counts = UserDefaults.standard.bool(forKey: DefaultsKey.teleprompterCountdown)
        guard counts else { isPlaying = true; return }
        countdown = TeleprompterSupport.countdownSeconds
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            guard let self, let current = self.countdown else { timer.invalidate(); return }
            if current <= 1 {
                timer.invalidate()
                self.countdownTimer = nil
                self.countdown = nil
                self.isPlaying = true
            } else {
                self.countdown = current - 1
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        countdownTimer = timer
    }

    func pause() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdown = nil
        isPlaying = false
    }

    func restart() {
        guard isPrompting else { return }
        prompter?.scrollToStart()
    }

    /// The prompter reports reaching the end of the script.
    func prompterDidReachEnd() {
        isPlaying = false
    }

    func prompterDidMove(remaining: Double) {
        if abs(remaining - remainingPoints) >= 1 || remaining == 0 { remainingPoints = remaining }
    }

    func registerPrompter(_ view: TeleprompterScrollView) {
        prompter = view
    }

    func stepSpeed(by delta: Double) {
        let defaults = UserDefaults.standard
        let current = defaults.double(forKey: DefaultsKey.teleprompterSpeed)
        defaults.set(TeleprompterSupport.sanitizedSpeed(current + delta), forKey: DefaultsKey.teleprompterSpeed)
    }

    private func stepEditTextSize(by delta: Double) {
        let defaults = UserDefaults.standard
        let current = defaults.double(forKey: DefaultsKey.teleprompterEditTextSize)
        let next = delta == 0 ? TeleprompterSupport.defaultEditTextSize : current + delta
        defaults.set(TeleprompterSupport.sanitizedEditTextSize(next), forKey: DefaultsKey.teleprompterEditTextSize)
    }

    private func stepTextSize(by delta: Double) {
        let defaults = UserDefaults.standard
        let current = defaults.double(forKey: DefaultsKey.teleprompterTextSize)
        let next = delta == 0 ? TeleprompterSupport.defaultTextSize : current + delta
        defaults.set(TeleprompterSupport.sanitizedTextSize(next), forKey: DefaultsKey.teleprompterTextSize)
    }

    func toggleDefault(_ key: String) {
        let defaults = UserDefaults.standard
        defaults.set(!defaults.bool(forKey: key), forKey: key)
    }

    // MARK: - Browse

    var browseResults: [ScratchpadPad] {
        ScratchpadSupport.browseResults(pads, query: browseQuery, defaultName: strings.scriptName)
    }

    func toggleBrowse() {
        isBrowsing ? endBrowsing() : beginBrowsing()
    }

    func beginBrowsing() {
        guard isVisible, !isBrowsing else { return }
        stopPrompting()
        if let textView, textView.window === panel { Self.hideFindBar(in: textView) }
        browseQuery = ""
        browseSelection = selectedPadID
        isBrowsing = true
        panel?.makeFirstResponder(nil)
    }

    func endBrowsing() {
        guard isBrowsing else { return }
        isBrowsing = false
        browseQuery = ""
    }

    func openFromBrowse(_ id: UUID? = nil) {
        guard let id = id ?? browseSelection else { return }
        endBrowsing()
        if id != selectedPadID { selectPad(id) }
    }

    func selectInBrowse(_ id: UUID) {
        browseSelection = id
    }

    func moveBrowseSelection(by offset: Int) {
        let results = browseResults
        guard !results.isEmpty else { return }
        let current = results.firstIndex(where: { $0.id == browseSelection })
        let next = current.map { min(max($0 + offset, 0), results.count - 1) } ?? (offset > 0 ? 0 : results.count - 1)
        browseSelection = results[next].id
    }

    private func keepBrowseSelectionVisible() {
        guard isBrowsing else { return }
        let results = browseResults
        if !results.contains(where: { $0.id == browseSelection }) { browseSelection = results.first?.id }
    }

    func focusTextAfterBrowsing() {
        focusText()
    }

    private static func hideFindBar(in editor: NSTextView) {
        guard editor.enclosingScrollView?.isFindBarVisible == true else { return }
        let sender = NSMenuItem()
        sender.tag = NSTextFinder.Action.hideFindInterface.rawValue
        editor.performTextFinderAction(sender)
    }

    // MARK: - Focus

    func registerTextView(_ view: NSTextView) {
        textView = view
    }

    var textScrollView: NSScrollView? { textView?.enclosingScrollView }

    private func focusText() {
        guard let panel, panel.isVisible else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible, !self.isPrompting, !self.isBrowsing,
                  let textView = self.textView else { return }
            panel.makeFirstResponder(textView)
        }
    }

    // MARK: - Panel

    private final class KeyableTeleprompterPanel: OverlayPanel {
        override var canBecomeKey: Bool { true }
    }

    static var showsWindowButtons: Bool {
        UserDefaults.standard.object(forKey: DefaultsKey.teleprompterShowsWindowButtons) as? Bool ?? true
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        // The scratchpad's window: titled and clear, its own traffic lights
        // (optional), edge resizing, the footer as the drag handle.
        let panel = KeyableTeleprompterPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 320),
                                             styleMask: [.titled, .closable, .resizable,
                                                         .fullSizeContentView, .nonactivatingPanel],
                                             backing: .buffered,
                                             defer: false)
        panel.settingsFeature = .teleprompter
        panel.title = strings.pageTitle
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentMinSize = NSSize(width: 360, height: 220)
        panel.minSize = NSSize(width: 360, height: 220)
        panel.delegate = self
        let host = NSHostingController(rootView: TeleprompterView())
        host.sizingOptions = []
        panel.contentViewController = host
        panel.standardWindowButton(.zoomButton)?.isEnabled = false
        applyWindowPreferences(to: panel)
        panel.setContentSize(NSSize(width: 560, height: 320))
        // In from the 26pt corner, the close button on the text's left edge.
        buttonInset = WindowButtonInset(window: panel, inset: TeleprompterView.textLeading)
        placeUnderCamera(panel)
        self.panel = panel
        return panel
    }

    private func applyWindowPreferences(to panel: NSPanel) {
        let hidden = !Self.showsWindowButtons
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(kind)?.isHidden = hidden
        }
        let hideFromCapture = UserDefaults.standard.bool(forKey: DefaultsKey.teleprompterHideFromCapture)
        panel.sharingType = hideFromCapture ? .none : .readOnly
    }

    func windowPreferencesDidChange() {
        guard let panel else { return }
        applyWindowPreferences(to: panel)
    }

    func dragWindow(with event: NSEvent) {
        panel?.performDrag(with: event)
    }

    /// Top centre of the pointer's screen, just under the menu bar, which on
    /// a laptop is right under the camera, so the eyes stay near the lens.
    private func placeUnderCamera(_ panel: NSPanel) {
        let size = panel.frame.size
        let screen = NSScreen.pointerVisibleFrame
        panel.setFrame(NSRect(x: screen.midX - size.width / 2,
                              y: screen.maxY - size.height - 8,
                              width: size.width,
                              height: size.height),
                       display: true,
                       animate: false)
    }

    private func startHoverWatch() {
        hoverTimer?.invalidate()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            if RunLoop.current.currentMode == .eventTracking, self.showsChrome { return }
            let inside = Self.mouseIsInside(panel)
            if inside != self.showsChrome { self.setChromeVisible(inside, animated: true) }
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    private func setChromeVisible(_ visible: Bool, animated: Bool) {
        showsChrome = visible
        guard let titleBar = panel?.standardWindowButton(.closeButton)?.superview else { return }
        let alpha: CGFloat = visible ? 1 : 0
        guard animated else { titleBar.alphaValue = alpha; return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            titleBar.animator().alphaValue = alpha
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        return false
    }

    private static func mouseIsInside(_ panel: NSPanel) -> Bool {
        panel.frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation)
    }

    // MARK: - Keyboard

    private func installMonitors(for panel: NSPanel) {
        removeMonitors()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak panel] event in
            guard let self, let panel, event.window === panel else { return event }
            return self.handleKey(event, in: panel) ? nil : event
        }
    }

    /// True when the key was the window's own.
    private func handleKey(_ event: NSEvent, in panel: NSPanel) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let commandOnly = flags == .command
        let plain = flags.isEmpty || flags == .shift
        let key = event.charactersIgnoringModifiers?.lowercased()

        if Int(event.keyCode) == kVK_Escape {
            if let textView, textView.hasMarkedText() { return false }
            if PlainTextEditor.findBarHasKeyboard(in: panel) { return false }
            if isBrowsing { endBrowsing(); return true }
            if isPrompting { stopPrompting(); return true }
            hide()
            return true
        }
        guard !modalInteractionActive else { return false }

        if commandOnly, key == "p" { toggleBrowse(); return true }
        if commandOnly, key == "t" {
            endBrowsing(); createPad()
            return true
        }
        if commandOnly, key == "w" {
            if canClosePad { keyboardCloseSelectedPadSerial += 1 } else { hide() }
            return true
        }
        if commandOnly, Int(event.keyCode) == kVK_Return {
            togglePrompting()
            return true
        }

        if isBrowsing {
            switch Int(event.keyCode) {
            case kVK_DownArrow where plain: moveBrowseSelection(by: 1); return true
            case kVK_UpArrow where plain: moveBrowseSelection(by: -1); return true
            case kVK_Return, kVK_ANSI_KeypadEnter: openFromBrowse(); return true
            default: return false
            }
        }

        // ⌘+ and ⌘− zoom the text in either mode, as on the scratchpad.
        if commandOnly, !isPrompting {
            switch key {
            case "+", "=": stepEditTextSize(by: 1); return true
            case "-": stepEditTextSize(by: -1); return true
            case "0": stepEditTextSize(by: 0); return true
            default: break
            }
        }

        guard isPrompting else { return false }
        if commandOnly {
            switch key {
            case "+", "=": stepTextSize(by: 2); return true
            case "-": stepTextSize(by: -2); return true
            case "0": stepTextSize(by: 0); return true
            default: break
            }
            if Int(event.keyCode) == kVK_UpArrow { restart(); return true }
        }
        guard plain else { return false }
        switch Int(event.keyCode) {
        case kVK_Space, kVK_Return, kVK_ANSI_KeypadEnter: togglePlaying(); return true
        case kVK_UpArrow: stepSpeed(by: TeleprompterSupport.speedStep); return true
        case kVK_DownArrow: stepSpeed(by: -TeleprompterSupport.speedStep); return true
        case kVK_LeftArrow: prompter?.jump(lines: -1); return true
        case kVK_RightArrow: prompter?.jump(lines: 1); return true
        case kVK_Home: restart(); return true
        case kVK_ANSI_E: stopPrompting(); return true
        case kVK_ANSI_M: toggleDefault(DefaultsKey.teleprompterMirror); return true
        default: return true // Nothing to type into while prompting.
        }
    }

    private func removeMonitors() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }
}
