// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// How long each scratchpad keeps text that nobody edits. The check runs only
/// when the panel opens, against the stored edit dates, so the feature needs
/// no timer at all.
enum ScratchpadRetention: String, CaseIterable {
    case never
    case day
    case week
    case month

    /// Seconds the text may sit unedited before it clears; nil keeps forever.
    var maxIdleInterval: TimeInterval? {
        switch self {
        case .never: return nil
        case .day: return 86_400
        case .week: return 7 * 86_400
        case .month: return 30 * 86_400
        }
    }

    /// Corrupt or unknown stored values fall back to keeping the text.
    static func sanitized(_ rawValue: String?) -> ScratchpadRetention {
        guard let rawValue,
              let retention = ScratchpadRetention(rawValue: rawValue) else {
            return .never
        }
        return retention
    }
}

struct ScratchpadMarkdownBlock: Equatable {
    enum Kind: Equatable {
        case paragraph
        case heading(Int)
        case unorderedListItem(depth: Int)
        /// A `- [ ]` or `- [x]` item; `box` is the UTF-16 offset of its `[`
        /// in the text, so a click edits the very box it was drawn from.
        case taskListItem(depth: Int, checked: Bool, box: Int)
        case orderedListItem(ordinal: Int, depth: Int)
        case quote(depth: Int)
        case code
        case thematicBreak
    }

    let kind: Kind
    let containerID: Int?
    let text: AttributedString
    /// The quotes around a list item, which its reading keeps ahead of its
    /// marker; a quote's own paragraphs carry their depth in `kind`.
    var quoteDepth = 0
}

struct ScratchpadPad: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    var text: String
    var modifiedAt: Date?
    /// Pinned pads head the sidebar. Stored only while true (`nil` = not
    /// pinned), so older files and unpinned pads read the same.
    var pinned: Bool? = nil

    var isPinned: Bool { pinned == true }

    // The store skips equal documents. Even with the same timestamp, a
    // different spelling of the same characters can move a task's NSRange.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.modifiedAt == rhs.modifiedAt
            && lhs.pinned == rhs.pinned && (lhs.text as NSString).isEqual(to: rhs.text)
    }
}

/// The whole scratchpad state travels as one small document. Stable ids keep
/// selection independent from names, while array order is the tab order.
struct ScratchpadDocument: Codable, Equatable {
    static let maximumNameLength = 40

    var pads: [ScratchpadPad]
    var selectedID: UUID

    static func initial(defaultName: String,
                        id: UUID = UUID(),
                        text: String = "",
                        modifiedAt: Date? = nil) -> ScratchpadDocument {
        let name = ScratchpadSupport.nextPadName(defaultName: defaultName, existingNames: [])
        let pad = ScratchpadPad(id: id,
                                name: name,
                                text: text,
                                modifiedAt: text.isEmpty ? nil : modifiedAt)
        return ScratchpadDocument(pads: [pad], selectedID: pad.id)
    }

    static func decoded(_ data: Data?, defaultName: String) -> ScratchpadDocument? {
        guard let data,
              let decoded = try? JSONDecoder().decode(ScratchpadDocument.self, from: data)
        else { return nil }
        return decoded.sanitized(defaultName: defaultName)
    }

    func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }

    func sanitized(defaultName: String) -> ScratchpadDocument {
        var seen = Set<UUID>()
        var cleanPads: [ScratchpadPad] = []
        for pad in pads where seen.insert(pad.id).inserted {
            let fallback = ScratchpadSupport.nextPadName(defaultName: defaultName,
                                                         existingNames: cleanPads.map(\.name))
            let name = ScratchpadSupport.sanitizedPadName(pad.name)
            cleanPads.append(ScratchpadPad(id: pad.id,
                                           name: name.isEmpty ? fallback : name,
                                           text: pad.text,
                                           modifiedAt: pad.text.isEmpty ? nil : pad.modifiedAt,
                                           pinned: pad.isPinned ? true : nil))
        }
        guard !cleanPads.isEmpty else { return .initial(defaultName: defaultName) }
        let selection = cleanPads.contains(where: { $0.id == selectedID })
            ? selectedID : cleanPads[0].id
        return ScratchpadDocument(pads: cleanPads, selectedID: selection)
    }

    func addingPad(defaultName: String, id: UUID = UUID()) -> ScratchpadDocument {
        var next = self
        let name = ScratchpadSupport.nextPadName(defaultName: defaultName,
                                                 existingNames: pads.map(\.name))
        next.pads.append(ScratchpadPad(id: id, name: name, text: "", modifiedAt: nil))
        next.selectedID = id
        return next
    }

    /// Deleted text back as a new pad, selected. A pad that had its own
    /// name gets it back; one named by default gets the next default name.
    func restoring(_ entry: ScratchpadDeletedText, defaultName: String, now: Date,
                   id: UUID = UUID()) -> ScratchpadDocument {
        var next = addingPad(defaultName: defaultName, id: id)
        let name = ScratchpadSupport.sanitizedPadName(entry.name)
        if !name.isEmpty, !ScratchpadSupport.isGeneratedName(name, defaultName: defaultName) {
            next.pads[next.pads.count - 1].name = name
        }
        next.pads[next.pads.count - 1].text = entry.text
        next.pads[next.pads.count - 1].modifiedAt = entry.text.isEmpty ? nil : now
        return next
    }

    func selecting(_ id: UUID) -> ScratchpadDocument? {
        guard pads.contains(where: { $0.id == id }) else { return nil }
        var next = self
        next.selectedID = id
        return next
    }

    func renaming(_ id: UUID, to proposedName: String) -> ScratchpadDocument? {
        let name = ScratchpadSupport.sanitizedPadName(proposedName)
        guard !name.isEmpty, let index = pads.firstIndex(where: { $0.id == id }) else { return nil }
        var next = self
        next.pads[index].name = name
        return next
    }

    /// Pins the pad, or unpins a pinned one.
    func togglingPin(_ id: UUID) -> ScratchpadDocument? {
        guard let index = pads.firstIndex(where: { $0.id == id }) else { return nil }
        var next = self
        next.pads[index].pinned = pads[index].isPinned ? nil : true
        return next
    }

    func removing(_ id: UUID) -> ScratchpadDocument? {
        guard pads.count > 1, let index = pads.firstIndex(where: { $0.id == id }) else { return nil }
        var next = self
        next.pads.remove(at: index)
        if selectedID == id {
            next.selectedID = next.pads[min(index, next.pads.count - 1)].id
        }
        return next
    }

    mutating func updateSelectedText(_ text: String, modifiedAt: Date) {
        guard let index = pads.firstIndex(where: { $0.id == selectedID }),
              !(pads[index].text as NSString).isEqual(to: text) else { return }
        pads[index].text = text
        pads[index].modifiedAt = text.isEmpty ? nil : modifiedAt
    }

    mutating func applyRetention(_ retention: ScratchpadRetention, now: Date) {
        for index in pads.indices where ScratchpadSupport.shouldClear(
            lastEdited: pads[index].modifiedAt, now: now, retention: retention
        ) {
            pads[index].text = ""
            pads[index].modifiedAt = nil
        }
    }
}

/// What the keyboard means while the pad has focus. Tabs mirror the browser:
/// Command-T opens one and Command-W closes one, or hides the pad when only the
/// last tab remains. Command-F is the system's own find, which the text view
/// already knows how to run, and Command-G and Shift-Command-G step through
/// its matches, since no menu in the app carries them. One table, so both
/// pads answer the same keys. `commandOnly` is Command without Control or
/// Option; Shift is its own flag because only G takes it.
enum ScratchpadFocusedShortcut {
    enum Action: Equatable {
        case createPad
        case closeSelectedPad
        case hidePad
        case find
        case findNext
        case findPrevious
        /// Shift-Command-L, as in Apple Notes: the line (or selected lines)
        /// becomes a checklist, or stops being one.
        case checklist
    }

    static func action(charactersIgnoringModifiers: String?,
                       commandOnly: Bool,
                       shift: Bool = false,
                       canClosePad: Bool) -> Action? {
        guard commandOnly else { return nil }
        switch charactersIgnoringModifiers?.lowercased() {
        case "g":
            return shift ? .findPrevious : .findNext
        case "l" where shift:
            return .checklist
        case _ where shift:
            return nil
        case "t":
            return .createPad
        case "w":
            return canClosePad ? .closeSelectedPad : .hidePad
        case "f":
            return .find
        default:
            return nil
        }
    }
}

enum ScratchpadSupport {
    /// The fill sits over the existing material: zero preserves the familiar
    /// frosted pad, while one fully covers what is behind the window.
    static let backgroundOpacityRange: ClosedRange<Double> = 0...1

    /// The size the whole pad draws at, for anyone who finds the editor's own
    /// 13 small to live in. It is a preference rather than a mark: plain text cannot carry a
    /// point size, so one selection cannot differ from another, and the heading
    /// levels are the format's own way of making words bigger. They step up
    /// from whatever this is set to. Untouched, the pad keeps the 13 it drew
    /// at before there was a choice.
    static let defaultTextSize: Double = 13
    static let textSizeRange: ClosedRange<Double> = 10...22

