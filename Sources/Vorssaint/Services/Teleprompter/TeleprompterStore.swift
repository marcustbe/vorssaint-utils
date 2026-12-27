// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// The teleprompter's scripts, one small document beside the scratchpad's
/// (`Teleprompter.json` in the app's private folder). The same document type
/// as the scratchpad, so scripts get the same names, limits and list. A failed
/// read never authorizes a later save.
struct TeleprompterStore {
    static let fileName = "Teleprompter.json"
    let directoryURL: URL?
    private(set) var lastSavedDocument: ScratchpadDocument?
    private var canSave = false

    init(directoryURL: URL?) {
        self.directoryURL = directoryURL
    }

    mutating func load(defaultName: String) throws -> ScratchpadDocument {
        canSave = false
        lastSavedDocument = nil
        guard let directoryURL else { throw CocoaError(.fileReadUnknown) }
        let url = directoryURL.appendingPathComponent(Self.fileName)
        let decoded: ScratchpadDocument
        do {
            let data = try Data(contentsOf: url)
            decoded = try JSONDecoder().decode(ScratchpadDocument.self, from: data)
            lastSavedDocument = decoded
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            decoded = .initial(defaultName: defaultName)
        }
        let loaded = decoded.sanitized(defaultName: defaultName)
        canSave = true
        save(loaded)
        return loaded
    }

    @discardableResult
    mutating func save(_ document: ScratchpadDocument) -> Bool {
        guard canSave else { return false }
        if document == lastSavedDocument { return true }
        guard let directoryURL, let data = document.encoded() else { return false }
        let url = directoryURL.appendingPathComponent(Self.fileName)
        guard PrivateFileStore.createDirectory(at: directoryURL),
              PrivateFileStore.write(data, to: url),
              (try? Data(contentsOf: url)) == data else { return false }
        lastSavedDocument = document
        return true
    }
}
