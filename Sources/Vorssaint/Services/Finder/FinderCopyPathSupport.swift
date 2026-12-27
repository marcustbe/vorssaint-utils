// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// ⌘C in Finder: the copy stays as Finder made it while Finder is in front,
/// so ⌘V there still pastes the files. Once another app comes forward the
/// copy becomes the full paths as plain text, one per line, and turns back
/// into the files when Finder is in front again.
enum FinderCopyPathSupport {
    struct Entry: Equatable {
        let type: String
        let data: Data
    }

    typealias Item = [Entry]

    static let textType = NSPasteboard.PasteboardType.string.rawValue
    static let fileURLType = NSPasteboard.PasteboardType.fileURL.rawValue
    static let maxItems = 1_000

    /// The item's own file path, from its file URL (file reference URLs are
    /// resolved to a path).
    static func path(of item: Item) -> String? {
        guard let entry = item.first(where: { $0.type == fileURLType }),
              let string = String(data: entry.data, encoding: .utf8),
              let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.isFileURL
        else { return nil }
        let resolved = (url as NSURL).filePathURL ?? url
        let path = resolved.path
        return path.isEmpty ? nil : path
    }

    enum Form: Equatable {
        case files
        case text
    }

    /// The copied files' paths, or nil when the items are not all files.
    static func paths(_ items: [Item]) -> [String]? {
        guard !items.isEmpty, items.count <= maxItems else { return nil }
        let paths = items.compactMap(path(of:))
        return paths.count == items.count ? paths : nil
    }

    static func pathText(_ items: [Item]) -> String? {
        paths(items)?.joined(separator: "\n")
    }

    /// The paths of the files on the pasteboard, or nil when it holds
    /// anything else. Runs on the general pasteboard lane.
    static func copiedPaths(_ pasteboard: NSPasteboard) -> [String]? {
        guard let pasteboardItems = pasteboard.pasteboardItems,
              !pasteboardItems.isEmpty, pasteboardItems.count <= maxItems
        else { return nil }
        let types = (pasteboard.types ?? []).map(\.rawValue)
        if ClipboardHistorySensitiveText.isConcealed(types)
            || ClipboardHistorySensitiveText.isTransient(types) { return nil }
        return paths(pasteboardItems.map { item in
            item.data(forType: .fileURL).map { [Entry(type: fileURLType, data: $0)] } ?? []
        })
    }

    /// Puts the paths on the pasteboard as files (with the paths as their
    /// text) or as plain text only. Runs on the general pasteboard lane.
    static func write(_ paths: [String], as form: Form, to pasteboard: NSPasteboard) -> Bool {
        guard !paths.isEmpty else { return false }
        let text = paths.joined(separator: "\n")
        pasteboard.clearContents()
        switch form {
        case .text:
            return pasteboard.setString(text, forType: .string)
        case .files:
            let items = paths.enumerated().map { index, path -> NSPasteboardItem in
                let item = NSPasteboardItem()
                item.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
                if index == 0 { item.setString(text, forType: .string) }
                return item
            }
            return pasteboard.writeObjects(items)
        }
    }
}

/// The Finder copy being followed across app switches. Read and changed only
/// on the general pasteboard lane, behind a lock for the main-thread reset.
final class FinderCopyPathState {
    private let lock = NSLock()
    private var paths: [String] = []
    private var changeCount = -1
    private var form = FinderCopyPathSupport.Form.files

    func remember(_ paths: [String], changeCount: Int) {
        lock.withLock {
            self.paths = paths
            self.changeCount = changeCount
            form = .files
        }
    }

    func forget() {
        lock.withLock { paths = []; changeCount = -1 }
    }

    /// Rewrites the pasteboard into `wanted` if it still holds the copy.
    /// Returns the new change count when it wrote.
    func follow(_ wanted: FinderCopyPathSupport.Form, pasteboard: NSPasteboard) -> Int? {
        lock.withLock {
            guard !paths.isEmpty else { return nil }
            guard pasteboard.changeCount == changeCount else {
                paths = []
                changeCount = -1
                return nil
            }
            guard wanted != form,
                  FinderCopyPathSupport.write(paths, as: wanted, to: pasteboard) else { return nil }
            form = wanted
            changeCount = pasteboard.changeCount
            return changeCount
        }
    }
}
