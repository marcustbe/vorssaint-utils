// Generates EmojiPickerData.swift from Unicode's emoji-test.txt and CLDR
// annotations, keeping only emoji this Mac draws as one Apple Color Emoji glyph.
//
// swift Tools/generate-emoji-picker-data.swift emoji-test.txt \
//   cldr/common/annotations/en.xml cldr/common/annotationsDerived/en.xml \
//   Sources/Vorssaint/Services/EmojiPicker/EmojiPickerData.swift
import Foundation
import CoreText

let args = CommandLine.arguments
let testText = try! String(contentsOfFile: args[1], encoding: .utf8)
let annotationFiles = [args[2], args[3]]
let outPath = args[4]

func stripVS(_ s: String) -> String { String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.value != 0xFE0F })) }

// CLDR keywords, keyed by the emoji without variation selectors.
var keywords: [String: String] = [:]
let re = try! NSRegularExpression(pattern: #"<annotation cp="([^"]+)">([^<]*)</annotation>"#)
for file in annotationFiles {
    let xml = try! String(contentsOfFile: file, encoding: .utf8)
    for m in re.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)) {
        let cp = String(xml[Range(m.range(at: 1), in: xml)!])
        let words = String(xml[Range(m.range(at: 2), in: xml)!])
            .replacingOccurrences(of: "&amp;", with: "&")
            .split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let key = stripVS(cp)
        let joined = words.joined(separator: " ")
        keywords[key] = keywords[key].map { $0 + " " + joined } ?? joined
    }
}

let font = CTFontCreateWithName("Apple Color Emoji" as CFString, 32, nil)
func drawsAsOneGlyph(_ s: String) -> Bool {
    let attr = NSAttributedString(string: s, attributes: [kCTFontAttributeName as NSAttributedString.Key: font])
    let line = CTLineCreateWithAttributedString(attr)
    let runs = CTLineGetGlyphRuns(line) as! [CTRun]
    guard runs.count == 1 else { return false }
    let run = runs[0]
    guard CTRunGetGlyphCount(run) == 1 else { return false }
    let attrs = CTRunGetAttributes(run) as NSDictionary
    let runFont = attrs[kCTFontAttributeName] as! CTFont
    guard (CTFontCopyPostScriptName(runFont) as String) == "AppleColorEmoji" else { return false }
    var glyph = CGGlyph(0)
    CTRunGetGlyphs(run, CFRange(location: 0, length: 1), &glyph)
    return glyph != 0
}

struct Item { var char: String; var name: String; var tone: String? }
var groups: [(String, [Item])] = []
var group = ""
var toneTemplates: [String: String] = [:] // base name -> template with \u{1F3FB}
var dropped = 0
for line in testText.split(separator: "\n", omittingEmptySubsequences: false) {
    if line.hasPrefix("# group: ") {
        group = String(line.dropFirst(9))
        if group != "Component" { groups.append((group, [])) }
        continue
    }
    guard !line.hasPrefix("#"), line.contains("; fully-qualified"), group != "Component" else { continue }
    // "1F600 ; fully-qualified # 😀 E1.0 grinning face"
    let comment = line.split(separator: "#", maxSplits: 1)[1].trimmingCharacters(in: .whitespaces)
    let parts = comment.split(separator: " ", maxSplits: 2)
    let char = String(parts[0])
    let name = String(parts[2])
    if name.hasSuffix(": light skin tone") {
        let base = String(name.dropLast(": light skin tone".count))
        toneTemplates[base] = char
        continue
    }
    if name.contains("skin tone") { continue }
    guard drawsAsOneGlyph(char) else { dropped += 1; continue }
    groups[groups.count - 1].1.append(Item(char: char, name: name, tone: nil))
}

// Attach tone templates where every tone draws.
let tones: [Unicode.Scalar] = [0x1F3FB, 0x1F3FC, 0x1F3FD, 0x1F3FE, 0x1F3FF].map { Unicode.Scalar($0)! }
for g in groups.indices {
    for i in groups[g].1.indices {
        let item = groups[g].1[i]
        guard let template = toneTemplates[item.name] else { continue }
        let ok = tones.allSatisfy { t in
            drawsAsOneGlyph(String(String.UnicodeScalarView(template.unicodeScalars.map { $0.value == 0x1F3FB ? t : $0 })))
        }
        if ok { groups[g].1[i].tone = template }
    }
}

func esc(_ s: String) -> String {
    s.unicodeScalars.map { sc -> String in
        switch sc {
        case "\\": return "\\\\"
        case "\"": return "\\\""
        case "\t", "\n": return " "
        default: return String(sc)
        }
    }.joined()
}

var out = """
// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

// Generated from Unicode emoji-test.txt (\(testText.split(separator: "\n").first(where: { $0.hasPrefix("# Version:") })?.dropFirst(11) ?? "?")) and CLDR
// English annotations by Tools/generate-emoji-picker-data.swift. Only emoji
// macOS draws as a single Apple Color Emoji glyph are kept. Do not edit.

enum EmojiPickerData {
    /// One line per emoji: character, name, CLDR keywords, and the light
    /// skin tone form when every tone draws (empty otherwise), tab-separated.
    /// Groups start with a line holding "@" and the group's name.
    static let table = #\"\"\"

"""
var total = 0
for (name, items) in groups where !items.isEmpty {
    out += "@\t\(name)\n"
    for item in items {
        let kw = keywords[stripVS(item.char)] ?? ""
        out += "\(item.char)\t\(esc(item.name))\t\(esc(kw))\t\(item.tone ?? "")\n"
        total += 1
    }
}
out += "\"\"\"#\n}\n"
try! out.write(toFile: outPath, atomically: true, encoding: .utf8)
FileHandle.standardError.write("kept \(total), dropped \(dropped), toneable \(groups.flatMap { $0.1 }.filter { $0.tone != nil }.count)\n".data(using: .utf8)!)
