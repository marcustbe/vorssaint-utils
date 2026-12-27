// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// The picker's SF Symbols side: every symbol this Mac draws, read from the
/// system's own catalogue (CoreGlyphs), so it grows with each macOS release.
/// Pure Foundation, so the tests can pin loading and search order.
enum SymbolPickerSupport {
    static let directory = URL(fileURLWithPath:
        "/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources", isDirectory: true)

    struct Symbol: Equatable {
        let name: String
        /// "heart.circle.fill" → heart, circle, fill.
        let nameWords: [String]
        /// The catalogue's search terms ("love" for heart).
        let keywords: [String]
        /// The SF Symbols app's longer, looser term list ("print" and "close"
        /// sit on the share icon too), ranked below the system's terms.
        var looseKeywords: [String] = []
        /// Words people mean this symbol by: Apple's plain names and the
        /// picker's own synonyms ("settings" for gearshape). They rank above
        /// the catalogues' looser terms.
        var aliases: [String] = []
        /// The first of its categories in the SF Symbols app's sidebar order.
        var category: String? = nil
    }

    struct Cell: EmojiPickerGridCell {
        let id: String
        let symbol: Symbol
    }

    typealias Row = EmojiPickerSupport.GridRow<Cell>

    /// Which symbols show: both, only outline ones, or only ".fill" ones.
    enum Fill: String, CaseIterable {
        case all, outline, filled

        func matches(_ symbol: Symbol) -> Bool {
            switch self {
            case .all: return true
            case .outline: return !symbol.nameWords.contains("fill")
            case .filled: return symbol.nameWords.contains("fill")
            }
        }
    }

    /// Script variants (".ar", ".hi", ".rtl"…) duplicate a base symbol drawn
    /// for another writing system; the base one stands in for them.
    static let scriptSuffixes: Set<String> = [
        "ar", "hi", "rtl", "he", "ja", "th", "zh", "bn", "gu", "kn", "ko", "ml", "mni", "mr",
        "or", "pa", "sat", "te", "si", "ta", "el", "ru", "km", "my",
    ]

    /// Each symbol's character in SF Pro (a private-use code point), for the
    /// ones the generator could match by shape. Text set in SF Pro (Figma's
    /// Apple design kits, Keynote) draws it as the symbol.
    static let characters: [String: String] = {
        var map: [String: String] = [:]
        for line in SymbolPickerCharacters.table.split(separator: "\n") {
            let fields = line.split(separator: "\t")
            guard fields.count == 2, let code = UInt32(fields[1], radix: 16),
                  let scalar = Unicode.Scalar(code) else { continue }
            map[String(fields[0])] = String(Character(scalar))
        }
        return map
    }()

    /// Loaded on first use: the picker opens on emoji.
    static let catalog: [Symbol] = load(from: directory)

    /// The SF Symbols app's own search terms: far richer than the system's
    /// ("cog" and "preferences" for the gear, "close" for xmark). Used when
    /// the app is installed.
    static let enhancedKeywords = URL(fileURLWithPath:
        "/Applications/SF Symbols.app/Contents/Resources/symbols_with_enhanced_keywords.plist")

    static func load(from directory: URL, enhanced: URL = enhancedKeywords) -> [Symbol] {
        func read(_ file: String) -> Any? { plist(directory.appendingPathComponent(file)) }
        let order = read("symbol_order.plist") as? [String] ?? []
        var search = read("symbol_search.plist") as? [String: [String]] ?? [:]
        let loose = plist(enhanced) as? [String: [String]] ?? [:]
        var aliases = synonyms
        // Plain names Apple gives some symbols ("search" for magnifyingglass).
        for (term, name) in read("semantic_to_descriptive_name.strings") as? [String: String] ?? [:] {
            aliases[name, default: []].append(term)
        }
        // Old names still find renamed symbols ("doc" for document), as loose
        // terms: their words wander ("close" sits in an old printer name).
        for (old, name) in read("name_aliases.strings") as? [String: String] ?? [:] {
            search[name, default: []].append(old)
        }
        let sidebar = (read("categories.plist") as? [[String: Any]] ?? []).compactMap { $0["key"] as? String }
        let categories = read("symbol_categories.plist") as? [String: [String]] ?? [:]
        return symbols(order: order, search: search, loose: loose, aliases: aliases,
                       sidebar: sidebar, categories: categories)
    }

