// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Scripts and AI tools edit the notes through `Vorssaint scratchpad` while the
/// app may hold unsaved typing: neither side's edit may be lost, and every CLI
/// command must leave a file the app reads back as it was written.
enum ScratchpadSyncTests {
    static func run(_ expect: (Bool, String) -> Void) {
        merges(expect)
        changedRanges(expect)
        cli(expect)
        store(expect)
        pins(expect)
    }

    private static func pins(_ expect: (Bool, String) -> Void) {
        let a = pad("alpha", name: "Scratchpad 1"), b = pad("beta", name: "Scratchpad 2")
        let base = ScratchpadDocument(pads: [a, b], selectedID: a.id)

        let pinned = base.togglingPin(b.id)
        expect(pinned?.pads[1].isPinned == true && pinned?.togglingPin(b.id)?.pads[1].pinned == nil,
               "pinning sets the flag and unpinning clears it to nil")

        var ours = base; ours.pads[0].text = "alpha typed"
        var merged = ScratchpadSync.merge(base: base, ours: ours, theirs: pinned!)
        expect(merged.document.pads[1].isPinned && merged.document.pads[0].text == "alpha typed",
               "a pin the AI set survives the app's typing")
        merged = ScratchpadSync.merge(base: base, ours: pinned!, theirs: base)
        expect(merged.document.pads[1].isPinned, "a pin the app set survives a merge with disk")

        let old = #"{"pads":[{"id":"\#(a.id.uuidString)","name":"Scratchpad 1","text":"x"}],"selectedID":"\#(a.id.uuidString)"}"#
        let decoded = ScratchpadDocument.decoded(Data(old.utf8), defaultName: "Scratchpad")
        expect(decoded?.pads.first?.isPinned == false, "a file from before pins reads as unpinned")
        let roundTrip = pinned?.encoded().flatMap { ScratchpadDocument.decoded($0, defaultName: "Scratchpad") }
        expect(roundTrip?.pads[1].isPinned == true, "a pin survives saving and loading")

        var older = a; older.modifiedAt = Date(timeIntervalSince1970: 1)
        var newer = b; newer.modifiedAt = Date(timeIntervalSince1970: 2)
        older.pinned = true
        let order = ScratchpadSupport.browseResults([newer, older], query: "", defaultName: "Scratchpad").map(\.id)
        expect(order == [a.id, b.id], "pinned pads head the sidebar before newer ones")
    }

    private static func pad(_ text: String, name: String = "Scratchpad 1", id: UUID = UUID()) -> ScratchpadPad {
        ScratchpadPad(id: id, name: name, text: text, modifiedAt: text.isEmpty ? nil : Date(timeIntervalSince1970: 1))
    }

