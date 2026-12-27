// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

enum EmojiPickerTests {
    static func run(_ suite: TestSuite) {
        let groups = EmojiPickerSupport.groups
        let all = groups.flatMap(\.emoji)
        suite.expect(groups.count == 9 && groups.first?.name == "Smileys & Emotion"
                     && groups.last?.name == "Flags", "the picker has Unicode's nine groups in order")
        suite.expect(all.count > 1800, "the picker carries the full emoji set")
        suite.expect(Set(all.map(\.character)).count == all.count, "no emoji appears twice")

        func first(_ query: String) -> String? { EmojiPickerSupport.search(query, in: groups).first?.character }
        suite.expect(first("grinning face") == "😀", "an exact name comes first")
        suite.expect(first("thumbs") == "👍", "a name prefix finds thumbs up")
        suite.expect(first("lol") != nil, "CLDR keywords find emoji their names don't")
        suite.expect(first("denmark") == "🇩🇰", "flags are found by country")
        suite.expect(first("cote") == "🇨🇮", "accents don't matter")
        suite.expect(first("red heart") == "❤️", "every word has to match")
        suite.expect(first("heart") == "❤️", "the most used emoji win ties")
        suite.expect(EmojiPickerSupport.search("heart", in: groups, recents: ["💜"]).first?.character == "💜",
                     "recently used wins ties first")
        suite.expect(EmojiPickerSupport.search("zzzqqq", in: groups).isEmpty, "nonsense finds nothing")
        suite.expect(first("🚀") == "🚀", "a pasted emoji finds itself")

        let wave = all.first { $0.character == "👋" }
        suite.expect(wave?.rendered(.dark) == "👋🏿" && wave?.rendered(.none) == "👋", "tones apply to hands")
        let coder = all.first { $0.name == "technologist" }
        suite.expect(coder?.rendered(.medium) == "🧑🏽‍💻", "tones land inside ZWJ sequences")
        let rocket = all.first { $0.character == "🚀" }
        suite.expect(rocket?.rendered(.dark) == "🚀", "emoji without tones stay as they are")

        let rows = EmojiPickerSupport.rows(query: "", category: nil, recents: ["🚀", "nonsense"],
                                           resultsTitle: "Results", recentsTitle: "Recent")
        suite.expect(rows.first?.title == "Recent" && rows[1].cells.map(\.emoji.character) == ["🚀"],
                     "recently used leads and drops unknown entries")
        suite.expect(Set(rows.map(\.id)).count == rows.count, "row ids are unique")
        suite.expect(rows.allSatisfy { $0.cells.count <= EmojiPickerSupport.columns }, "rows hold at most a row's worth")
        let flags = EmojiPickerSupport.rows(query: "", category: "Flags", recents: ["🚀"],
                                            resultsTitle: "Results", recentsTitle: "Recent")
        suite.expect(flags.first?.title == "Flags" && flags.count > 2, "a category shows only itself, no recents")

        // Movement: three full rows of the first section after its heading.
        let grid = rows.filter { !$0.cells.isEmpty }
        let start = grid[1].cells[2].id
        suite.expect(EmojiPickerSupport.move(.down, from: start, in: rows) == grid[2].cells[2].id, "down keeps the column")
        suite.expect(EmojiPickerSupport.move(.up, from: grid[1].cells[0].id, in: rows) == grid[0].cells[0].id,
                     "up crosses into the section above")
        suite.expect(EmojiPickerSupport.move(.right, from: start, in: rows) == grid[1].cells[3].id, "right steps one")
        suite.expect(EmojiPickerSupport.move(.left, from: grid[1].cells[0].id, in: rows) == grid[0].cells.last?.id,
                     "left wraps to the row before")
        suite.expect(EmojiPickerSupport.move(.up, from: grid[0].cells[0].id, in: rows) == grid[0].cells[0].id,
                     "up at the top stays")
        suite.expect(EmojiPickerSupport.move(.down, from: nil, in: rows) == grid[0].cells[0].id,
                     "no selection starts at the first cell")

        var recents: [String] = []
        for character in ["a", "b", "a"] { recents = EmojiPickerSupport.recording(character, in: recents) }
        suite.expect(recents == ["a", "b"], "recents are newest first without repeats")
        for index in 0..<40 { recents = EmojiPickerSupport.recording("\(index)", in: recents) }
        suite.expect(recents.count == EmojiPickerSupport.recentLimit, "recents are capped")

        // SF Symbols, read from this Mac's own catalogue.
        let symbols = SymbolPickerSupport.catalog
        let names = Set(symbols.map(\.name))
        suite.expect(symbols.count > 5000, "the symbol side carries the system's catalogue")
        suite.expect(names.count == symbols.count, "no symbol appears twice")
        suite.expect(names.contains("heart.fill") && !names.contains("0.circle.ar"),
                     "script variants give way to their base symbol")
        func firstSymbol(_ query: String, recents: [String] = []) -> String? {
            SymbolPickerSupport.search(query, in: symbols, recents: recents).first?.name
        }
        suite.expect(firstSymbol("heart.fill") == "heart.fill", "a typed name finds itself")
        suite.expect(firstSymbol("heart fill") == "heart.fill", "spaces stand for dots")
        suite.expect(firstSymbol("heart") == "heart", "the bare symbol beats its variants")
        func firstRow(_ query: String) -> [String] {
            SymbolPickerSupport.search(query, in: symbols).prefix(EmojiPickerSupport.columns).map(\.name)
        }
        suite.expect(firstRow("settings").contains("gearshape") && firstSymbol("cog") == "gearshape",
                     "everyday words find the symbol people mean")
        suite.expect(firstSymbol("close") == "xmark" && firstSymbol("share") == "square.and.arrow.up",
                     "curated words beat names that only start with the query")
        suite.expect(firstSymbol("hearts") == "heart", "plurals find the singular")
        suite.expect(firstRow("copy").contains("document.on.document"), "old names and synonyms find renamed symbols")
        suite.expect(SymbolPickerSupport.token("boxes", finds: "box") && !SymbolPickerSupport.token("bus", finds: "bu"),
                     "plural folding only strips real plural endings")
        let heartTop = SymbolPickerSupport.search("heart", in: symbols).prefix(4).map(\.name)
        suite.expect(!heartTop.contains("bolt.heart"), "names starting with the query come first")
        suite.expect(symbols.first { $0.name == "message" }?.category == "communication",
                     "symbols take their first subject category")
        suite.expect(firstSymbol("heart circ") == "heart.circle", "shorter names win ties")
        suite.expect(firstSymbol("heart circ", recents: ["heart.circle.fill"]) == "heart.circle.fill",
                     "recently used wins ties first")
        let synthetic = SymbolPickerSupport.symbols(
            order: ["trash", "trash.ar", "gearshape", "gearshape"], search: ["gearshape": ["settings"]],
            sidebar: ["all", "whatsnew", "objectsandtools", "editing"],
            categories: ["trash": ["whatsnew", "editing", "objectsandtools"]])
        suite.expect(synthetic.map(\.name) == ["trash", "gearshape"], "loading drops variants and repeats")
        suite.expect(SymbolPickerSupport.search("settings", in: synthetic).first?.name == "gearshape",
                     "search terms find symbols their names don't")
        suite.expect(synthetic.first?.category == "objectsandtools", "the first category in sidebar order wins")
        let symbolRows = SymbolPickerSupport.rows(query: "", recents: ["gearshape", "nope"], symbols: synthetic,
                                                  resultsTitle: "Results", recentsTitle: "Recent", otherTitle: "Other")
        suite.expect(symbolRows.compactMap(\.title) == ["Recent", "Objects & Tools", "Other"]
                     && symbolRows[1].cells.map(\.symbol.name) == ["gearshape"],
                     "recently used symbols lead, unknown ones dropped")
        let filled = SymbolPickerSupport.rows(query: "heart", recents: [], fill: .filled,
                                              resultsTitle: "R", recentsTitle: "Recent", otherTitle: "Other")
            .flatMap(\.cells).map(\.symbol.name)
        let outline = SymbolPickerSupport.rows(query: "heart", recents: [], fill: .outline,
                                               resultsTitle: "R", recentsTitle: "Recent", otherTitle: "Other")
            .flatMap(\.cells).map(\.symbol.name)
        suite.expect(filled.first == "heart.fill" && filled.allSatisfy { $0.contains("fill") },
                     "the filled filter keeps only .fill symbols")
        suite.expect(outline.first == "heart" && !outline.contains { $0.split(separator: ".").contains("fill") },
                     "the outline filter drops .fill symbols")
        // SVG for Figma: real outlines, eraser layers cut out.
        let heartSVG = SymbolOutline.svg("heart.fill") ?? ""
        suite.expect(heartSVG.hasPrefix("<svg ") && heartSVG.contains("<path d=\"M") && heartSVG.hasSuffix("</svg>"),
                     "a symbol converts to SVG markup")
        let plain = SymbolOutline.outline("person.crop.circle")?.path.boundingBoxOfPath.width ?? 0
        let badged = SymbolOutline.outline("person.crop.circle.badge.checkmark")?.path.boundingBoxOfPath.width ?? 0
        suite.expect(badged > plain && plain > 0, "badge layers join the outline")
        suite.expect(SymbolOutline.svg("no.such.symbol.zzz") == nil, "an unknown symbol gives no SVG")
        let characters = SymbolPickerSupport.characters
        suite.expect(characters["heart.fill"] == "\u{1002B5}" && characters["gearshape"] == "\u{1008CB}",
                     "symbols copy as their SF Pro characters")
        suite.expect(Double(characters.count) > Double(symbols.count) * 0.9,
                     "most symbols have a character")
        suite.expect(EmojiPickerSupport.move(.down, from: symbolRows[1].cells[0].id, in: symbolRows)
                     == symbolRows[3].cells[0].id, "arrows move through symbol rows too")
    }
}
