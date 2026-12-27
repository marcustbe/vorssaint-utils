// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// A grid cell the picker can select and move between: an emoji or an
/// SF Symbol.
protocol EmojiPickerGridCell: Equatable {
    var id: String { get }
}

/// The emoji picker's data, search and grid layout. Pure Foundation, so the
/// tests can pin search order and arrow-key movement.
enum EmojiPickerSupport {
    static let columns = 8
    static let recentLimit = 16

    struct Emoji: Equatable {
        let character: String
        let name: String
        /// Words that find it: the name's own words, then CLDR's keywords.
        let words: [String]
        /// The light-tone form, when every skin tone draws on this Mac.
        let toneTemplate: String?

        /// The emoji wearing a tone, or as it is when it takes none.
        func rendered(_ tone: CommandBarEmoji.SkinTone) -> String {
            guard let template = toneTemplate, let modifier = tone.modifier else { return character }
            return String(String.UnicodeScalarView(template.unicodeScalars.map {
                $0.value == 0x1F3FB ? modifier : $0
            }))
        }

        /// "flag: Denmark" reads as "Flag: Denmark" in the footer.
        var displayName: String { name.prefix(1).uppercased() + name.dropFirst() }
    }

    struct Group: Equatable {
        let name: String
        let emoji: [Emoji]
    }

    struct Cell: EmojiPickerGridCell {
        let id: String
        let emoji: Emoji
    }

    /// One line of the grid: a section heading, or up to `columns` cells.
    struct GridRow<C: EmojiPickerGridCell>: Equatable, Identifiable {
        let id: String
        let title: String?
        let cells: [C]
    }

    typealias Row = GridRow<Cell>

    static let groups: [Group] = parse(EmojiPickerData.table)

