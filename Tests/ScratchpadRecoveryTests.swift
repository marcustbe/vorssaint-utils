// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Deleting from the scratchpad has to be recoverable: big deletions keep a
/// copy for 30 days, and pasted pictures outlive their text by as long,
/// since their paths may already sit in a message sent elsewhere.
enum ScratchpadRecoveryTests {
    static func run(_ expect: (Bool, String) -> Void) {
        let picture = "![Pasted image.png](</tmp/Scratchpad Images/A.png>)"
        let note = "Look at this\n\(picture)\nand this"

        // What counts as a deletion worth keeping.
        expect(ScratchpadRecovery.shouldKeep(old: note, new: ""), "emptying a pad keeps its text")
        expect(ScratchpadRecovery.shouldKeep(old: note, new: "  \n"), "so does leaving only blanks")
        expect(ScratchpadRecovery.shouldKeep(old: note, new: "Look at this\n\nand this"),
               "deleting a picture keeps the text it was in")
        let long = String(repeating: "word ", count: 30)
        expect(ScratchpadRecovery.shouldKeep(old: long + "end", new: "end"), "a big cut keeps the text")
        expect(!ScratchpadRecovery.shouldKeep(old: "hello", new: "hell"), "a backspace does not")
        expect(!ScratchpadRecovery.shouldKeep(old: "hell", new: "hello"), "typing does not")
        expect(!ScratchpadRecovery.shouldKeep(old: "  \n", new: ""), "nor emptying blanks")
        expect(!ScratchpadRecovery.shouldKeep(old: note, new: note + "!"), "nor growing text with pictures")

        // The list: newest first, deduplicated, 30 days, capped.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func entry(_ text: String, daysAgo: Double) -> ScratchpadDeletedText {
            ScratchpadDeletedText(id: UUID(), name: "Scratchpad", text: text,
                                  deletedAt: now.addingTimeInterval(-daysAgo * 86_400))
        }
        let old = entry("old", daysAgo: 31), recent = entry("recent", daysAgo: 1)
        let list = ScratchpadRecovery.adding(entry("new", daysAgo: 0), to: [old, recent], now: now)
        expect(list.map(\.text) == ["new", "recent"], "newest first, older than 30 days gone, got \(list.map(\.text))")
        let again = ScratchpadRecovery.adding(entry("recent", daysAgo: 0), to: list, now: now)
        expect(again.map(\.text) == ["recent", "new"], "the same text deleted again only moves up")
        let many = (0..<80).map { entry("\($0)", daysAgo: Double($0) / 100) }
        expect(ScratchpadRecovery.pruned(many, now: now).count == ScratchpadRecovery.maximumCount, "the list is capped")

        // Pictures: kept 30 days after nothing points at them.
        let day: TimeInterval = 86_400
        let first = ScratchpadRecovery.pictureTidy(files: ["A.png", "B.png"], kept: ["A.png"], released: [:], now: now)
        expect(first.delete.isEmpty, "a picture just left unused is not deleted")
        expect(first.released == ["B.png": now], "its first unused moment is noted")
        let later = ScratchpadRecovery.pictureTidy(files: ["A.png", "B.png"], kept: ["A.png"],
                                                   released: first.released, now: now + 29 * day)
        expect(later.delete.isEmpty && later.released == ["B.png": now], "still there after 29 days")
        let expired = ScratchpadRecovery.pictureTidy(files: ["A.png", "B.png"], kept: ["A.png"],
                                                     released: first.released, now: now + 30 * day)
        expect(expired.delete == ["B.png"] && expired.released.isEmpty, "gone after 30 days")
        let reused = ScratchpadRecovery.pictureTidy(files: ["A.png", "B.png"], kept: ["A.png", "B.png"],
                                                    released: first.released, now: now + 40 * day)
        expect(reused.delete.isEmpty && reused.released.isEmpty, "a picture used again is never deleted")
        let gone = ScratchpadRecovery.pictureTidy(files: ["A.png"], kept: [], released: ["Z.png": now], now: now)
        expect(gone.released.keys.sorted() == ["A.png"], "files already gone drop out of the ledger")

        // Restoring: a new pad, selected, with its own name back.
        let base = ScratchpadDocument.initial(defaultName: "Scratchpad")
        let named = ScratchpadDeletedText(id: UUID(), name: "Ideas", text: note, deletedAt: now)
        let restored = base.restoring(named, defaultName: "Scratchpad", now: now)
        let pad = restored.pads.last
        expect(restored.pads.count == 2 && restored.selectedID == pad?.id, "the restored pad is new and selected")
        expect(pad?.name == "Ideas" && pad?.text == note && pad?.modifiedAt == now, "with its name and text")
        let generated = ScratchpadDeletedText(id: UUID(), name: "Scratchpad", text: "x", deletedAt: now)
        let renamed = base.restoring(generated, defaultName: "Scratchpad", now: now).pads.last?.name
        expect(renamed == "Scratchpad 2", "a default name gets the next free one, got \(renamed ?? "nil")")
        var lots = base
        for _ in 0..<40 { lots = lots.addingPad(defaultName: "Scratchpad") }
        let restoredPastTwelve = lots.restoring(named, defaultName: "Scratchpad", now: now)
        expect(restoredPastTwelve.pads.count == 42 && restoredPastTwelve.pads.last?.text == note,
               "there is no pad limit: restoring still adds a pad past 12")
        expect(Set(lots.pads.map(\.name)).count == lots.pads.count, "every added pad gets its own name")
        let reloaded = ScratchpadDocument.decoded(lots.encoded(), defaultName: "Scratchpad")
        expect(reloaded?.pads.count == lots.pads.count, "loading keeps every pad, got \(reloaded?.pads.count ?? 0)")

        // Where each pad was left, so it opens there again.
        let spot = ScratchpadPosition(selection: 40, length: 5, top: 30, topOffset: 4)
        expect(spot.clamped(toLength: 100) == spot, "a spot inside the text stays as it was")
        expect(spot.clamped(toLength: 42) == ScratchpadPosition(selection: 40, length: 2, top: 30, topOffset: 4),
               "a text cut short keeps the caret and trims the selection")
        expect(spot.clamped(toLength: 10) == ScratchpadPosition(selection: 10, length: 0, top: 10, topOffset: 4),
               "past the end the caret and top go to the end")
        let odd = ScratchpadPosition(selection: -3, length: -1, top: -2, topOffset: .nan).clamped(toLength: 5)
        expect(odd == ScratchpadPosition(selection: 0, length: 0, top: 0, topOffset: 0), "nonsense reads as the start")
        let kept = base.pads[0].id, closed = UUID()
        let data = ScratchpadPosition.encoded([kept.uuidString: spot, closed.uuidString: spot], keeping: [kept])
        expect(ScratchpadPosition.decoded(data) == [kept.uuidString: spot], "a closed pad's spot is dropped, an open one's kept")
        expect(ScratchpadPosition.decoded(Data("nope".utf8)).isEmpty && ScratchpadPosition.decoded(nil).isEmpty,
               "unreadable positions read as none")
    }
}
