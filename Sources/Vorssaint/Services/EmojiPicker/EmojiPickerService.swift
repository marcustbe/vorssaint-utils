// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A Raycast-style emoji grid on its own shortcut, with SF Symbols one Tab
/// away. The panel never activates Vorssaint, so the app being typed in
/// keeps focus and Return types the emoji (or the symbol's name) into it.
final class EmojiPickerService: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = EmojiPickerService()

    enum Mode: String { case emoji, symbols }

    @Published var query = "" { didSet { if query != oldValue { rebuild() } } }
    /// Remembered between showings: it opens where it was left.
    @Published var mode: Mode =
        Mode(rawValue: UserDefaults.standard.string(forKey: DefaultsKey.emojiPickerMode) ?? "") ?? .emoji {
        didSet {
            guard mode != oldValue else { return }
            UserDefaults.standard.set(mode.rawValue, forKey: DefaultsKey.emojiPickerMode)
            selections[oldValue] = selectedID
            showMode()
        }
    }
    @Published var symbolFill: SymbolPickerSupport.Fill =
        SymbolPickerSupport.Fill(rawValue: UserDefaults.standard.string(forKey: DefaultsKey.symbolPickerFill) ?? "")
            ?? .all {
        didSet {
            guard symbolFill != oldValue else { return }
            UserDefaults.standard.set(symbolFill.rawValue, forKey: DefaultsKey.symbolPickerFill)
            rebuild()
        }
    }
    @Published private(set) var rows: [EmojiPickerSupport.Row] = []
    @Published private(set) var symbolRows: [SymbolPickerSupport.Row] = []
    @Published var selectedID: String?
    /// Bumped when the keyboard moves the selection, so the grid scrolls to
    /// it; hover moves the selection without scrolling.
    @Published private(set) var keyboardMoveSerial = 0
    @Published private(set) var focusSerial = 0
    @Published private(set) var shortcutRegistrationFailed = false
    @Published var skinTone: CommandBarEmoji.SkinTone =
        CommandBarEmoji.SkinTone(rawValue: UserDefaults.standard.string(forKey: DefaultsKey.emojiPickerSkinTone) ?? "")
            ?? .none {
        didSet { UserDefaults.standard.set(skinTone.rawValue, forKey: DefaultsKey.emojiPickerSkinTone) }
    }
    /// Where the pointer was when hover last picked a cell. A grid scrolled
    /// by the keyboard under a resting pointer must not steal the selection.
    var lastHoverPointer: NSPoint = .zero

    private final class KeyablePanel: OverlayPanel {
        override var canBecomeKey: Bool { true }
    }

    private let hotkey = QuickToolHotkey(id: 90)
    private var panel: NSPanel?
    private var keyMonitor: Any?

    private override init() {
        super.init()
        hotkey.onPress = { [weak self] in self?.toggle() }
    }

    private var strings: EmojiPickerStrings { FeatureStrings.emojiPicker(L10n.shared.language) }

    private var recentsKey: String {
        mode == .emoji ? DefaultsKey.emojiPickerRecents : DefaultsKey.symbolPickerRecents
    }

    var recents: [String] {
        UserDefaults.standard.stringArray(forKey: recentsKey) ?? []
    }

    var selectedCell: EmojiPickerSupport.Cell? { Self.cell(selectedID, in: rows) }
    var selectedSymbol: SymbolPickerSupport.Cell? { Self.cell(selectedID, in: symbolRows) }

    private static func cell<C>(_ id: String?, in rows: [EmojiPickerSupport.GridRow<C>]) -> C? {
        guard let id else { return nil }
        for row in rows {
            if let cell = row.cells.first(where: { $0.id == id }) { return cell }
        }
        return nil
    }

    var hasSelection: Bool { mode == .emoji ? selectedCell != nil : selectedSymbol != nil }

    // MARK: - Lifecycle

    func syncWithPreferences() {
        let available = AppFeature.emojiPicker.isAvailable
        let enabled = available
            && UserDefaults.standard.bool(forKey: DefaultsKey.emojiPickerShortcutEnabled)
        let shortcut = GlobalShortcut.saved(for: DefaultsKey.emojiPickerShortcut,
                                            fallback: .emojiPickerDefault)
        shortcutRegistrationFailed = !hotkey.sync(enabled: enabled, shortcut: shortcut,
                                                  storageKey: DefaultsKey.emojiPickerShortcut)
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

    func toggle() {
        isVisible ? hide() : show()
    }

    func show() {
        guard AppFeature.emojiPicker.isAvailable else { return }
        if isVisible {
            focusSerial += 1
            return
        }
        query = ""
        rebuild()
        prepareOtherMode()
        lastHoverPointer = NSEvent.mouseLocation
        let panel = ensurePanel()
        position(panel)
        installMonitor(for: panel)
        panel.orderFrontRegardless()
        panel.makeKey()
        focusSerial += 1
    }

    func hide() {
        removeMonitor()
        panel?.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        // A click in another app or on the desktop closes it, like Raycast.
        hide()
    }

    // MARK: - Grid

    /// Both grids stay built and on screen (the hidden one invisible), so
    /// switching only swaps which shows. `built` says what each was built for.
    private var built: [Mode: String] = [:]
    private var selections: [Mode: String] = [:]

    private func recents(for target: Mode) -> [String] {
        UserDefaults.standard.stringArray(
            forKey: target == .emoji ? DefaultsKey.emojiPickerRecents : DefaultsKey.symbolPickerRecents) ?? []
    }

    private func buildKey(for target: Mode) -> String {
        query + "\u{1}" + (target == .symbols ? symbolFill.rawValue : "") + "\u{1}"
            + recents(for: target).joined(separator: "\u{1}")
    }

    private func build(_ target: Mode) {
        switch target {
        case .emoji:
            rows = EmojiPickerSupport.rows(query: query, category: nil, recents: recents(for: .emoji),
                                           resultsTitle: strings.results,
                                           recentsTitle: strings.recentlyUsed)
        case .symbols:
            symbolRows = SymbolPickerSupport.rows(query: query, recents: recents(for: .symbols), fill: symbolFill,
                                                  resultsTitle: strings.results,
                                                  recentsTitle: strings.recentlyUsed,
                                                  otherTitle: strings.otherSymbols)
        }
        built[target] = buildKey(for: target)
        selections[target] = nil
    }

    private var firstID: String? {
        mode == .emoji
            ? rows.first(where: { !$0.cells.isEmpty })?.cells.first?.id
            : symbolRows.first(where: { !$0.cells.isEmpty })?.cells.first?.id
    }

    private func rebuild() {
        build(mode)
        selectedID = firstID
        keyboardMoveSerial += 1
    }

    /// Shows the grid for the new mode: reused as it is when nothing it
    /// shows changed since it was built, with its selection kept.
    private func showMode() {
        guard built[mode] == buildKey(for: mode) else { return rebuild() }
        if let saved = selections[mode],
           mode == .emoji ? Self.cell(saved, in: rows) != nil : Self.cell(saved, in: symbolRows) != nil {
            selectedID = saved
        } else {
            selectedID = firstID
        }
    }

    /// Builds the hidden grid once the panel is up, so the first switch is
    /// instant too. The symbol catalogue loads off the main thread first.
    private func prepareOtherMode() {
        DispatchQueue.global(qos: .userInitiated).async {
            _ = SymbolPickerSupport.catalog
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, self.isVisible else { return }
                let other: Mode = self.mode == .emoji ? .symbols : .emoji
                if self.built[other] != self.buildKey(for: other) { self.build(other) }
            }
        }
    }

    func toggleMode() {
        mode = mode == .emoji ? .symbols : .emoji
        focusSerial += 1
    }

    func move(_ move: EmojiPickerSupport.Move) {
        selectedID = mode == .emoji
            ? EmojiPickerSupport.move(move, from: selectedID, in: rows)
            : EmojiPickerSupport.move(move, from: selectedID, in: symbolRows)
        keyboardMoveSerial += 1
    }

    func clearRecents() {
        UserDefaults.standard.removeObject(forKey: recentsKey)
        rebuild()
    }

    // MARK: - Actions

    /// Types the emoji into the app in front. Without Accessibility, or when
    /// Vorssaint itself is in front, it lands on the clipboard instead.
    func paste(_ cell: EmojiPickerSupport.Cell? = nil) {
        guard let cell = cell ?? selectedCell else { return }
        record(cell.emoji.character)
        type(cell.emoji.rendered(skinTone))
    }

    static let vectorPasteApps: Set<String> = ["com.figma.Desktop"]

    /// Whether Return drops symbols in as vectors: Figma is in front.
    var pastesVectors: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier.map(Self.vectorPasteApps.contains) ?? false
    }

    /// In Figma a symbol pastes as an SVG vector; anywhere else it types its
    /// name ("heart.fill"): SF Symbols have no characters that draw outside
    /// Apple's SF fonts.
    func paste(_ cell: SymbolPickerSupport.Cell) {
        record(cell.symbol.name)
        guard pastesVectors, let svg = SymbolOutline.svg(cell.symbol.name) else {
            type(cell.symbol.name)
            return
        }
        hide()
        guard AXIsProcessTrusted() else {
            copyToPasteboard(svg, shown: cell.symbol.name)
            return
        }
        TransientPaste.shared.paste(svg, didFail: { [weak self] in
            self?.copyToPasteboard(svg, shown: cell.symbol.name)
        })
    }

    /// Return and the footer's first action, in either mode.
    func pasteSelection() {
        if mode == .emoji {
            paste()
        } else if let cell = selectedSymbol {
            paste(cell)
        }
    }

    private func type(_ text: String) {
        hide()
        let frontIsSelf = NSWorkspace.shared.frontmostApplication?.processIdentifier
            == ProcessInfo.processInfo.processIdentifier
        guard AXIsProcessTrusted(), !frontIsSelf else {
            copyToPasteboard(text)
            return
        }
        CommandBarTyping.post(text: text, attempt: 0)
    }

    func copy(_ cell: EmojiPickerSupport.Cell? = nil) {
        guard let cell = cell ?? selectedCell else { return }
        record(cell.emoji.character)
        hide()
        copyToPasteboard(cell.emoji.rendered(skinTone))
    }

    /// The symbol itself, like the SF Symbols app's Copy Symbol: its SF Pro
    /// character, which pastes into text set in SF Pro. A symbol without a
    /// known character (about 7%, mostly newer than the font) copies as SVG.
    func copy(_ cell: SymbolPickerSupport.Cell) {
        guard let character = SymbolPickerSupport.characters[cell.symbol.name] else {
            return copySymbolSVG(cell)
        }
        record(cell.symbol.name)
        hide()
        copyToPasteboard(character, shown: cell.symbol.name)
    }

    func copySymbolName(_ cell: SymbolPickerSupport.Cell? = nil) {
        guard let cell = cell ?? selectedSymbol else { return }
        record(cell.symbol.name)
        hide()
        copyToPasteboard(cell.symbol.name)
    }

    func copySelection() {
        if mode == .emoji {
            copy()
        } else if let cell = selectedSymbol {
            copy(cell)
        }
    }

    /// The selected symbol as SVG markup, which Figma (and most vector
    /// apps) paste as an editable shape.
    func copySymbolSVG(_ cell: SymbolPickerSupport.Cell? = nil) {
        guard let cell = cell ?? selectedSymbol, let svg = SymbolOutline.svg(cell.symbol.name) else { return }
        record(cell.symbol.name)
        hide()
        copyToPasteboard(svg, shown: cell.symbol.name)
    }

    private func copyToPasteboard(_ text: String, shown: String? = nil) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        QuickToolHUD.show(icon: "doc.on.doc", message: "\(strings.copied) \(shown ?? text)")
    }

    private func record(_ item: String) {
        UserDefaults.standard.set(EmojiPickerSupport.recording(item, in: recents), forKey: recentsKey)
    }

    // MARK: - Panel

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: EmojiPickerView.size.width,
                                                     height: EmojiPickerView.size.height),
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered,
                                 defer: false)
        panel.settingsFeature = .emojiPicker
        panel.title = "Vorssaint"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.delegate = self
        panel.contentViewController = NSHostingController(rootView: EmojiPickerView())
        self.panel = panel
        return panel
    }

    /// Centred on the pointer's screen, a little above the middle, where the
    /// Command Bar opens too.
    private func position(_ panel: NSPanel) {
        let screen = NSScreen.pointerVisibleFrame
        let size = EmojiPickerView.size
        let top = screen.minY + screen.height * 0.72
        let y = max(screen.minY + 8, min(top, screen.maxY - 8) - size.height)
        panel.setFrame(NSRect(x: screen.midX - size.width / 2, y: y,
                              width: size.width, height: size.height),
                       display: false)
    }

    private func installMonitor(for panel: NSPanel) {
        removeMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak panel] event in
            guard let self, let panel, event.window === panel else { return event }
            // Let input methods finish composing before the keys mean moves.
            if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() { return event }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            switch Int(event.keyCode) {
            case kVK_Escape:
                if self.query.isEmpty { self.hide() } else { self.query = "" }
                return nil
            case kVK_Return, kVK_ANSI_KeypadEnter:
                self.pasteSelection()
                return nil
            case kVK_Tab where flags.isEmpty || flags == .shift:
                self.toggleMode()
                return nil
            case kVK_LeftArrow where flags.isEmpty: self.move(.left); return nil
            case kVK_RightArrow where flags.isEmpty: self.move(.right); return nil
            case kVK_UpArrow where flags.isEmpty: self.move(.up); return nil
            case kVK_DownArrow where flags.isEmpty: self.move(.down); return nil
            case kVK_ANSI_C where flags == .command:
                // Text picked in the search field copies as text.
                if let editor = panel.firstResponder as? NSTextView, editor.selectedRange().length > 0 {
                    return event
                }
                self.copySelection()
                return nil
            case kVK_ANSI_C where flags == [.command, .shift] && self.mode == .symbols:
                self.copySymbolName()
                return nil
            case kVK_ANSI_C where flags == [.command, .option] && self.mode == .symbols:
                self.copySymbolSVG()
                return nil
            case kVK_ANSI_W where flags == .command:
                self.hide()
                return nil
            default:
                return event
            }
        }
    }

    private func removeMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}