    static func parse(_ table: String) -> [Group] {
        var groups: [Group] = []
        var name: String?
        var emoji: [Emoji] = []
        func flush() {
            if let name, !emoji.isEmpty { groups.append(Group(name: name, emoji: emoji)) }
            emoji = []
        }
        for line in table.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if fields.first == "@" {
                flush()
                name = fields.count > 1 ? fields[1] : nil
                continue
            }
            guard fields.count >= 2, !fields[0].isEmpty else { continue }
            let keywords = fields.count > 2 ? fields[2] : ""
            let template = fields.count > 3 && !fields[3].isEmpty ? fields[3] : nil
            emoji.append(Emoji(character: fields[0],
                               name: fields[1],
                               words: words(in: fields[1]) + words(in: keywords),
                               toneTemplate: template))
        }
        flush()
        return groups
    }

    /// Lowercased, accent-free words: "Côte d’Ivoire" finds with "cote".
    static func words(in text: String) -> [String] {
        fold(text).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Every query word has to start some word of the emoji. An exact name
    /// comes first, then names holding the query as whole words (ending on
    /// it first), names
    /// starting with it, names with words starting with it, then keywords.
    /// Ties go to recently used, then the most used emoji, then the shorter
    /// name, then Unicode's order: "heart" gives ❤️ before 💘.
    static func search(_ query: String, in groups: [Group], recents: [String] = []) -> [Emoji] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let tokens = words(in: trimmed)
        let all = groups.flatMap(\.emoji)
        guard !tokens.isEmpty else {
            // An emoji typed or pasted into the field finds itself.
            let bare = trimmed.unicodeScalars.filter { $0.value != 0xFE0F }
            guard !bare.isEmpty else { return [] }
            return all.filter {
                String(String.UnicodeScalarView($0.character.unicodeScalars.filter { $0.value != 0xFE0F }))
                    == String(String.UnicodeScalarView(bare))
            }
        }
        let folded = fold(trimmed)
        var preference: [String: Int] = [:]
        for (rank, character) in (recents + mostUsed).enumerated() {
            let key = withoutSelectors(character)
            if preference[key] == nil { preference[key] = rank }
        }
        var scored: [(score: Int, preference: Int, length: Int, index: Int, emoji: Emoji)] = []
        for (index, emoji) in all.enumerated() {
            guard tokens.allSatisfy({ token in emoji.words.contains { $0.hasPrefix(token) } }) else { continue }
            let name = fold(emoji.name)
            let nameWords = words(in: emoji.name)
            let score: Int
            if name == folded {
                score = 0
            } else if tokens.allSatisfy({ nameWords.contains($0) }) {
                // English puts the thing last: "red heart" is a heart,
                // "heart hands" are hands.
                score = nameWords.last == tokens.last ? 1 : 2
            } else if name.hasPrefix(folded) {
                score = 3
            } else if tokens.allSatisfy({ token in nameWords.contains { $0.hasPrefix(token) } }) {
                score = 4
            } else {
                score = 5
            }
            scored.append((score, preference[withoutSelectors(emoji.character)] ?? Int.max,
                           nameWords.count, index, emoji))
        }
        return scored.sorted {
            ($0.score, $0.preference, $0.length, $0.index) < ($1.score, $1.preference, $1.length, $1.index)
        }.map(\.emoji)
    }

    /// Unicode's emoji frequency ranking (most used first), which breaks
    /// search ties after the person's own recently used.
    static let mostUsed = [
        "😂", "❤️", "🤣", "👍", "😭", "🙏", "😘", "🥰", "😍", "😊", "🎉", "😁", "💕", "🥺", "😅",
        "🔥", "☺️", "🤦", "♥️", "🤷", "🙄", "😆", "🤗", "😉", "🎂", "🤔", "👏", "🙂", "😳", "🥳",
        "😎", "👌", "💜", "😔", "💪", "✨", "💖", "👀", "😋", "😏", "😢", "👉", "💗", "😩", "💯",
        "🌹", "💞", "🎈", "💙", "😃", "😡", "💐", "😜", "🙈", "🤞", "😄", "🤤", "🙌", "🤪", "❣️",
        "😀", "💋", "💀", "👇", "💔", "😌", "💓", "🤩", "🙃", "😬", "😱", "😴", "🤭", "😐", "🌞",
        "😒", "😇", "🌸", "😈", "🎶", "✌️", "🎊", "🥵", "😞", "💚", "☀️", "🖤", "💰", "😚", "👑",
        "🎁", "💥", "🙋", "☹️", "😑", "🥴", "👈", "💩", "✅", "👋", "🤝", "🚀", "💡", "⭐", "🤍",
    ]

    private static func withoutSelectors(_ character: String) -> String {
        String(String.UnicodeScalarView(character.unicodeScalars.filter { $0.value != 0xFE0F }))
    }

    /// The grid as rows. Without a query: recently used first, then each
    /// category (or only the chosen one). With a query: one block of results.
    static func rows(query: String, category: String?, recents: [String],
                     groups: [Group] = groups, resultsTitle: String,
                     recentsTitle: String) -> [Row] {
        var sections: [(title: String?, items: [Emoji])] = []
        let visible = category.map { name in groups.filter { $0.name == name } } ?? groups
        if !query.trimmingCharacters(in: .whitespaces).isEmpty {
            sections.append((resultsTitle, search(query, in: visible, recents: recents)))
        } else {
            if category == nil, !recents.isEmpty {
                let byCharacter = Dictionary(groups.flatMap(\.emoji).map { ($0.character, $0) },
                                             uniquingKeysWith: { first, _ in first })
                sections.append((recentsTitle, recents.compactMap { byCharacter[$0] }))
            }
            sections += visible.map { ($0.name, $0.emoji) }
        }
        return layout(sections) { key, emoji in Cell(id: key + "|" + emoji.character, emoji: emoji) }
    }

    /// Sections as grid rows: a heading row, then `columns` cells a row.
    /// `cell` gets the section's key, which keeps ids unique when the same
    /// item shows twice (recently used and its own section).
    static func layout<Item, C>(_ sections: [(title: String?, items: [Item])],
                                cell: (String, Item) -> C) -> [GridRow<C>] {
        var rows: [GridRow<C>] = []
        for (sectionIndex, section) in sections.enumerated() where !section.items.isEmpty {
            let key = "\(sectionIndex)"
            if let title = section.title {
                rows.append(GridRow(id: "h\(key)", title: title, cells: []))
            }
            let cells = section.items.map { cell(key, $0) }
            stride(from: 0, to: cells.count, by: columns).forEach { start in
                rows.append(GridRow(id: "r\(key)-\(start)", title: nil,
                                    cells: Array(cells[start..<min(start + columns, cells.count)])))
            }
        }
        return rows
    }

    enum Move { case left, right, up, down }

    /// Where an arrow key takes the selection. Left and right run through
    /// the cells in reading order; up and down keep the column, landing on
    /// the last cell of a shorter row. Headings are skipped.
    static func move<C>(_ move: Move, from id: String?, in rows: [GridRow<C>]) -> String? {
        let grid = rows.filter { !$0.cells.isEmpty }
        guard let first = grid.first?.cells.first else { return nil }
        guard let id,
              let rowIndex = grid.firstIndex(where: { $0.cells.contains { $0.id == id } }),
              let column = grid[rowIndex].cells.firstIndex(where: { $0.id == id })
        else { return first.id }
        switch move {
        case .left, .right:
            let flat = grid.flatMap(\.cells)
            guard let index = flat.firstIndex(where: { $0.id == id }) else { return first.id }
            let next = move == .left ? max(index - 1, 0) : min(index + 1, flat.count - 1)
            return flat[next].id
        case .up, .down:
            let target = move == .up ? rowIndex - 1 : rowIndex + 1
            guard grid.indices.contains(target) else { return id }
            let cells = grid[target].cells
            return cells[min(column, cells.count - 1)].id
        }
    }

    /// Newest first, no repeats, at most `recentLimit`.
    static func recording(_ character: String, in recents: [String]) -> [String] {
        Array(([character] + recents.filter { $0 != character }).prefix(recentLimit))
    }

    /// The SF Symbol for each Unicode group in the category menu.
    static func symbol(for group: String) -> String {
        switch group {
        case "Smileys & Emotion": return "face.smiling"
        case "People & Body": return "person"
        case "Animals & Nature": return "leaf"
        case "Food & Drink": return "fork.knife"
        case "Travel & Places": return "car"
        case "Activities": return "soccerball"
        case "Objects": return "lightbulb"
        case "Symbols": return "number"
        case "Flags": return "flag"
        default: return "circle"
        }
    }
}
