// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// Words typed on the screen while Explain records (the bar's text button or
/// `⇧T`): a click puts a box there and he types. Return or a click elsewhere
/// keeps the words, Esc drops them. A kept box stays a few seconds, like a pen
/// line, and is in the recorded pictures.
///
/// The box takes the keyboard while it is typed in, but Vorssaint never comes
/// forward: the app he explains stays in front and gets the keys back after.
@MainActor
final class ExplainTextBox {
    static let holdTime: TimeInterval = 5
    static let fadeTime: TimeInterval = 0.5
    private static let maximumWidth: CGFloat = 460
    private static let padding = NSSize(width: 11, height: 6)
    private static let font = NSFont.systemFont(ofSize: 24, weight: .semibold)

    enum End { case kept(String), dropped, droppedEmpty }
    /// Once, when typing ends.
    var onEnd: ((End) -> Void)?
    /// When the box has faded and is off the screen.
    var onGone: (() -> Void)?

    private let panel: BoxPanel
    private let textView: BoxTextView
    private let screen: NSRect
    /// Where he clicked: the box's left end at half its height.
    private let anchor: NSPoint
    private var fade: DispatchWorkItem?
    private(set) var isTyping = true

    var frame: NSRect { panel.frame }
    var windowNumber: Int { panel.windowNumber }
    var words: String { textView.string.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(at point: NSPoint, on screen: NSRect, level: NSWindow.Level) {
        self.anchor = point
        self.screen = screen
        panel = BoxPanel(contentRect: NSRect(origin: point, size: NSSize(width: 40, height: 40)),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = level
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        textView = BoxTextView(frame: .zero)
        textView.isRichText = false
        textView.font = Self.font
        textView.textColor = .white
        textView.insertionPointColor = .white
        textView.drawsBackground = false
        textView.allowsUndo = true
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = false
        // What he types is what the agent reads: nothing is "corrected",
        // least of all a Danish word in an English sentence.
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.inlinePredictionType = .no

        let background = NSView()
        background.wantsLayer = true
        background.layer?.backgroundColor = ExplainPen.inkColor.cgColor
        background.layer?.cornerRadius = 10
        background.layer?.cornerCurve = .continuous
        // A white edge, like the pen's lines.
        background.layer?.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
        background.layer?.borderWidth = 1.5
        background.addSubview(textView)
        panel.contentView = background

        textView.onChange = { [weak self] in self?.fit() }
        textView.onReturn = { [weak self] in self?.finish() }
        textView.onEscape = { [weak self] in self?.drop() }
    }

    func open() {
        fit()
        // The headless probe must never take the keyboard.
        if ExplainPen.probeLevel == nil {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
        panel.makeFirstResponder(textView)
    }

    /// For the headless probe.
    func typeForProbe(_ text: String) { textView.insertText(text, replacementRange: textView.selectedRange()) }

    /// Hugs the words, wraps at `maximumWidth`, and stays on the screen.
    private func fit() {
        let shown = textView.string.isEmpty ? " " : textView.string
        let limit = Self.maximumWidth
        // A trailing line break needs its own line.
        let measured = (shown.hasSuffix("\n") ? shown + " " : shown) as NSString
        let text = measured.boundingRect(with: NSSize(width: limit, height: .greatestFiniteMagnitude),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading],
                                         attributes: [.font: Self.font])
        let line = ceil(Self.font.ascender - Self.font.descender + Self.font.leading)
        // Room for the caret after the last letter.
        let width = min(limit, ceil(text.width) + 3), height = max(line, ceil(text.height))
        let size = NSSize(width: max(width, 14) + Self.padding.width * 2, height: height + Self.padding.height * 2)
        let top = anchor.y + (line + Self.padding.height * 2) / 2
        let origin = NSPoint(x: max(screen.minX + 6, min(anchor.x, screen.maxX - size.width - 6)),
                             y: max(screen.minY + 6, min(top, screen.maxY - 6) - size.height))
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        textView.frame = NSRect(x: Self.padding.width, y: Self.padding.height,
                                width: size.width - Self.padding.width * 2, height: height)
        textView.textContainer?.size = NSSize(width: size.width - Self.padding.width * 2, height: .greatestFiniteMagnitude)
    }

    /// Keeps the words (or drops an empty box).
    func finish() {
        guard isTyping else { return }
        let words = self.words
        guard !words.isEmpty else { return drop() }
        isTyping = false
        if textView.string != words { textView.string = words; fit() }
        // No caret in the picture.
        textView.isSelectable = false
        textView.isEditable = false
        textView.insertionPointColor = .clear
        letGoOfKeyboard()
        let work = DispatchWorkItem { MainActor.assumeIsolated { [weak self] in self?.fadeOut() } }
        fade = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdTime, execute: work)
        onEnd?(.kept(words))
    }

    func drop() {
        guard isTyping else { return }
        isTyping = false
        let empty = words.isEmpty
        close()
        onEnd?(empty ? .droppedEmpty : .dropped)
    }

    /// Off the screen at once.
    func close() {
        fade?.cancel()
        fade = nil
        panel.canTakeKeys = false
        panel.orderOut(nil)
    }

    /// Only ordering a key panel out gives the keyboard back to the app in
    /// front, so it goes out and straight back in as a picture of itself.
    private func letGoOfKeyboard() {
        panel.canTakeKeys = false
        panel.ignoresMouseEvents = true
        NSAnimationContext.beginGrouping()
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
        panel.orderFrontRegardless()
        NSAnimationContext.endGrouping()
    }

    private func fadeOut() {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.fadeTime
            panel.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated { [weak self] in
                self?.close()
                self?.onGone?()
            }
        })
    }

    private final class BoxPanel: NSPanel {
        var canTakeKeys = true
        override var canBecomeKey: Bool { canTakeKeys }
        override var canBecomeMain: Bool { false }

        /// Vorssaint's menu isn't the one in front, so its Edit keys are handled here.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            guard let view = firstResponder as? NSTextView, flags.contains(.command) else {
                return super.performKeyEquivalent(with: event)
            }
            switch (event.charactersIgnoringModifiers?.lowercased(), flags) {
            case ("v", [.command]): view.pasteAsPlainText(nil)
            case ("c", [.command]): view.copy(nil)
            case ("x", [.command]): view.cut(nil)
            case ("a", [.command]): view.selectAll(nil)
            case ("z", [.command]): view.undoManager?.undo()
            case ("z", [.command, .shift]): view.undoManager?.redo()
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
    }

    private final class BoxTextView: NSTextView {
        var onChange: (() -> Void)?
        var onReturn: (() -> Void)?
        var onEscape: (() -> Void)?

        override func didChangeText() {
            super.didChangeText()
            onChange?()
        }

        override func doCommand(by selector: Selector) {
            switch selector {
            case #selector(insertNewline(_:)):
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                    insertNewlineIgnoringFieldEditor(nil)
                } else {
                    onReturn?()
                }
            case #selector(cancelOperation(_:)): onEscape?()
            default: super.doCommand(by: selector)
            }
        }
    }
}
