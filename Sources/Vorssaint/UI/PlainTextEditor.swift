// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

/// An AppKit text view configured as a pure plain-text surface: no smart
/// quotes or dashes, no substitutions, no rich paste, with undo. SwiftUI's
/// editor cannot switch all of that off, and its TextEditor(text:selection:)
/// would cover the caret tracking below but needs macOS 15, a version past
/// this app's floor.
struct PlainTextEditor: NSViewRepresentable {
    /// Both shared with callers that overlay their own text on the editor,
    /// so a placeholder can be positioned from the same numbers as the
    /// first line rather than from literals that drift apart.
    /// `lineFragmentPadding` sits inside the inset and is set on the text
    /// container below rather than assumed, so this stays the source of
    /// the number instead of a copy of AppKit's default.
    static let defaultFontSize: CGFloat = 13
    static let lineFragmentPadding: CGFloat = 5

    /// The point size this editor draws at. Callers that overlay their own
    /// text pass the same number rather than the default, or the placeholder
    /// stops sitting on the first line as soon as the size is changed.
    var fontSize: CGFloat = PlainTextEditor.defaultFontSize

    /// Whether the keyboard is in a find bar's search field rather than in
    /// the text it searches, so Esc can put the search away before the pad.
    static func findBarHasKeyboard(in window: NSWindow?) -> Bool {
        guard let field = window?.firstResponder as? NSTextView, field.isFieldEditor,
              let control = field.delegate as? NSView else { return false }
        return sequence(first: control, next: \.superview).contains { view in
            guard let bar = (view as? NSScrollView)?.findBarView else { return false }
            return control.isDescendant(of: bar)
        }
    }

    @Binding var text: String
    /// Character offsets rather than String.Index: an index computed
    /// against one version of the text is undefined behavior to read back
    /// against another, and this binding outlives the edit that produced
    /// it. Offsets can simply be clamped by whoever reads them.
    var selectedRange: Binding<Range<Int>?>?
    /// Appearance is applied when the view is made, not on update, so
    /// these are configuration rather than state: a caller that derives
    /// one from something that changes will not see it re-applied.
    var textColor: NSColor?
    var textContainerInset: NSSize?
    /// Turns on AppKit's own find bar: the real Command-F, with its counter,
    /// its highlighting and Command-G, none of which is worth rewriting.
    var usesFindBar = false
    /// Typing the `]` of `- [` makes it `- [ ]`, the empty checkbox of a
    /// Markdown task list, so the box never needs its space typed.
    var completesTaskBoxes = false
    /// Shift-Return carries a list on: the next line opens with the same bullet,
    /// box or number. Off, it adds a line as Return does.
    var continuesLists = false
    /// Command-Return, which the caller takes for its own: the pad turns it into
    /// the formatted reading.
    var onCommandReturn: (() -> Void)?
    /// False while the editor sits under something else, as the pad's
    /// formatted reading covers it: it is then hidden, so its text cursor
    /// does not show over what is on top.
    var isActive = true
    /// Handed the text view once, for callers that need to reach it later.
    var onCreate: ((NSTextView) -> Void)?
    /// Pictures drawn in place of the Markdown that names them, and taken in
    /// from a paste or a drop. Off by default: the editor is plain text.
    var pictures: Pictures?
    /// Names whose text is showing, when one editor shows several texts in
    /// turn (the scratchpad's pads). Each name keeps its own undo history,
    /// so switching away and back still lets Command-Z take back what was
    /// done there. Nil: one history, cleared whenever the text is replaced.
    var undoKey: AnyHashable?

    struct Picture {
        var range: NSRange
        var image: NSImage
        /// The file name the chip shows while folded.
        var title: String
        var collapsed: Bool
        /// The Markdown that folds or unfolds it.
        var toggledMarkdown: String
    }

    struct Pictures {
        /// Each picture the text holds, by the range of its Markdown.
        var find: (NSString) -> [Picture]
        /// The Markdown for the pictures a paste or drop carries, or nil to
        /// take it as text.
        var importMarkdown: (NSPasteboard) -> String?
        /// Lets the text scroll past its end until only its last line is
        /// left, at the top. View geometry only, never blank lines.
        var scrollsPastEnd = false
        /// Draws task lines with real checkboxes, and lets a checklist fold
        /// to one chip named by its first item (or this, when it has none).
        var checklistTitle: String?
        /// What `/` at the start of a line offers.
        var slashCommands: [SlashCommand] = []
        /// Grey text on the empty first line, laid out as typed text is, so it
        /// starts exactly where the caret stands.
        var placeholder: String?
        /// Opens a picture (given by its Markdown) for drawing on; the
        /// callback swaps in the Markdown of the marked-up picture. Shows a
        /// pencil button on each open picture.
        var editPicture: ((_ markdown: String, _ replace: @escaping (String) -> Void) -> Void)?
    }