    private static func merges(_ expect: (Bool, String) -> Void) {
        let a = pad("alpha", name: "Scratchpad 1"), b = pad("beta", name: "Scratchpad 2")
        let base = ScratchpadDocument(pads: [a, b], selectedID: a.id)

        var ours = base; ours.pads[0].text = "alpha typed"
        var theirs = base; theirs.pads[1].text = "beta from AI"
        var merged = ScratchpadSync.merge(base: base, ours: ours, theirs: theirs)
        expect(merged.document.pads.map(\.text) == ["alpha typed", "beta from AI"] && merged.overwritten.isEmpty,
               "edits to different pads both survive, got \(merged.document.pads.map(\.text))")

        theirs = base; theirs.pads[0].text = "alpha from AI"
        merged = ScratchpadSync.merge(base: base, ours: ours, theirs: theirs)
        expect(merged.document.pads[0].text == "alpha typed" && merged.overwritten.map(\.text) == ["alpha from AI"],
               "on the same pad the app's typing wins and the AI's text is kept")

        let added = pad("new from AI", name: "Scratchpad 3")
        theirs = base; theirs.pads.append(added); theirs.pads[1].name = "Ideas"
        merged = ScratchpadSync.merge(base: base, ours: ours, theirs: theirs)
        expect(merged.document.pads.map(\.id) == [a.id, b.id, added.id] && merged.document.pads[1].name == "Ideas",
               "a pad and a name the AI added are kept")
        expect(merged.document.selectedID == a.id, "the app keeps its selection")

        theirs = base; theirs.pads.removeLast()
        merged = ScratchpadSync.merge(base: base, ours: ours, theirs: theirs)
        expect(merged.document.pads.map(\.id) == [a.id], "a pad the AI closed and the app left alone stays closed")
        var oursEdited = base; oursEdited.pads[1].text = "beta typed"
        merged = ScratchpadSync.merge(base: base, ours: oursEdited, theirs: theirs)
        expect(merged.document.pads.map(\.text) == ["alpha", "beta typed"], "a pad the app was editing is not closed under it")

        var oursClosed = base; oursClosed.pads.removeLast()
        merged = ScratchpadSync.merge(base: base, ours: oursClosed, theirs: base)
        expect(merged.document.pads.map(\.id) == [a.id], "a pad the app closed stays closed")
        theirs = base; theirs.pads[1].text = "beta from AI"
        merged = ScratchpadSync.merge(base: base, ours: oursClosed, theirs: theirs)
        expect(merged.document.pads.count == 2, "unless the AI edited it meanwhile")

        let full = ScratchpadDocument(pads: (1...12).map { pad("p\($0)", name: "Scratchpad \($0)") }, selectedID: UUID())
        var fullOurs = full; fullOurs.pads.removeLast(); fullOurs.pads.append(pad("mine"))
        var fullTheirs = full; fullTheirs.pads.removeFirst(); fullTheirs.pads.append(pad("theirs"))
        merged = ScratchpadSync.merge(base: full, ours: fullOurs, theirs: fullTheirs)
        expect(merged.document.pads.count == 12, "both sides' new pads fit when each closed one")
    }

