// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Carbon.HIToolbox
import SwiftUI
import UniformTypeIdentifiers

/// A floating pad for short-lived text: meeting notes, numbers, fragments on
/// their way somewhere else. Summoned from the panel, the quick panel or a
/// global shortcut, it saves every edit by itself in a small tabbed document, so
/// nothing runs at rest and edits remain available between openings. It steps
/// aside on a click outside, and an option keeps it floating over other apps
/// instead.
final class ScratchpadService: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = ScratchpadService()

    @Published private(set) var shortcutRegistrationFailed = false
    @Published private(set) var isPinned = false
    @Published private(set) var isPreviewing = false
    /// Not a preference: the row is a thing you reach for while writing, not a
    /// choice about the pad, so every opening starts without it and one click
    /// brings it back. Held here rather than in either view so both pads agree
    /// while the pad is up.
    @Published private(set) var marksExpanded = false
    /// The floating pad's sidebar listing every pad on its left, beside the
    /// text (the sidebar button, Command-S). Stays as left between openings
    /// while the app runs. The island keeps its own pad picker.
    @Published private(set) var isBrowsing = false
    /// The text column's width, held while the window slides the sidebar
    /// in or out, so the text never reflows mid-animation.
    @Published private(set) var pinnedTextWidth: CGFloat?
    private var sidebarAnimating = false
    @Published var browseQuery = "" {
        didSet { keepBrowseSelectionVisible() }
    }
    @Published private(set) var browseSelection: UUID?
    @Published private(set) var pads: [ScratchpadPad] = []
    @Published private(set) var selectedPadID: UUID?
    /// Text the pads lost (pads closed or emptied, pictures deleted, big
    /// cuts) in the last 30 days, newest first; the ⌘ menu puts it back.
    @Published private(set) var recentlyDeleted: [ScratchpadDeletedText] = []
    private var hasLoadedDeleted = false
    /// Every Recently Deleted entry this run has seen, so entries an AI tool
    /// added on disk are picked up and ones restored here stay gone.
    private var knownDeletedIDs = Set<UUID>()
    /// Both pads show this in place until a write succeeds again.
    @Published private(set) var saveFailed = false
    /// Bumped when Command-W asks the view to close the selected tab
    /// (so confirmation stays in SwiftUI).
    @Published private(set) var keyboardCloseSelectedPadSerial = 0
    @Published var text = "" {
        didSet {
            guard hasLoaded, !isReplacingText, var document else { return }
            if ScratchpadRecovery.shouldKeep(old: oldValue, new: text) {
                keepDeleted(oldValue, name: selectedPadName)
            }
            document.updateSelectedText(text, modifiedAt: Date())
            self.document = document
            pads = document.pads
            scheduleSave()
        }
    }

    private let hotkey = QuickToolHotkey(id: 18)
    private var panel: NSPanel?
    private var buttonInset: WindowButtonInset?
    private var keyMonitor: Any?
    private var localClickMonitor: Any?
    private var swipeMonitor: Any?
    /// Sideways finger travel in the current two-finger scroll, and whether
    /// it already switched pads.
    private var swipeTravel = CGSize.zero
    private var swipeFired = false
    private var outsideClickMonitor: Any?
    private weak var textView: NSTextView?
    private var pendingSave: DispatchWorkItem?
    private var document: ScratchpadDocument?
    private var store = ScratchpadStore(directoryURL: PrivateFileStore.containerURL,
                                        defaults: .standard)
    private var hasLoaded = false
    private var isReplacingText = false
    /// Watches the notes folder once they are loaded, so an external edit
    /// (`Vorssaint scratchpad`) shows up in the open pad straight away.
    private var diskWatch: DispatchSourceFileSystemObject?
    private var pendingDiskCheck: DispatchWorkItem?
    private(set) var modalInteractionActive = false
    /// Where each pad was left (caret and scroll), by pad id, kept across
    /// restarts, so a pad opens where it was closed or switched away from.
    private lazy var positions = ScratchpadPosition.decoded(
        UserDefaults.standard.data(forKey: DefaultsKey.scratchpadPadPositions))
    /// The pad whose caret and scroll the text view holds as they were left
    /// there. Nil while the pad is away (hidden) or its text is still on the
    /// way into the view, when the view's caret says nothing about the pad.
    private var livePositionPad: UUID?

    private override init() {
        super.init()
        hotkey.onPress = { [weak self] in self?.toggle() }
    }

    func syncWithPreferences() {
        let available = AppFeature.scratchpad.isAvailable
        let enabled = available
            && UserDefaults.standard.bool(forKey: DefaultsKey.scratchpadShortcutEnabled)
        let shortcut = GlobalShortcut.saved(for: DefaultsKey.scratchpadShortcut,
                                            fallback: .scratchpadDefault)
        shortcutRegistrationFailed = !hotkey.sync(enabled: enabled, shortcut: shortcut,
                                                  storageKey: DefaultsKey.scratchpadShortcut)
        if !available {
            hide()
            // Uninstalled in the hub: nothing stays resident.
            panel = nil
            stopWatchingDisk()
        }
    }

    func suspend() {
        hotkey.unregister()
        hide()
    }

    var isVisible: Bool {
        panel?.isVisible == true
    }

    /// The shortcut is a strict toggle: a visible pad closes, focused or not
    /// (Marcus: pressing it on a pad that lost focus should close it, not
    /// bring it back into focus).
    func toggle() {
        guard !modalInteractionActive else { return }
        if NotchService.shared.showScratchpad(toggle: true) {
            if isVisible { hide() }
            return
        }
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    /// The island's own open action passes false: it moves the document out
    /// to the floating pad instead of routing it back into the island.
    func show(allowsIsland: Bool = true) {
        guard AppFeature.scratchpad.isAvailable, !modalInteractionActive else { return }
        if allowsIsland, NotchService.shared.showScratchpad() {
            if isVisible { hide() }
            return
        }
        if isVisible {
            focusText(requiresKeyWindow: false)
            return
        }
        isPreviewing = false
        marksExpanded = false
        browseQuery = ""
        isPinned = !closesOnClickOutside
        guard loadApplyingRetention() else {
            QuickToolHUD.show(
                icon: "exclamationmark.triangle",
                message: FeatureStrings.scratchpad(L10n.shared.language).loadFailed)
            return
        }
        let panel = ensurePanel()
        installMonitors(for: panel)
        // The pad keeps the spot and size the user gave it while the app
        // runs; it only re-centers when that spot is no longer on any screen.
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame) }) {
            center(panel)
        }
        // Straight up, no fade (Marcus asked for the animation to go).
        panel.alphaValue = 1
        browseSelection = selectedPadID
        buttonInset?.apply()
        panel.orderFrontRegardless()
        syncTouchWatch()
        focusText(requiresKeyWindow: false)
    }

    /// The island edits the same document in place: load it (or the current
    /// copy) without showing the floating pad, and commit when it leaves.
    func loadForEmbedding() -> Bool {
        guard AppFeature.scratchpad.isAvailable else { return false }
        marksExpanded = false
        return loadApplyingRetention()
    }

    /// The inline warning leaves with the pad or the island, so a final
    /// write that fails on the way out falls back to the HUD.
    func commitEdits() {
        flushSave()
        if saveFailed {
            QuickToolHUD.show(
                icon: "exclamationmark.triangle",
                message: FeatureStrings.scratchpad(L10n.shared.language).saveFailed)
        }
    }

    func hide() {
        guard panel != nil else { return }
        rememberPosition()
        livePositionPad = nil
        commitEdits()
        removeMonitors()
        ScratchpadTouchWatch.stop()
        panel?.orderOut(nil)
        isPinned = false
        isPreviewing = false
        browseQuery = ""
        modalInteractionActive = false
    }

    // MARK: - Document

    @discardableResult
    private func loadApplyingRetention() -> Bool {
        if hasLoaded, let document, document != store.lastSavedDocument {
            flushSave()
            return true
        }
        let defaults = UserDefaults.standard
        let defaultName = FeatureStrings.scratchpad(L10n.shared.language).pageTitle
        let retention = ScratchpadRetention.sanitized(
            defaults.string(forKey: DefaultsKey.scratchpadRetention))
        do {
            let loaded = try store.load(defaultName: defaultName, retention: retention, now: Date())
            apply(loaded)
            loadDeleted()
            // Pictures no pad has used for 30 days.
            ScratchpadImageStore.shared.removePictures(notIn: loaded.pads.map(\.text))
            hasLoaded = true
            watchDisk()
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
        // The write folded in an AI tool's edit: show what is on disk now.
        if save(document), let saved = store.lastSavedDocument, saved != document {
            applyFromDisk(saved)
        }
    }

    /// A failed write keeps the edits in memory and retries on the next change.
    /// Text an outside edit had put where the app's own edit won goes to
    /// Recently Deleted.
    private func save(_ next: ScratchpadDocument) -> Bool {
        saveFailed = !store.save(next)
        for pad in store.takeMergeOverwrote()
        where !pad.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            keepDeleted(pad.text, name: pad.name)
        }
        return !saveFailed
    }

    // MARK: - Edits from AI tools

    private func watchDisk() {
        guard diskWatch == nil, let directory = PrivateFileStore.containerURL else { return }
        let descriptor = open(directory.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                                                               eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in self?.scheduleDiskCheck() }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        diskWatch = source
    }

    private func stopWatchingDisk() {
        pendingDiskCheck?.cancel()
        pendingDiskCheck = nil
        diskWatch?.cancel()
        diskWatch = nil
    }

    private func scheduleDiskCheck() {
        pendingDiskCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.diskChanged() }
        pendingDiskCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// Something in the notes folder changed. The app's own writes match
    /// what it last saved and do nothing; an AI tool's edit is merged with
    /// unsaved typing, or else taken as it is.
    private func diskChanged() {
        guard hasLoaded, let document else { return }
        mergeDeletedFromDisk()
        if document != store.lastSavedDocument {
            flushSave()
        } else if let disk = store.reloadIfChangedOnDisk() {
            let defaultName = FeatureStrings.scratchpad(L10n.shared.language).pageTitle
            applyFromDisk(disk.sanitized(defaultName: defaultName))
        }
    }

    /// Shows a document that came from disk without moving focus. A change
    /// to the open pad goes through its text view as one undoable edit, so
    /// Command-Z takes an AI tool's edit back and the caret stays put.
    private func applyFromDisk(_ next: ScratchpadDocument) {
        let newText = next.pads.first(where: { $0.id == next.selectedID })?.text ?? ""
        let samePad = next.selectedID == selectedPadID
        if !samePad { rememberPosition() }
        document = next
        pads = next.pads
        if !samePad {
            livePositionPad = nil
            selectedPadID = next.selectedID
            browseSelection = next.selectedID
        }
        guard newText != text else { return }
        if samePad, panel?.isVisible == true,
           let textView = textView.flatMap({ $0.window === panel ? $0 : nil }),
           textView.string == text, !textView.hasMarkedText(),
           let edit = ScratchpadSync.changedRange(from: textView.string, to: newText) {
            // Its own undo group: this arrives from a file event, not a key
            // press, so nothing else would close the group around it.
            let undoManager = textView.undoManager
            textView.breakUndoCoalescing()
            undoManager?.beginUndoGrouping()
            if textView.shouldChangeText(in: edit.range, replacementString: edit.replacement) {
                textView.replaceCharacters(in: edit.range, with: edit.replacement)
                textView.didChangeText()
            }
            undoManager?.endUndoGrouping()
            textView.breakUndoCoalescing()
            // AppKit closes the run loop's undo group only after an event;
            // without one the next keystroke would join this undo step.
            if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                              timestamp: 0, windowNumber: 0, context: nil,
                                              subtype: 0, data1: 0, data2: 0) {
                NSApp.postEvent(event, atStart: false)
            }
            if text == newText { return }
        }
        isReplacingText = true
        text = newText
        isReplacingText = false
        if text.isEmpty { isPreviewing = false }
        if !samePad, panel?.isVisible == true { DispatchQueue.main.async { [weak self] in self?.restorePosition() } }
    }

    private func apply(_ document: ScratchpadDocument, focus: Bool = false) {
        if document.selectedID != selectedPadID {
            rememberPosition()
            livePositionPad = nil
        }
        self.document = document
        pads = document.pads
        selectedPadID = document.selectedID
        browseSelection = document.selectedID
        let selectedText = document.pads.first(where: { $0.id == document.selectedID })?.text ?? ""
        isReplacingText = true
        text = selectedText
        isReplacingText = false
        if text.isEmpty { isPreviewing = false }
        if focus { focusText() }
    }

    var canClosePad: Bool { pads.count > 1 }
    var selectedPadName: String {
        pads.first(where: { $0.id == selectedPadID })?.name
            ?? FeatureStrings.scratchpad(L10n.shared.language).pageTitle
    }

    func createPad(defaultName: String) {
        guard let next = document?.addingPad(defaultName: defaultName), save(next) else { return }
        apply(store.lastSavedDocument ?? next, focus: true)
    }

    func selectPad(_ id: UUID) {
        guard id != selectedPadID, let document, let next = document.selecting(id), save(next) else { return }
        apply(store.lastSavedDocument ?? next, focus: true)
    }

    func renamePad(_ id: UUID, to name: String) {
        guard let document, let next = document.renaming(id, to: name), save(next) else { return }
        apply(store.lastSavedDocument ?? next, focus: id == selectedPadID)
    }

    /// Pins a pad to the top of the sidebar, or unpins it.
    func togglePadPin(_ id: UUID) {
        guard let document, let next = document.togglingPin(id), save(next) else { return }
        apply(store.lastSavedDocument ?? next)
    }

    @discardableResult
    func closePad(_ id: UUID) -> Bool {
        guard let document, let next = document.removing(id), save(next) else { return false }
        if let pad = document.pads.first(where: { $0.id == id }),
           !pad.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            keepDeleted(pad.text, name: pad.name)
        }
        apply(store.lastSavedDocument ?? next, focus: true)
        return true
    }

    // MARK: - Recently deleted

    private var deletedURL: URL? {
        PrivateFileStore.containerURL?.appendingPathComponent("Scratchpad Deleted.json")
    }

    private func loadDeleted() {
        guard !hasLoadedDeleted else {
            recentlyDeleted = ScratchpadRecovery.pruned(recentlyDeleted, now: Date())
            return
        }
        hasLoadedDeleted = true
        let stored = deletedURL.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([ScratchpadDeletedText].self, from: $0) } ?? []
        knownDeletedIDs.formUnion(stored.map(\.id))
        recentlyDeleted = ScratchpadRecovery.pruned(stored, now: Date())
        if recentlyDeleted != stored { saveDeleted() }
    }

    /// Entries an AI tool kept on disk (text it replaced or deleted) that
    /// this run has not seen yet.
    private func mergeDeletedFromDisk() {
        guard hasLoadedDeleted, let directory = PrivateFileStore.containerURL else { return }
        let fresh = ScratchpadSync.readDeleted(in: directory).filter { !knownDeletedIDs.contains($0.id) }
        guard !fresh.isEmpty else { return }
        knownDeletedIDs.formUnion(fresh.map(\.id))
        let texts = Set(recentlyDeleted.map(\.text))
        recentlyDeleted = ScratchpadRecovery.pruned(
            recentlyDeleted + fresh.filter { !texts.contains($0.text) }, now: Date())
    }

    private func saveDeleted() {
        guard let directory = PrivateFileStore.containerURL,
              PrivateFileStore.createDirectory(at: directory) else { return }
        ScratchpadSync.withLock(in: directory) {
            mergeDeletedFromDisk()
            ScratchpadSync.writeDeleted(recentlyDeleted, in: directory)
        }
    }

    private func keepDeleted(_ text: String, name: String) {
        let entry = ScratchpadDeletedText(id: UUID(), name: name, text: text, deletedAt: Date())
        knownDeletedIDs.insert(entry.id)
        recentlyDeleted = ScratchpadRecovery.adding(entry, to: recentlyDeleted, now: Date())
        saveDeleted()
    }

    /// Puts deleted text back as a pad of its own.
    func restoreDeleted(_ id: UUID) {
        guard let entry = recentlyDeleted.first(where: { $0.id == id }), let document else { return }
        let defaultName = FeatureStrings.scratchpad(L10n.shared.language).pageTitle
        let next = document.restoring(entry, defaultName: defaultName, now: Date())
        guard save(next) else { return }
        apply(store.lastSavedDocument ?? next, focus: true)
        recentlyDeleted.removeAll { $0.id == id }
        saveDeleted()
    }

    func setModalInteractionActive(_ active: Bool) {
        modalInteractionActive = active
    }

    /// Settings export asks for a current document only when the user invokes
    /// it; normal app launch still performs no scratchpad content read.
    func prepareForSettingsBackup() {
        if hasLoaded { flushSave() } else { loadApplyingRetention() }
    }

    /// Import intentionally replaces settings. Drop the in-memory document so
    /// the termination flush cannot overwrite the restored backup on the way out.
    func prepareForSettingsRestore() {
        pendingSave?.cancel()
        pendingSave = nil
        hasLoaded = false
        document = nil
        store = ScratchpadStore(directoryURL: PrivateFileStore.containerURL, defaults: .standard)
    }

    // MARK: - Actions

    func copyAll() {
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.declareVorssaintSource()
        pasteboard.setString(text, forType: .string)
    }

    /// Clearing goes through the text view when it is up, so one Cmd+Z brings
    /// everything back while the pad stays open. The island passes its own
    /// editor for the same undo there.
    func clear(through editor: NSTextView? = nil) {
        guard !text.isEmpty else { return }
        if let textView = editor ?? textView.flatMap({ $0.window === panel ? $0 : nil }) {
            // A live input-method composition holds a marked range into the
            // storage; replacing the whole text underneath it leaves that
            // range pointing at nothing. Commit it first.
            if textView.hasMarkedText() { textView.unmarkText() }
            let full = NSRange(location: 0, length: (textView.string as NSString).length)
            if textView.shouldChangeText(in: full, replacementString: "") {
                textView.replaceCharacters(in: full, with: "")
                textView.didChangeText()
            }
        } else {
            text = ""
        }
        if isPreviewing {
            isPreviewing = false
            focusText()
        }
        flushSave()
    }

    /// A checkbox clicked in the formatted reading flips its box through the
    /// text view when it is up, so the click is one edit that Cmd+Z takes
    /// back and the history typed before it stays. The island passes its own
    /// editor for the same undo there.
    func toggleTask(box: Int, through editor: NSTextView? = nil) {
        if let textView = editor ?? textView.flatMap({ $0.window === panel ? $0 : nil }) {
            // A live input-method composition holds a marked range into the
            // storage; editing around it leaves that range pointing at nothing.
            if textView.hasMarkedText() { textView.unmarkText() }
            guard let edit = ScratchpadSupport.taskToggleEdit(box: box, in: textView.string) else { return }
            // Its own undo step, never folded into the typing before it.
            textView.breakUndoCoalescing()
            guard textView.shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return }
            textView.replaceCharacters(in: edit.range, with: edit.replacement)
            textView.didChangeText()
        } else {
            guard let edit = ScratchpadSupport.taskToggleEdit(box: box, in: text) else { return }
            text = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        }
        flushSave()
    }

    /// The toolbar types the Markdown the user would have typed, through the
    /// text view so one Cmd+Z takes the whole mark back. The island passes its
    /// own editor for the same undo there.
    func apply(_ mark: ScratchpadMark, through editor: NSTextView? = nil) {
        guard !isPreviewing else { return }
        guard let textView = editor ?? textView.flatMap({ $0.window === panel ? $0 : nil }) else { return }
        // A live input-method composition holds a marked range into the
        // storage; editing around it leaves that range pointing at nothing.
        if textView.hasMarkedText() { textView.unmarkText() }
        // Clicking a button takes first responder away from the editor, and a
        // selection set on a view that is not first responder does not show.
        textView.window?.makeFirstResponder(textView)
        let edit = ScratchpadSupport.edit(applying: mark,
                                          to: textView.string,
                                          selection: textView.selectedRange())
        guard (textView.string as NSString).substring(with: edit.range) != edit.replacement else { return }
        guard textView.shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return }
        textView.replaceCharacters(in: edit.range, with: edit.replacement)
        textView.didChangeText()
        textView.setSelectedRange(edit.selection)
        textView.scrollRangeToVisible(edit.selection)
        flushSave()
    }

    func toggleMarks() {
        marksExpanded.toggle()
    }

    /// Picks picture files and puts them at the caret, like a paste.
    func chooseImages() {
        guard let panel, panel.isVisible, !modalInteractionActive else { return }
        isPreviewing = false
        modalInteractionActive = true
        let open = NSOpenPanel()
        open.allowedContentTypes = [.image]
        open.allowsMultipleSelection = true
        open.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self] in
            let response = open.runModal()
            self?.modalInteractionActive = false
            guard let self, panel.isVisible else { return }
            panel.makeKey()
            guard response == .OK,
                  let markdown = ScratchpadImageStore.shared.markdown(forFiles: open.urls),
                  let textView = self.textView as? PlainTextEditor.PictureTextView, textView.window === panel
            else { return }
            panel.makeFirstResponder(textView)
            textView.insertPictures(markdown)
        }
    }

    // MARK: - Browse

    var browseResults: [ScratchpadPad] {
        ScratchpadSupport.browseResults(pads, query: browseQuery,
                                        defaultName: FeatureStrings.scratchpad(L10n.shared.language).pageTitle)
    }

    func toggleBrowse() {
        guard !sidebarAnimating else { return }
        isBrowsing ? endBrowsing() : beginBrowsing()
    }

    /// Opens the sidebar on the pad's left: the window grows that way by the
    /// sidebar's width, so the text keeps its place and size.
    func beginBrowsing() {
        guard isVisible, !isBrowsing, let panel else { return }
        browseQuery = ""
        browseSelection = selectedPadID
        pinnedTextWidth = panel.frame.width
        isBrowsing = true
        buttonInset?.apply()
        var frame = panel.frame
        frame.origin.x -= ScratchpadView.sidebarWidth
        frame.size.width += ScratchpadView.sidebarWidth
        // Kept on the screen: pushed right if it runs off the left edge.
        if let screen = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame, frame.minX < screen.minX {
            frame.origin.x = screen.minX
        }
        slideSidebar(to: frame) { [weak self] in
            self?.pinnedTextWidth = nil
            self?.buttonInset?.apply()
        }
    }

    func endBrowsing() {
        guard isBrowsing, let panel else { return }
        browseQuery = ""
        if panel.firstResponder !== textView { focusText() }
        let textWidth = max(panel.frame.width - ScratchpadView.sidebarWidth, 280)
        pinnedTextWidth = textWidth
        var frame = panel.frame
        frame.origin.x = frame.maxX - textWidth
        frame.size.width = textWidth
        slideSidebar(to: frame) { [weak self] in
            self?.isBrowsing = false
            self?.pinnedTextWidth = nil
            self?.buttonInset?.apply()
        }
    }

    /// The window grows or shrinks on its left edge while the text column
    /// keeps its width, so the sidebar slides in from (or out to) the left.
    private func slideSidebar(to frame: NSRect, completion: @escaping () -> Void) {
        guard let panel else { return }
        sidebarAnimating = true
        // The traffic lights follow the text column every frame of the slide.
        let follow = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in self?.buttonInset?.apply() }
        RunLoop.main.add(follow, forMode: .common)
        NSAnimationContext.runAnimationGroup({ context in
            // Quick, with a firm ease at both ends.
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.7, 0, 0.3, 1)
            context.allowsImplicitAnimation = true
            panel.animator().setFrame(frame, display: true)
        }, completionHandler: { [weak self] in
            follow.invalidate()
            panel.setFrame(frame, display: true)
            self?.sidebarAnimating = false
            completion()
        })
    }

    /// A click (or Return in the search field) opens the pad beside the
    /// sidebar and puts the caret in its text; the sidebar stays.
    func openFromBrowse(_ id: UUID? = nil) {
        guard let id = id ?? browseSelection else { return }
        if id != selectedPadID {
            selectPad(id)
        } else {
            focusText()
        }
    }

    /// The sidebar's search field holds the keyboard (not the text).
    private var sidebarHasKeyboard: Bool {
        guard isBrowsing, let panel else { return false }
        return (panel.firstResponder as? NSTextView)?.isFieldEditor == true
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

    /// The highlight stays on a pad the search still shows, else the first.
    private func keepBrowseSelectionVisible() {
        guard isBrowsing else { return }
        let results = browseResults
        if !results.contains(where: { $0.id == browseSelection }) { browseSelection = results.first?.id }
    }

    func togglePreview() {
        guard !text.isEmpty else { return }
        isPreviewing.toggle()
        if isPreviewing { marksExpanded = false }
        if isPreviewing {
            if let textView = textView, textView.window === panel { hideFindBar(in: textView) }
            panel?.makeFirstResponder(nil)
        } else {
            focusText()
        }
    }

    func togglePin() {
        guard isVisible else { return }
        isPinned.toggle()
    }

    func outsideClickPreferenceDidChange() {
        guard isVisible else { return }
        isPinned = !closesOnClickOutside
    }

    /// Activate for dialog input and return focus to the originating host.
    /// The island's dialog floats just above it: a sheet would move and
    /// reskin the borderless surface.
    func exportText(suggestedName: String, from window: NSWindow? = nil) {
        guard !text.isEmpty, !modalInteractionActive, let padID = selectedPadID,
              let sourceWindow = window ?? panel, sourceWindow.isVisible else { return }
        modalInteractionActive = true
        flushSave()
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.plainText]
        savePanel.canCreateDirectories = true
        savePanel.isExtensionHidden = false
        savePanel.nameFieldStringValue = suggestedName
        let complete: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            self?.modalInteractionActive = false
            if response == .OK, let url = savePanel.url {
                do {
                    // The island's dialog leaves the pad editable, so the file
                    // gets the pad as it is when the save is confirmed. A pad
                    // closed meanwhile is reported like any failed write.
                    guard let content = self?.document?.pads.first(where: { $0.id == padID })?.text else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    try content.write(to: url, atomically: true, encoding: .utf8)
                } catch {
                    // A read-only volume or a full disk used to end here in
                    // silence, with the save panel closed and nothing written.
                    QuickToolHUD.show(
                        icon: "exclamationmark.triangle",
                        message: FeatureStrings.scratchpad(L10n.shared.language).exportFailed)
                }
            }
            // Dismissal restores the previous key window after completion.
            DispatchQueue.main.async {
                if sourceWindow.isVisible { sourceWindow.makeKey() }
            }
        }
        if sourceWindow === NotchService.shared.presentationWindow {
            // modalInteractionActive keeps the island's working surface
            // while its independent dialog is up.
            savePanel.level = NSWindow.Level(rawValue: sourceWindow.level.rawValue + 1)
            // Like the sheet it replaces, it stays up while another app is active.
            savePanel.hidesOnDeactivate = false
            savePanel.begin(completionHandler: complete)
            NSApp.activate(ignoringOtherApps: true)
            // Activation alone can leave the nonactivating island holding focus.
            savePanel.makeKeyAndOrderFront(nil)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.async { complete(savePanel.runModal()) }
        }
    }

    // MARK: - Focus

    /// The editor registers itself while the pad's view is alive; the service
    /// only ever aims focus and the undoable clear at it.
    func registerTextView(_ view: NSTextView) {
        textView = view
    }

    /// The floating pad's text scroller, so its insets can follow Settings.
    var textScrollView: NSScrollView? { textView?.enclosingScrollView }

    var previewDocument: (text: String, editor: NSTextView?) { (text, textView) }

    /// Document actions keep focus in their host. Only an explicit show may
    /// bring the floating pad forward while the island or another app is key.
    private func focusText(requiresKeyWindow: Bool = true) {
        guard let panel, panel.isVisible, !requiresKeyWindow || panel.isKeyWindow else { return }
        panel.makeKey()
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible, panel.isKeyWindow,
                  let textView = self.textView else { return }
            panel.makeFirstResponder(textView)
            self.restorePosition()
        }
    }

    // MARK: - Where each pad was left

    /// Notes where the open pad's caret and scroll are, while the view holds
    /// them as they were left there.
    private func rememberPosition() {
        guard let padID = selectedPadID, livePositionPad == padID,
              let textView = textView.flatMap({ $0.window === panel ? $0 : nil }),
              textView.string == text, let position = Self.position(of: textView) else { return }
        positions[padID.uuidString] = position
        UserDefaults.standard.set(ScratchpadPosition.encoded(positions, keeping: pads.map(\.id)),
                                  forKey: DefaultsKey.scratchpadPadPositions)
    }

    /// Puts the caret and scroll back where the open pad was left: at once
    /// when the view already holds them, else from what was noted, else at
    /// the end of a pad never left before. Waits a moment for the pad's text
    /// to reach the view after a switch.
    private func restorePosition(attempt: Int = 0) {
        guard let padID = selectedPadID, livePositionPad != padID, panel?.isVisible == true,
              let textView = textView.flatMap({ $0.window === panel ? $0 : nil }),
              let scroll = textView.enclosingScrollView else { return }
        guard textView.string == text, scroll.contentView.bounds.width > 0, !textView.hasMarkedText() else {
            if attempt < 10 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in self?.restorePosition(attempt: attempt + 1) }
            }
            return
        }
        livePositionPad = padID
        let length = (textView.string as NSString).length
        guard let position = positions[padID.uuidString]?.clamped(toLength: length) else {
            let end = NSRange(location: length, length: 0)
            textView.setSelectedRange(end)
            textView.scrollRangeToVisible(end)
            return
        }
        Self.restore(position, in: textView)
    }

    /// The selection, and the row at the top of the view with how far into
    /// it the view starts.
    private static func position(of textView: NSTextView) -> ScratchpadPosition? {
        let selection = textView.selectedRange()
        guard selection.location != NSNotFound else { return nil }
        var top = 0
        var offset: CGFloat = 0
        if let scroll = textView.enclosingScrollView, let layout = textView.layoutManager,
           let container = textView.textContainer, layout.numberOfGlyphs > 0 {
            let y = scroll.contentView.bounds.minY + scroll.contentInsets.top - textView.textContainerOrigin.y
            if y > 0 {
                layout.ensureLayout(for: container)
                let glyph = layout.glyphIndex(for: NSPoint(x: 0, y: y), in: container)
                var row = NSRange()
                let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &row)
                top = layout.characterIndexForGlyph(at: row.location)
                offset = max(0, y - fragment.minY)
            }
        }
        return ScratchpadPosition(selection: selection.location, length: selection.length,
                                  top: top, topOffset: Double(offset))
    }

    private static func restore(_ position: ScratchpadPosition, in textView: NSTextView) {
        textView.setSelectedRange(NSRange(location: position.selection, length: position.length))
        guard let scroll = textView.enclosingScrollView, let layout = textView.layoutManager,
              let container = textView.textContainer else { return }
        (scroll as? PlainTextEditor.PastEndScrollView)?.fitCanvas()
        var y = -scroll.contentInsets.top
        let length = (textView.string as NSString).length
        if length > 0, position.top > 0 || position.topOffset > 0 {
            layout.ensureLayout(for: container)
            let glyph = layout.glyphIndexForCharacter(at: min(position.top, length - 1))
            let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            y = fragment.minY + CGFloat(position.topOffset) + textView.textContainerOrigin.y - scroll.contentInsets.top
        }
        let clip = scroll.contentView
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: y),
                                                        size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
    }

    // MARK: - Panel

    /// Borderless panels refuse key status by default; the pad needs it so
    /// typing and Esc work without activating the app.
    private final class KeyableScratchpadPanel: OverlayPanel {
        override var canBecomeKey: Bool { true }

        override func sendEvent(_ event: NSEvent) {
            DragSelectionWheel.sendEvent(event, in: self) { super.sendEvent(event) }
        }

        override func nextEvent(matching mask: NSEvent.EventTypeMask, until expiration: Date?,
                                inMode mode: RunLoop.Mode, dequeue deqFlag: Bool) -> NSEvent? {
            DragSelectionWheel.nextEvent(matching: mask, dequeue: deqFlag, in: self, next: {
                super.nextEvent(matching: $0, until: expiration, inMode: mode, dequeue: deqFlag)
            }, scroll: { ($0.window ?? self).sendEvent($0) })
        }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        // A titled window like Raycast's notes: the system's own traffic
        // lights (or none, Settings › Show window buttons) and edge resizing.
        // The actions sit in the footer, which is also the drag handle, so
        // the text gets the whole top. The view draws the rounded backdrop,
        // so the window is clear.
        let panel = KeyableScratchpadPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 380),
                                           styleMask: [.titled, .closable, .resizable,
                                                       .fullSizeContentView, .nonactivatingPanel],
                                           backing: .buffered,
                                           defer: false)
        panel.settingsFeature = .scratchpad
        panel.title = FeatureStrings.scratchpad(L10n.shared.language).pageTitle
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isReleasedWhenClosed = false
        // Dragging inside the pad must select text, never move the window;
        // the title bar is the handle.
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        // No fade or zoom when it opens or closes.
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentMinSize = NSSize(width: 280, height: 220)
        panel.minSize = NSSize(width: 280, height: 220)
        panel.delegate = self
        let host = NSHostingController(rootView: ScratchpadView())
        // No preferred-size tracking: the pad is user-resizable and the view
        // fills whatever frame the panel has.
        host.sizingOptions = []
        panel.contentViewController = host
        // Minimize and zoom stay grey, as on Raycast's notes; only close works.
        panel.standardWindowButton(.zoomButton)?.isEnabled = false
        applyWindowButtons(to: panel)
        // Assigning the content controller shrinks the window to the view's
        // minimum; restore the pad's starting size.
        panel.setContentSize(NSSize(width: 400, height: 380))
        // In from the 26pt corner, the close button on the text's left edge.
        // Centred 26pt from the top and level, sideways, with the footer's
        // sidebar button below (both 26pt from their edge).
        buttonInset = WindowButtonInset(window: panel, inset: ScratchpadView.textLeading,
                                        top: ScratchpadView.controlCentre - 7)
        // Over the text column, not the sidebar: the sidebar's share of the
        // width, which grows and shrinks with the window while it slides.
        buttonInset?.leadingOffset = { [weak self, weak panel] in
            guard let self, let panel, self.isBrowsing else { return 0 }
            let textWidth = self.pinnedTextWidth ?? panel.frame.width - ScratchpadView.sidebarWidth
            return max(panel.frame.width - textWidth, 0)
        }
        center(panel)
        self.panel = panel
        return panel
    }

    /// Settings › Show window buttons, read live so an open pad follows it.
    static var showsWindowButtons: Bool {
        UserDefaults.standard.object(forKey: DefaultsKey.scratchpadShowsWindowButtons) as? Bool ?? true
    }

    private func applyWindowButtons(to panel: NSPanel) {
        let hidden = !Self.showsWindowButtons
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(kind)?.isHidden = hidden
        }
    }

    func windowButtonsPreferenceDidChange() {
        guard let panel else { return }
        applyWindowButtons(to: panel)
    }

    /// Moves the pad from its footer, the handle now that the title bar
    /// holds nothing but the traffic lights.
    func dragWindow(with event: NSEvent) {
        panel?.performDrag(with: event)
    }

    /// ⌘+ and ⌘− step the pad's text size, ⌘0 puts it back.
    private func stepTextSize(_ characters: String?) -> Bool {
        let step: Double
        switch characters {
        case "+", "=": step = 1
        case "-": step = -1
        case "0": step = 0
        default: return false
        }
        let defaults = UserDefaults.standard
        let current = ScratchpadSupport.sanitizedTextSize(
            defaults.object(forKey: DefaultsKey.scratchpadTextSize) as? Double ?? ScratchpadSupport.defaultTextSize)
        let next = step == 0 ? ScratchpadSupport.defaultTextSize : ScratchpadSupport.sanitizedTextSize(current + step)
        defaults.set(next, forKey: DefaultsKey.scratchpadTextSize)
        return true
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        NSSize(width: max(280, frameSize.width), height: max(220, frameSize.height))
    }

    /// The red button puts the pad away like Esc; the window is reused.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        return false
    }

    private func center(_ panel: NSPanel) {
        let size = panel.frame.size
        let screen = NSScreen.pointerVisibleFrame
        let x = screen.midX - size.width / 2
        let y = screen.minY + (screen.height - size.height) * 0.58
        panel.setFrame(NSRect(x: max(screen.minX + 16, min(x, screen.maxX - size.width - 16)),
                              y: max(screen.minY + 16, min(y, screen.maxY - size.height - 16)),
                              width: size.width,
                              height: size.height),
                       display: true,
                       animate: false)
    }

    // MARK: - Monitors

    /// Esc always closes the pad, and so does a click anywhere outside it
    /// unless the user asked for a pad that stays put while working in other
    /// apps. The choice is read at click time, so flipping it in Settings
    /// takes effect on an open pad.
    private var closesOnClickOutside: Bool {
        UserDefaults.standard.bool(forKey: DefaultsKey.scratchpadCloseOnClickOutside)
    }

    /// The export dialog is a click outside the pad by geometry, so saving to
    /// a file must never be what closes it.
    private var dismissesOnOutsideClick: Bool {
        ScratchpadSupport.dismissesOnOutsideClick(isPinned: isPinned,
                                                  exportModalActive: modalInteractionActive)
    }

    private func performFocusedTabShortcut(_ action: ScratchpadFocusedShortcut.Action) {
        switch action {
        case .createPad:
            createPad(defaultName: FeatureStrings.scratchpad(L10n.shared.language).pageTitle)
        case .closeSelectedPad:
            keyboardCloseSelectedPadSerial += 1
        case .hidePad:
            hide()
        case .find:
            performFind(.showFindInterface)
        case .findNext:
            performFind(.nextMatch)
        case .findPrevious:
            performFind(.previousMatch)
        case .checklist:
            apply(.task)
        }
    }

    /// The text view runs the find itself; it only has to be told which of the
    /// finder's actions was asked for, and that arrives as a sender's tag.
    func performFind(_ action: NSTextFinder.Action, in editor: NSTextView? = nil) {
        guard let textView = editor ?? textView.flatMap({ $0.window === panel ? $0 : nil }) else { return }
        // Both hosts keep the editor at zero opacity while previewing. Finding
        // there would open a bar or select a match nobody can see, over a
        // source nobody is reading, so the pad comes back to the text first.
        let leftPreview = isPreviewing
        if isPreviewing {
            isPreviewing = false
        }
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        // Stepping through matches leaves the keyboard where it is, so
        // Command-G from the search field keeps typing in the field. Preview
        // took the keyboard from the text, so a step out of it gives it back.
        if action == .showFindInterface || leftPreview {
            textView.window?.makeFirstResponder(textView)
        }
        textView.performTextFinderAction(sender)
    }

    /// Both hosts draw the editor at zero opacity in preview, and its find bar
    /// with it, so the bar closes rather than keep a search nobody can see.
    func hideFindBar(in editor: NSTextView) {
        guard editor.enclosingScrollView?.isFindBarVisible == true else { return }
        let sender = NSMenuItem()
        sender.tag = NSTextFinder.Action.hideFindInterface.rawValue
        editor.performTextFinderAction(sender)
    }

    private func installMonitors(for panel: NSPanel) {
        removeMonitors()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak panel] event in
            guard let self, let panel, event.window === panel else { return event }
            if event.keyCode == UInt16(kVK_Escape) {
                // Mid-composition Esc belongs to the input method, not the pad.
                if let textView = self.textView, textView.hasMarkedText() {
                    return event
                }
                // The find bar puts itself away on Esc and hands the keyboard
                // back to the text; the pad hides on the next one.
                if PlainTextEditor.findBarHasKeyboard(in: panel) { return event }
                // The `/` commands go first, as a menu does.
                if (self.textView as? PlainTextEditor.PictureTextView)?.closeSlashMenu() == true { return nil }
                // Esc in the sidebar's search goes back to the text first.
                if self.sidebarHasKeyboard {
                    self.browseQuery = ""
                    self.focusText()
                    return nil
                }
                self.hide()
                return nil
            }
            guard !self.modalInteractionActive else { return event }
            let commandOnly = event.modifierFlags
                .intersection([.command, .option, .control]) == .command
            // The formatted reading takes the keyboard from the text, whose
            // own Command-Return then never fires: the pad answers it here,
            // or the reading could not be left.
            if self.isPreviewing, commandOnly, !event.modifierFlags.contains(.shift),
               [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)) {
                self.togglePreview()
                return nil
            }
            let shift = event.modifierFlags.contains(.shift)
            if commandOnly, !self.sidebarHasKeyboard, self.stepTextSize(event.charactersIgnoringModifiers) {
                return nil
            }
            if commandOnly, !shift, event.charactersIgnoringModifiers?.lowercased() == "s" {
                self.toggleBrowse()
                return nil
            }
            if self.sidebarHasKeyboard {
                let plain = event.modifierFlags.intersection([.command, .option, .control]).isEmpty
                switch Int(event.keyCode) {
                case kVK_DownArrow where plain:
                    self.moveBrowseSelection(by: 1)
                    return nil
                case kVK_UpArrow where plain:
                    self.moveBrowseSelection(by: -1)
                    return nil
                case kVK_Return, kVK_ANSI_KeypadEnter:
                    self.openFromBrowse()
                    return nil
                default:
                    break
                }
            }
            if let action = ScratchpadFocusedShortcut.action(
                charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                commandOnly: commandOnly,
                shift: shift,
                canClosePad: self.canClosePad
            ) {
                self.performFocusedTabShortcut(action)
                return nil
            }
            // At the tab limit Command-T still belongs to the pad, not the text.
            if commandOnly, !shift, event.charactersIgnoringModifiers?.lowercased() == "t" {
                return nil
            }
            return event
        }
        swipeMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self, weak panel] event in
            guard let self, let panel, event.window === panel else { return event }
            self.handleSwipe(event)
            return event
        }
        let mouseEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseEvents) { [weak self, weak panel] event in
            guard let self, let panel, panel.isVisible, self.dismissesOnOutsideClick else { return event }
            // The pad's own child windows (the `/` commands) are the pad.
            if event.window !== panel, event.window?.parent !== panel, !Self.mouseIsInside(panel) {
                self.hide()
            }
            return event
        }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseEvents) { [weak self, weak panel] event in
            guard let self, let panel, panel.isVisible, self.dismissesOnOutsideClick else { return }
            if event.windowNumber != panel.windowNumber, !Self.mouseIsInside(panel),
               // Every key on the Accessibility Keyboard is a click outside this
               // panel. Dismissing on those makes the panel impossible to type into.
               !AssistiveKeyboard.ownsCocoaPoint(NSEvent.mouseLocation) {
                self.hide()
            }
        }
    }

    /// Sideways trackpad swipes step through the pads, once per gesture.
    private func handleSwipe(_ event: NSEvent) {
        let mode = ScratchpadSwipe.sanitized(UserDefaults.standard.string(forKey: DefaultsKey.scratchpadSwipe))
        guard !modalInteractionActive, pads.count > 1 else { return }
        switch (mode, event.type) {
        case (.twoFingers, .scrollWheel):
            guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return }
            if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
                swipeTravel = .zero
                swipeFired = false
            }
            // Finger movement, whatever the natural scrolling setting.
            let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
            swipeTravel.width += event.scrollingDeltaX * sign
            swipeTravel.height += abs(event.scrollingDeltaY)
            if !swipeFired, abs(swipeTravel.width) >= ScratchpadSwipe.threshold,
               abs(swipeTravel.width) > swipeTravel.height * 2 {
                swipeFired = true
                stepPad(fingersRight: swipeTravel.width > 0)
            }
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                swipeTravel = .zero
                swipeFired = false
            }
        default:
            return
        }
    }

    /// Three fingers, read straight off the trackpad (`ScratchpadTouchWatch`)
    /// while the pad shows: NSTouch events never reached the editor, and with
    /// the system's three-finger swipe off there is no event of its own.
    /// Counts while the pad has the keyboard or the pointer is over it.
    fileprivate func threeFingerSwipe(fingersRight: Bool) {
        guard let panel, panel.isVisible, panel.isKeyWindow || Self.mouseIsInside(panel),
              !modalInteractionActive, pads.count > 1 else { return }
        stepPad(fingersRight: fingersRight)
    }

    private func syncTouchWatch() {
        let mode = ScratchpadSwipe.sanitized(UserDefaults.standard.string(forKey: DefaultsKey.scratchpadSwipe))
        if isVisible, mode == .threeFingers {
            ScratchpadTouchWatch.start { [weak self] right in self?.threeFingerSwipe(fingersRight: right) }
        } else {
            ScratchpadTouchWatch.stop()
        }
    }

    func swipePreferenceDidChange() {
        syncTouchWatch()
    }

    private func stepPad(fingersRight: Bool) {
        guard let current = pads.firstIndex(where: { $0.id == selectedPadID }),
              let target = ScratchpadSwipe.target(from: current, count: pads.count, fingersRight: fingersRight)
        else { return }
        selectPad(pads[target].id)
    }

    /// A click on the pad's own edge (its resize border) still belongs to it.
    private static func mouseIsInside(_ panel: NSPanel) -> Bool {
        panel.frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation)
    }

    private func removeMonitors() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let swipeMonitor {
            NSEvent.removeMonitor(swipeMonitor)
            self.swipeMonitor = nil
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
    }
}