    static func sanitizedTextSize(_ value: Double) -> Double {
        guard value.isFinite else { return defaultTextSize }
        return min(max(value.rounded(), textSizeRange.lowerBound), textSizeRange.upperBound)
    }

    static func sanitizedBackgroundOpacity(_ value: Double) -> Double {
        guard value.isFinite else { return backgroundOpacityRange.upperBound }
        return min(max(value, backgroundOpacityRange.lowerBound), backgroundOpacityRange.upperBound)
    }

    static func dismissesOnOutsideClick(isPinned: Bool, exportModalActive: Bool) -> Bool {
        !isPinned && !exportModalActive
    }

    /// Rendering is on demand and never changes the stored plain text. Native
    /// presentation intents keep headings, lists and quotes semantic without a
    /// second Markdown parser or any work while the preview is closed.
    static func markdownPreview(_ text: String) -> [ScratchpadMarkdownBlock] {
        guard !text.isEmpty else { return [] }
        // Source positions say where each task's box sits in the text. They
        // leave the blocks once read, so the reading never carries them.
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible,
            appliesSourcePositionAttributes: true)
        guard let parsed = try? AttributedString(markdown: withoutFoldLines(previewSafeImages(text)), options: options) else {
            return [ScratchpadMarkdownBlock(kind: .paragraph,
                                            containerID: nil,
                                            text: AttributedString(text))]
        }

        var blocks: [ScratchpadMarkdownBlock] = []
        var currentID: Int?
        var currentKind = ScratchpadMarkdownBlock.Kind.paragraph
        var currentContainerID: Int?
        var currentQuoteDepth = 0
        var currentText = AttributedString()

        func finishBlock() {
            guard currentID != nil else { return }
            if currentKind == .code {
                while currentText.characters.last?.isNewline == true {
                    currentText.characters.removeLast()
                }
            }
            blocks.append(ScratchpadMarkdownBlock(kind: currentKind,
                                                  containerID: currentContainerID,
                                                  text: currentText,
                                                  quoteDepth: currentQuoteDepth))
            currentText = AttributedString()
        }

        for run in parsed.runs {
            let components = run.presentationIntent?.components ?? []
            let blockID = components.first?.identity ?? 0
            if blockID != currentID {
                finishBlock()
                currentID = blockID
                let presentation = markdownBlockPresentation(components)
                currentKind = presentation.kind
                currentContainerID = presentation.containerID
                currentQuoteDepth = presentation.quoteDepth
            }
            currentText.append(AttributedString(parsed[run.range]))
        }
        finishBlock()
        let lineStarts = lineStarts(in: text)
        blocks = blocks.map { withTask($0, in: text, lineStarts: lineStarts) }

