// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// The scratchpad has two writers: the app, and AI tools or scripts reading and
/// editing the notes through `Vorssaint scratchpad`. Both write the same
/// `Scratchpad.json` while holding one lock file, and the app folds in what
/// the other side wrote since its last read instead of writing over it.
enum ScratchpadSync {
    static let documentName = "Scratchpad.json"
    static let deletedName = "Scratchpad Deleted.json"
    static let lockName = "Scratchpad.lock"

    /// Runs `body` holding an exclusive `flock` on the lock file in
    /// `directory`. A lock that cannot be opened never blocks a write: the
    /// merge still catches most of what a race could lose.
    static func withLock<T>(in directory: URL, _ body: () throws -> T) rethrows -> T {
        let path = directory.appendingPathComponent(lockName).path
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        if descriptor >= 0 { flock(descriptor, LOCK_EX) }
        defer {
            if descriptor >= 0 {
                flock(descriptor, LOCK_UN)
                close(descriptor)
            }
        }
        return try body()
    }

    static func readDocument(in directory: URL) -> ScratchpadDocument? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(documentName)) else { return nil }
        return try? JSONDecoder().decode(ScratchpadDocument.self, from: data)
    }

    static func readDeleted(in directory: URL) -> [ScratchpadDeletedText] {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(deletedName)),
              let entries = try? JSONDecoder().decode([ScratchpadDeletedText].self, from: data)
        else { return [] }
        return entries
    }

    @discardableResult
    static func writeDeleted(_ entries: [ScratchpadDeletedText], in directory: URL) -> Bool {
        let url = directory.appendingPathComponent(deletedName)
        if entries.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return true
        }
        guard let data = try? JSONEncoder().encode(entries) else { return false }
        return PrivateFileStore.write(data, to: url)
    }

    struct Merge: Equatable {
        var document: ScratchpadDocument
        /// Text one side changed that the other side's change replaced, or
        /// that no longer fit in the pad limit: kept in Recently Deleted.
        var overwritten: [ScratchpadPad]
    }

    /// Three-way merge of whole pads. `base` is what both sides last agreed
    /// on (the app's last read or save), `ours` the app's document, `theirs`
    /// what is on disk now. A side that left a pad's text, name or pin alone takes
    /// the other side's; when both changed the same text, the app's wins and
    /// the other text is kept. A pad one side deleted stays deleted unless the
    /// other side edited it. The selection is always the app's.
    static func merge(base: ScratchpadDocument, ours: ScratchpadDocument,
                      theirs: ScratchpadDocument) -> Merge {
        let basePads = Dictionary(base.pads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ourPads = Dictionary(ours.pads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let theirIDs = Set(theirs.pads.map(\.id))
        var overwritten: [ScratchpadPad] = []
        var merged: [ScratchpadPad] = []

        for their in theirs.pads {
            let original = basePads[their.id]
            guard let our = ourPads[their.id] else {
                // Gone from the app: deleted there, unless it is new on disk
                // or was edited on disk since.
                if original == nil || original != their { merged.append(their) }
                continue
            }
            guard let original else {
                merged.append(our)
                continue
            }
            var pad = our
            if our.text == original.text {
                pad.text = their.text
                pad.modifiedAt = their.modifiedAt
            } else if their.text != original.text, their.text != our.text {
                overwritten.append(their)
            }
            if our.name == original.name { pad.name = their.name }
            if our.isPinned == original.isPinned { pad.pinned = their.pinned }
            merged.append(pad)
        }
        for our in ours.pads where !theirIDs.contains(our.id) {
            // Gone from disk: deleted there, unless the app added or edited it.
            if let original = basePads[our.id], original == our { continue }
            merged.append(our)
        }

        guard !merged.isEmpty else { return Merge(document: ours, overwritten: overwritten) }
        let selection = merged.contains(where: { $0.id == ours.selectedID }) ? ours.selectedID : merged[0].id
        return Merge(document: ScratchpadDocument(pads: merged, selectedID: selection),
                     overwritten: overwritten)
    }

    /// The smallest range of `old` (UTF-16) to replace to get `new`, and its
    /// replacement: an edit from outside lands as one undoable change that
    /// keeps the caret and scroll where they were.
    static func changedRange(from old: String, to new: String) -> (range: NSRange, replacement: String)? {
        let a = old as NSString, b = new as NSString
        guard !a.isEqual(to: new) else { return nil }
        let shorter = min(a.length, b.length)
        var prefix = 0
        while prefix < shorter, a.character(at: prefix) == b.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < shorter - prefix,
              a.character(at: a.length - 1 - suffix) == b.character(at: b.length - 1 - suffix) {
            suffix += 1
        }
        // Never split a surrogate pair or a composed character.
        let safePrefix = prefix < a.length ? a.rangeOfComposedCharacterSequence(at: prefix).location : prefix
        var oldEnd = a.length - suffix, newEnd = b.length - suffix
        if oldEnd < a.length {
            let composed = a.rangeOfComposedCharacterSequence(at: oldEnd)
            let shift = NSMaxRange(composed) - oldEnd
            if composed.location < oldEnd { oldEnd += shift; newEnd += shift }
        }
        let range = NSRange(location: safePrefix, length: oldEnd - safePrefix)
        let replacement = b.substring(with: NSRange(location: safePrefix, length: newEnd - safePrefix))
        return (range, replacement)
    }
}