    /// Everyday interface words no catalogue gives the symbol people mean.
    static let synonyms: [String: [String]] = [
        "line.3.horizontal": ["menu", "hamburger", "navigation"],
        "chevron.left": ["back", "previous"], "chevron.backward": ["back", "previous"],
        "chevron.right": ["next", "forward"], "chevron.forward": ["next", "forward"],
        "checkmark": ["done", "tick", "ok", "confirm"], "checkmark.circle": ["done", "success", "tick", "ok"],
        "xmark.circle": ["error", "failed", "close"], "exclamationmark.circle": ["error", "alert"],
        "bubble.left": ["chat", "comment", "message"], "bubble.left.and.bubble.right": ["chat", "conversation"],
        "xmark": ["close", "dismiss", "cancel", "clear"], "phone": ["call"], "clock": ["time"], "envelope": ["email"],
        "rectangle.portrait.and.arrow.right": ["logout", "log out", "sign out", "exit"],
        "rectangle.portrait.and.arrow.forward": ["logout", "log out", "sign out"],
        "person.crop.circle": ["account", "profile", "user", "avatar"],
        "sparkles": ["ai", "magic", "generate"], "apple.intelligence": ["ai"],
        "moon": ["dark mode", "night"], "circle.lefthalf.filled": ["dark mode", "appearance", "theme"],
        "sun.max": ["light mode", "brightness"], "cart": ["shop", "basket", "checkout"], "bag": ["shop", "shopping"],
        "dollarsign": ["money", "price"], "dollarsign.circle": ["money", "price", "payment"], "banknote": ["money", "cash"],
        "bolt": ["flash", "power", "fast"], "document.on.document": ["copy", "duplicate"],
        "document.on.clipboard": ["paste"], "document": ["file"], "mic": ["microphone", "record", "voice"],
        "speaker.wave.2": ["sound", "audio"], "speaker.slash": ["mute", "silent"], "eye": ["visible", "show"],
        "eye.slash": ["hide", "hidden", "invisible"], "plus": ["add", "new", "create"], "minus": ["remove", "subtract"],
        "trash": ["bin", "delete", "remove", "garbage"], "magnifyingglass": ["find", "lookup"],
        "square.and.arrow.down": ["save", "download"], "paperplane": ["send", "submit"],
        "questionmark.circle": ["help", "support", "faq"], "info.circle": ["info", "about", "details"],
        "line.3.horizontal.decrease": ["filter"], "line.3.horizontal.decrease.circle": ["filter"],
        "arrow.up.arrow.down": ["sort", "reorder"], "exclamationmark.triangle": ["warning", "caution", "alert"],
        "arrow.uturn.backward": ["undo", "revert"], "arrow.uturn.forward": ["redo"],
        "arrow.clockwise": ["refresh", "reload", "retry"], "speaker.wave.3": ["sound", "volume", "loud"],
        "ellipsis": ["more", "options", "overflow"], "ellipsis.circle": ["more", "options"],
        "arrow.up.left.and.arrow.down.right": ["fullscreen", "expand", "maximize"],
        "arrow.down.right.and.arrow.up.left": ["collapse", "minimize", "exit fullscreen"],
        "gearshape": ["settings", "preferences", "cog", "config"], "house": ["home", "start"],
        "bell": ["notification", "alert"], "globe": ["language", "web", "internet", "world"],
        "photo": ["image", "picture", "gallery"], "link": ["url", "hyperlink"], "paperclip": ["attach", "attachment"],
        "square.and.arrow.up": ["share", "export", "upload"], "lock.open": ["unlock", "unlocked"],
        "hand.thumbsup": ["like", "thumbs up", "approve"], "hand.thumbsdown": ["dislike", "thumbs down"],
        "star": ["favorite", "favourite", "rate"], "heart": ["like", "love", "favorite", "favourite"],
        "chevron.left.forwardslash.chevron.right": ["code", "html", "developer"], "curlybraces": ["code", "json"],
        "chart.bar": ["chart", "graph", "analytics", "stats", "statistics"],
        "chart.line.uptrend.xyaxis": ["chart", "graph", "analytics", "growth", "trend"],
        "chart.pie": ["chart", "analytics"], "thermometer.medium": ["temperature"],
        "person.2": ["people", "group", "team", "users"], "person.3": ["people", "group", "team"],
    ]