        return blocks.isEmpty
            ? [ScratchpadMarkdownBlock(kind: .paragraph,
                                       containerID: nil,
                                       text: AttributedString(text))]
            : blocks
    }

    /// The checkbox opening a list item's text: `[ ]`, `[x]` or `[X]`, and
    /// the bare `[]` that is easy to type, followed by a space or the end.
    private static func taskMarker(in text: String) -> (checked: Bool, length: Int)? {
        let characters = Array(text.prefix(4))
        func closes(_ at: Int) -> Bool { characters.count == at || characters[at] == " " || characters[at] == "\t" }
        guard characters.first == "[" else { return nil }
        if characters.count > 1, characters[1] == "]", closes(2) { return (false, 2) }
        if characters.count > 2, characters[2] == "]", closes(3) {
            if characters[1] == " " { return (false, 3) }
            if characters[1] == "x" || characters[1] == "X" { return (true, 3) }
        }
        return nil
    }

    /// Turns a list item that opens with a checkbox into a task that knows
    /// where its box is in `source`: the parser's own position of the item's
    /// first run, so the reading and a click can never disagree about which
    /// line a box belongs to. Source positions leave the block here.
    private static func withTask(_ block: ScratchpadMarkdownBlock, in source: String,
                                 lineStarts: [String.Index]) -> ScratchpadMarkdownBlock {
        var text = block.text
        let first = text.runs.first
        text.markdownSourcePosition = nil
        let plain = ScratchpadMarkdownBlock(kind: block.kind, containerID: block.containerID, text: text,
                                            quoteDepth: block.quoteDepth)
        // The box has to open the item as plain text: `[ ]` in code or
        // emphasis is only text, and so is an escaped or encoded bracket,
        // which reads the same but leaves no box where its run starts.
        guard case .unorderedListItem(let depth) = block.kind,
              let first, first.inlinePresentationIntent == nil, first.link == nil,
              let position = first.markdownSourcePosition,
              // The parser's line and UTF-8 column, read against lines
              // counted here. Foundation's own conversion slips a line after
              // a lazy continuation line or a NUL, and its NSRange variant
              // after every CRLF.
              position.startLine >= 1, position.startLine <= lineStarts.count, position.startColumn >= 1,
              let start = source.utf8.index(lineStarts[position.startLine - 1],
                                            offsetBy: position.startColumn - 1,
                                            limitedBy: source.utf8.endIndex),
              let marker = taskMarker(in: String(text.characters))
        else { return plain }
        // A position that still lands elsewhere, as one after a NUL on the
        // item's own line does, must not reach a box of the same shape, so
        // the text there has to read as the run does, up to the first escape
        // or entity the parser resolved.
        let run = String(block.text[first.range].characters)
        guard run.hasPrefix(source[start...].prefix(run.count).prefix { !"\\&\u{0}".contains($0) })
        else { return plain }
        let box = NSRange(start..<start, in: source).location
        guard let written = taskBox(at: box, in: source),
              written.checked == marker.checked, written.length == marker.length else { return plain }
        let opening = text.characters.startIndex
        var end = text.characters.index(opening, offsetBy: marker.length)
        if end < text.characters.endIndex, text.characters[end] == " " || text.characters[end] == "\t" {
            end = text.characters.index(after: end)
        }
        text.removeSubrange(opening..<end)
        return ScratchpadMarkdownBlock(kind: .taskListItem(depth: depth, checked: marker.checked, box: box),
                                       containerID: block.containerID, text: text, quoteDepth: block.quoteDepth)
    }

    /// Where each line of `text` starts, ending lines at \n, \r\n and a lone
    /// \r, as the Markdown parser does.
    private static func lineStarts(in text: String) -> [String.Index] {
        let bytes = text.utf8
        var starts = [bytes.startIndex]
        var index = bytes.startIndex
        while index < bytes.endIndex {
            let byte = bytes[index]
            index = bytes.index(after: index)
            guard byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") else { continue }
            if byte == UInt8(ascii: "\r"), index < bytes.endIndex, bytes[index] == UInt8(ascii: "\n") {
                index = bytes.index(after: index)
            }
            starts.append(index)
        }
        return starts
    }

    /// The box whose `[` sits at UTF-16 offset `box` of `text`: `[ ]`, `[x]`,
    /// `[X]` or the bare `[]`, or nil when no box starts there.
    private static func taskBox(at box: Int, in text: String) -> (checked: Bool, length: Int)? {
        let text = text as NSString
        func character(_ offset: Int) -> String? {
            box + offset < text.length ? text.substring(with: NSRange(location: box + offset, length: 1)) : nil
        }
        guard box >= 0, character(0) == "[" else { return nil }
        if character(1) == "]" { return (false, 2) }
        guard let mark = character(1), [" ", "x", "X"].contains(mark), character(2) == "]" else { return nil }
        return (mark != " ", 3)
    }

    static let taskScheme = "vorssaint-task"

    /// The edit that checks or unchecks the box whose `[` sits at UTF-16
    /// offset `box`, or nil when the text holds no box there any more.
    static func taskToggleEdit(box: Int, in text: String) -> (range: NSRange, replacement: String)? {
        guard let current = taskBox(at: box, in: text) else { return nil }
        if current.length == 2 { return (NSRange(location: box + 1, length: 0), "x") }
        return (NSRange(location: box + 1, length: 1), current.checked ? " " : "x")
    }

    // MARK: - Checklists in the editor

    /// The line that folds the checklist right under it. An HTML comment, so
    /// the Markdown reads the same anywhere else.
    static let checklistFoldMarker = "<!-- folded -->"
    private static let checklistItemLine = try! NSRegularExpression(pattern: #"^[ \t]*([-*+][ \t]+\[( |x|X)?\])([ \t]|$)"#)
    private static let checklistFoldLine = try! NSRegularExpression(pattern: #"^[ \t]*<!--[ \t]*folded[ \t]*-->[ \t]*$"#)
    private static let codeFenceLine = try! NSRegularExpression(pattern: #"^[ \t]*(```|~~~)"#)

    /// The text with each fold mark taken out, for the formatted reading: a
    /// fold line is emptied and a mark at a line's end dropped. Lines stay
    /// where they are, and what comes before a mark on its line, so every
    /// task box keeps its line and column.
    static func withoutFoldLines(_ text: String) -> String {
        guard text.contains("<!--") else { return text }
        return text.replacingOccurrences(of: #"(?m)[ \t]*<!--[ \t]*folded[ \t]*-->[ \t]*$"#, with: "",
                                         options: .regularExpression)
    }

    // MARK: - Folding headings and list items

    /// Ends a heading or list item line that is folded: what belongs under it
    /// is hidden until it opens again.
    static let foldSuffix = " <!-- folded -->"
    private static let headingLine = try! NSRegularExpression(pattern: #"^(#{1,6})([ \t]|$)"#)
    private static let listItemLine = try! NSRegularExpression(pattern: #"^([ \t]*)([-*+]|\d+[.)])([ \t]|$)"#)

    private struct SourceLine {
        let content: NSRange
        let text: String
        /// Inside a code block, or one of its fences.
        let isCode: Bool
        var isBlank: Bool { text.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private static func sourceLines(of text: NSString) -> [SourceLine] {
        var lines: [SourceLine] = []
        var inFence = false
        var location = 0
        while location < text.length {
            var lineEnd = 0
            var contentsEnd = 0
            text.getLineStart(nil, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            let content = NSRange(location: location, length: contentsEnd - location)
            let line = text.substring(with: content)
            let fence = codeFenceLine.firstMatch(in: line, range: NSRange(location: 0, length: content.length)) != nil
            lines.append(SourceLine(content: content, text: line, isCode: inFence || fence))
            if fence { inFence.toggle() }
            location = lineEnd
        }
        return lines
    }

    /// Whether a line ends in Markdown's own line break, two spaces or a
    /// backslash: the next line is the same block, as Shift-Return makes it.
    static func endsInSoftBreak(_ line: String) -> Bool {
        // A line of only spaces (an open item's empty line) breaks nothing.
        guard line.contains(where: { $0 != " " && $0 != "\t" }) else { return false }
        return line.hasSuffix("  ") || line.hasSuffix("\t") || (line.hasSuffix("\\") && !line.hasSuffix("\\\\"))
    }

    /// Where each code block line sits, fences included.
    static func codeLines(in text: NSString) -> [NSRange] {
        guard text.range(of: "```").location != NSNotFound || text.range(of: "~~~").location != NSNotFound else { return [] }
        return sourceLines(of: text).filter(\.isCode).map(\.content)
    }

    /// What Shift-Return does: a line break inside the same block, as
    /// Markdown spells it (two spaces before the break). In a list item the
    /// next line lines up under the item's words.
    static func softBreakEdit(in text: String, selection: NSRange) -> (range: NSRange, replacement: String, caret: Int) {
        let whole = text as NSString
        let location = min(selection.location, whole.length)
        let line = whole.lineRange(for: NSRange(location: location, length: 0))
        let before = whole.substring(with: NSRange(location: line.location, length: location - line.location))
        var indent = ""
        if let listMarker, let match = listMarker.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)) {
            indent = String(repeating: " ", count: match.range.length)
        } else {
            indent = String(before.prefix { $0 == " " || $0 == "\t" })
        }
        let trailing = before.reversed().prefix { $0 == " " }.count
        let spaces = String(repeating: " ", count: max(0, 2 - trailing))
        let replacement = spaces + "\n" + indent
        return (NSRange(location: location, length: selection.length), replacement, location + (replacement as NSString).length)
    }

    /// What Return does in the floating pad: Shift-Return's `lineBreakEdit`,
    /// also from the rest of a list item after a Shift-Return, where the
    /// next item follows the item those lines belong to.
    static func returnEdit(in text: String, selection: NSRange) -> (range: NSRange, replacement: String, caret: Int) {
        let whole = text as NSString
        let location = min(selection.location, whole.length)
        let line = whole.lineRange(for: NSRange(location: location, length: 0))
        var start = line.location
        while start > 0 {
            var previousStart = 0
            var contentsEnd = 0
            whole.getLineStart(&previousStart, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: start - 1, length: 0))
            guard endsInSoftBreak(whole.substring(with: NSRange(location: previousStart, length: contentsEnd - previousStart))) else { break }
            start = previousStart
        }
        guard start != line.location, selection.length == 0 else { return lineBreakEdit(in: text, selection: selection) }
        var contentsEnd = 0
        whole.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: start, length: 0))
        let item = whole.substring(with: NSRange(location: start, length: contentsEnd - start))
        let edit = lineBreakEdit(in: item, selection: NSRange(location: (item as NSString).length, length: 0))
        guard edit.replacement.hasPrefix("\n"), edit.replacement != "\n" else { return lineBreakEdit(in: text, selection: selection) }
        return (NSRange(location: location, length: 0), edit.replacement, location + (edit.replacement as NSString).length)
    }

    /// Whether the line starting at `lineStart` sits in a code block.
    static func isInCodeBlock(_ text: NSString, at lineStart: Int) -> Bool {
        guard text.range(of: "```").location != NSNotFound || text.range(of: "~~~").location != NSNotFound else { return false }
        return sourceLines(of: text).first { NSLocationInRange(lineStart, $0.content) || $0.content.location == lineStart }?.isCode ?? false
    }

    /// How far a line is indented, a tab counting as four spaces.
    private static func indentWidth(_ line: String) -> Int {
        var width = 0
        for character in line {
            if character == " " { width += 1 } else if character == "\t" { width += 4 } else { break }
        }
        return width
    }

    /// Headings and list items that have something under them to fold: a
    /// heading folds its section, up to the next heading of its level or
    /// above; a list item folds the lines indented under it.
    static func foldables(in text: NSString) -> [ScratchpadFoldable] {
        guard text.length > 0 else { return [] }
        let lines = sourceLines(of: text)
        var result: [ScratchpadFoldable] = []
        func level(_ line: SourceLine) -> Int? {
            guard !line.isCode, let match = headingLine.firstMatch(in: line.text, range: NSRange(location: 0, length: (line.text as NSString).length))
            else { return nil }
            return match.range(at: 1).length
        }
        for (index, line) in lines.enumerated() where !line.isCode && !line.isBlank {
            let marker = line.text.hasSuffix(foldSuffix)
                ? NSRange(location: NSMaxRange(line.content) - (foldSuffix as NSString).length, length: (foldSuffix as NSString).length)
                : nil
            var last: Int?
            if let headingLevel = level(line) {
                var next = index + 1
                while next < lines.count, (level(lines[next]) ?? Int.max) > headingLevel {
                    if !lines[next].isBlank { last = next }
                    next += 1
                }
            } else if listItemLine.firstMatch(in: line.text, range: NSRange(location: 0, length: (line.text as NSString).length)) != nil {
                let indent = indentWidth(line.text)
                var next = index + 1
                // An indented empty line is the item's own, ready to write
                // in: an open item with nothing in it yet keeps it.
                while next < lines.count, indentWidth(lines[next].text) > indent {
                    // The rest of a line after a Shift-Return is the same
                    // item, not a child to fold.
                    if !endsInSoftBreak(lines[next - 1].text) { last = next }
                    next += 1
                }
            }
            guard let last else { continue }
            let bodyStart = NSMaxRange(line.content)
            result.append(ScratchpadFoldable(line: line.content, marker: marker,
                                             body: NSRange(location: bodyStart, length: NSMaxRange(lines[last].content) - bodyStart)))
        }
        return result
    }

    /// Moves whole lines: the lines `block` touches go before the line that
    /// starts at `target` (or to the end), as one replace of the span between.
    /// Nil when that leaves the text as it is. `moved` is where the block's
    /// first line starts afterwards. `leaving` is a line put where the block
    /// was: the empty line an open item keeps when all it held moves out.
    static func moveLinesEdit(in text: String, block: NSRange, to target: Int, indentedBy indent: String? = nil,
                              leaving: String? = nil) -> (range: NSRange, replacement: String, moved: Int)? {
        let whole = text as NSString
        guard block.location >= 0, NSMaxRange(block) <= whole.length, target >= 0, target <= whole.length else { return nil }
        var lines = text.components(separatedBy: "\n")
        func lineIndex(at offset: Int) -> Int {
            whole.substring(to: min(offset, whole.length)).reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        }
        let first = lineIndex(at: block.location)
        let last = lineIndex(at: max(block.location, NSMaxRange(block) - (block.length > 0 ? 1 : 0)))
        // A text ending in a line break ends in an empty line; the end of
        // the text is before it, so moved lines never trail it.
        let endsWithBreak = text.hasSuffix("\n")
        var destination = target >= whole.length && !endsWithBreak ? lines.count : lineIndex(at: target)
        if endsWithBreak, destination >= lines.count - 1 { destination = lines.count - 1 }
        guard destination < first || destination > last + 1 else { return nil }
        var moving = Array(lines[first...last])
        // Dropped onto an item: the lines nest under it, their own
        // indentation kept relative to each other.
        if let indent {
            let common = moving.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .map { $0.prefix { $0 == " " || $0 == "\t" }.count }.min() ?? 0
            moving = moving.map { $0.trimmingCharacters(in: .whitespaces).isEmpty ? $0 : indent + String($0.dropFirst(common)) }
        }
        lines.removeSubrange(first...last)
        if destination > last { destination -= moving.count }
        if let leaving {
            lines.insert(leaving, at: first)
            if destination >= first { destination += 1 }
        }
        lines.insert(contentsOf: moving, at: destination)
        let result = lines.joined(separator: "\n") as NSString
        guard result as String != text else { return nil }
        var prefix = 0
        let shorter = min(whole.length, result.length)
        while prefix < shorter, whole.character(at: prefix) == result.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < shorter - prefix,
              whole.character(at: whole.length - 1 - suffix) == result.character(at: result.length - 1 - suffix) { suffix += 1 }
        let range = NSRange(location: prefix, length: whole.length - prefix - suffix)
        let replacement = result.substring(with: NSRange(location: prefix, length: result.length - prefix - suffix))
        let moved = lines[..<destination].reduce(0) { $0 + ($1 as NSString).length + 1 }
        return (range, replacement, moved)
    }

    /// Consecutive task lines (`- [ ] a`, `* [x] b`) outside code blocks, as
    /// the editor draws them: boxes in place of their markers, and a fold.
    static func checklists(in text: NSString) -> [ScratchpadChecklist] {
        guard text.range(of: "[").location != NSNotFound else { return [] }
        var result: [ScratchpadChecklist] = []
        var items: [ScratchpadChecklist.Item] = []
        var fold: NSRange?
        var pendingFold: NSRange?
        var inFence = false
        var location = 0
        var runEnd = 0
        var previousSoftBreak = false
        func finish() {
            if !items.isEmpty { result.append(ScratchpadChecklist(items: items, foldLine: fold, end: runEnd, text: text)) }
            items = []
            fold = nil
        }
        while location < text.length {
            var lineEnd = 0
            var contentsEnd = 0
            text.getLineStart(nil, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            let content = NSRange(location: location, length: contentsEnd - location)
            let line = text.substring(with: content)
            let whole = NSRange(location: 0, length: content.length)
            if codeFenceLine.firstMatch(in: line, range: whole) != nil {
                inFence.toggle()
                finish()
                pendingFold = nil
            } else if !inFence, let match = checklistItemLine.firstMatch(in: line, range: whole) {
                if items.isEmpty { fold = pendingFold }
                pendingFold = nil
                let marker = match.range(at: 1)
                let space = match.range(at: 3)
                let hidden = NSRange(location: content.location + marker.location,
                                     length: marker.length + (space.location == NSNotFound ? 0 : space.length))
                let box = content.location + (line as NSString).range(of: "[", range: marker).location
                let mark = match.range(at: 2)
                let checked = mark.location != NSNotFound && (line as NSString).substring(with: mark) != " "
                items.append(.init(line: content, marker: hidden, box: box, checked: checked))
                runEnd = NSMaxRange(content)
            } else if !inFence, !items.isEmpty, previousSoftBreak, line.hasPrefix(" ") || line.hasPrefix("\t") {
                // The rest of an item, after a Shift-Return.
                runEnd = NSMaxRange(content)
            } else {
                finish()
                pendingFold = !inFence && checklistFoldLine.firstMatch(in: line, range: whole) != nil
                    ? NSRange(location: location, length: lineEnd - location) : nil
            }
            previousSoftBreak = endsInSoftBreak(line)
            location = lineEnd
        }
        finish()
        return result
    }

    private static let listMarker = try? NSRegularExpression(
        pattern: #"^([ \t]*(?:>[ \t]*)*)([-*+]|\d+[.)])([ \t]+)(\[[ xX]?\](?:[ \t]+|$))?"#)

    /// What Shift-Return does with the caret at `caret`: in a list item it
    /// opens the next one, with the same marker, a fresh unchecked box for a
    /// task and the next number for a numbered item; on an empty item it ends
    /// the list instead; anywhere else it is a plain line break. `range` is
    /// what is replaced and `caret` the offset after the edit.
    static func lineBreakEdit(in text: String, selection: NSRange) -> (range: NSRange, replacement: String, caret: Int) {
        let plain = (range: selection, replacement: "\n", caret: selection.location + 1)
        let whole = text as NSString
        guard selection.length == 0, selection.location <= whole.length, let listMarker else { return plain }
        let line = whole.lineRange(for: NSRange(location: selection.location, length: 0))
        var content = line
        while content.length > 0, "\n\r".contains(whole.substring(with: NSRange(location: NSMaxRange(content) - 1, length: 1))) {
            content.length -= 1
        }
        let lineText = whole.substring(with: content)
        guard let match = listMarker.firstMatch(in: lineText, range: NSRange(location: 0, length: (lineText as NSString).length))
        else { return plain }
        let markerEnd = content.location + match.range.length
        guard selection.location >= markerEnd else { return plain }
        let lineNS = lineText as NSString
        let prefix = lineNS.substring(with: match.range(at: 1))
        let marker = lineNS.substring(with: match.range(at: 2))
        let spacing = lineNS.substring(with: match.range(at: 3))
        let hasBox = match.range(at: 4).location != NSNotFound
        if selection.location == NSMaxRange(content), match.range.length == lineNS.length || lineNS.substring(from: match.range.length).trimmingCharacters(in: .whitespaces).isEmpty {
            // An empty item: the list ends, and the marker goes.
            return (content, "", content.location)
        }
        var next = marker
        // The largest number has no next one; its item repeats it.
        if let digits = Int(marker.dropLast()), digits < Int.max, let delimiter = marker.last {
            next = "\(digits + 1)\(delimiter)"
        }
        let replacement = "\n" + prefix + next + spacing + (hasBox ? "[ ] " : "")
        return (selection, replacement, selection.location + (replacement as NSString).length)
    }

    /// Whether `before`, the text of a line up to the caret, ends with the
    /// `[` of a list item's checkbox, so that a `]` typed next closes an
    /// empty box: `- [`, `  * [`, `> - [`.
    static func completesEmptyTaskBox(before: String) -> Bool {
        guard before.hasSuffix("["), let marker = taskLine else { return false }
        let box = before + " ]"
        return marker.firstMatch(in: box, range: NSRange(box.startIndex..., in: box)) != nil
    }

    private static let taskLine = try? NSRegularExpression(pattern: #"^[\s>]*[-*+][ \t]+\[( |x|X)?\]([ \t]|$)"#)

    private static func markdownBlockPresentation(
        _ components: [PresentationIntent.IntentType]
    ) -> (kind: ScratchpadMarkdownBlock.Kind, containerID: Int?, quoteDepth: Int) {
        var listDepth = 0
        var listIsOrdered: Bool?
        var listOrdinal = 1
        var quoteDepth = 0
        // Components run from the innermost out, so a quote met after a list
        // holds that list, and its items keep the quote around their marker.
        var listQuoteDepth = 0
        var containerID: Int?

        for component in components {
            switch component.kind {
            case .header(let level):
                return (.heading(level), nil, 0)
            case .codeBlock:
                return (.code, nil, 0)
            case .thematicBreak:
                return (.thematicBreak, nil, 0)
            case .listItem(let ordinal):
                if listDepth == 0 { listOrdinal = ordinal }
            case .orderedList:
                listDepth += 1
                if listIsOrdered == nil { listIsOrdered = true }
                containerID = component.identity
            case .unorderedList:
                listDepth += 1
                if listIsOrdered == nil { listIsOrdered = false }
                containerID = component.identity
            case .blockQuote:
                quoteDepth += 1
                if listDepth > 0 { listQuoteDepth += 1 }
                containerID = component.identity
            case .paragraph, .table, .tableHeaderRow, .tableRow, .tableCell:
                break
            @unknown default:
                break
            }
        }

        if listIsOrdered == true {
            return (.orderedListItem(ordinal: listOrdinal, depth: max(1, listDepth)), containerID, listQuoteDepth)
        }
        if listIsOrdered == false {
            return (.unorderedListItem(depth: max(1, listDepth)), containerID, listQuoteDepth)
        }
        if quoteDepth > 0 { return (.quote(depth: quoteDepth), containerID, 0) }
        return (.paragraph, nil, 0)
    }

    static func sanitizedPadName(_ name: String) -> String {
        let words = name.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        return String(words.joined(separator: " ").prefix(ScratchpadDocument.maximumNameLength))
    }

    static func nextPadName(defaultName: String, existingNames: [String]) -> String {
        let base = sanitizedPadName(defaultName)
        let safeBase = base.isEmpty ? "Scratchpad" : base
        let used = Set(existingNames)
        let firstName = "\(safeBase) 1"
        guard used.contains(safeBase) || used.contains(firstName) else { return firstName }
        for number in 2...(existingNames.count + 1) where !used.contains("\(safeBase) \(number)") {
            return "\(safeBase) \(number)"
        }
        return "\(safeBase) \(existingNames.count + 1)"
    }

    /// What the floating pad calls a pad in its title and its list: the name
    /// someone gave it, or else its first line of text, as Raycast's notes
    /// are titled. A pad still under its numbered default name has nothing
    /// better to show until it holds text.
    static func displayTitle(of pad: ScratchpadPad, defaultName: String) -> String {
        guard isGeneratedName(pad.name, defaultName: defaultName) else { return pad.name }
        return firstLine(of: pad.text) ?? pad.name
    }

    static func isGeneratedName(_ name: String, defaultName: String) -> Bool {
        let base = sanitizedPadName(defaultName)
        let safeBase = base.isEmpty ? "Scratchpad" : base
        if name == safeBase { return true }
        guard name.hasPrefix(safeBase + " ") else { return false }
        let number = name.dropFirst(safeBase.count + 1)
        return !number.isEmpty && number.allSatisfy(\.isNumber)
    }

    /// The first line that has words in it, without the Markdown marks a
    /// line can open with or the ones around emphasis. Pictures are skipped.
    static func firstLine(of text: String) -> String? {
        for line in withoutImages(text).split(whereSeparator: \.isNewline) {
            let title = String(line)
                .replacingOccurrences(of: #"^\s*((#{1,6}|[-*+]|>|\d+[.)])\s+)*(\[[ xX]\]\s+)?"#,
                                      with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(\*\*|__|~~|`)"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if !title.isEmpty { return String(title.prefix(120)) }
        }
        return nil
    }

    /// The heading level (1-6) of the line `firstLine` titles a pad with,
    /// so the list can show its # marks; 0 when it is not a heading.
    static func firstLineHeadingLevel(of text: String) -> Int {
        for line in withoutImages(text).split(whereSeparator: \.isNewline) {
            guard firstLine(of: String(line)) != nil else { continue }
            guard let marks = line.range(of: #"^\s*#{1,6}\s+"#, options: .regularExpression) else { return 0 }
            return line[marks].filter { $0 == "#" }.count
        }
        return 0
    }

    /// Pictures are not words.
    static func wordCount(_ text: String) -> Int {
        let words = withoutImages(text)
        var count = 0
        words.enumerateSubstrings(in: words.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in
            count += 1
        }
        return count
    }

    // MARK: - Pictures

    /// A picture in a pad is Markdown pointing at the picture's own file,
    /// where it already lives: `![<file name>](</full/path/to/file.png>)`.
    /// Nothing is copied, so the path in the text is the real file (an LLM
    /// reading the pad can open it). Only a pasted picture with no file of
    /// its own is written to the app's folder, and linked the same way.
    /// Pictures show folded to a one-line chip; ` "expanded"` after the path
    /// shows the picture itself. Older pads point at `vorssaint-image:<UUID>.<ext>`
    /// in the app's folder, which still draw.
    static let imageScheme = "vorssaint-image"
    static let expandedMarker = "expanded"
    static let imageFileExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "tiff", "tif", "webp", "bmp"]
    private static let imageReference = try! NSRegularExpression(
        pattern: #"!\[([^\]\n]*)\]\((?:<([^>\n]+)>|([^\s()<>\n]+))(?: "(expanded)")?\)"#)

    /// Only names the store itself writes, so a name in the text can never
    /// reach outside its folder.
    static func isImageFileName(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 2 && UUID(uuidString: String(parts[0])) != nil
            && imageFileExtensions.contains(parts[1].lowercased())
    }

    enum ImageLocation: Equatable {
        /// A file in the app's own picture folder, by name (older pads).
        case stored(String)
        /// A picture file anywhere on the Mac, by its full path.
        case file(String)
    }

    struct ImageReference {
        let range: NSRange
        let location: ImageLocation
        /// The destination as the Markdown spells it, without a fold mark.
        let destination: String
        /// The name it is shown under: the original file's.
        let title: String
        let collapsed: Bool

        /// The same Markdown with the picture folded the other way.
        var toggledMarkdown: String {
            ScratchpadSupport.imageMarkdown(title: title, destination: destination, expanded: collapsed)
        }
    }

    static func imageMarkdown(title: String, destination: String, expanded: Bool) -> String {
        let link = destination.contains(where: { $0 == " " || $0 == "(" || $0 == ")" }) ? "<\(destination)>" : destination
        return "![\(imageTitle(title))](\(link)\(expanded ? " \"\(expandedMarker)\"" : ""))"
    }

    /// Markdown for a picture file where it lies, folded.
    static func imageMarkdown(forFile path: String, title: String? = nil) -> String {
        imageMarkdown(title: title ?? (path as NSString).lastPathComponent, destination: path, expanded: false)
    }

    /// Where a destination in the text points, if it is a picture the pad
    /// can draw: a stored name, a full path or a `file://` URL to a picture.
    static func imageLocation(of destination: String) -> ImageLocation? {
        if destination.hasPrefix(imageScheme + ":") {
            let name = String(destination.dropFirst(imageScheme.count + 1).split(separator: "#").first ?? "")
            return isImageFileName(name) ? .stored(name) : nil
        }
        var path = destination
        if destination.hasPrefix("file://") {
            guard let url = URL(string: destination), url.isFileURL else { return nil }
            path = url.path
        } else if destination.hasPrefix("~/") {
            path = (destination as NSString).expandingTildeInPath
        }
        guard path.hasPrefix("/"),
              imageFileExtensions.contains((path as NSString).pathExtension.lowercased()) else { return nil }
        return .file(path)
    }

    static func imageReferences(in text: NSString) -> [ImageReference] {
        guard text.range(of: "![").location != NSNotFound else { return [] }
        return imageReference.matches(in: text as String, range: NSRange(location: 0, length: text.length)).compactMap { match in
            let angled = match.range(at: 2)
            var destination = text.substring(with: angled.location != NSNotFound ? angled : match.range(at: 3))
            guard let location = imageLocation(of: destination) else { return nil }
            if case .stored(let name) = location { destination = "\(imageScheme):\(name)" }
            let alt = text.substring(with: match.range(at: 1))
            let fileName: String
            switch location {
            case .stored(let name): fileName = name
            case .file(let path): fileName = (path as NSString).lastPathComponent
            }
            return ImageReference(range: match.range, location: location, destination: destination,
                                  title: alt.isEmpty || alt == "image" ? fileName : alt,
                                  collapsed: match.range(at: 4).location == NSNotFound)
        }
    }

    /// A file name fit for the Markdown's brackets.
    static func imageTitle(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: #"[\[\]\n\r]"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Image" : String(cleaned.prefix(80))
    }

    static func withoutImages(_ text: String) -> String {
        let references = imageReferences(in: text as NSString)
        guard !references.isEmpty else { return text }
        let result = NSMutableString(string: text)
        for reference in references.reversed() { result.replaceCharacters(in: reference.range, with: "") }
        return result as String
    }

    /// The formatted reading parses the text with Foundation, which cannot
    /// take a path with spaces. Each picture is respelled as a URL it can:
    /// `file://` or the stored scheme, with `#collapsed` while folded.
    static func previewSafeImages(_ text: String) -> String {
        let references = imageReferences(in: text as NSString)
        guard !references.isEmpty else { return text }
        let result = NSMutableString(string: text)
        for reference in references.reversed() {
            let url: String
            switch reference.location {
            case .stored(let name): url = "\(imageScheme):\(name)"
            case .file(let path): url = URL(fileURLWithPath: path).absoluteString
            }
            // Hard breaks around the picture, so it never runs into the
            // lines beside it. Spaces at a line's end only: the lines stay
            // where they were, and the task boxes with them.
            let source = text as NSString
            let end = NSMaxRange(reference.range)
            let breakAfter = end < source.length && source.character(at: end) == 10
                && end + 1 < source.length && source.character(at: end + 1) != 10
            let start = reference.range.location
            let breakBefore = start > 1 && source.character(at: start - 1) == 10 && source.character(at: start - 2) != 10
            result.replaceCharacters(in: reference.range,
                                     with: "![\(reference.title)](\(url)\(reference.collapsed ? "#collapsed" : ""))\(breakAfter ? "  " : "")")
            if breakBefore { result.insert("  ", at: start - 1) }
        }
        return result as String
    }

    /// The pads the list shows for a search: matched on title, name and
    /// text, most recently edited first. Pads never edited keep their order
    /// after the rest.
    static func browseResults(_ pads: [ScratchpadPad], query: String, defaultName: String) -> [ScratchpadPad] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = needle.isEmpty ? pads : pads.filter {
            displayTitle(of: $0, defaultName: defaultName).localizedStandardContains(needle)
                || $0.name.localizedStandardContains(needle)
                || $0.text.localizedStandardContains(needle)
        }
        // Pinned pads first, each group newest first.
        return matching.enumerated().sorted { first, second in
            if first.element.isPinned != second.element.isPinned { return first.element.isPinned }
            switch (first.element.modifiedAt, second.element.modifiedAt) {
            case let (one?, two?) where one != two: return one > two
            case (_?, nil): return true
            case (nil, _?): return false
            default: return first.offset < second.offset
            }
        }.map(\.element)
    }

    static func requiresCloseConfirmation(_ pad: ScratchpadPad) -> Bool {
        !pad.text.isEmpty
    }

    /// Whether the saved text expired: it only clears when a retention period
    /// is chosen and the last edit is older than that period. No saved text
    /// (or a clock that moved backwards) never clears.
    static func shouldClear(lastEdited: Date?, now: Date, retention: ScratchpadRetention) -> Bool {
        guard let limit = retention.maxIdleInterval, let lastEdited else { return false }
        let idle = now.timeIntervalSince(lastEdited)
        return idle > limit
    }

    /// Suggested name for the exported file, like "Scratchpad 2026-07-17.txt".
    static func exportFileName(title: String, date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let safeTitle = sanitizedPadName(title)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return "\(safeTitle) \(formatter.string(from: date)).txt"
    }
}

/// A mark the formatting toolbar can apply. Each one is written as the
/// Markdown a user would have typed by hand, so the pad stays plain text and
/// the preview parser needs nothing new to understand it.
enum ScratchpadMark: String, CaseIterable {
    case bold, italic, strikethrough, heading, bullet
    case numbered, quote, code, link
    /// Only the floating pad's capsule offers these, from its menus.
    case heading1, heading2, heading3, codeBlock, task

    /// The island's row, unchanged.
    static let islandRow: [ScratchpadMark] = [.bold, .italic, .strikethrough, .heading, .bullet,
                                              .numbered, .quote, .code, .link]

    /// Inline marks wrap the selection.
    var wrap: String? {
        switch self {
        case .bold: return "**"
        case .italic: return "*"
        case .strikethrough: return "~~"
        case .code: return "`"
        case .heading, .bullet, .numbered, .quote, .link,
             .heading1, .heading2, .heading3, .codeBlock, .task: return nil
        }
    }

    /// Line marks prefix every line the selection touches, and clicking steps
    /// along this list before coming back off. A bullet is only on or off, but
    /// a heading has levels, and the preview draws each at its own size, so the
    /// button walks down them rather than stranding everyone on the largest.
    var lineCycle: [String] {
        switch self {
        case .heading: return ["# ", "## ", "### "]
        case .bullet: return ["- "]
        case .numbered: return ["1. "]
        case .quote: return ["> "]
        case .heading1: return ["# "]
        case .heading2: return ["## "]
        case .heading3: return ["### "]
        case .task: return ["- [ ] "]
        case .bold, .italic, .strikethrough, .code, .link, .codeBlock: return []
        }
    }

    /// Ordered items are numbered as they are written, so the prefix a line
    /// ends up with is not the prefix the line after it gets.
    var isNumbered: Bool { self == .numbered }

    /// A letter drawn in place of the symbol, where one says the thing better.
    /// None now: Marcus wants SF Symbols throughout.
    var glyph: String? { nil }

    var symbol: String {
        switch self {
        case .bold: return "bold"
        case .italic: return "italic"
        case .strikethrough: return "strikethrough"
        // Never reached while `glyph` answers for headings, and kept honest in
        // case it stops: every symbol for this reads as font size, which is a
        // different thing, and not one plain Markdown can say.
        case .heading: return "textformat.size"
        case .bullet: return "list.bullet"
        case .numbered: return "list.number"
        case .quote: return "text.quote"
        case .code: return "chevron.left.slash.chevron.right"
        case .link: return "link"
        case .heading1: return "1.square"
        case .heading2: return "2.square"
        case .heading3: return "3.square"
        case .codeBlock: return "curlybraces.square"
        case .task: return "checklist"
        }
    }
}

/// One replacement, ready for the text view: what to swap out, what to put
/// there, and where the selection belongs afterwards.
struct ScratchpadMarkEdit: Equatable {
    /// Both ranges are in UTF-16 units, the same units NSTextView selections
    /// use, so nothing has to be converted on the way in or out.
    let range: NSRange
    let replacement: String
    let selection: NSRange
}

extension ScratchpadSupport {
    /// Every mark toggles: applying one to text that already carries it takes
    /// it back off, so a second click on the same button undoes the first.
    static func edit(applying mark: ScratchpadMark,
                     to text: String,
                     selection: NSRange) -> ScratchpadMarkEdit {
        let ns = text as NSString
        let location = min(max(selection.location, 0), ns.length)
        let length = min(max(selection.length, 0), ns.length - location)
        var safe = NSRange(location: location, length: length)
        if mark == .link {
            return linkEdit(in: ns, selection: safe)
        }
        if mark == .codeBlock {
            return codeBlockEdit(in: ns, selection: safe)
        }
        // A drag across words picks up the space after them, and Markdown will
        // not close a mark against a space, so "**word **" would never render.
        if mark.wrap != nil {
            safe = trimmingSpace(from: safe, in: ns)
        }
        if mark == .italic {
            return italicEdit(in: ns, selection: safe)
        }
        if let wrap = mark.wrap {
            return inlineEdit(wrap: wrap, in: ns, selection: safe)
        }
        return linePrefixEdit(mark: mark, in: ns, selection: safe)
    }

    private static func trimmingSpace(from selection: NSRange, in ns: NSString) -> NSRange {
        func isSpace(_ unit: unichar) -> Bool {
            UnicodeScalar(unit).map(CharacterSet.whitespacesAndNewlines.contains) ?? false
        }
        var start = selection.location
        var end = selection.location + selection.length
        while start < end, isSpace(ns.character(at: start)) { start += 1 }
        while end > start, isSpace(ns.character(at: end - 1)) { end -= 1 }
        // Nothing but space selected: there are no words to keep the marks on.
        return start == end ? selection : NSRange(location: start, length: end - start)
    }

    /// What a link needs next is the address, so it goes in as a placeholder
    /// that arrives selected: the first keystroke after the click replaces it.
    /// Asking for the address up front would need a dialog the pad has no room
    /// for, and would stop anyone pasting a link they have not copied yet.
    static let linkPlaceholder = "url"

    private static func linkEdit(in ns: NSString, selection: NSRange) -> ScratchpadMarkEdit {
        // A second click means here what it means for every other mark: take it
        // back off. The first click leaves the address selected, not the whole
        // link, so the link has to be recognised from anywhere inside it.
        if let existing = enclosingLink(in: ns, selection: selection) {
            if existing.isImage {
                return ScratchpadMarkEdit(range: selection,
                                          replacement: ns.substring(with: selection),
                                          selection: selection)
            }
            let label = ns.substring(with: existing.label)
            return ScratchpadMarkEdit(
                range: existing.whole,
                replacement: label,
                selection: NSRange(location: existing.whole.location,
                                   length: (label as NSString).length))
        }
        let selected = ns.substring(with: selection)
        let opening = (selected as NSString).length + 3   // "[" + text + "]("
        return ScratchpadMarkEdit(
            range: selection,
            replacement: "[\(selected)](\(linkPlaceholder))",
            selection: NSRange(location: selection.location + opening,
                               length: (linkPlaceholder as NSString).length))
    }

    /// The link the selection sits in, with the range of its words. A caret has
    /// to be strictly inside one: resting it against either edge is where
    /// someone is about to write a new link, not undo the one behind them.
    private static func enclosingLink(in ns: NSString,
                                      selection: NSRange) -> (whole: NSRange, label: NSRange, isImage: Bool)? {
        var start = 0
        while start < ns.length {
            defer { start += 1 }
            guard ns.character(at: start) == 91, !isEscaped(start, in: ns) else { continue }
            var labelEnd = start + 1
            var brackets = 1
            while labelEnd < ns.length, brackets > 0 {
                if !isEscaped(labelEnd, in: ns) {
                    if ns.character(at: labelEnd) == 91 { brackets += 1 }
                    if ns.character(at: labelEnd) == 93 { brackets -= 1 }
                }
                labelEnd += 1
            }
            guard brackets == 0, labelEnd < ns.length,
                  ns.character(at: labelEnd) == 40 else { continue }
            var end = labelEnd + 1
            var parentheses = 1
            while end < ns.length, parentheses > 0 {
                if !isEscaped(end, in: ns) {
                    if ns.character(at: end) == 40 { parentheses += 1 }
                    if ns.character(at: end) == 41 { parentheses -= 1 }
                }
                end += 1
            }
            guard parentheses == 0 else { continue }
            let whole = NSRange(location: start, length: end - start)
            if selection.length == 0 {
                guard selection.location > whole.location, selection.location < end else { continue }
            } else {
                guard selection.location >= whole.location,
                      selection.location + selection.length <= end else { continue }
            }
            let isImage = start > 0 && ns.character(at: start - 1) == 33
                && !isEscaped(start - 1, in: ns)
            return (whole, NSRange(location: start + 1, length: labelEnd - start - 2), isImage)
        }
        return nil
    }

    private static func isEscaped(_ index: Int, in ns: NSString) -> Bool {
        var cursor = index
        while cursor > 0, ns.character(at: cursor - 1) == 92 { cursor -= 1 }
        return (index - cursor) % 2 == 1
    }

    private static func inlineEdit(wrap: String,
                                   in ns: NSString,
                                   selection: NSRange) -> ScratchpadMarkEdit {
        let markerLength = (wrap as NSString).length
        let selected = ns.substring(with: selection)

        // The markers sit inside the selection, which is what a selection
        // dragged across the whole marked span looks like.
        if selected.count >= wrap.count * 2,
           selected.hasPrefix(wrap), selected.hasSuffix(wrap) {
            let inner = String(selected.dropFirst(wrap.count).dropLast(wrap.count))
            return existingInlineEdit(wrap: wrap, inner: inner,
                                      whole: selection, selection: selection)
        }

        // Or just outside it, which is where the second click lands: applying
        // a mark leaves the inner text selected, not the markers.
        let before = NSRange(location: selection.location - markerLength, length: markerLength)
        let after = NSRange(location: selection.location + selection.length, length: markerLength)
        if before.location >= 0,
           after.location + after.length <= ns.length,
           ns.substring(with: before) == wrap,
           ns.substring(with: after) == wrap {
            return existingInlineEdit(
                wrap: wrap, inner: selected,
                whole: NSRange(location: before.location,
                               length: markerLength * 2 + selection.length),
                selection: selection)
        }

        // With no selection the pair still goes in, with the caret between the
        // halves, so the button can be clicked before the words are typed.
        return ScratchpadMarkEdit(
            range: selection,
            replacement: wrap + selected + wrap,
            selection: NSRange(location: selection.location + markerLength,
                               length: selection.length))
    }

    /// Adjacent marked spans are not one wrapper. Joining their content under
    /// one pair gives the whole selection the mark; the next click removes it.
    /// Leave ambiguous or escaped delimiters alone rather than break the text.
    private static func existingInlineEdit(wrap: String, inner: String,
                                           whole: NSRange, selection: NSRange) -> ScratchpadMarkEdit {
        let pieces = inner.components(separatedBy: wrap)
        if pieces.count == 1 {
            return ScratchpadMarkEdit(
                range: whole, replacement: inner,
                selection: NSRange(location: whole.location, length: (inner as NSString).length))
        }
        let original = wrap + inner + wrap
        let hasOtherMarkup = wrap == "`"
            ? inner.hasPrefix("`") || inner.hasSuffix("`")
            : inner.contains("`") || inner.contains("](")
        guard (pieces.count - 1).isMultiple(of: 2),
              !inner.contains("\\" + wrap), !hasOtherMarkup else {
            return ScratchpadMarkEdit(range: whole, replacement: original, selection: selection)
        }
        let joined = pieces.joined()
        return ScratchpadMarkEdit(
            range: whole, replacement: wrap + joined + wrap,
            selection: NSRange(location: whole.location + (wrap as NSString).length,
                               length: (joined as NSString).length))
    }

    /// Italic's marker is a single star, which is also half of bold's pair, so
    /// no one character says whether a star belongs to italic. What settles it
    /// is how many stars run together: an odd run has an italic star on the
    /// inside of however many bold pairs sit outside it. Reading one character
    /// instead left a second click adding a pair rather than removing one, and
    /// bold and italic together grew a star on every click.
    private static func italicEdit(in ns: NSString, selection: NSRange) -> ScratchpadMarkEdit {
        let selected = ns.substring(with: selection)
        let leading = selected.prefix(while: { $0 == "*" }).count
        let trailing = selected.reversed().prefix(while: { $0 == "*" }).count

        // The stars are inside the selection, which is what selecting the whole
        // marked span looks like. Only the innermost pair is italic's.
        if leading % 2 == 1, trailing % 2 == 1, selected.count > leading + trailing - 1 {
            let inner = String(selected.dropFirst().dropLast())
            if leading == 1, trailing == 1, inner.contains("*"), !inner.contains("**") {
                return existingInlineEdit(wrap: "*", inner: inner,
                                          whole: selection, selection: selection)
            }
            if inner.contains("***") {
                return ScratchpadMarkEdit(range: selection, replacement: selected, selection: selection)
            }
            return ScratchpadMarkEdit(
                range: selection,
                replacement: inner,
                selection: NSRange(location: selection.location,
                                   length: (inner as NSString).length))
        }

        // Or just outside it, which is where the second click lands, since the
        // first leaves the words selected and the markers around them.
        if starRun(in: ns, endingAt: selection.location) % 2 == 1,
           starRun(in: ns, startingAt: selection.location + selection.length) % 2 == 1 {
            let outer = NSRange(location: selection.location - 1, length: selection.length + 2)
            if starRun(in: ns, endingAt: selection.location) == 1,
               starRun(in: ns, startingAt: selection.location + selection.length) == 1,
               selected.contains("*"), !selected.contains("**") {
                return existingInlineEdit(wrap: "*", inner: selected,
                                          whole: outer, selection: selection)
            }
            if selected.contains("***") {
                return ScratchpadMarkEdit(range: outer,
                                          replacement: ns.substring(with: outer),
                                          selection: selection)
            }
            return ScratchpadMarkEdit(
                range: outer,
                replacement: selected,
                selection: NSRange(location: outer.location, length: selection.length))
        }

        return ScratchpadMarkEdit(
            range: selection,
            replacement: "*" + selected + "*",
            selection: NSRange(location: selection.location + 1, length: selection.length))
    }

    private static func starRun(in ns: NSString, endingAt index: Int) -> Int {
        var count = 0
        var cursor = index - 1
        while cursor >= 0, ns.substring(with: NSRange(location: cursor, length: 1)) == "*" {
            count += 1
            cursor -= 1
        }
        return count
    }

    private static func starRun(in ns: NSString, startingAt index: Int) -> Int {
        var count = 0
        var cursor = index
        while cursor < ns.length, ns.substring(with: NSRange(location: cursor, length: 1)) == "*" {
            count += 1
            cursor += 1
        }
        return count
    }

    private static func linePrefixEdit(mark: ScratchpadMark,
                                       in ns: NSString,
                                       selection: NSRange) -> ScratchpadMarkEdit {
        let cycle = mark.lineCycle
        guard !cycle.isEmpty else {
            return ScratchpadMarkEdit(range: selection, replacement: "", selection: selection)
        }
        let lineRange = ns.lineRange(for: selection)
        let block = ns.substring(with: lineRange)
        // lineRange keeps the line terminator. Splitting with it still attached
        // invents a trailing empty line that would collect a prefix of its own.
        let terminator = block.hasSuffix("\n") ? "\n" : ""
        let body = terminator.isEmpty ? block : String(block.dropLast())
        let lines = body.components(separatedBy: "\n")

        // Indentation is what nests a list, so the mark goes after it and the
        // line keeps its depth rather than growing "-   - text".
        func indent(of line: String) -> Substring { line.prefix(while: { $0 == " " || $0 == "\t" }) }
        // Blank lines are skipped rather than marked, except in a pad that is
        // blank altogether, where the click is how the first line gets started.
        let written = lines.map { String($0.dropFirst(indent(of: $0).count)) }.filter { !$0.isEmpty }
        // Where the lines already sit in the cycle, and so what the click
        // means. Past the last step the mark comes off, so a button clicked
        // until something looks right always has an empty rung to land on.
        let step: Int?
        if mark.isNumbered {
            step = !written.isEmpty && written.allSatisfy { numberedPrefix(of: $0) != nil } ? 0 : nil
        } else {
            step = cycle.firstIndex { prefix in
                !written.isEmpty && written.allSatisfy { $0.hasPrefix(prefix) }
            }
        }
        let next = step.map { $0 + 1 < cycle.count ? cycle[$0 + 1] : "" } ?? cycle[0]
        var ordinal = 0
        let updated: [String] = lines.map { line in
            let lead = String(indent(of: line))
            let rest = String(line.dropFirst(lead.count))
            if rest.isEmpty, lines.count > 1 { return line }
            let body = strippingLineMark(from: rest)
            guard !next.isEmpty else { return lead + body }
            guard mark.isNumbered else { return lead + next + body }
            ordinal += 1
            return lead + "\(ordinal). " + body
        }

        let replacement = updated.joined(separator: "\n") + terminator
        let firstDelta = (updated[0] as NSString).length - (lines[0] as NSString).length
        let totalDelta = (replacement as NSString).length - (block as NSString).length
        // Both ends move with the prefixes before them. The start is held at
        // the line's start when a removed prefix would pull it past that, and
        // the end is worked out on its own so that hold is not added to the
        // length, which ran the selection into the text after the lines.
        let start = max(lineRange.location, selection.location + firstDelta)
        let end = max(start, selection.location + selection.length + totalDelta)
        return ScratchpadMarkEdit(
            range: lineRange,
            replacement: replacement,
            selection: NSRange(location: start, length: end - start))
    }

    /// A line already carrying a line mark has it replaced rather than
    /// stacked, whichever mark it was: a heading cannot grow into "# ## text",
    /// and asking a bullet for a heading gives a heading, not "# - text".
    /// Fences around the lines the selection touches, on lines of their
    /// own; an empty line gets the caret between them. Fences already round
    /// the lines come off again.
    private static func codeBlockEdit(in ns: NSString, selection: NSRange) -> ScratchpadMarkEdit {
        let lineRange = ns.lineRange(for: selection)
        let block = ns.substring(with: lineRange)
        let terminator = block.hasSuffix("\n") ? "\n" : ""
        let body = terminator.isEmpty ? block : String(block.dropLast())
        let lines = body.components(separatedBy: "\n")
        if lines.count >= 2, lines.first?.hasPrefix("```") == true, lines.last == "```" {
            let inner = lines.dropFirst().dropLast().joined(separator: "\n")
            let replacement = inner + terminator
            return ScratchpadMarkEdit(range: lineRange, replacement: replacement,
                                      selection: NSRange(location: lineRange.location, length: (inner as NSString).length))
        }
        let replacement = "```\n" + body + "\n```" + terminator
        let innerStart = lineRange.location + 4
        return ScratchpadMarkEdit(range: lineRange, replacement: replacement,
                                  selection: NSRange(location: innerStart, length: (body as NSString).length))
    }

    private static func strippingLineMark(from line: String) -> String {
        for box in ["- [ ] ", "- [x] ", "- [X] "] where line.hasPrefix(box) {
            return String(line.dropFirst(box.count))
        }
        let hashes = line.prefix(while: { $0 == "#" })
        if !hashes.isEmpty, hashes.count <= 6, line.dropFirst(hashes.count).hasPrefix(" ") {
            return String(line.dropFirst(hashes.count + 1))
        }
        if let first = line.first, "-*+>".contains(first), line.dropFirst().hasPrefix(" ") {
            return String(line.dropFirst(2))
        }
        if let numbered = numberedPrefix(of: line) {
            return String(line.dropFirst(numbered.count))
        }
        return line
    }

    /// "12. " and the like, however many digits the list has run to.
    private static func numberedPrefix(of line: String) -> String? {
        let digits = line.prefix(while: { $0.isNumber })
        guard !digits.isEmpty, line.dropFirst(digits.count).hasPrefix(". ") else { return nil }
        return String(line.prefix(digits.count + 2))
    }
}

/// A run of task lines in the pad's text, as the editor draws it: each item's
/// `- [ ] ` marker hidden behind a checkbox, and the whole run foldable to one
/// chip by a `<!-- folded -->` line right above it.
struct ScratchpadChecklist: Equatable {
    struct Item: Equatable {
        /// The item's line, without its line break.
        let line: NSRange
        /// From the bullet through the box and the space after it.
        let marker: NSRange
        /// Where its `[` sits.
        let box: Int
        let checked: Bool

        /// The item's own words, after the marker.
        var text: NSRange { NSRange(location: NSMaxRange(marker), length: NSMaxRange(line) - NSMaxRange(marker)) }
    }

    let items: [Item]
    /// The fold line with its line break, while folded.
    let foldLine: NSRange?
    /// The first item's words, or empty.
    let title: String
    /// Where its last line ends: the last item's, or the rest of it after a
    /// Shift-Return.
    let end: Int

    init(items: [Item], foldLine: NSRange?, end: Int? = nil, text: NSString) {
        self.items = items
        self.foldLine = foldLine
        self.end = max(end ?? 0, items.last.map { NSMaxRange($0.line) } ?? 0)
        let first = items.first.map { text.substring(with: $0.text) } ?? ""
        title = (first.hasSuffix(ScratchpadSupport.foldSuffix) ? String(first.dropLast(ScratchpadSupport.foldSuffix.count)) : first)
            .trimmingCharacters(in: .whitespaces)
    }

    var folded: Bool { foldLine != nil }
    var done: Int { items.filter(\.checked).count }

    /// What a folded checklist hides behind its chip: the fold line through
    /// the last item's words.
    var foldedRange: NSRange {
        let start = foldLine?.location ?? items[0].line.location
        return NSRange(location: start, length: end - start)
    }

    /// Folds it (a fold line goes in above the first item) or unfolds it.
    var foldEdit: (range: NSRange, replacement: String) {
        if let foldLine { return (foldLine, "") }
        return (NSRange(location: items[0].line.location, length: 0), ScratchpadSupport.checklistFoldMarker + "\n")
    }
}

/// A heading or list item with lines under it, which the editor can fold:
/// ` <!-- folded -->` at the end of its line hides them.
struct ScratchpadFoldable: Equatable {
    /// Its own line, without the line break.
    let line: NSRange
    /// The fold mark ending the line, while folded.
    let marker: NSRange?
    /// From its line's end (the break) through the last line under it.
    let body: NSRange

    var folded: Bool { marker != nil }

    /// What a fold hides: the mark through the last line under it.
    var hiddenRange: NSRange {
        let start = marker?.location ?? body.location
        return NSRange(location: start, length: NSMaxRange(body) - start)
    }

    /// The line and everything under it.
    var blockRange: NSRange { NSRange(location: line.location, length: NSMaxRange(body) - line.location) }

    var foldEdit: (range: NSRange, replacement: String) {
        if let marker { return (marker, "") }
        return (NSRange(location: NSMaxRange(line), length: 0), ScratchpadSupport.foldSuffix)
    }
}

/// Where a pad was left: its selection and the row at the top of the view,
/// so the pad opens there again, after a restart too. Offsets are UTF-16, as
/// the text view counts them.
struct ScratchpadPosition: Codable, Equatable {
    var selection: Int
    var length: Int
    /// The first character of the row at the top of the view, and how far
    /// below that row's top the view starts.
    var top: Int
    var topOffset: Double

    /// The same spot in a text `textLength` long, which an edit from outside
    /// may have shortened since.
    func clamped(toLength textLength: Int) -> ScratchpadPosition {
        let start = min(max(0, selection), textLength)
        return ScratchpadPosition(selection: start, length: min(max(0, length), textLength - start),
                                  top: min(max(0, top), textLength),
                                  topOffset: topOffset.isFinite ? max(0, topOffset) : 0)
    }

    /// By pad id. Anything unreadable reads as no positions at all.
    static func decoded(_ data: Data?) -> [String: ScratchpadPosition] {
        guard let data, let positions = try? JSONDecoder().decode([String: ScratchpadPosition].self, from: data)
        else { return [:] }
        return positions
    }

    /// Only the pads in `ids` keep theirs: a closed pad's spot goes with it.
    static func encoded(_ positions: [String: ScratchpadPosition], keeping ids: [UUID]) -> Data? {
        let live = Set(ids.map(\.uuidString))
        return try? JSONEncoder().encode(positions.filter { live.contains($0.key) })
    }
}

/// Text taken out of a pad (the pad closed or emptied, a picture deleted, a
/// big cut), kept so it can be put back after the undo history is gone.
struct ScratchpadDeletedText: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    var text: String
    var deletedAt: Date
}

/// How long deleted scratchpad content stays recoverable. Pasted pictures
/// are files whose paths may already sit in a message sent elsewhere, so a
/// picture no pad points at any more stays on disk for the same time.
enum ScratchpadRecovery {
    static let keepFor: TimeInterval = 30 * 86_400
    static let maximumCount = 50
    /// One edit taking out this many characters keeps a copy of the text.
    static let bigCut = 80

    /// Whether an edit from `old` to `new` lost enough to keep `old`: the
    /// pad emptied, a picture gone, or a big cut. Typing and small deletes
    /// never count, and neither does anything that grew the text.
    static func shouldKeep(old: String, new: String) -> Bool {
        let oldLength = (old as NSString).length, newLength = (new as NSString).length
        guard newLength < oldLength,
              !old.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if new.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if oldLength - newLength >= bigCut { return true }
        let oldPictures = ScratchpadSupport.imageReferences(in: old as NSString).count
        return oldPictures > 0 && ScratchpadSupport.imageReferences(in: new as NSString).count < oldPictures
    }

    /// Newest first, nothing older than `keepFor`, at most `maximumCount`.
    static func pruned(_ entries: [ScratchpadDeletedText], now: Date) -> [ScratchpadDeletedText] {
        Array(entries.filter { now.timeIntervalSince($0.deletedAt) < keepFor }
            .sorted { $0.deletedAt > $1.deletedAt }
            .prefix(maximumCount))
    }

    /// Adds `entry` on top. The same text deleted again only moves up.
    static func adding(_ entry: ScratchpadDeletedText, to entries: [ScratchpadDeletedText],
                       now: Date) -> [ScratchpadDeletedText] {
        pruned([entry] + entries.filter { $0.text != entry.text }, now: now)
    }

    /// Which stored picture files to delete: those no pad has pointed at for
    /// `keepFor`. `released` holds when each file was first seen unused; the
    /// returned map is the one to keep for next time.
    static func pictureTidy(files: [String], kept: Set<String>, released: [String: Date],
                            now: Date) -> (delete: [String], released: [String: Date]) {
        var next: [String: Date] = [:]
        var delete: [String] = []
        for file in files where !kept.contains(file) {
            let since = released[file] ?? now
            if now.timeIntervalSince(since) >= keepFor { delete.append(file) } else { next[file] = since }
        }
        return (delete, next)
    }
}
