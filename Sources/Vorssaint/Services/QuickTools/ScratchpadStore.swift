// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// A failed read must never authorize a later autosave or migration cleanup.
struct ScratchpadStore {
    let directoryURL: URL?
    let defaults: UserDefaults
    private(set) var lastSavedDocument: ScratchpadDocument?
    private var canSave = false

    init(directoryURL: URL?, defaults: UserDefaults) {
        self.directoryURL = directoryURL
        self.defaults = defaults
    }

    mutating func load(defaultName: String,
                       retention: ScratchpadRetention,
                       now: Date) throws -> ScratchpadDocument {
        canSave = false
        lastSavedDocument = nil
        guard let directoryURL else { throw CocoaError(.fileReadUnknown) }
        let url = directoryURL.appendingPathComponent("Scratchpad.json")
        let legacyURL = directoryURL.appendingPathComponent("Scratchpad.txt")
        let storedData = try Self.readIfPresent(at: url)
        let preference = defaults.object(forKey: DefaultsKey.scratchpadDocument)
        let decoded: ScratchpadDocument
        var migratedLegacyFile = false

        if let storedData {
            decoded = try JSONDecoder().decode(ScratchpadDocument.self, from: storedData)
            lastSavedDocument = decoded
        } else if let preference {
            guard let data = preference as? Data else { throw CocoaError(.fileReadCorruptFile) }
            decoded = try JSONDecoder().decode(ScratchpadDocument.self, from: data)
        } else if let data = try Self.readIfPresent(at: legacyURL) {
            guard let text = String(data: data, encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            let attributes = try FileManager.default.attributesOfItem(atPath: legacyURL.path)
            decoded = .initial(defaultName: defaultName, text: text,
                               modifiedAt: attributes[.modificationDate] as? Date)
            migratedLegacyFile = true
        } else {
            decoded = .initial(defaultName: defaultName)
        }

        var loaded = decoded.sanitized(defaultName: defaultName)
        loaded.applyRetention(retention, now: now)
        canSave = true
        if save(loaded) {
            if preference != nil { defaults.removeObject(forKey: DefaultsKey.scratchpadDocument) }
            if migratedLegacyFile { try? FileManager.default.removeItem(at: legacyURL) }
        }
        return loaded
    }

    /// Pads whose text an outside edit made while the app changed the same
    /// text: the app's text was saved, these are for Recently Deleted.
    private(set) var mergeOverwrote: [ScratchpadPad] = []

    /// Writes `document`, first folding in whatever an AI tool wrote to the
    /// file since the last read or save (`ScratchpadSync.merge`), so neither
    /// side's edit is lost. `lastSavedDocument` is then what landed on disk,
    /// which the caller should show when it differs from `document`.
    @discardableResult
    mutating func save(_ document: ScratchpadDocument) -> Bool {
        guard canSave else { return false }
        if document == lastSavedDocument { return true }
        guard let directoryURL, PrivateFileStore.createDirectory(at: directoryURL) else { return false }
        let url = directoryURL.appendingPathComponent(ScratchpadSync.documentName)
        let base = lastSavedDocument
        let result: (saved: ScratchpadDocument, overwrote: [ScratchpadPad])? = ScratchpadSync.withLock(in: directoryURL) {
            var next = document, overwrote: [ScratchpadPad] = []
            if let base, let disk = ScratchpadSync.readDocument(in: directoryURL), disk != base {
                let merge = ScratchpadSync.merge(base: base, ours: document, theirs: disk)
                next = merge.document
                overwrote = merge.overwritten
            }
            guard let data = next.encoded(),
                  PrivateFileStore.write(data, to: url),
                  (try? Data(contentsOf: url)) == data else { return nil }
            return (next, overwrote)
        }
        guard let result else { return false }
        lastSavedDocument = result.saved
        mergeOverwrote += result.overwrote
        return true
    }

    mutating func takeMergeOverwrote() -> [ScratchpadPad] {
        defer { mergeOverwrote = [] }
        return mergeOverwrote
    }

    /// What an AI tool wrote since the last read or save, or nil when the
    /// file still holds that. Only after a good load: a damaged or unread
    /// file is never adopted here.
    mutating func reloadIfChangedOnDisk() -> ScratchpadDocument? {
        guard canSave, let directoryURL else { return nil }
        let disk = ScratchpadSync.withLock(in: directoryURL) { ScratchpadSync.readDocument(in: directoryURL) }
        guard let disk, disk != lastSavedDocument else { return nil }
        lastSavedDocument = disk
        return disk
    }

    private static func readIfPresent(at url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }
}
