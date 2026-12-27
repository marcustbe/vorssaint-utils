// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// ⌘C in Finder: files while Finder is in front, full paths as plain text
/// everywhere else. Runs on a private named pasteboard, never the user's general one.
enum FinderCopyPathTests {
    typealias Entry = FinderCopyPathSupport.Entry

    static func run(_ suite: TestSuite) {
        func file(_ url: String) -> [Entry] {
            [Entry(type: FinderCopyPathSupport.fileURLType, data: Data(url.utf8))]
        }

        suite.expect(FinderCopyPathSupport.pathText([file("file:///Users/me/My%20Files/photo.png")])
                     == "/Users/me/My Files/photo.png",
                     "one copied file becomes its full, unescaped path")
        suite.expect(FinderCopyPathSupport.pathText([file("file:///Users/me/a.txt"),
                                                     file("file:///Users/me/Folder/")])
                     == "/Users/me/a.txt\n/Users/me/Folder",
                     "several files give one path per line, folders without a slash")
        suite.expect(FinderCopyPathSupport.pathText([[]]) == nil, "an item without a file is left alone")
        suite.expect(FinderCopyPathSupport.pathText([file("https://example.com")]) == nil,
                     "web links are not file paths")
        suite.expect(FinderCopyPathSupport.pathText([file("file:///Users/me/a.txt"), []]) == nil,
                     "mixed content is left alone")

        // The copy follows the app in front, on a private pasteboard.
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.vorssaint.tests.finder-copy-path"))
        let item = NSPasteboardItem()
        item.setString("file:///tmp/a%20b.txt", forType: .fileURL)
        item.setString("a b.txt", forType: .string)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        let paths = FinderCopyPathSupport.copiedPaths(pasteboard)
        suite.expect(paths == ["/tmp/a b.txt"], "Finder's copy is read as paths")
        let state = FinderCopyPathState()
        state.remember(paths ?? [], changeCount: pasteboard.changeCount)
        suite.expect(state.follow(.files, pasteboard: pasteboard) == nil,
                     "in Finder the copy stays as Finder wrote it")
        suite.expect(state.follow(.text, pasteboard: pasteboard) != nil
                     && pasteboard.string(forType: .string) == "/tmp/a b.txt"
                     && pasteboard.types?.contains(.fileURL) == false,
                     "in another app it is the path as plain text only")
        suite.expect(state.follow(.files, pasteboard: pasteboard) != nil
                     && (pasteboard.readObjects(forClasses: [NSURL.self],
                                                options: [.urlReadingFileURLsOnly: true]) as? [URL])?
                        .map(\.path) == ["/tmp/a b.txt"],
                     "back in Finder it is the file again")
        pasteboard.clearContents()
        pasteboard.setString("something else", forType: .string)
        suite.expect(state.follow(.text, pasteboard: pasteboard) == nil
                     && pasteboard.string(forType: .string) == "something else",
                     "a newer copy is never touched")
        suite.expect(FinderCopyPathSupport.copiedPaths(pasteboard) == nil, "plain text is not a Finder copy")
        pasteboard.releaseGlobally()
    }
}