    /// Sidebar entries that cut across subjects; a symbol's own section is
    /// its first subject category.
    static let crossCuttingCategories: Set<String> = ["all", "whatsnew", "draw", "variable", "multicolor"]

    static func symbols(order: [String], search: [String: [String]], loose: [String: [String]] = [:],
                        aliases: [String: [String]] = [:],
                        sidebar: [String] = [], categories: [String: [String]] = [:]) -> [Symbol] {
        let rank = Dictionary(sidebar.filter { !crossCuttingCategories.contains($0) }.enumerated().map { ($1, $0) },
                              uniquingKeysWith: { first, _ in first })
        let all = Set(order)
        var seen = Set<String>()
        return order.compactMap { name in
            guard seen.insert(name).inserted else { return nil }
            if let dot = name.lastIndex(of: "."),
               scriptSuffixes.contains(String(name[name.index(after: dot)...])),
               all.contains(String(name[..<dot])) {
                return nil
            }
            return Symbol(name: name,
                          nameWords: EmojiPickerSupport.words(in: name),
                          keywords: unique((search[name] ?? []).flatMap(EmojiPickerSupport.words(in:))),
                          looseKeywords: unique((loose[name] ?? []).flatMap(EmojiPickerSupport.words(in:))),
                          aliases: unique((aliases[name] ?? []).flatMap(EmojiPickerSupport.words(in:))),
                          category: (categories[name] ?? []).filter { rank[$0] != nil }
                              .min { rank[$0]! < rank[$1]! })
        }
    }

    private static func unique(_ words: [String]) -> [String] {
        var seen = Set<String>()
        return words.filter { seen.insert($0).inserted }
    }

    /// The SF Symbols app's names for its categories.
    static func title(for category: String?, other: String) -> String {
        guard let category else { return other }
        let titles = [
            "communication": "Communication", "weather": "Weather", "maps": "Maps",
            "objectsandtools": "Objects & Tools", "devices": "Devices", "cameraandphotos": "Camera & Photos",
            "gaming": "Gaming", "connectivity": "Connectivity", "transportation": "Transportation",
            "automotive": "Automotive", "accessibility": "Accessibility",
            "privacyandsecurity": "Privacy & Security", "human": "Human", "home": "Home",
            "fitness": "Fitness", "nature": "Nature", "editing": "Editing",
            "textformatting": "Text Formatting", "media": "Media", "keyboard": "Keyboard",
            "commerce": "Commerce", "time": "Time", "health": "Health", "shapes": "Shapes",
            "arrows": "Arrows", "indices": "Indices", "math": "Math",
        ]
        return titles[category] ?? category.prefix(1).uppercased() + category.dropFirst()
    }

    /// Symbols in sections by category, in sidebar order (Apple's order
    /// inside each), with uncategorised ones last.
    static func sections(_ symbols: [Symbol], sidebar: [String] = sidebarOrder,
                         other: String) -> [(title: String?, items: [Symbol])] {
        var byCategory: [String?: [Symbol]] = [:]
        for symbol in symbols { byCategory[symbol.category, default: []].append(symbol) }
        let known = sidebar.filter { byCategory[$0] != nil }
        let rest = byCategory.keys.compactMap { $0 }.filter { !known.contains($0) }.sorted()
        return (known + rest).map { (title(for: $0, other: other), byCategory[$0]!) }
            + (byCategory[nil].map { [(other, $0)] } ?? [])
    }

    static let sidebarOrder: [String] =
        ((plist(directory.appendingPathComponent("categories.plist")) as? [[String: Any]]) ?? [])
            .compactMap { $0["key"] as? String }