    private static func changedRanges(_ expect: (Bool, String) -> Void) {
        func apply(_ old: String, _ new: String) -> String? {
            guard let edit = ScratchpadSync.changedRange(from: old, to: new) else { return old == new ? old : nil }
            return (old as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        }
        for (old, new) in [("hello world", "hello brave world"), ("abc", ""), ("", "abc"), ("aaa", "aa"),
                           ("one 👍 two", "one 👎 two"), ("x👍", "x👍👍"), ("- [ ] milk", "- [x] milk")] {
            expect(apply(old, new) == new, "the edit from \(old.debugDescription) gives \(new.debugDescription)")
        }
        let edit = ScratchpadSync.changedRange(from: "hello world", to: "hello brave world")
        expect(edit?.range == NSRange(location: 6, length: 0) && edit?.replacement == "brave ",
               "only the changed part is replaced, got \(String(describing: edit))")
        expect(ScratchpadSync.changedRange(from: "same", to: "same") == nil, "no change, no edit")
    }

    private static func cli(_ expect: (Bool, String) -> Void) {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("scratchpad-cli-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: directory) }
        let notes = ScratchpadNotes(directory: directory, defaultName: "Scratchpad")

        var stdinText = ""
        var files: [String: String] = [:]
        func run(_ args: [String]) -> ScratchpadCLI.Result {
            ScratchpadCLI.execute(
                args,
                notes: notes,
                readStdin: { stdinText },
                readFile: { path in
                    guard let value = files[path] else {
                        throw ScratchpadNotes.Failure(message: "Missing file \(path)")
                    }
                    return value
                }
            )
        }
        func jsonObject(_ result: ScratchpadCLI.Result) -> [String: Any]? {
            try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any]
        }

        // Help & empty args
        expect(run([]).exitCode == 0 && run([]).stdout.contains("Vorssaint scratchpad list"), "bare scratchpad prints usage")
        expect(run(["--help"]).exitCode == 0 && run(["edit", "-h"]).exitCode == 0, "help flags exit 0")
        expect(run(["bogus"]).exitCode == 1 && run(["bogus"]).stderr.contains("Unknown scratchpad command"), "unknown command fails")

        // List (text & json)
        let initialList = run(["list"])
        expect(initialList.exitCode == 0 && initialList.stdout.hasPrefix("1 pad:"), "no file yet lists one empty pad")
        let initialJSON = jsonObject(run(["list", "--json"]))
        expect(initialJSON?["count"] as? Int == 1 && (initialJSON?["pads"] as? [[String: Any]])?.count == 1, "list --json returns structured pads")

        // Create (does not steal selection)
        let created = run(["create", "# Groceries\n- [ ] milk\n- [ ] eggs", "--name", ""])
        expect(created.exitCode == 0 && created.stdout.contains("\"Groceries\""), "a new pad is titled by its first line: \(created.stdout)")
        let document = notes.read()
        expect(document.pads.count == 2 && document.selectedID == document.pads[0].id,
               "creating a pad does not take over the open window")

        // Edit (case-insensitive title, values starting with '-', ambiguous, missing, --all, --new "")
        let edited = run(["edit", "groceries", "--old", "- [ ] milk", "--new", "- [x] milk"])
        expect(edited.exitCode == 0 && edited.stdout.contains("1 change"), "edit finds pad by title ignoring case and handles dash-prefixed values: \(edited.stderr)")
        let readDefault = run(["read", "Groceries"])
        expect(readDefault.exitCode == 0 && readDefault.stdout.hasSuffix("# Groceries\n- [x] milk\n- [ ] eggs"), "an edit lands exactly")
        let readRaw = run(["read", "Groceries", "--raw"])
        expect(readRaw.exitCode == 0 && readRaw.stdout == "# Groceries\n- [x] milk\n- [ ] eggs" && !readRaw.appendNewline,
               "read --raw outputs exact text without header or extra newline")
        let readJSON = jsonObject(run(["--json", "read", "Groceries"]))
        expect(readJSON?["title"] as? String == "Groceries" && readJSON?["text"] as? String == "# Groceries\n- [x] milk\n- [ ] eggs",
               "read --json includes metadata and text")
        expect(run(["read", "Groceries", "--raw", "--json"]).exitCode == 1, "--raw and --json cannot be combined")
        expect(run(["read"]).exitCode == 0, "read with no note reads the open pad")

        let twice = run(["edit", "Groceries", "--old", "- [", "--new", "* ["])
        expect(twice.exitCode == 1 && twice.stderr.contains("2 times"), "an ambiguous edit is refused")
        expect(run(["edit", "Groceries", "--old", "bread", "--new", "x"]).exitCode == 1, "missing text is refused")

        // --old-file / --new-file / stdin / --all / --new ""
        files["/tmp/old.txt"] = "- [x] milk"
        stdinText = "- [ ] oat milk"
        let fileEdit = run(["edit", "Groceries", "--old-file", "/tmp/old.txt", "--new-file", "-", "--json"])
        expect(fileEdit.exitCode == 0 && jsonObject(fileEdit)?["changes"] as? Int == 1, "edit reads --old-file and --new-file -")
        expect(run(["edit", "Groceries", "--old-file", "-", "--new-file", "-"]).exitCode == 1, "cannot read both old and new from stdin")
        expect(run(["edit", "Groceries", "--old", "- [ ] ", "--new", "- [x] ", "--all"]).exitCode == 0, "--all replaces multiple occurrences")
        expect(run(["read", "Groceries", "--raw"]).stdout == "# Groceries\n- [x] oat milk\n- [x] eggs", "--all updated both lines")
        expect(run(["edit", "Groceries", "--old", "\n- [x] eggs", "--new", ""]).exitCode == 0, "--new empty deletes matched text")
        expect(run(["read", "Groceries", "--raw"]).stdout == "# Groceries\n- [x] oat milk", "empty replacement removed the line")
        expect(run(["edit", "Groceries", "--old", "oat milk", "--new", "--help"]).exitCode == 0, "--new --help is treated as text, not help flag")
        expect(run(["edit", "Groceries", "--old", "--help", "--new", "milk"]).exitCode == 0, "--old --help is treated as text, not help flag")

        // Append (positional markdown starting with '-', --stdin, missing text error)
        expect(run(["append", "Groceries", "- [ ] bread"]).exitCode == 0, "append accepts markdown bullet positionally")
        expect(run(["read", "Groceries", "--raw"]).stdout.hasSuffix("milk\n- [ ] bread"), "appending starts a new line")
        stdinText = "---\n- [ ] butter"
        expect(run(["append", "Groceries", "--stdin"]).exitCode == 0, "append --stdin reads multiline content")
        expect(run(["read", "Groceries", "--raw"]).stdout.hasSuffix("- [ ] bread\n---\n- [ ] butter"), "append --stdin preserved newlines")
        expect(run(["append", "Groceries"]).exitCode == 1, "append without text fails instead of reading empty stdin")
        expect(run(["append", "Groceries", "--bogus", "hi"]).exitCode == 1, "unknown option is rejected")

        // Search (text & json)
        let search = run(["search", "BREAD"])
        expect(search.exitCode == 0 && search.stdout.contains("3: - [ ] bread"), "search finds lines with their numbers: \(search.stdout)")
        let searchJSON = jsonObject(run(["search", "BREAD", "--json"]))
        let matches = searchJSON?["matches"] as? [[String: Any]]
        expect(matches?.count == 1 && ((matches?.first?["lines"] as? [[String: Any]])?.first?["line"] as? Int) == 3, "search --json returns line numbers")

        // Write (--file, --text, missing text rejected, Recently Deleted saved)
        expect(run(["write", "Groceries"]).exitCode == 1, "write without text fails safely")
        files["/tmp/rewrite.md"] = "Shopping done"
        expect(run(["write", "Groceries", "--file", "/tmp/rewrite.md"]).exitCode == 0, "a pad can be rewritten from --file")
        let deleted = ScratchpadSync.readDeleted(in: directory)
        expect(deleted.first?.text.hasPrefix("# Groceries") == true, "rewritten text goes to Recently Deleted")

        // Rename & Delete
        expect(run(["rename", "Shopping done", "Errands"]).exitCode == 0 && notes.read().pads[1].name == "Errands", "a pad can be renamed")
        expect(run(["rename", "Errands", "--name", "Tasks"]).exitCode == 0 && notes.read().pads[1].name == "Tasks", "rename accepts --name")
        let delResult = run(["delete", "tasks", "--json"])
        expect(delResult.exitCode == 0 && jsonObject(delResult)?["deleted"] as? Bool == true && notes.read().pads.count == 1,
               "a pad can be closed")
        expect(ScratchpadSync.readDeleted(in: directory).first?.text == "Shopping done", "and its text is kept")
        expect(run(["delete", notes.read().pads[0].id.uuidString]).exitCode == 1, "the last pad stays")

        // No pad limit
        for _ in 0..<11 { _ = run(["create", "--text", "x"]) }
        expect(run(["create", "--text", "the thirteenth"]).exitCode == 0 && notes.read().pads.count == 13,
               "there is no pad limit")
        let listed = jsonObject(run(["list", "--json"]))
        expect(listed?["count"] as? Int == 13 && listed?["maxPads"] == nil, "list reports every pad, no maximum")
    }

    /// The app's store folds in what the CLI wrote instead of writing over it.
    private static func store(_ expect: (Bool, String) -> Void) {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("scratchpad-sync-\(UUID().uuidString)")
        let suiteName = "com.vorssaint.tests.scratchpad-sync.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            try? manager.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suiteName)
        }
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        var store = ScratchpadStore(directoryURL: directory, defaults: defaults)
        guard var document = try? store.load(defaultName: "Scratchpad", retention: .never, now: Date()) else {
            return expect(false, "the store loads")
        }
        let notes = ScratchpadNotes(directory: directory, defaultName: "Scratchpad")
        _ = try? notes.createPad(text: "from the AI", name: nil)
        expect(store.reloadIfChangedOnDisk()?.pads.count == 2, "the app sees a CLI new pad")
        expect(store.reloadIfChangedOnDisk() == nil, "and nothing more once it has it")

        document = store.lastSavedDocument!
        _ = try? notes.writePad("from the AI", text: "AI edit")
        document.updateSelectedText("typed in the app", modifiedAt: Date())
        expect(store.save(document), "the app saves over a CLI edit")
        let saved = store.lastSavedDocument
        expect(saved?.pads.map(\.text) == ["typed in the app", "AI edit"],
               "both edits are on disk, got \(saved?.pads.map(\.text) ?? [])")
        expect(ScratchpadSync.readDocument(in: directory) == saved, "and the file holds the merge")
    }
}