    init(text: Binding<String>,
         fontSize: CGFloat = PlainTextEditor.defaultFontSize,
         selectedRange: Binding<Range<Int>?>? = nil,
         textColor: NSColor? = nil,
         textContainerInset: NSSize? = nil,
         usesFindBar: Bool = false,
         completesTaskBoxes: Bool = false,
         continuesLists: Bool = false,
         onCommandReturn: (() -> Void)? = nil,
         isActive: Bool = true,
         onCreate: ((NSTextView) -> Void)? = nil,
         pictures: Pictures? = nil,
         undoKey: AnyHashable? = nil) {
        self._text = text
        self.fontSize = fontSize
        self.selectedRange = selectedRange
        self.textColor = textColor
        self.textContainerInset = textContainerInset
        self.usesFindBar = usesFindBar
        self.completesTaskBoxes = completesTaskBoxes
        self.continuesLists = continuesLists
        self.onCommandReturn = onCommandReturn
        self.isActive = isActive
        self.onCreate = onCreate
        self.pictures = pictures
        self.undoKey = undoKey
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = pictures.map(Self.pictureScrollView) ?? NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        guard let textView = scroll.documentView as? NSTextView else { return scroll }
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: fontSize)
        textView.textContainer?.lineFragmentPadding = Self.lineFragmentPadding
        textView.allowsUndo = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        if usesFindBar {
            textView.usesFindBar = true
            textView.isIncrementalSearchingEnabled = true
        }
        if let textColor {
            textView.textColor = textColor
        }
        if let textContainerInset {
            textView.textContainerInset = textContainerInset
        }
        context.coordinator.undoKey = undoKey
        textView.string = text
        // Delegate last: assigning .string posts a selection notification
        // synchronously, and makeNSView runs inside SwiftUI's update pass,
        // where writing state is undefined behavior.
        textView.delegate = context.coordinator
        context.coordinator.completesTaskBoxes = completesTaskBoxes
        context.coordinator.continuesLists = continuesLists
        context.coordinator.onCommandReturn = onCommandReturn
        context.coordinator.installLineMoveMonitor(for: textView)
        onCreate?(textView)
        return scroll
    }

    /// A tabbed editor reuses the same text view across documents. The owner
    /// selects the new ID before publishing its text, even for identical notes.
    static func trackDocument(in view: NSTextView, text: Published<String>.Publisher,
                              id: @escaping () -> UUID?) {
        guard let coordinator = view.delegate as? Coordinator else { return }
        // The window's undo manager can also hold edits to other fields.
        let undo = UndoManager()
        coordinator.documentUndo = undo
        var current = id()
        let observation = text.sink { [weak coordinator, weak view] next in
            let selected = id()
            guard let coordinator, let view else { return }
            // A reload or another host can replace the same note. Invalidate
            // stale undo immediately, but let SwiftUI batch the text updates
            // in a hidden editor instead of copying the note on every key.
            if selected == current {
                guard !coordinator.isPublishingEdit, undo.canUndo || undo.canRedo,
                      !(view.string as NSString).isEqual(to: next) else { return }
                view.breakUndoCoalescing()
                undo.removeAllActions()
                return
            }
            // SwiftUI can coalesce a trip through another tab into one update.
            // Keep the position of the last rendered document until then.
            if coordinator.departure == nil, !view.hasMarkedText() {
                coordinator.departure = (current, view.selectedRange(), view.visibleRect.origin)
            }
            current = selected
            // A keystroke can arrive before SwiftUI renders the new tab.
            coordinator.isApplyingExternalText = true
            if view.hasMarkedText() { view.unmarkText() }
            view.breakUndoCoalescing()
            undo.removeAllActions()
            // While previewing, the next search scrolls from the hidden
            // editor's current position. Resetting it can hide a saved match.
            if !view.isHiddenOrHasHiddenAncestor { view.scroll(.zero) }
            view.string = next
            if let start = coordinator.departure, start.id == selected,
               Range(start.selection, in: next) != nil {
                view.setSelectedRange(start.selection)
                view.layoutSubtreeIfNeeded()
                view.scroll(start.origin)
            }
            coordinator.isApplyingExternalText = false
        }
        // AppKit can replay a text edit without notifying the delegate,
        // particularly while the preview has the keyboard.
        let center = NotificationCenter.default
        let replay = center.publisher(for: .NSUndoManagerDidUndoChange, object: undo)
            .merge(with: center.publisher(for: .NSUndoManagerDidRedoChange, object: undo))
            .sink { [weak coordinator, weak view] _ in
                guard let view, current == id() else { return }
                coordinator?.publishEdit(in: view)
            }
        coordinator.cancelObservation = {
            observation.cancel()
            replay.cancel()
        }
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.cancelObservation?()
        coordinator.removeLineMoveMonitor()
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? NSTextView else { return }
        context.coordinator.departure = nil
        context.coordinator.continuesLists = continuesLists
        context.coordinator.onCommandReturn = onCommandReturn
        // Hidden, not disabled: it keeps its text and undo history, and can
        // still be cleared through, but a hidden view has no cursor rects.
        if nsView.isHidden == isActive { nsView.isHidden = !isActive }
        // Size is a preference and can change under a view that is already up,
        // so it is applied before the text guard below rather than after it.
        if textView.font?.pointSize != fontSize {
            textView.font = .systemFont(ofSize: fontSize)
            textView.layoutManager.map { $0.invalidateLayout(forCharacterRange: NSRange(location: 0, length: textView.string.utf16.count), actualCharacterRange: nil) }
            textView.needsDisplay = true
        }
        if let pictureView = textView as? PictureTextView, pictureView.placeholder != pictures?.placeholder {
            pictureView.placeholder = pictures?.placeholder
        }
        defer { (nsView as? PastEndScrollView)?.fitCanvas() }
        let coordinator = context.coordinator
        let switchedText = coordinator.undoKey != undoKey
        if switchedText {
            textView.breakUndoCoalescing()
            if let old = coordinator.undoKey { coordinator.undoTexts[old] = textView.string }
            coordinator.undoKey = undoKey
            // A history only replays on the very text it was recorded on.
            if let undoKey, coordinator.undoTexts[undoKey] != text {
                coordinator.undoManagers[undoKey]?.removeAllActions()
            }
        }
        guard !textView.hasMarkedText(), !context.coordinator.matches(textView.string, text) else { return }
        // Setting .string posts a selection notification, and answering it
        // here would write state from inside a view update.
        context.coordinator.isApplyingExternalText = true
        textView.string = text
        context.coordinator.isApplyingExternalText = false
        // Programmatic replaces (load, retention, restore) invalidate undo
        // entries recorded against the old storage; replaying one would
        // resurrect cleared text or throw a range exception. Switching to
        // another key's text keeps that key's history, checked above.
        if !switchedText { textView.undoManager?.removeAllActions() }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, selectedRange: selectedRange)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        private let text: Binding<String>
        private let selectedRange: Binding<Range<Int>?>?
        var isApplyingExternalText = false
        fileprivate var isPublishingEdit = false
        var completesTaskBoxes = false
        var continuesLists = false
        var onCommandReturn: (() -> Void)?
        private weak var textView: NSTextView?
        private var lineMoveMonitor: Any?
        /// One history per `undoKey`, and the text each was left on.
        var undoKey: AnyHashable?
        var undoManagers: [AnyHashable: UndoManager] = [:]
        var undoTexts: [AnyHashable: String] = [:]
        /// The history of an editor that follows its document through
        /// `trackDocument`; it replaces the per-key ones there.
        fileprivate var documentUndo: UndoManager?
        fileprivate var cancelObservation: (() -> Void)?
        fileprivate var departure: (id: UUID?, selection: NSRange, origin: NSPoint)?

        func undoManager(for view: NSTextView) -> UndoManager? {
            if let documentUndo { return documentUndo }
            guard let undoKey else { return view.window?.undoManager }
            if let manager = undoManagers[undoKey] { return manager }
            let manager = UndoManager()
            undoManagers[undoKey] = manager
            return manager
        }

        // A tracked note shares UTF-16 offsets with its Markdown preview.
        // Swift considers "é" and "e\u{301}" equal even though their ranges differ.
        fileprivate func matches(_ lhs: String, _ rhs: String) -> Bool {
            guard documentUndo != nil || undoKey != nil else { return lhs == rhs }
            return (lhs as NSString).isEqual(to: rhs)
        }

        init(text: Binding<String>, selectedRange: Binding<Range<Int>?>?) {
            self.text = text
            self.selectedRange = selectedRange
        }

        /// Option-Up/Down moves the current line (or every line a selection
        /// touches) past its neighbor, as in most code editors. AppKit has
        /// no default key binding for it, so it is caught here rather than
        /// through a selector NSTextView would otherwise never resolve.
        func installLineMoveMonitor(for textView: NSTextView) {
            self.textView = textView
            lineMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if let self, let textView = self.textView,
                   event.window === textView.window,
                   textView.window?.firstResponder === textView,
                   !textView.hasMarkedText(),
                   [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)) {
                    let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
                    if flags == .shift, self.continuesLists {
                        // The floating pad: Shift-Return stays in the block.
                        if let pad = textView as? PictureTextView, pad.drawsBlocks {
                            pad.insertSoftBreak()
                        } else {
                            self.continueList(in: textView)
                        }
                        return nil
                    }
                    if flags == .command, let onCommandReturn = self.onCommandReturn {
                        onCommandReturn()
                        return nil
                    }
                }
                guard let self, let textView = self.textView,
                      event.window === textView.window,
                      textView.window?.firstResponder === textView,
                      !textView.hasMarkedText(),
                      event.modifierFlags.intersection([.command, .option, .shift, .control]) == .option
                else { return event }
                let direction: PlainTextLineMover.Direction
                switch Int(event.keyCode) {
                case kVK_UpArrow: direction = .up
                case kVK_DownArrow: direction = .down
                default: return event
                }
                return self.moveLine(direction, in: textView) ? nil : event
            }
        }

        /// Shift-Return: the next list item, or a plain line.
        private func continueList(in textView: NSTextView) {
            let selection = textView.selectedRange()
            // On a folded line, the next item goes after what it hides.
            if selection.length == 0, let layout = textView.layoutManager as? PictureLayoutManager,
               let section = layout.foldedSection(at: selection.location) {
                let line = (textView.string as NSString).substring(with: section.line)
                let edit = ScratchpadSupport.lineBreakEdit(in: line, selection: NSRange(location: (line as NSString).length - (section.marker?.length ?? 0), length: 0))
                let replacement = edit.replacement.hasPrefix("\n") ? edit.replacement : "\n"
                (textView as? PictureTextView)?.newLine(after: section, text: replacement)
                return
            }
            let edit = ScratchpadSupport.lineBreakEdit(in: textView.string, selection: selection)
            textView.breakUndoCoalescing()
            textView.insertText(edit.replacement, replacementRange: edit.range)
            textView.setSelectedRange(NSRange(location: edit.caret, length: 0))
            textView.scrollRangeToVisible(textView.selectedRange())
        }

        func removeLineMoveMonitor() {
            if let lineMoveMonitor {
                NSEvent.removeMonitor(lineMoveMonitor)
                self.lineMoveMonitor = nil
            }
        }

        private func moveLine(_ direction: PlainTextLineMover.Direction, in textView: NSTextView) -> Bool {
            let before = textView.selectedRange()
            guard let result = PlainTextLineMover.moving(direction, in: textView.string, selection: before)
            else { return false }
            // Only the two neighbours trade places, in a span that keeps its
            // length, so only that span is replaced: undo then restores two
            // lines rather than the whole note.
            let full = textView.string as NSString
            let block = full.lineRange(for: before)
            let span = direction == .up
                ? NSUnionRange(full.lineRange(for: NSRange(location: block.location - 1, length: 0)), block)
                : NSUnionRange(block, full.lineRange(for: NSRange(location: NSMaxRange(block), length: 0)))
            let replacement = (result.text as NSString).substring(with: span)
            if !matches(replacement, full.substring(with: span)) {
                guard textView.isEditable else { return false }
                textView.breakUndoCoalescing()
                // Undo leaves the caret at the end of what it restored;
                // these put the selection back on both sides of the step.
                // The first goes in before the text view's own undo, so it
                // runs after it.
                Self.keepSelection(before, whenUndoing: true, in: textView)
                guard textView.shouldChangeText(in: span, replacementString: replacement) else { return false }
                textView.textStorage?.replaceCharacters(in: span, with: replacement)
                textView.didChangeText()
                Self.keepSelection(result.selection, whenUndoing: false, in: textView)
            }
            textView.setSelectedRange(result.selection)
            textView.scrollRangeToVisible(result.selection)
            return true
        }

        /// Selects `selection` when the step is undone (or redone), and
        /// registers itself again each time so the pair survives any number
        /// of round trips.
        private static func keepSelection(_ selection: NSRange, whenUndoing: Bool, in textView: NSTextView) {
            textView.undoManager?.registerUndo(withTarget: textView) { textView in
                if textView.undoManager?.isUndoing == whenUndoing { textView.setSelectedRange(selection) }
                keepSelection(selection, whenUndoing: whenUndoing, in: textView)
            }
        }

        /// The caret never stops inside a picture's hidden Markdown, and a
        /// selection that reaches into one takes all of it.
        func textView(_ textView: NSTextView,
                      willChangeSelectionFromCharacterRange oldRange: NSRange,
                      toCharacterRange newRange: NSRange) -> NSRange {
            guard let layout = textView.layoutManager as? PictureLayoutManager else { return newRange }
            return layout.snapped(newRange, from: oldRange)
        }

        /// Typing `]` right after `- [` puts the box's space in with it. Only
        /// typing does: deleting the space leaves `[]` as it was left.
        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange,
                      replacementString: String?) -> Bool {
            if let layout = textView.layoutManager as? PictureLayoutManager,
               (textView as? PictureTextView)?.isApplyingControlEdit != true,
               textView.undoManager?.isUndoing != true, textView.undoManager?.isRedoing != true,
               !textView.hasMarkedText(),
               let handled = foldedSectionEdit(in: textView, layout: layout, range: range, replacement: replacementString ?? "") {
                return handled
            }
            // An edit that cuts into a picture's Markdown takes the whole
            // picture, so Delete removes it rather than breaking its text.
            if let layout = textView.layoutManager as? PictureLayoutManager,
               (textView as? PictureTextView)?.isApplyingControlEdit != true,
               // Undo puts back exactly what an edit took; widened, undoing a
               // fold would take the folded checklist with it.
               textView.undoManager?.isUndoing != true, textView.undoManager?.isRedoing != true,
               let whole = layout.wholePictures(around: range), whole != range {
                let replacement = replacementString ?? ""
                if textView.shouldChangeText(in: whole, replacementString: replacement) {
                    textView.textStorage?.replaceCharacters(in: whole, with: replacement)
                    textView.didChangeText()
                    textView.setSelectedRange(NSRange(location: whole.location + (replacement as NSString).length, length: 0))
                }
                return false
            }
            guard completesTaskBoxes, replacementString == "]", range.length == 0,
                  !textView.hasMarkedText() else { return true }
            let full = textView.string as NSString
            guard range.location <= full.length else { return true }
            let line = full.lineRange(for: NSRange(location: range.location, length: 0))
            let before = full.substring(with: NSRange(location: line.location, length: range.location - line.location))
            guard ScratchpadSupport.completesEmptyTaskBox(before: before) else { return true }
            textView.insertText(" ]", replacementRange: range)
            return false
        }

        /// Edits next to a folded heading or list item, whose lines must
        /// never take text nobody can see. A new line typed at the end of its
        /// line opens after what it hides; Backspace at the start of the line
        /// after it goes to its end; anything else cutting into the hidden
        /// lines opens them first. Nil leaves the edit alone.
        private func foldedSectionEdit(in textView: NSTextView, layout: PictureLayoutManager,
                                       range: NSRange, replacement: String) -> Bool? {
            if range.length == 0, replacement.hasPrefix("\n"), let section = layout.foldedSection(at: range.location) {
                guard let view = textView as? PictureTextView else { return false }
                let caret = view.selectedRange()
                view.newLine(after: section, text: replacement)
                // A refused edit puts the old selection back after this.
                let after = view.selectedRange()
                DispatchQueue.main.async { if view.selectedRange() == caret { view.setSelectedRange(after) } }
                return false
            }
            if range.length == 1, replacement.isEmpty,
               let section = layout.hidden.compactMap({ item -> ScratchpadFoldable? in
                   if case .foldedSection(let section) = item.element, NSMaxRange(section.hiddenRange) == range.location { return section }
                   return nil
               }).first {
                textView.setSelectedRange(NSRange(location: section.hiddenRange.location, length: 0))
                return false
            }
            if let section = layout.sectionCut(by: range) {
                let open = section.foldEdit
                if textView.shouldChangeText(in: open.range, replacementString: open.replacement) {
                    textView.textStorage?.replaceCharacters(in: open.range, with: open.replacement)
                    textView.didChangeText()
                    textView.setSelectedRange(NSRange(location: open.range.location, length: 0))
                }
                return false
            }
            return nil
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            publishEdit(in: textView)
        }

        fileprivate func publishEdit(in textView: NSTextView) {
            guard !isApplyingExternalText else { return }
            let current = textView.string
            if !matches(current, text.wrappedValue) {
                isPublishingEdit = true
                text.wrappedValue = current
                isPublishingEdit = false
            }
            publishSelection(of: textView, in: current)
        }

        /// Publishes the caret only. Never writes the text binding: a caret
        /// move would then republish whatever the view currently holds,
        /// which for a caller that reloads its text out-of-band means
        /// writing stale content back over the fresh content.
        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isApplyingExternalText,
                  selectedRange != nil,
                  let textView = notification.object as? NSTextView else { return }
            publishSelection(of: textView, in: textView.string)
        }

        private func publishSelection(of textView: NSTextView, in current: String) {
            guard let selectedRange else { return }
            // A selection that will not convert leaves the last known caret
            // alone, since nil here would read as "caret at the end".
            guard let converted = Range(textView.selectedRange(), in: current) else { return }
            selectedRange.wrappedValue =
                current.distance(from: current.startIndex, to: converted.lowerBound)
                    ..< current.distance(from: current.startIndex, to: converted.upperBound)
        }
    }

    // MARK: - Pictures

    /// The editor on TextKit 1, whose layout manager can hide a picture's
    /// Markdown and draw the picture in its place.
    private static func pictureScrollView(_ pictures: Pictures) -> NSScrollView {
        let scroll = PastEndScrollView()
        scroll.scrollsPastEnd = pictures.scrollsPastEnd
        let storage = NSTextStorage()
        let layout = PictureLayoutManager()
        layout.find = pictures.find
        if let title = pictures.checklistTitle {
            layout.drawsChecklists = true
            layout.checklistTitle = title
        }
        storage.addLayoutManager(layout)
        if layout.drawsChecklists { storage.delegate = layout }
        let container = NSTextContainer(containerSize: NSSize(width: scroll.contentSize.width,
                                                              height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let textView = PictureTextView(frame: NSRect(origin: .zero, size: scroll.contentSize), textContainer: container)
        textView.importMarkdown = pictures.importMarkdown
        textView.slashCommands = pictures.slashCommands
        textView.placeholder = pictures.placeholder
        textView.editPicture = pictures.editPicture
        layout.editsPictures = pictures.editPicture != nil
        textView.minSize = NSSize(width: 0, height: scroll.contentSize.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        scroll.documentView = textView
        return scroll
    }

    /// Takes pictures from a paste or a drop as their Markdown, on a line of
    /// its own; everything else pastes as plain text.
    /// Grows the text view's canvas so the note can scroll past its end
    /// until only its last line is left at the top, then stops.
    final class PastEndScrollView: NSScrollView {
        var scrollsPastEnd = false
        /// Set while a fold or move shrinks the text under the reader: the
        /// canvas keeps its height, so the view does not jump, until typing.
        var holdsHeight = false
        private var fitting = false

        override func tile() {
            super.tile()
            fitCanvas()
        }

        func fitCanvas() {
            guard scrollsPastEnd, !fitting, let text = documentView as? NSTextView,
                  let layoutManager = text.layoutManager, let container = text.textContainer else { return }
            fitting = true
            defer { fitting = false }
            layoutManager.ensureLayout(for: container)
            let used = layoutManager.usedRect(for: container)
            let textBottom = text.textContainerOrigin.y + used.maxY
            let height = contentView.bounds.height
            let visible = height - contentInsets.top - contentInsets.bottom
            // Stop with only the note's last line left, at the top.
            let lastLine = Self.lastLineHeight(of: text, layoutManager: layoutManager)
            var minimum = max(visible, textBottom - lastLine + visible)
            if holdsHeight { minimum = max(minimum, text.minSize.height) }
            guard abs(text.minSize.height - minimum) > 0.5 else { return }
            text.minSize.height = minimum
            text.sizeToFit()
        }

        /// The last line's height, or a line of the text's font when the
        /// note is empty or ends in a line break.
        private static func lastLineHeight(of text: NSTextView, layoutManager: NSLayoutManager) -> CGFloat {
            let extra = layoutManager.extraLineFragmentRect
            if !extra.isEmpty { return extra.height }
            let glyphs = layoutManager.numberOfGlyphs
            if glyphs > 0 {
                let rect = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphs - 1, effectiveRange: nil)
                if rect.height > 0 { return rect.height }
            }
            return layoutManager.defaultLineHeight(for: text.font ?? .systemFont(ofSize: NSFont.systemFontSize))
        }
    }

    final class PictureTextView: NSTextView {
        var importMarkdown: ((NSPasteboard) -> String?)?
        /// What `/` at the start of a line offers.
        var slashCommands: [SlashCommand] = []
        /// Drawn on the first line while the text is empty.
        var placeholder: String? { didSet { needsDisplay = true } }
        /// A click's own edit inside hidden Markdown (a box's `[ ]`), which
        /// must not grow to the whole marker as typing there would.
        fileprivate(set) var isApplyingControlEdit = false
        /// The row under the pointer, by where it starts; its margin control
        /// shows while it is there.
        private var hoveredRow: Int?
        private var hoverArea: NSTrackingArea?
        /// A row being dragged: the lines it moves, and where they would land.
        private var drag: (block: NSRange, target: DropTarget?)?

        /// Where dragged rows would land, and whether they join a checklist.
        private struct DropTarget {
            let offset: Int
            /// The drop line, or nil while the rows go into a checklist.
            let lineY: CGFloat?
            /// The row outlined while the rows go into its checklist.
            let into: NSRect?
            /// Set when the rows nest under a checklist item: their new indent.
            let nestIndent: String?
            /// Where the drop line starts: the item's words while nesting.
            var lineX: CGFloat? = nil
        }
        /// The last shortcut that turned what was typed into Markdown, so
        /// Backspace right after it gives back what was typed.
        private var autoFormat: (range: NSRange, typed: String, length: Int)?
        private var lastTyping: TimeInterval = 0
        private var slashMenu: SlashCommandMenu?
        private var slashAnchor = 0

        private var blockLayout: PictureLayoutManager? {
            (layoutManager as? PictureLayoutManager).flatMap { $0.drawsChecklists ? $0 : nil }
        }

        var drawsBlocks: Bool { blockLayout != nil }

        override func didChangeText() {
            super.didChangeText()
            (enclosingScrollView as? PastEndScrollView)?.fitCanvas()
            // The placeholder comes and goes with the first character.
            if placeholder != nil, (string as NSString).length < 2 { needsDisplay = true }
            // Margin controls move with the lines around them.
            if blockLayout != nil { needsDisplay = true }
            updateSlashMenu()
        }

        override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
            super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
            if slashMenu != nil { updateSlashMenu() }
        }

        // MARK: Typing

        /// Undo takes back a word, or what was typed since a pause, rather
        /// than everything typed since the caret last moved. `[]` and a space
        /// at a line's start make a checkbox; `/` there opens the commands.
        override func insertText(_ insertString: Any, replacementRange: NSRange) {
            let typed = (insertString as? String) ?? (insertString as? NSAttributedString)?.string ?? ""
            let isTyping = replacementRange.location == NSNotFound && !hasMarkedText() && !isApplyingControlEdit
            if isTyping { keepTitle() }
            guard isTyping, blockLayout != nil else {
                super.insertText(insertString, replacementRange: replacementRange)
                return
            }
            autoFormat = nil
            let full = string as NSString
            let caret = selectedRange()
            let now = ProcessInfo.processInfo.systemUptime
            let startsWord = caret.location > 0 && !typed.isEmpty
                && typed.unicodeScalars.allSatisfy { !CharacterSet.whitespacesAndNewlines.contains($0) }
                && CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(full.character(at: caret.location - 1)) ?? " ")
            if now - lastTyping > 1 || startsWord || typed.contains("\n") { breakUndoCoalescing() }
            lastTyping = now
            if typed == " ", caret.length == 0, convertTaskShortcut(at: caret.location) { return }
            // A new line at the end of a folded line opens after what it hides.
            if typed.hasPrefix("\n"), caret.length == 0, let layout = blockLayout,
               let section = layout.foldedSection(at: caret.location) {
                newLine(after: section, text: typed)
                return
            }
            super.insertText(insertString, replacementRange: replacementRange)
            if typed == "/", caret.length == 0, !slashCommands.isEmpty {
                let line = full.lineRange(for: NSRange(location: caret.location, length: 0))
                let before = full.substring(with: NSRange(location: line.location, length: caret.location - line.location))
                if before.trimmingCharacters(in: .whitespaces).isEmpty { openSlashMenu(at: caret.location) }
            }
        }

        override func insertNewline(_ sender: Any?) {
            let caret = selectedRange()
            if caret.length == 0, !hasMarkedText(), let layout = blockLayout,
               let section = layout.foldedSection(at: caret.location) {
                // A folded item's next item follows what it holds.
                let line = (string as NSString).substring(with: section.line)
                let visible = (line as NSString).length - (section.marker?.length ?? 0)
                let edit = ScratchpadSupport.lineBreakEdit(in: line, selection: NSRange(location: visible, length: 0))
                newLine(after: section, text: edit.replacement.hasPrefix("\n") && edit.range.length == 0 ? edit.replacement : "\n")
                return
            }
            // At the end of an open item that holds only an empty line, Return
            // goes into that line rather than adding an item above it.
            if caret.length == 0, !hasMarkedText(), let layout = blockLayout,
               let fold = layout.foldables.first(where: { !$0.folded && NSMaxRange($0.line) == caret.location }) {
                let full = string as NSString
                let held = full.substring(with: fold.body)
                if held.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, NSMaxRange(fold.body) > fold.body.location + 1 {
                    setSelectedRange(NSRange(location: NSMaxRange(fold.body), length: 0))
                    scrollRangeToVisible(selectedRange())
                    return
                }
                // The line right under an open checklist item is inside it:
                // Return opens one there, lined up with the item's words,
                // never a new item between it and what it holds.
                if let item = layout.checklists.lazy.flatMap(\.items).first(where: { $0.line.location == fold.line.location }) {
                    let lead = full.substring(with: NSRange(location: item.line.location, length: item.marker.location - item.line.location))
                    breakUndoCoalescing()
                    insertText("\n" + lead + String(repeating: " ", count: item.marker.length), replacementRange: caret)
                    scrollRangeToVisible(selectedRange())
                    return
                }
            }
            // Inside an item's fold: the next line stays in it, even from an
            // empty one. Backspace at a nested line's start is the way out.
            if blockLayout != nil, !hasMarkedText(), caret.length == 0 {
                let full = string as NSString
                var start = 0
                var contentsEnd = 0
                full.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: caret.location, length: 0))
                let line = full.substring(with: NSRange(location: start, length: contentsEnd - start))
                let indent = String(line.prefix { $0 == " " || $0 == "\t" })
                let isList = ScratchpadSupport.returnEdit(in: string, selection: caret).replacement != "\n"
                if !indent.isEmpty, !isList {
                    breakUndoCoalescing()
                    insertText("\n" + indent, replacementRange: caret)
                    scrollRangeToVisible(selectedRange())
                    return
                }
            }
            // Return makes a new block: in a list, the next item (or, on an
            // empty one, the end of the list), as in Notion.
            if blockLayout != nil, !hasMarkedText() {
                let edit = ScratchpadSupport.returnEdit(in: string, selection: caret)
                if edit.replacement != "\n" || edit.range != caret {
                    breakUndoCoalescing()
                    insertText(edit.replacement, replacementRange: edit.range)
                    setSelectedRange(NSRange(location: edit.caret, length: 0))
                    scrollRangeToVisible(selectedRange())
                    return
                }
            }
            super.insertNewline(sender)
        }

        /// Shift-Return: a line break inside the same block, with no gap.
        func insertSoftBreak() {
            let caret = selectedRange()
            if caret.length == 0, let layout = blockLayout, let section = layout.foldedSection(at: caret.location) {
                newLine(after: section, text: "\n")
                return
            }
            let edit = ScratchpadSupport.softBreakEdit(in: string, selection: caret)
            breakUndoCoalescing()
            insertText(edit.replacement, replacementRange: edit.range)
            setSelectedRange(NSRange(location: edit.caret, length: 0))
            scrollRangeToVisible(selectedRange())
        }

        /// A new line typed at the end of a folded line. A list item's goes
        /// after the lines it hides. A heading's section runs on to the next
        /// heading, so anything after it would vanish into the fold: the
        /// heading opens instead, and the line goes right under it.
        func newLine(after section: ScratchpadFoldable, text: String) {
            let isHeading = (string as NSString).substring(with: section.line).hasPrefix("#")
            if isHeading, let marker = section.marker {
                applyEdit(range: marker, replacement: text, caret: marker.location + (text as NSString).length)
            } else {
                let end = NSMaxRange(section.hiddenRange)
                applyEdit(range: NSRange(location: end, length: 0), replacement: text, caret: end + (text as NSString).length)
            }
            scrollRangeToVisible(selectedRange())
        }

        /// `-`, `[]`, `[ ]` or `[x]` typed at a line's start, then a space: a
        /// checklist item, as its own undo step. Backspace right after gives
        /// back what was typed, so `- ` still makes a plain bullet.
        private func convertTaskShortcut(at caret: Int) -> Bool {
            let full = string as NSString
            let line = full.lineRange(for: NSRange(location: caret, length: 0))
            let before = full.substring(with: NSRange(location: line.location, length: caret - line.location))
            guard let match = Self.taskShortcut.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)),
                  !ScratchpadSupport.isInCodeBlock(full, at: line.location) else { return false }
            let indent = (before as NSString).substring(with: match.range(at: 1))
            let box = match.range(at: 2)
            let checked = box.location != NSNotFound && (before as NSString).substring(with: box).lowercased() == "x"
            let range = NSRange(location: line.location + indent.utf16.count, length: caret - line.location - indent.utf16.count)
            let replacement = "- [\(checked ? "x" : " ")] "
            let typed = full.substring(with: range)
            breakUndoCoalescing()
            isApplyingControlEdit = true
            defer { isApplyingControlEdit = false }
            guard shouldChangeText(in: range, replacementString: replacement) else { return false }
            textStorage?.replaceCharacters(in: range, with: replacement)
            didChangeText()
            let made = NSRange(location: range.location, length: (replacement as NSString).length)
            setSelectedRange(NSRange(location: NSMaxRange(made), length: 0))
            breakUndoCoalescing()
            autoFormat = (made, typed + " ", (string as NSString).length)
            return true
        }

        private static let taskShortcut = try! NSRegularExpression(pattern: #"^([ \t]*)(?:\[([ xX]?)\]|-)$"#)

        /// Backspace right after a shortcut made a checkbox gives back what
        /// was typed, as in Notion.
        override func deleteBackward(_ sender: Any?) {
            if let format = autoFormat, selectedRange() == NSRange(location: NSMaxRange(format.range), length: 0),
               (string as NSString).length == format.length {
                autoFormat = nil
                applyEdit(range: format.range, replacement: format.typed,
                          caret: format.range.location + (format.typed as NSString).length)
                return
            }
            autoFormat = nil
            // At the start of a line nested under a checklist item, Backspace
            // takes the line out of the item: its indent goes, in one step.
            let caret = selectedRange()
            if blockLayout != nil, caret.length == 0, !hasMarkedText(), let indent = nestedIndent(at: caret.location) {
                applyEdit(range: NSRange(location: caret.location - indent, length: indent), replacement: "", caret: caret.location - indent)
                return
            }
            super.deleteBackward(sender)
        }

        /// The length of the indent the caret sits right after, when its line
        /// is nested under a checklist item; nil anywhere else.
        private func nestedIndent(at caret: Int) -> Int? {
            let full = string as NSString
            var start = 0
            var contentsEnd = 0
            full.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: caret, length: 0))
            let line = full.substring(with: NSRange(location: start, length: contentsEnd - start))
            let indent = line.prefix { $0 == " " || $0 == "\t" }.utf16.count
            guard indent > 0, caret == start + indent,
                  ScratchpadSupport.returnEdit(in: string, selection: NSRange(location: caret, length: 0)).replacement == "\n"
                      || line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            // Up through the lines indented as deep or deeper, to the line
            // that holds them: it has to be a checklist item.
            var above = start
            while above > 0 {
                var previous = 0
                var previousEnd = 0
                full.getLineStart(&previous, end: nil, contentsEnd: &previousEnd, for: NSRange(location: above - 1, length: 0))
                let text = full.substring(with: NSRange(location: previous, length: previousEnd - previous))
                let depth = text.prefix { $0 == " " || $0 == "\t" }.utf16.count
                above = previous
                if text.trimmingCharacters(in: .whitespaces).isEmpty || depth >= indent { continue }
                let isItem = (layoutManager as? PictureLayoutManager)?.checklists
                    .contains { $0.items.contains { $0.line.location == previous } } ?? false
                return isItem ? indent : nil
            }
            return nil
        }

        override func keyDown(with event: NSEvent) {
            (enclosingScrollView as? PastEndScrollView)?.holdsHeight = false
            // Controls under a resting pointer step aside while typing.
            if hoveredRow != nil {
                hoveredRow = nil
                needsDisplay = true
            }
            super.keyDown(with: event)
        }

        override func doCommand(by selector: Selector) {
            if Self.titleKeepingCommands.contains(selector) { keepTitle() }
            if let menu = slashMenu {
                switch selector {
                case #selector(moveUp(_:)): menu.move(by: -1); return
                case #selector(moveDown(_:)): menu.move(by: 1); return
                case #selector(insertNewline(_:)), #selector(insertTab(_:)):
                    if let command = menu.selected { runSlashCommand(command) }
                    return
                case #selector(cancelOperation(_:)): closeSlashMenu(); return
                default: break
                }
            }
            super.doCommand(by: selector)
        }

        // MARK: Title

        /// Commands that take the selection away, by key.
        private static let titleKeepingCommands: Set<Selector> = [
            #selector(deleteBackward(_:)), #selector(deleteForward(_:)),
            #selector(deleteWordBackward(_:)), #selector(deleteWordForward(_:)),
            #selector(deleteBackwardByDecomposingPreviousCharacter(_:)),
            #selector(insertNewline(_:)), #selector(insertLineBreak(_:)), #selector(insertTab(_:))
        ]

        /// A pad that opens with a `# ` heading keeps it through an edit that
        /// runs from the top on past it, as Command-A then Command-X does: the
        /// selection drops the title line and only what follows goes. A
        /// selection of the title alone (or of a pad that is only its title)
        /// still edits it.
        func keepTitle() {
            guard drawsBlocks, !hasMarkedText() else { return }
            let selection = selectedRange()
            guard selection.location == 0, let end = Self.titleEnd(in: string), NSMaxRange(selection) > end else { return }
            setSelectedRange(NSRange(location: end, length: NSMaxRange(selection) - end))
        }

        /// Where the title line ends, its line break included, when the text
        /// opens with a level-one heading (`# Title`, or a bare `#`).
        static func titleEnd(in text: String) -> Int? {
            let full = text as NSString
            guard full.length > 0 else { return nil }
            var end = 0
            var contentsEnd = 0
            full.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: 0, length: 0))
            let line = full.substring(to: contentsEnd)
            guard line == "#" || line.hasPrefix("# ") else { return nil }
            return end
        }

        /// The title stays in the pad but still goes along on the clipboard,
        /// `# ` included: the whole selection is copied, then only what
        /// follows the title is deleted.
        override func cut(_ sender: Any?) {
            let selection = selectedRange()
            guard isEditable, let end = Self.titleEnd(in: string), drawsBlocks, !hasMarkedText(),
                  selection.location == 0, NSMaxRange(selection) > end else {
                super.cut(sender)
                return
            }
            copy(sender)
            keepTitle()
            super.delete(sender)
        }

        override func delete(_ sender: Any?) {
            keepTitle()
            super.delete(sender)
        }

        override func paste(_ sender: Any?) {
            keepTitle()
            super.paste(sender)
        }

        override func pasteAsPlainText(_ sender: Any?) {
            keepTitle()
            super.pasteAsPlainText(sender)
        }

        // MARK: Placeholder

        /// The placeholder laid out by a layout manager of its own with the
        /// typing attributes, then drawn at the empty first line, so its first
        /// letter starts and sits where typed text would.
        private func drawPlaceholder() {
            guard let placeholder, !placeholder.isEmpty, string.isEmpty,
                  let layoutManager, let container = textContainer else { return }
            var attributes = typingAttributes
            attributes[.foregroundColor] = NSColor.tertiaryLabelColor
            let storage = NSTextStorage(string: placeholder, attributes: attributes)
            let manager = NSLayoutManager()
            manager.typesetterBehavior = layoutManager.typesetterBehavior
            manager.usesFontLeading = layoutManager.usesFontLeading
            let box = NSTextContainer(size: NSSize(width: container.size.width, height: .greatestFiniteMagnitude))
            box.lineFragmentPadding = container.lineFragmentPadding
            manager.addTextContainer(box)
            storage.addLayoutManager(manager)
            let glyphs = manager.glyphRange(for: box)
            let line = layoutManager.extraLineFragmentRect
            var origin = textContainerOrigin
            if !line.isEmpty { origin.y += line.minY }
            manager.drawGlyphs(forGlyphRange: glyphs, at: origin)
        }

        // MARK: Slash commands

        private func openSlashMenu(at anchor: Int) {
            slashAnchor = anchor
            let menu = slashMenu ?? SlashCommandMenu()
            menu.onPick = { [weak self] command in self?.runSlashCommand(command) }
            slashMenu = menu
            updateSlashMenu()
        }

        /// Puts the commands away, if they are up. True when they were.
        @discardableResult
        func closeSlashMenu() -> Bool {
            guard let menu = slashMenu else { return false }
            slashMenu = nil
            menu.close()
            return true
        }

        /// What follows the `/` filters the commands; the menu goes once the
        /// caret leaves the word or nothing matches.
        private func updateSlashMenu() {
            guard let menu = slashMenu else { return }
            let full = string as NSString
            let caret = selectedRange()
            guard window != nil, caret.length == 0, slashAnchor < full.length,
                  full.character(at: slashAnchor) == 0x2F, caret.location > slashAnchor,
                  caret.location - slashAnchor <= 24 else { closeSlashMenu(); return }
            let query = full.substring(with: NSRange(location: slashAnchor + 1, length: caret.location - slashAnchor - 1))
            guard !query.contains("\n"), !query.hasPrefix(" ") else { closeSlashMenu(); return }
            let matches = SlashCommand.filter(slashCommands, by: query)
            guard !matches.isEmpty, let window else { closeSlashMenu(); return }
            let rect = firstRect(forCharacterRange: NSRange(location: slashAnchor, length: 1), actualRange: nil)
            menu.show(matches, below: rect, in: window)
        }

        private func runSlashCommand(_ command: SlashCommand) {
            let typed = NSRange(location: slashAnchor, length: selectedRange().location - slashAnchor)
            closeSlashMenu()
            guard typed.length > 0, NSMaxRange(typed) <= (string as NSString).length else { return }
            if shouldChangeText(in: typed, replacementString: "") {
                textStorage?.replaceCharacters(in: typed, with: "")
                didChangeText()
                setSelectedRange(NSRange(location: typed.location, length: 0))
            }
            command.run(self)
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { closeSlashMenu() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func resignFirstResponder() -> Bool {
            closeSlashMenu()
            return super.resignFirstResponder()
        }

        /// A click into the pad while another app has the keyboard puts the
        /// caret where it lands, as the pad takes the keyboard. AppKit's text
        /// view only takes that first click on its selection, so the caret
        /// stayed wherever it was, and Return and typing went in there, a
        /// line or more from the spot clicked.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            drawsBlocks ? true : super.acceptsFirstMouse(for: event)
        }

        // MARK: Margin controls

        /// What the margin control of a row does: fold or unfold, and which
        /// lines a drag of it moves.
        private struct RowControl {
            let row: PictureLayoutManager.Row
            /// The fold edit, for a row that folds.
            let fold: (range: NSRange, replacement: String)?
            let folded: Bool
            /// Whole lines a drag moves.
            let block: NSRange
            /// Shown without the pointer over its row: a fold that is
            /// closed, or a checklist's.
            var alwaysShown = false

            var frame: NSRect {
                NSRect(x: row.controlCentre.x - 8, y: row.controlCentre.y - 8, width: 16, height: 16)
            }
        }

        private func control(for row: PictureLayoutManager.Row, in layout: PictureLayoutManager) -> RowControl? {
            guard !row.isBlank else { return nil }
            let full = string as NSString
            let start = row.characters.location
            let line = full.lineRange(for: NSRange(location: start, length: 0))
            let isItem = layout.checklists.contains { $0.items.contains { $0.line.location == start } }
            if let item = layout.foldables.first(where: { $0.line.location == start }) {
                // A checklist item folds from the chevron after its words; its
                // margin keeps the handle, which moves it with what it holds.
                if isItem { return RowControl(row: row, fold: nil, folded: false, block: item.blockRange) }
                let isHeading = full.substring(with: item.line).hasPrefix("#")
                return RowControl(row: row, fold: item.foldEdit, folded: item.folded,
                                  block: item.folded || !isHeading ? item.blockRange : line,
                                  alwaysShown: item.folded)
            }
            if let list = layout.checklists.first(where: { $0.foldedRange.location == start || $0.items[0].line.location == start }) {
                // Items fold one by one, from their own chevrons; a list
                // folded whole before that still shows as its chip.
                if list.folded {
                    return RowControl(row: row, fold: nil, folded: false, block: list.foldedRange)
                }
            }
            return RowControl(row: row, fold: nil, folded: false, block: line)
        }

        private func row(at point: NSPoint, in rows: [PictureLayoutManager.Row]) -> PictureLayoutManager.Row? {
            rows.first { point.y >= $0.frame.minY && point.y < $0.frame.maxY }
        }

        private func containerPoint(_ event: NSEvent) -> NSPoint {
            let point = convert(event.locationInWindow, from: nil)
            return NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let hoverArea { removeTrackingArea(hoverArea) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            hoverArea = area
        }

        /// Shows the margin control of the row under the pointer; a hand over
        /// anything a click works.
        override func mouseMoved(with event: NSEvent) {
            let point = containerPoint(event)
            guard let layout = layoutManager as? PictureLayoutManager else { super.mouseMoved(with: event); return }
            if blockLayout != nil {
                let hovered = row(at: point, in: layout.rows()).flatMap { $0.isBlank ? nil : $0.characters.location }
                if hovered != hoveredRow {
                    hoveredRow = hovered
                    needsDisplay = true
                }
                if layout.itemChevrons().contains(where: { ($0.fold != nil || $0.item.line.location == hovered)
                    && $0.frame.insetBy(dx: -4, dy: -3).contains(point) }) {
                    NSCursor.pointingHand.set()
                    return
                }
                if let start = hovered, let row = layout.rows().first(where: { $0.characters.location == start }),
                   let control = control(for: row, in: layout), control.frame.insetBy(dx: -3, dy: -3).contains(point) {
                    (control.fold == nil ? NSCursor.openHand : NSCursor.pointingHand).set()
                    return
                }
            }
            if layout.isControl(at: point) {
                NSCursor.pointingHand.set()
                return
            }
            super.mouseMoved(with: event)
        }

        override func mouseExited(with event: NSEvent) {
            super.mouseExited(with: event)
            if hoveredRow != nil {
                hoveredRow = nil
                needsDisplay = true
            }
        }

        /// A margin control: a click folds (or selects the row's lines), a
        /// drag moves them. A checkbox, a chip or a picture's fold button
        /// does its own thing, as one undoable edit.
        override func mouseDown(with event: NSEvent) {
            closeSlashMenu()
            let point = containerPoint(event)
            guard let layout = layoutManager as? PictureLayoutManager else { super.mouseDown(with: event); return }
            if blockLayout != nil, let chevron = layout.itemChevrons().first(where: { chevron in
                (chevron.fold != nil || hoveredRow == chevron.item.line.location)
                    && chevron.frame.insetBy(dx: -4, dy: -3).contains(point)
            }) {
                if let fold = chevron.fold {
                    applyEdit(range: fold.foldEdit.range, replacement: fold.foldEdit.replacement, caret: nil, anchoredAt: point)
                } else {
                    // An empty fold: a line under the item, lined up with its
                    // words, to write or drop into.
                    let full = string as NSString
                    let lead = full.substring(with: NSRange(location: chevron.item.line.location,
                                                            length: chevron.item.marker.location - chevron.item.line.location))
                    let indent = lead + String(repeating: " ", count: chevron.item.marker.length)
                    let end = NSMaxRange(chevron.item.line)
                    window?.makeFirstResponder(self)
                    applyEdit(range: NSRange(location: end, length: 0), replacement: "\n" + indent,
                              caret: end + 1 + (indent as NSString).length)
                }
                return
            }
            if blockLayout != nil, let start = hoveredRow,
               let row = layout.rows().first(where: { $0.characters.location == start }),
               let control = control(for: row, in: layout), control.frame.insetBy(dx: -3, dy: -3).contains(point) {
                pressControl(control, with: event, in: layout)
                return
            }
            if let picture = layout.pictureToEdit(at: point), let editPicture {
                let markdown = (string as NSString).substring(with: picture.range)
                editPicture(markdown) { [weak self] replacement in
                    self?.replacePicture(markdown, near: picture.range.location, with: replacement)
                }
                return
            }
            if let edit = layout.edit(at: point) {
                applyEdit(range: edit.range, replacement: edit.replacement, caret: nil, anchoredAt: point)
                return
            }
            super.mouseDown(with: event)
        }

        var editPicture: ((_ markdown: String, _ replace: @escaping (String) -> Void) -> Void)?

        /// Swaps a picture's Markdown once its markup is saved, as one
        /// undoable edit (⌘Z brings the old picture back). The text may have
        /// changed meanwhile, so the line is found again: the copy nearest
        /// where it was.
        func replacePicture(_ markdown: String, near location: Int, with replacement: String) {
            let full = string as NSString
            var best: NSRange?
            var search = NSRange(location: 0, length: full.length)
            while true {
                let found = full.range(of: markdown, options: [], range: search)
                guard found.location != NSNotFound else { break }
                if best == nil || abs(found.location - location) < abs(best!.location - location) { best = found }
                search = NSRange(location: NSMaxRange(found), length: full.length - NSMaxRange(found))
            }
            guard let range = best else { return }
            applyEdit(range: range, replacement: replacement, caret: nil)
        }

        private func pressControl(_ control: RowControl, with event: NSEvent, in layout: PictureLayoutManager) {
            let start = event.locationInWindow
            var dragging = false
            // A handle inside a highlight drags every line the highlight
            // touches, across items and blocks alike.
            var block = control.block
            let selection = selectedRange()
            if selection.length > 0 {
                let lines = (string as NSString).lineRange(for: selection)
                if NSLocationInRange(control.row.characters.location, lines) || NSIntersectionRange(lines, control.block).length > 0 {
                    block = NSUnionRange(block, lines)
                }
            }
            while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                if next.type == .leftMouseUp { break }
                if !dragging, hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y) > 3 {
                    dragging = true
                    NSCursor.closedHand.set()
                }
                guard dragging else { continue }
                autoscroll(with: next)
                drag = (block, dropTarget(at: containerPoint(next), in: layout.rows(), moving: block, layout: layout))
                needsDisplay = true
            }
            guard dragging else {
                if let fold = control.fold {
                    applyEdit(range: fold.range, replacement: fold.replacement, caret: nil,
                              anchoredAt: control.row.controlCentre)
                } else {
                    window?.makeFirstResponder(self)
                    let full = string as NSString
                    let lines = full.lineRange(for: control.block)
                    var end = NSMaxRange(lines)
                    if end > lines.location, end <= full.length, full.character(at: end - 1) == 10 { end -= 1 }
                    setSelectedRange(NSRange(location: lines.location, length: end - lines.location))
                }
                return
            }
            let target = drag?.target
            drag = nil
            needsDisplay = true
            NSCursor.arrow.set()
            guard let target,
                  let move = ScratchpadSupport.moveLinesEdit(in: string, block: block, to: target.offset,
                                                             indentedBy: target.nestIndent,
                                                             leaving: emptiedItemLine(by: block, in: layout)) else { return }
            let full = string as NSString
            let lineCount = full.substring(with: full.lineRange(for: block)).trimmingCharacters(in: .newlines)
                .components(separatedBy: "\n").count
            applyEdit(range: move.range, replacement: move.replacement, caret: nil)
            // The moved lines stay highlighted when they came highlighted,
            // else the caret goes to the end of the first.
            let now = string as NSString
            var end = min(move.moved, now.length)
            for _ in 0..<(selection.length > 0 ? lineCount : 1) {
                end = NSMaxRange(now.lineRange(for: NSRange(location: min(end, now.length), length: 0)))
            }
            if end > move.moved, end <= now.length, now.character(at: end - 1) == 10 { end -= 1 }
            if selection.length > 0 {
                setSelectedRange(NSRange(location: move.moved, length: max(0, end - move.moved)))
            } else {
                let firstEnd = NSMaxRange(now.lineRange(for: NSRange(location: min(move.moved, now.length), length: 0)))
                let caret = firstEnd > move.moved && firstEnd <= now.length && now.character(at: firstEnd - 1) == 10 ? firstEnd - 1 : firstEnd
                setSelectedRange(layout.snapped(NSRange(location: caret, length: 0), from: NSRange(location: caret, length: 0)))
            }
        }

        /// The empty line to leave in an open checklist item when `block`
        /// takes everything it holds, so it stays open with a line to type
        /// in; nil when it keeps something or the item moves too.
        private func emptiedItemLine(by block: NSRange, in layout: PictureLayoutManager) -> String? {
            let full = string as NSString
            let lines = full.lineRange(for: block)
            let holders = layout.checklists.flatMap(\.items).filter { item in
                guard let fold = layout.foldables.first(where: { $0.line.location == item.line.location }),
                      !fold.folded, fold.body.length > 1, item.line.location < lines.location else { return false }
                return lines.location <= fold.body.location + 1 && NSMaxRange(lines) >= NSMaxRange(fold.body)
            }
            guard let item = holders.max(by: { $0.line.location < $1.line.location }) else { return nil }
            let lead = full.substring(with: NSRange(location: item.line.location, length: item.marker.location - item.line.location))
            return lead + String(repeating: " ", count: item.marker.length)
        }

        /// Where dropped rows would land: before the row under the pointer's
        /// upper half, after it from its lower half. Over the middle of a
        /// checklist item they nest under it, after what it already holds,
        /// lined up with its words.
        private func dropTarget(at point: NSPoint, in rows: [PictureLayoutManager.Row], moving block: NSRange,
                                layout: PictureLayoutManager) -> DropTarget? {
            guard let first = rows.first, let last = rows.last else { return nil }
            let text = string as NSString
            let items = layout.checklists.flatMap(\.items).filter { NSIntersectionRange($0.line, block).length == 0 && !NSLocationInRange($0.line.location, block) }
            func nestIndent(_ item: ScratchpadChecklist.Item) -> String {
                text.substring(with: NSRange(location: item.line.location, length: item.marker.location - item.line.location))
                    + String(repeating: " ", count: item.marker.length)
            }
            func blockEnd(_ item: ScratchpadChecklist.Item) -> Int {
                layout.foldables.first { $0.line.location == item.line.location }.map { NSMaxRange($0.body) } ?? NSMaxRange(item.line)
            }
            /// A drop line at `offset`: among an open item's nested lines it
            /// nests there; right under an item's last line it nests while the
            /// pointer is over the item's words, as Notion reads the pointer.
            func line(_ offset: Int, _ y: CGFloat) -> DropTarget {
                let holder = items.filter { item in
                    let end = blockEnd(item)
                    let folded = layout.foldables.first { $0.line.location == item.line.location }?.folded ?? false
                    return !folded && offset > NSMaxRange(item.line) && offset <= (end < text.length ? end + 1 : text.length)
                }.max { $0.line.location < $1.line.location }
                guard let holder, let x = layout.wordsX(of: holder) else { return DropTarget(offset: offset, lineY: y, into: nil, nestIndent: nil) }
                let end = blockEnd(holder)
                let inside = offset <= end
                guard inside || point.x >= x - 8 else { return DropTarget(offset: offset, lineY: y, into: nil, nestIndent: nil) }
                return DropTarget(offset: offset, lineY: y, into: nil, nestIndent: nestIndent(holder), lineX: x)
            }
            if point.y < first.frame.minY { return line(first.characters.location, first.frame.minY) }
            for row in rows where point.y < row.frame.maxY {
                let start = row.characters.location
                if let item = items.first(where: { $0.line.location == start }) {
                    let third = row.frame.height / 3
                    if point.y >= row.frame.minY + third, point.y < row.frame.maxY - third {
                        let end = blockEnd(item)
                        return DropTarget(offset: end < text.length ? end + 1 : text.length, lineY: nil, into: row.frame,
                                          nestIndent: nestIndent(item))
                    }
                }
                return point.y < row.frame.midY ? line(start, row.frame.minY) : line(NSMaxRange(row.characters), row.frame.maxY)
            }
            return line(NSMaxRange(last.characters), last.frame.maxY)
        }

        /// One undoable edit made by a click, keeping the clicked row where
        /// it sits on screen, however the lines around it change.
        private func applyEdit(range: NSRange, replacement: String, caret newCaret: Int?, anchoredAt point: NSPoint? = nil) {
            guard let layout = layoutManager as? PictureLayoutManager else { return }
            let caret = selectedRange()
            let anchorRow = point.flatMap { row(at: $0, in: layout.rows()) }
            breakUndoCoalescing()
            isApplyingControlEdit = true
            defer { isApplyingControlEdit = false }
            let scroll = enclosingScrollView as? PastEndScrollView
            scroll?.holdsHeight = true
            guard shouldChangeText(in: range, replacementString: replacement) else { return }
            textStorage?.replaceCharacters(in: range, with: replacement)
            didChangeText()
            let delta = (replacement as NSString).length - range.length
            let length = (string as NSString).length
            let location = newCaret ?? (caret.location >= NSMaxRange(range) ? caret.location + delta : caret.location)
            setSelectedRange(layout.snapped(NSRange(location: min(max(0, location), length), length: 0), from: caret))
            breakUndoCoalescing()
            if let anchorRow, let clip = scroll?.contentView {
                var anchor = anchorRow.characters.location
                if NSMaxRange(range) <= anchor, range.location < anchor { anchor += delta }
                if let moved = layout.rows().first(where: { NSLocationInRange(anchor, $0.characters) || $0.characters.location == anchor }) {
                    let shift = moved.frame.minY - anchorRow.frame.minY
                    if abs(shift) > 0.5 {
                        var origin = clip.bounds.origin
                        origin.y += shift
                        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
                        scroll?.reflectScrolledClipView(clip)
                    }
                }
            }
        }

        /// The margin controls sit outside the lines the layout manager draws,
        /// so the view draws them: the hovered row's, and every folded row's
        /// chevron. While a row is dragged, its lines tint and a line shows
        /// where they would land.
        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            drawPlaceholder()
            guard let layout = blockLayout else { return }
            let origin = textContainerOrigin
            let rows = layout.rows()
            var controls: [RowControl] = []
            for row in rows {
                guard let control = control(for: row, in: layout) else { continue }
                if control.alwaysShown || (drag == nil && row.characters.location == hoveredRow) { controls.append(control) }
            }
            // Each checklist item's own chevron, after its words: always on an
            // item that holds lines, on the hovered item otherwise.
            for chevron in layout.itemChevrons() {
                let hovered = drag == nil && hoveredRow == chevron.item.line.location
                guard chevron.fold != nil || hovered else { continue }
                let symbol = chevron.fold?.folded == true ? "chevron.right" : (chevron.fold == nil ? "chevron.right" : "chevron.down")
                let color: NSColor = chevron.fold == nil ? .tertiaryLabelColor : .secondaryLabelColor
                PictureLayoutManager.draw(PictureLayoutManager.symbol(symbol, size: 9.5, color: color),
                                          centredIn: chevron.frame.offsetBy(dx: origin.x, dy: origin.y))
            }
            guard !controls.isEmpty || drag != nil else { return }
            // The text view clips its drawing to the text inset; the margin
            // is still its own to draw in.
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: dirtyRect.intersection(visibleRect)).setClip()
            for control in controls {
                let frame = control.frame.offsetBy(dx: origin.x, dy: origin.y)
                if control.fold != nil {
                    let symbol = control.folded ? "chevron.right" : "chevron.down"
                    PictureLayoutManager.draw(PictureLayoutManager.symbol(symbol, size: 9.5, color: .secondaryLabelColor),
                                              centredIn: frame)
                } else {
                    Self.drawHandle(in: frame)
                }
            }
            if let drag {
                NSColor.controlAccentColor.withAlphaComponent(0.1).setFill()
                for row in rows where NSIntersectionRange(row.characters, drag.block).length > 0 {
                    NSBezierPath(roundedRect: row.frame.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: 0, dy: 0.5),
                                 xRadius: 4, yRadius: 4).fill()
                }
                if let into = drag.target?.into {
                    let outline = NSBezierPath(roundedRect: into.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -2, dy: 0.5),
                                               xRadius: 5, yRadius: 5)
                    NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
                    outline.fill()
                    NSColor.controlAccentColor.setStroke()
                    outline.lineWidth = 1.5
                    outline.stroke()
                }
                if let y = drag.target?.lineY {
                    NSColor.controlAccentColor.setFill()
                    let padding = textContainer?.lineFragmentPadding ?? 0
                    let x = drag.target?.lineX ?? padding
                    NSBezierPath(roundedRect: NSRect(x: origin.x + x, y: origin.y + y - 1,
                                                     width: max(0, (textContainer?.size.width ?? 0) - padding - x), height: 2),
                                 xRadius: 1, yRadius: 1).fill()
                }
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        /// Six dots, two by three, as Notion's handle.
        private static func drawHandle(in frame: NSRect) {
            NSColor.secondaryLabelColor.setFill()
            let dot: CGFloat = 2.2
            for column in 0..<2 {
                for line in 0..<3 {
                    let x = frame.midX + (CGFloat(column) - 0.5) * 4.5 - dot / 2
                    let y = frame.midY + (CGFloat(line) - 1) * 4.5 - dot / 2
                    NSBezierPath(ovalIn: NSRect(x: x, y: y, width: dot, height: dot)).fill()
                }
            }
        }

        private static let pictureTypes: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff]

        override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
            Self.pictureTypes + super.readablePasteboardTypes.filter { !Self.pictureTypes.contains($0) }
        }

        override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
            Array(Set(super.acceptableDragTypes + Self.pictureTypes))
        }

        override func preferredPasteboardType(from availableTypes: [NSPasteboard.PasteboardType],
                                              restrictedToTypesFrom allowedTypes: [NSPasteboard.PasteboardType]?) -> NSPasteboard.PasteboardType? {
            if let picture = Self.pictureTypes.first(where: availableTypes.contains) { return picture }
            return super.preferredPasteboardType(from: availableTypes, restrictedToTypesFrom: allowedTypes)
        }

        override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
            if Self.pictureTypes.contains(type) {
                if let markdown = importMarkdown?(pboard) {
                    insertPictures(markdown)
                    return true
                }
                // Not a picture after all (a text file, a picture of some
                // copied text): what the pasteboard says in words.
                if pboard.types?.contains(.string) == true {
                    return super.readSelection(from: pboard, type: .string)
                }
            }
            return super.readSelection(from: pboard, type: type)
        }

        /// Puts the pictures' Markdown at the selection, on lines of their own,
        /// as one undoable edit.
        func insertPictures(_ markdown: String) {
            let full = string as NSString
            let range = selectedRange()
            let atLineStart = range.location == 0 || full.character(at: range.location - 1) == 10
            let end = NSMaxRange(range)
            let atLineEnd = end >= full.length || full.character(at: end) == 10
            let insertion = (atLineStart ? "" : "\n") + markdown + (atLineEnd ? "" : "\n")
            breakUndoCoalescing()
            insertText(insertion, replacementRange: range)
            breakUndoCoalescing()
        }
    }

    /// Hides each picture's Markdown and draws the picture over the space
    /// its first character is given, on a line made as tall as the picture.
    /// Checklists the same way: each `- [ ] ` behind a checkbox, and a
    /// folded checklist behind one chip.
    final class PictureLayoutManager: NSLayoutManager, NSLayoutManagerDelegate, NSTextStorageDelegate {
        var find: ((NSString) -> [Picture])?
        /// Open pictures get a pencil button beside the fold button.
        var editsPictures = false
        var drawsChecklists = false
        /// The chip's name for a checklist whose first item has no words.
        var checklistTitle = "Checklist"
        private var cached: [Hidden]?
        private var cachedChecklists: [ScratchpadChecklist]?
        private var cachedFoldables: [ScratchpadFoldable]?
        private var cachedCodeLines: [NSRange]?
        private var cachedEmptyNestedLines: [NSRange]?
        private static let maximumWidth: CGFloat = 240
        private static let maximumHeight: CGFloat = 150
        private static let gap: CGFloat = 6
        private static let chipHeight: CGFloat = 26
        private static let chipFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        private static let foldButton: CGFloat = 22
        /// Room after a checkbox before its words.
        private static let boxGap: CGFloat = 6

        /// Markdown drawn as something else.
        enum Element {
            case picture(Picture)
            case box(ScratchpadChecklist.Item)
            case foldedChecklist(ScratchpadChecklist)
            /// A folded heading or list item: its mark and the lines under
            /// it take no room, and nothing is drawn in their place.
            case foldedSection(ScratchpadFoldable)

            /// Drawn over the space its first character is given.
            var drawsInPlace: Bool {
                if case .foldedSection = self { return false }
                return true
            }

            /// Hides line breaks, so the lines it covers take no room.
            var hidesLines: Bool {
                switch self {
                case .foldedChecklist, .foldedSection: return true
                case .picture, .box: return false
                }
            }
        }

        struct Hidden {
            let range: NSRange
            let element: Element
        }

        /// What a click on the drawing does to the text.
        struct Edit {
            let range: NSRange
            let replacement: String
        }

        override init() {
            super.init()
            delegate = self
        }

        required init?(coder: NSCoder) { nil }

        var checklists: [ScratchpadChecklist] {
            if let cachedChecklists { return cachedChecklists }
            let found = drawsChecklists ? textStorage.map { ScratchpadSupport.checklists(in: $0.string as NSString) } ?? [] : []
            cachedChecklists = found
            return found
        }

        /// Headings and list items with lines under them.
        var foldables: [ScratchpadFoldable] {
            if let cachedFoldables { return cachedFoldables }
            let found = drawsChecklists ? textStorage.map { ScratchpadSupport.foldables(in: $0.string as NSString) } ?? [] : []
            cachedFoldables = found
            return found
        }

        /// The lines of only spaces inside an open checklist item, without
        /// their breaks: the line an open item keeps to type in.
        var emptyNestedLines: [NSRange] {
            if let cachedEmptyNestedLines { return cachedEmptyNestedLines }
            var found: [NSRange] = []
            if drawsChecklists, let storage = textStorage {
                let text = storage.string as NSString
                let items = Set(checklists.flatMap(\.items).map(\.line.location))
                for fold in foldables where !fold.folded && items.contains(fold.line.location) && fold.body.length > 1 {
                    let lines = NSRange(location: fold.body.location + 1, length: fold.body.length - 1)
                    text.enumerateSubstrings(in: lines, options: .byLines) { line, range, _, _ in
                        guard let line, !line.isEmpty, line.allSatisfy({ $0 == " " || $0 == "\t" }),
                              !found.contains(range) else { return }
                        found.append(range)
                    }
                }
            }
            cachedEmptyNestedLines = found
            return found
        }

        /// Everything drawn in place of Markdown. A fold takes everything
        /// inside it, and the outermost fold wins.
        var hidden: [Hidden] {
            if let cached { return cached }
            var folds = checklists.filter(\.folded).map { Hidden(range: $0.foldedRange, element: .foldedChecklist($0)) }
                + foldables.filter(\.folded).map { Hidden(range: $0.hiddenRange, element: .foldedSection($0)) }
            folds.sort { $0.range.location != $1.range.location ? $0.range.location < $1.range.location : $0.range.length > $1.range.length }
            var found: [Hidden] = []
            for fold in folds where !found.contains(where: { NSIntersectionRange($0.range, fold.range).length > 0 }) {
                found.append(fold)
            }
            let folded = found.map(\.range)
            func isFolded(_ range: NSRange) -> Bool {
                folded.contains { NSIntersectionRange($0, range).length > 0 || ($0.location < range.location && NSMaxRange($0) >= NSMaxRange(range)) }
            }
            for list in checklists where !list.folded {
                found += list.items.filter { !isFolded($0.marker) }.map { Hidden(range: $0.marker, element: .box($0)) }
            }
            let pictures = textStorage.map { find?($0.string as NSString) ?? [] } ?? []
            found += pictures.filter { !isFolded($0.range) }.map { Hidden(range: $0.range, element: .picture($0)) }
            found.sort { $0.range.location < $1.range.location }
            cached = found
            return found
        }

        override func processEditing(for textStorage: NSTextStorage, edited editMask: NSTextStorageEditActions,
                                     range newCharRange: NSRange, changeInLength delta: Int,
                                     invalidatedRange invalidatedCharRange: NSRange) {
            cached = nil
            cachedChecklists = nil
            cachedFoldables = nil
            cachedCodeLines = nil
            cachedEmptyNestedLines = nil
            // A line can turn into an item (or stop being one) by an edit
            // elsewhere on it, and a fold reaches over several lines, so the
            // invalidated span grows to whole lines, plus the line after.
            var invalidated = invalidatedCharRange
            if drawsChecklists {
                let text = textStorage.string as NSString
                let start = min(invalidated.location, text.length)
                var lines = text.lineRange(for: NSRange(location: start, length: min(invalidated.length, text.length - start)))
                if NSMaxRange(lines) < text.length {
                    lines = NSUnionRange(lines, text.lineRange(for: NSRange(location: NSMaxRange(lines), length: 0)))
                }
                invalidated = NSUnionRange(invalidated, lines)
                // Folding or unfolding hides or shows every item, well past
                // the line edited, so a checklist next to the edit is laid
                // out again whole.
                let reach = NSRange(location: max(0, lines.location - 1), length: lines.length + 2)
                for list in checklists {
                    let whole = NSUnionRange(list.foldedRange, list.items[0].line)
                    if NSIntersectionRange(whole, reach).length > 0 || NSLocationInRange(whole.location, reach) {
                        invalidated = NSUnionRange(invalidated, NSUnionRange(whole, list.items[list.items.count - 1].line))
                    }
                }
                for item in foldables where NSIntersectionRange(item.blockRange, reach).length > 0
                    || NSLocationInRange(item.blockRange.location, reach) {
                    invalidated = NSUnionRange(invalidated, item.blockRange)
                }
                invalidated = NSIntersectionRange(invalidated, NSRange(location: 0, length: text.length))
            }
            super.processEditing(for: textStorage, edited: editMask, range: newCharRange,
                                 changeInLength: delta, invalidatedRange: invalidated)
        }

        /// A line that wraps carries on under its own first words, not at
        /// the left edge: under an indented line's text, a bullet's words,
        /// or a checklist item's words past its box.
        func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                         range editedRange: NSRange, changeInLength delta: Int) {
            guard drawsChecklists, textStorage.length > 0 else { return }
            let text = textStorage.string as NSString
            let start = min(editedRange.location, text.length)
            let lines = text.lineRange(for: NSRange(location: start, length: min(editedRange.length, text.length - start)))
            let boxes = ScratchpadSupport.checklists(in: text).flatMap(\.items)
                .filter { NSIntersectionRange($0.line, lines).length > 0 }
            let fallback = firstTextView?.font ?? .systemFont(ofSize: fontSize)
            var changes: [(NSRange, CGFloat)] = []
            text.enumerateSubstrings(in: lines, options: [.byLines, .substringNotRequired]) { _, line, whole, _ in
                guard whole.length > 0 else { return }
                let font = textStorage.attribute(.font, at: whole.location, effectiveRange: nil) as? NSFont ?? fallback
                let indent = Self.hangingIndent(of: line, in: text, box: boxes.first { $0.line.location == line.location },
                                                font: font)
                var styled = NSRange()
                let current = textStorage.attribute(.paragraphStyle, at: whole.location,
                                                    longestEffectiveRange: &styled, in: whole) as? NSParagraphStyle
                if styled != whole || (current?.headIndent ?? 0) != indent { changes.append((whole, indent)) }
            }
            for (range, indent) in changes {
                let style = NSParagraphStyle.default.mutableCopy() as! NSMutableParagraphStyle
                style.headIndent = indent
                textStorage.addAttribute(.paragraphStyle, value: style, range: range)
            }
        }

        /// How far in a line's wrapped rows start: past its leading spaces
        /// and tabs, then past a bullet or number, or past a checkbox.
        static func hangingIndent(of line: NSRange, in text: NSString, box: ScratchpadChecklist.Item?,
                                  font: NSFont) -> CGFloat {
            var end = line.location
            if let box {
                end = box.marker.location
            } else {
                while end < NSMaxRange(line), [32, 9].contains(text.character(at: end)) { end += 1 }
                let rest = text.substring(with: NSRange(location: end, length: NSMaxRange(line) - end))
                if let bullet = rest.range(of: #"^(?:[-*+]|\d{1,9}[.)])[ \t]+(?=\S)"#, options: .regularExpression) {
                    end += (rest[bullet] as Substring).utf16.count
                }
            }
            guard end > line.location || box != nil else { return 0 }
            let tabs = NSParagraphStyle.default.tabStops.map(\.location)
            let interval = NSParagraphStyle.default.defaultTabInterval > 0 ? NSParagraphStyle.default.defaultTabInterval : 28
            var x: CGFloat = 0
            var run = ""
            func flush() {
                if !run.isEmpty { x += (run as NSString).size(withAttributes: [.font: font]).width; run = "" }
            }
            for index in line.location..<end {
                let unit = text.character(at: index)
                if unit == 9 {
                    flush()
                    x = tabs.first { $0 > x + 0.5 } ?? ((x / interval).rounded(.down) + 1) * interval
                } else {
                    run += String(utf16CodeUnits: [unit], count: 1)
                }
            }
            flush()
            if box != nil { x += (font.pointSize * 1.15).rounded() + boxGap }
            return x
        }

        private func element(containing index: Int) -> Hidden? {
            hidden.first { NSLocationInRange(index, $0.range) }
        }

        private func element(startingAt index: Int) -> Hidden? {
            hidden.first { $0.range.location == index }
        }

        private var fontSize: CGFloat { firstTextView?.font?.pointSize ?? PlainTextEditor.defaultFontSize }

        /// The checkbox's side: a little over the text's size, as in Notes.
        private var boxSize: CGFloat { (fontSize * 1.15).rounded() }

        private func chipWidth(title: String, trailing: String?, limit: CGFloat) -> CGFloat {
            let name = (title as NSString).size(withAttributes: [.font: Self.chipFont]).width
            let count = trailing.map { ($0 as NSString).size(withAttributes: [.font: Self.chipFont]).width + 8 } ?? 0
            return min(limit, (10 + 14 + 6 + name + count + 8 + 12 + 10).rounded(.up))
        }

        /// A folded picture is a chip as wide as its name needs; an open one
        /// is fitted into 240x150 and the text's width. A checkbox is a
        /// little square, and a folded checklist a chip like a picture's.
        private func size(of element: Element, in container: NSTextContainer?) -> NSSize {
            let padding = container?.lineFragmentPadding ?? 0
            let available = (container?.size.width ?? 300) - padding * 2
            let width = max(40, min(Self.maximumWidth, available))
            switch element {
            case .box:
                return NSSize(width: boxSize + Self.boxGap, height: boxSize)
            case .foldedSection:
                return .zero
            case .foldedChecklist(let list):
                return NSSize(width: chipWidth(title: chipTitle(list), trailing: chipCount(list),
                                               limit: max(40, min(360, available))),
                              height: Self.chipHeight)
            case .picture(let picture):
                if picture.collapsed {
                    return NSSize(width: chipWidth(title: picture.title, trailing: nil, limit: width), height: Self.chipHeight)
                }
                let natural = picture.image.size
                guard natural.width > 0, natural.height > 0 else { return NSSize(width: 0, height: 0) }
                let scale = min(1, width / natural.width, Self.maximumHeight / natural.height)
                return NSSize(width: (natural.width * scale).rounded(), height: (natural.height * scale).rounded())
            }
        }

        private func chipTitle(_ list: ScratchpadChecklist) -> String {
            list.title.isEmpty ? checklistTitle : list.title
        }

        private func chipCount(_ list: ScratchpadChecklist) -> String {
            "\(list.done)/\(list.items.count)"
        }

        func snapped(_ range: NSRange, from old: NSRange) -> NSRange {
            var start = range.location
            var end = NSMaxRange(range)
            let length = textStorage?.length ?? 0
            for item in hidden {
                let low = item.range.location
                let high = NSMaxRange(item.range)
                if range.length == 0 {
                    switch item.element {
                    case .box:
                        // The caret rests after a box, never before or in it,
                        // unless it steps left off the box on purpose.
                        guard start >= low, start < high else { continue }
                        start = old.location == high && old.length == 0 ? low : high
                        if start == low, old.location == low { start = high }
                    case .foldedSection:
                        // Nothing typed may land in the hidden lines: the
                        // caret stays at the end of the line that folds them,
                        // or steps on to the next line.
                        guard start > low, start <= high else { continue }
                        start = old.location <= low && high < length ? high + 1 : low
                    default:
                        guard start > low, start < high else { continue }
                        let forward = old.location <= low ? true : (old.location >= high ? false : start - low > high - start)
                        start = forward ? high : low
                    }
                    end = start
                } else {
                    if start > low, start < high { start = low }
                    if end > low, end < high { end = high }
                }
            }
            // On an open item's empty line the caret sits after the indent,
            // wherever the line was clicked, so what is typed goes inside the
            // item. Left (or the line's start) from there steps up out of it.
            if range.length == 0, let line = emptyNestedLines.first(where: { start >= $0.location && start < NSMaxRange($0) }) {
                let lineEnd = NSMaxRange(line)
                let stepsOut = old.length == 0 && old.location == lineEnd && line.location > 0
                    && (start == lineEnd - 1 || start == line.location)
                start = stepsOut ? line.location - 1 : lineEnd
                end = start
            }
            return NSRange(location: start, length: end - start)
        }

        /// The range widened to everything drawn in place of Markdown that it
        /// cuts into, or nil when it cuts into none.
        func wholePictures(around range: NSRange) -> NSRange? {
            var start = range.location
            var end = NSMaxRange(range)
            var touched = false
            for item in hidden {
                if case .foldedSection = item.element { continue }
                let low = item.range.location
                let high = NSMaxRange(item.range)
                let cuts = range.length == 0 ? (range.location > low && range.location < high)
                    : (range.location < high && NSMaxRange(range) > low)
                guard cuts else { continue }
                touched = true
                start = min(start, low)
                end = max(end, high)
            }
            return touched ? NSRange(location: start, length: end - start) : nil
        }

        /// A folded section an edit of `range` cuts into without taking all of
        /// it, which opens rather than losing lines nobody can see.
        func sectionCut(by range: NSRange) -> ScratchpadFoldable? {
            for item in hidden {
                guard case .foldedSection(let section) = item.element else { continue }
                let low = item.range.location
                let high = NSMaxRange(item.range)
                let inside = range.length == 0 ? (range.location > low && range.location <= high)
                    : (range.location < high && NSMaxRange(range) > low && !(range.location <= low && NSMaxRange(range) >= high))
                if inside { return section }
            }
            return nil
        }

        /// The folded section whose hidden lines start at `location`, the end
        /// of the line that folds them.
        func foldedSection(at location: Int) -> ScratchpadFoldable? {
            for item in hidden {
                if case .foldedSection(let section) = item.element, item.range.location == location { return section }
            }
            return nil
        }

        /// Line breaks inside a fold, which must not start lines.
        private func isFoldedBreak(_ index: Int, in item: Hidden) -> Bool {
            guard item.element.hidesLines, index != item.range.location || !item.element.drawsInPlace,
                  let storage = textStorage, index < storage.length else { return false }
            let unit = (storage.string as NSString).character(at: index)
            return unit == 10 || unit == 13 || unit == 0x2028 || unit == 0x2029
        }

        func layoutManager(_ layoutManager: NSLayoutManager,
                           shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                           properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
                           characterIndexes charIndexes: UnsafePointer<Int>,
                           font aFont: NSFont,
                           forGlyphRange glyphRange: NSRange) -> Int {
            guard !hidden.isEmpty else { return 0 }
            var changed = false
            var properties = [NSLayoutManager.GlyphProperty](repeating: [], count: glyphRange.length)
            for index in 0..<glyphRange.length {
                properties[index] = props[index]
                guard let item = element(containing: charIndexes[index]) else { continue }
                if (charIndexes[index] == item.range.location && item.element.drawsInPlace) || isFoldedBreak(charIndexes[index], in: item) {
                    properties[index] = .controlCharacter
                } else {
                    properties[index] = .null
                }
                changed = true
            }
            guard changed else { return 0 }
            properties.withUnsafeBufferPointer { buffer in
                layoutManager.setGlyphs(glyphs, properties: buffer.baseAddress!, characterIndexes: charIndexes,
                                        font: aFont, forGlyphRange: glyphRange)
            }
            return glyphRange.length
        }

        func layoutManager(_ layoutManager: NSLayoutManager,
                           shouldUse action: NSLayoutManager.ControlCharacterAction,
                           forControlCharacterAt charIndex: Int) -> NSLayoutManager.ControlCharacterAction {
            guard let item = element(containing: charIndex) else { return action }
            if item.range.location == charIndex, item.element.drawsInPlace { return .whitespace }
            return isFoldedBreak(charIndex, in: item) ? .zeroAdvancement : action
        }

        func layoutManager(_ layoutManager: NSLayoutManager,
                           boundingBoxForControlGlyphAt glyphIndex: Int,
                           for textContainer: NSTextContainer,
                           proposedLineFragment proposedRect: NSRect,
                           glyphPosition: NSPoint,
                           characterIndex charIndex: Int) -> NSRect {
            guard let item = element(startingAt: charIndex), item.element.drawsInPlace else { return .zero }
            let size = size(of: item.element, in: textContainer)
            if case .box = item.element {
                // Only the advance matters: the box is drawn on the line's text.
                return NSRect(x: 0, y: 0, width: size.width, height: 0)
            }
            return NSRect(origin: .zero, size: size)
        }

        /// The line holding a picture or a folded checklist grows to its
        /// height, with a little room above and below. Lines a fold hides
        /// take no room at all.
        func layoutManager(_ layoutManager: NSLayoutManager,
                           shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                           lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
                           baselineOffset: UnsafeMutablePointer<CGFloat>,
                           in textContainer: NSTextContainer,
                           forGlyphRange glyphRange: NSRange) -> Bool {
            let characters = characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            if let tall = hidden.first(where: { item in
                switch item.element {
                case .box, .foldedSection: return false
                case .picture, .foldedChecklist: return NSLocationInRange(item.range.location, characters)
                }
            }) {
                let height = size(of: tall.element, in: textContainer).height + Self.gap * 2
                let extra = height - lineFragmentRect.pointee.height
                guard extra > 0 else { return false }
                lineFragmentRect.pointee.size.height += extra
                lineFragmentUsedRect.pointee.size.height += extra
                baselineOffset.pointee += extra
                return true
            }
            if characters.length > 0, let fold = hidden.first(where: { item in
                guard item.element.hidesLines else { return false }
                return characters.location > item.range.location && NSMaxRange(characters) <= NSMaxRange(item.range) + 1
            }) {
                // The last hidden line keeps the gap after it, so a folded
                // row stands apart from the next as it did open.
                let endsFold = NSMaxRange(characters) == NSMaxRange(fold.range) + 1
                let gap = endsFold ? max(0, lineFragmentRect.pointee.height - lineFragmentUsedRect.pointee.height) : 0
                lineFragmentRect.pointee.size.height = gap
                lineFragmentUsedRect.pointee.size.height = 0
                baselineOffset.pointee = 0
                return true
            }
            return false
        }

        /// The room after a block: each line Return ends is a block of its
        /// own and stands apart; a line Shift-Return ends (two spaces before
        /// its break) runs on into the next with no gap, as do a code block's
        /// lines.
        var blockSpacing: CGFloat { (fontSize * 0.55).rounded() }

        private var codeLines: [NSRange] {
            if let cachedCodeLines { return cachedCodeLines }
            let found = textStorage.map { ScratchpadSupport.codeLines(in: $0.string as NSString) } ?? []
            cachedCodeLines = found
            return found
        }

        func layoutManager(_ layoutManager: NSLayoutManager,
                           paragraphSpacingAfterGlyphAt glyphIndex: Int,
                           withProposedLineFragmentRect rect: NSRect) -> CGFloat {
            guard drawsChecklists, let storage = textStorage, storage.length > 0 else { return 0 }
            let index = min(characterIndexForGlyph(at: glyphIndex), storage.length - 1)
            if hidden.contains(where: { $0.element.hidesLines && NSLocationInRange(index, $0.range) }) { return 0 }
            let text = storage.string as NSString
            var lineEnd = 0
            var contentsEnd = 0
            var lineStart = 0
            text.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: index, length: 0))
            // A line with no break after it has nothing to stand apart from.
            // One Return just ended does, even before anything is typed
            // under it: the new line opens at its final place, not tight
            // against it and then pushed down by a later layout.
            guard lineEnd > contentsEnd else { return 0 }
            let line = text.substring(with: NSRange(location: lineStart, length: contentsEnd - lineStart))
            if ScratchpadSupport.endsInSoftBreak(line) { return 0 }
            let code = codeLines
            if !code.isEmpty, code.contains(where: { $0.location == lineStart }),
               code.contains(where: { $0.location == lineEnd }) { return 0 }
            return blockSpacing
        }

        /// Checked items read as done: grey and struck through, as in the
        /// formatted reading.
        func layoutManager(_ layoutManager: NSLayoutManager,
                           shouldUseTemporaryAttributes attrs: [NSAttributedString.Key: Any] = [:],
                           forDrawingToScreen toScreen: Bool,
                           atCharacterIndex charIndex: Int,
                           effectiveRange effectiveCharRange: NSRangePointer?) -> [NSAttributedString.Key: Any]? {
            guard drawsChecklists else { return attrs }
            let done = checklists.filter { !$0.folded }.flatMap(\.items).filter(\.checked).map(\.text)
            func narrow(to range: NSRange) {
                guard let effectiveCharRange else { return }
                let current = effectiveCharRange.pointee
                let both = NSIntersectionRange(current, range)
                if both.length > 0 { effectiveCharRange.pointee = both }
            }
            if let range = done.first(where: { NSLocationInRange(charIndex, $0) }) {
                narrow(to: range)
                var styled = attrs
                styled[.foregroundColor] = NSColor.secondaryLabelColor
                styled[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                styled[.strikethroughColor] = NSColor.secondaryLabelColor
                return styled
            }
            let next = done.map(\.location).filter { $0 > charIndex }.min() ?? Int.max
            narrow(to: NSRange(location: charIndex, length: next == Int.max ? Int.max / 2 : next - charIndex))
            return attrs
        }

        /// Where an element is drawn, in text container coordinates.
        private func frame(of item: Hidden) -> NSRect {
            let glyph = glyphIndexForCharacter(at: item.range.location)
            let container = textContainer(forGlyphAt: glyph, effectiveRange: nil)
            let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let position = location(forGlyphAt: glyph)
            let size = size(of: item.element, in: container)
            if case .box = item.element {
                // Centred on the text's own height, from the baseline up.
                let font = firstTextView?.font ?? .systemFont(ofSize: fontSize)
                let baseline = line.minY + position.y
                let middle = baseline - (font.ascender + font.descender) / 2
                return NSRect(x: line.minX + position.x, y: (middle - size.height / 2).rounded(),
                              width: size.height, height: size.height)
            }
            return NSRect(x: line.minX + position.x, y: line.minY + Self.gap, width: size.width, height: size.height)
        }

        /// The round fold button in an open picture's top-right corner.
        private static func foldButtonFrame(in frame: NSRect) -> NSRect {
            NSRect(x: frame.maxX - foldButton - 6, y: frame.minY + 6, width: foldButton, height: foldButton)
        }

        private static func editButtonFrame(in frame: NSRect) -> NSRect {
            foldButtonFrame(in: frame).offsetBy(dx: -(foldButton + 4), dy: 0)
        }

        /// The open picture whose pencil button is at `point`.
        func pictureToEdit(at point: NSPoint) -> Picture? {
            guard editsPictures else { return nil }
            for item in hidden {
                guard case .picture(let picture) = item.element, !picture.collapsed,
                      Self.editButtonFrame(in: frame(of: item)).insetBy(dx: -3, dy: -3).contains(point) else { continue }
                return picture
            }
            return nil
        }

        /// One line as it shows: a line of the text with its wraps, and the
        /// lines a fold hides behind it.
        struct Row {
            /// From the line's start to the next row's start.
            let characters: NSRange
            /// Its visible line fragments, in container coordinates.
            let frame: NSRect
            /// Where a control in the margin before it is centred.
            let controlCentre: NSPoint
            let isBlank: Bool
        }

        /// Every visible row, top to bottom.
        func rows() -> [Row] {
            guard let storage = textStorage, let container = textContainers.first, storage.length > 0 else { return [] }
            ensureLayout(for: container)
            let text = storage.string as NSString
            var found: [(start: Int, end: Int, frame: NSRect, first: NSRect)] = []
            enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: numberOfGlyphs)) { rect, used, _, glyphs, _ in
                let characters = self.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                let startsLine = characters.location == 0 || text.character(at: characters.location - 1) == 10
                if rect.height > 0, startsLine || found.isEmpty {
                    found.append((characters.location, NSMaxRange(characters), rect, NSRect(x: rect.minX, y: used.minY, width: rect.width, height: used.height)))
                } else if !found.isEmpty {
                    found[found.count - 1].end = NSMaxRange(characters)
                    if rect.height > 0 { found[found.count - 1].frame = found[found.count - 1].frame.union(rect) }
                }
            }
            return found.map { row in
                let line = text.lineRange(for: NSRange(location: row.start, length: 0))
                let content = text.substring(with: NSRange(location: row.start, length: NSMaxRange(line) - row.start))
                let blank = content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let indent = content.prefix { $0 == " " || $0 == "\t" }.utf16.count
                let glyph = glyphIndexForCharacter(at: min(row.start + indent, storage.length - 1))
                let fragment = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let x = fragment.minX + location(forGlyphAt: glyph).x
                return Row(characters: NSRange(location: row.start, length: row.end - row.start), frame: row.frame,
                           controlCentre: NSPoint(x: x - 10, y: row.first.midY), isBlank: blank)
            }
        }

        /// Where a visible checklist item's words start, in container
        /// coordinates: just past its box.
        func wordsX(of item: ScratchpadChecklist.Item) -> CGFloat? {
            guard hidden.contains(where: { $0.range == item.marker }) else { return nil }
            let glyph = glyphIndexForCharacter(at: item.marker.location)
            let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            guard line.height > 0 else { return nil }
            return line.minX + location(forGlyphAt: glyph).x + boxSize + Self.boxGap
        }

        /// Each visible checklist item's fold chevron, just after its words:
        /// the item, the fold of the lines under it (nil when it has none),
        /// and the chevron's frame in container coordinates.
        func itemChevrons() -> [(item: ScratchpadChecklist.Item, fold: ScratchpadFoldable?, frame: NSRect)] {
            guard let storage = textStorage, storage.length > 0 else { return [] }
            let font = firstTextView?.font ?? .systemFont(ofSize: fontSize)
            return hidden.compactMap { hidden -> (ScratchpadChecklist.Item, ScratchpadFoldable?, NSRect)? in
                guard case .box(let item) = hidden.element else { return nil }
                let fold = foldables.first { $0.line.location == item.line.location }
                let textEnd = fold?.marker?.location ?? NSMaxRange(item.line)
                let last = max(item.marker.location, textEnd - 1)
                let glyph = glyphIndexForCharacter(at: min(last, storage.length - 1))
                let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                guard line.height > 0 else { return nil }
                let rect = boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainers[0])
                let baseline = line.minY + location(forGlyphAt: glyph).y
                let middle = baseline - (font.ascender + font.descender) / 2
                let side: CGFloat = 16
                return (item, fold, NSRect(x: rect.maxX + 4, y: (middle - side / 2).rounded(), width: side, height: side))
            }
        }

        /// What a click at `point` does: a checkbox checks or unchecks its
        /// item, a fold chevron or a folded checklist folds or unfolds it,
        /// and a picture's fold control folds or unfolds the picture.
        func edit(at point: NSPoint) -> Edit? {
            for item in hidden {
                let frame = frame(of: item)
                switch item.element {
                case .box(let box):
                    guard frame.insetBy(dx: -3, dy: -3).contains(point), let storage = textStorage,
                          let toggle = ScratchpadSupport.taskToggleEdit(box: box.box, in: storage.string) else { continue }
                    return Edit(range: toggle.range, replacement: toggle.replacement)
                case .foldedChecklist(let list):
                    guard frame.contains(point) else { continue }
                    return Edit(range: list.foldEdit.range, replacement: list.foldEdit.replacement)
                case .picture(let picture):
                    let hit = picture.collapsed ? frame.contains(point)
                        : Self.foldButtonFrame(in: frame).insetBy(dx: -3, dy: -3).contains(point)
                    guard hit else { continue }
                    return Edit(range: picture.range, replacement: picture.toggledMarkdown)
                case .foldedSection:
                    continue
                }
            }
            return nil
        }

        /// Whether the pointer over `point` is on something a click works.
        func isControl(at point: NSPoint) -> Bool {
            return hidden.contains { item in
                let frame = frame(of: item)
                switch item.element {
                case .box: return frame.insetBy(dx: -3, dy: -3).contains(point)
                case .foldedChecklist: return frame.contains(point)
                case .picture(let picture):
                    if !picture.collapsed, editsPictures,
                       Self.editButtonFrame(in: frame).insetBy(dx: -3, dy: -3).contains(point) { return true }
                    return picture.collapsed ? frame.contains(point)
                        : Self.foldButtonFrame(in: frame).insetBy(dx: -3, dy: -3).contains(point)
                case .foldedSection:
                    return false
                }
            }
        }

        static func symbol(_ name: String, size: CGFloat, color: NSColor, weight: NSFont.Weight = .semibold) -> NSImage? {
            NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: weight)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [color])))
        }

        static func draw(_ image: NSImage?, centredIn rect: NSRect) {
            guard let image else { return }
            let size = image.size
            image.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                                  width: size.width, height: size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }

        /// Grey chip: an icon, a name cut short with an ellipsis, an optional
        /// count, and a chevron that opens it.
        private func drawChip(icon: String, title: String, trailing: String?, in frame: NSRect, selected: Bool) {
            let shape = NSBezierPath(roundedRect: frame, xRadius: 7, yRadius: 7)
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            shape.fill()
            if selected {
                NSColor.controlAccentColor.setStroke()
                shape.lineWidth = 2
                shape.stroke()
            }
            Self.draw(Self.symbol(icon, size: 11, color: .secondaryLabelColor),
                      centredIn: NSRect(x: frame.minX + 10, y: frame.minY, width: 14, height: frame.height))
            Self.draw(Self.symbol("chevron.down", size: 9.5, color: .secondaryLabelColor),
                      centredIn: NSRect(x: frame.maxX - 10 - 12, y: frame.minY, width: 12, height: frame.height))
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let attributes: [NSAttributedString.Key: Any] = [.font: Self.chipFont, .foregroundColor: NSColor.labelColor,
                                                             .paragraphStyle: paragraph]
            let textHeight = ceil(Self.chipFont.ascender - Self.chipFont.descender)
            var countWidth: CGFloat = 0
            if let trailing {
                let countAttributes: [NSAttributedString.Key: Any] = [.font: Self.chipFont,
                                                                      .foregroundColor: NSColor.secondaryLabelColor]
                countWidth = (trailing as NSString).size(withAttributes: countAttributes).width
                let x = frame.maxX - (8 + 12 + 10) - countWidth
                (trailing as NSString).draw(at: NSPoint(x: x, y: frame.midY - textHeight / 2), withAttributes: countAttributes)
                countWidth += 8
            }
            let textRect = NSRect(x: frame.minX + 10 + 14 + 6, y: frame.midY - textHeight / 2,
                                  width: max(0, frame.width - (10 + 14 + 6) - (8 + 12 + 10) - countWidth), height: textHeight)
            (title as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                     attributes: attributes)
        }

        /// A round box as in Notes: an empty ring, or filled with a tick.
        private func drawBox(checked: Bool, in frame: NSRect) {
            let configuration = NSImage.SymbolConfiguration(pointSize: frame.height * 0.9, weight: .regular)
                .applying(checked
                    ? NSImage.SymbolConfiguration(paletteColors: [.white, .controlAccentColor])
                    : NSImage.SymbolConfiguration(hierarchicalColor: .tertiaryLabelColor))
            let symbol = NSImage(systemSymbolName: checked ? "checkmark.circle.fill" : "circle", accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration)
            Self.draw(symbol, centredIn: frame)
        }

        override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
            super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
            let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
            let selection = (firstTextView?.selectedRanges.map(\.rangeValue)) ?? []
            for item in hidden where item.element.drawsInPlace && NSLocationInRange(item.range.location, characters) {
                let frame = frame(of: item).offsetBy(dx: origin.x, dy: origin.y)
                let selected = selection.contains { $0.length > 0 && NSIntersectionRange($0, item.range).length > 0 }
                switch item.element {
                case .box(let box):
                    drawBox(checked: box.checked, in: frame)
                case .foldedChecklist(let list):
                    drawChip(icon: "checklist", title: chipTitle(list), trailing: chipCount(list), in: frame, selected: selected)
                case .foldedSection:
                    continue
                case .picture(let picture):
                    if picture.collapsed {
                        drawChip(icon: "link", title: picture.title, trailing: nil, in: frame, selected: selected)
                        continue
                    }
                    let shape = NSBezierPath(roundedRect: frame, xRadius: 8, yRadius: 8)
                    NSGraphicsContext.saveGraphicsState()
                    shape.addClip()
                    picture.image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1,
                                       respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
                    NSGraphicsContext.restoreGraphicsState()
                    // The fold button: a dark round chip with a chevron.
                    let button = Self.foldButtonFrame(in: frame)
                    NSColor.black.withAlphaComponent(0.45).setFill()
                    NSBezierPath(ovalIn: button).fill()
                    Self.draw(Self.symbol("chevron.up", size: 9.5, color: .white), centredIn: button)
                    if editsPictures {
                        let edit = Self.editButtonFrame(in: frame)
                        NSColor.black.withAlphaComponent(0.45).setFill()
                        NSBezierPath(ovalIn: edit).fill()
                        Self.draw(Self.symbol("pencil", size: 10.5, color: .white), centredIn: edit)
                    }
                    let rim = selected ? NSColor.controlAccentColor : NSColor.separatorColor
                    rim.setStroke()
                    shape.lineWidth = selected ? 3 : 1
                    shape.stroke()
                }
            }
        }
    }
}