    private static func plist(_ url: URL) -> Any? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil)
    }

    /// Whether a query word finds a word: as its start ("hea" finds heart),
    /// or as a plural of it ("hearts", "boxes").
    static func token(_ token: String, finds word: String) -> Bool {
        if word.hasPrefix(token) { return true }
        guard token.count > 3, token.hasSuffix("s") else { return false }
        if word == token.dropLast() { return true }
        return token.hasSuffix("es") && word == token.dropLast(2)
    }

    static func token(_ token: String, is word: String) -> Bool {
        word == token || (token.count > 3 && token.hasSuffix("s")
            && (word == token.dropLast() || (token.hasSuffix("es") && word == token.dropLast(2))))
    }

    /// Every query word has to start a word of the name or a search term.
    /// The exact name comes first ("heart fill" or "heart.fill"), then names
    /// made of the query's words (starting with them first), then symbols
    /// whose search terms hold the query's words whole ("close" → xmark),
    /// then names starting with the query, then partial words anywhere.
    /// Ties go to recently used, then the shorter name, then Apple's order.
    static func search(_ query: String, in symbols: [Symbol], recents: [String] = []) -> [Symbol] {
        let tokens = EmojiPickerSupport.words(in: query)
        guard !tokens.isEmpty else { return [] }
        let dotted = tokens.joined(separator: ".")
        var preference: [String: Int] = [:]
        for (rank, name) in recents.enumerated() where preference[name] == nil { preference[name] = rank }
        var scored: [(score: Int, preference: Int, length: Int, index: Int, symbol: Symbol)] = []
        for (index, symbol) in symbols.enumerated() {
            let inName = tokens.allSatisfy { token in symbol.nameWords.contains { Self.token(token, finds: $0) } }
            guard inName || tokens.allSatisfy({ token in
                symbol.nameWords.contains { Self.token(token, finds: $0) }
                    || symbol.aliases.contains { Self.token(token, finds: $0) }
                    || symbol.keywords.contains { Self.token(token, finds: $0) }
                    || symbol.looseKeywords.contains { Self.token(token, finds: $0) }
            }) else { continue }
            let name = symbol.nameWords.joined(separator: ".")
            let whole = { (token: String) in symbol.nameWords.contains { Self.token(token, is: $0) } }
            let score: Int
            if name == dotted {
                score = 0
            } else if tokens.allSatisfy(whole) {
                // "heart.circle" before "bolt.heart": the thing comes first.
                score = name.hasPrefix(dotted + ".") || Self.token(tokens[0], is: symbol.nameWords[0]) ? 1 : 2
            } else if tokens.allSatisfy({ token in
                whole(token) || symbol.aliases.contains { Self.token(token, is: $0) }
            }) {
                score = 3
            } else if tokens.allSatisfy({ token in
                whole(token) || symbol.aliases.contains { Self.token(token, is: $0) }
                    || symbol.keywords.contains { Self.token(token, is: $0) }
            }) {
                score = 4
            } else if tokens.allSatisfy({ token in
                whole(token) || symbol.aliases.contains { Self.token(token, is: $0) }
                    || symbol.keywords.contains { Self.token(token, is: $0) }
                    || symbol.looseKeywords.contains { Self.token(token, is: $0) }
            }) {
                score = 5
            } else if name.hasPrefix(dotted) {
                score = 6
            } else if inName {
                score = 7
            } else {
                score = 8
            }
            scored.append((score, preference[symbol.name] ?? Int.max, symbol.nameWords.count, index, symbol))
        }
        return scored.sorted {
            ($0.score, $0.preference, $0.length, $0.index) < ($1.score, $1.preference, $1.length, $1.index)
        }.map(\.symbol)
    }

    /// Without a query: recently used, then every symbol by category.
    /// With a query: one block of results.
    static func rows(query: String, recents: [String], symbols all: [Symbol] = catalog, fill: Fill = .all,
                     resultsTitle: String, recentsTitle: String, otherTitle: String) -> [Row] {
        let symbols = fill == .all ? all : all.filter(fill.matches)
        var sections: [(title: String?, items: [Symbol])] = []
        if !query.trimmingCharacters(in: .whitespaces).isEmpty {
            sections.append((resultsTitle, search(query, in: symbols, recents: recents)))
        } else {
            if !recents.isEmpty {
                let byName = Dictionary(symbols.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
                sections.append((recentsTitle, recents.compactMap { byName[$0] }))
            }
            sections += self.sections(symbols, other: otherTitle)
        }
        return EmojiPickerSupport.layout(sections) { key, symbol in
            Cell(id: key + "|" + symbol.name, symbol: symbol)
        }
    }
}
