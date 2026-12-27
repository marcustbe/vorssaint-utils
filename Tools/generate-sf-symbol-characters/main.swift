// Generates SymbolPickerCharacters.swift: the character each SF Symbol has in
// Apple's SF Pro font (a private-use code point), so the picker can copy the
// symbol itself, which pastes into any text set in SF Pro (Figma's Apple
// design kits, Keynote). macOS publishes no name → code point table, so this
// matches every symbol's outline against every private-use glyph in the font
// by shape and keeps only near-exact matches. Identical glyphs that sit at two
// code points (aliases such as heart) take the lower one.
//
// swiftc -O Tools/generate-sf-symbol-characters/main.swift \
//   Sources/Vorssaint/Services/EmojiPicker/SymbolOutline.swift -o /tmp/gen-sf && \
//   /tmp/gen-sf /Library/Fonts/SF-Pro.ttf Sources/Vorssaint/Services/EmojiPicker/SymbolPickerCharacters.swift
import AppKit
import CoreText

let args = CommandLine.arguments
guard args.count == 3 else {
    print("usage: gen-sf <SF-Pro.ttf> <output.swift>")
    exit(1)
}
let side = 64
let words = (side * side + 63) / 64
/// Bits out of 4,096 that may differ when the font draws the symbol the same
/// way (rasterising curves from two sources).
let exactDistance = 24
/// Beyond that, a match counts when the font's drawing is an older version
/// of the same symbol: still within this, and 3× closer than any other glyph.
/// Further out, badge variants (exclamation mark vs checkmark) start to pair
/// up wrongly (checked by eye: every match up to 40 was right, from 42 not).
let maxDistance = 40

struct Signature { let bits: [UInt64]; let aspect: Double; let code: UInt32 }

func signature(_ path: CGPath, flipped: Bool, code: UInt32) -> Signature? {
    let box = path.boundingBoxOfPath
    guard box.width > 0, box.height > 0 else { return nil }
    let scale = CGFloat(side) / max(box.width, box.height)
    let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    context.translateBy(x: (CGFloat(side) - box.width * scale) / 2, y: (CGFloat(side) - box.height * scale) / 2)
    if flipped {
        context.translateBy(x: 0, y: box.height * scale)
        context.scaleBy(x: scale, y: -scale)
    } else {
        context.scaleBy(x: scale, y: scale)
    }
    context.translateBy(x: -box.minX, y: -box.minY)
    context.addPath(path)
    context.setFillColor(gray: 1, alpha: 1)
    context.fillPath()
    let pixels = context.data!.bindMemory(to: UInt8.self, capacity: side * side)
    var bits = [UInt64](repeating: 0, count: words)
    for index in 0..<(side * side) where pixels[index] > 127 { bits[index / 64] |= 1 << UInt64(index % 64) }
    return Signature(bits: bits, aspect: Double(box.width / box.height), code: code)
}

func difference(_ a: Signature, _ b: Signature) -> Int {
    var distance = 0
    for word in 0..<words { distance += (a.bits[word] ^ b.bits[word]).nonzeroBitCount }
    return distance
}

guard let provider = CGDataProvider(filename: args[1]), let cgFont = CGFont(provider) else {
    print("can't read \(args[1])")
    exit(1)
}
let font = CTFontCreateWithGraphicsFont(cgFont, 100, nil, nil)
var glyphs: [Signature] = []
for code in UInt32(0x100000)...0x10FFFD {
    var units = Array(String(Character(Unicode.Scalar(code)!)).utf16)
    var glyph = [CGGlyph](repeating: 0, count: units.count)
    guard CTFontGetGlyphsForCharacters(font, &units, &glyph, units.count), glyph[0] != 0,
          let path = CTFontCreatePathForGlyph(font, glyph[0], nil),
          let signature = signature(path, flipped: false, code: code) else { continue }
    glyphs.append(signature)
}
glyphs.sort { $0.aspect < $1.aspect }

let resources = "/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/"
let order = NSArray(contentsOfFile: resources + "symbol_order.plist") as? [String] ?? []
let suffixes: Set<String> = ["ar", "hi", "rtl", "he", "ja", "th", "zh", "bn", "gu", "kn", "ko", "ml", "mni", "mr",
                             "or", "pa", "sat", "te", "si", "ta", "el", "ru", "km", "my"]
let all = Set(order)
var lines: [String] = []
var missed = 0
for name in order {
    if let dot = name.lastIndex(of: "."), suffixes.contains(String(name[name.index(after: dot)...])),
       all.contains(String(name[..<dot])) { continue }
    guard let outline = SymbolOutline.outline(name),
          let symbol = signature(outline.path, flipped: true, code: 0) else { missed += 1; continue }
    var low = 0, high = glyphs.count
    while low < high {
        let mid = (low + high) / 2
        if glyphs[mid].aspect < symbol.aspect * 0.96 { low = mid + 1 } else { high = mid }
    }
    var scored: [(distance: Int, code: UInt32, index: Int)] = []
    var index = low
    while index < glyphs.count, glyphs[index].aspect <= symbol.aspect * 1.04 {
        scored.append((difference(glyphs[index], symbol), glyphs[index].code, index))
        index += 1
    }
    scored.sort { ($0.distance, $0.code) < ($1.distance, $1.code) }
    guard let best = scored.first, best.distance <= maxDistance else { missed += 1; continue }
    // The closest other drawing; aliases (the same glyph at a second code
    // point) don't count against the match.
    let runnerUp = scored.dropFirst().first { difference(glyphs[best.index], glyphs[$0.index]) > 2 }
    let needed = best.distance <= exactDistance ? best.distance + 3 : best.distance * 3
    if let runnerUp, runnerUp.distance < needed { missed += 1; continue }
    lines.append(name + "\t" + String(best.code, radix: 16, uppercase: true))
}

let output = """
// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

// Generated by Tools/generate-sf-symbol-characters from SF Pro's
// private-use glyphs and macOS's SF Symbols outlines. Do not edit.

enum SymbolPickerCharacters {
    /// One line per symbol: name and its SF Pro code point (hex), tab-separated.
    static let table = #\"\"\"
\(lines.joined(separator: "\n"))
\"\"\"#
}

"""
try! output.write(toFile: args[2], atomically: true, encoding: .utf8)
print("matched \(lines.count), left out \(missed)")
