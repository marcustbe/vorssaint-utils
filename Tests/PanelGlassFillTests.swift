// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// The menu panel sits on glass, and a flat grey, black or white fill on glass
/// covers the wallpaper's colour with mud. Every neutral fill, line and
/// surface there goes through `GlassFill` (`glassFill`, `glassBackground`,
/// `glassBorder`, `glassStroke`, `GlassDivider`), which blends with
/// plus-darker / plus-lighter. A line that really is not on glass says so with
/// a `// glass-fill:` comment and its reason.
enum PanelGlassFillContract {
    static let drawCalls = [".fill(", ".background(", ".stroke(", ".strokeBorder(", ".overlay("]
    static let flatNeutrals = ["Color.primary", "Color.secondary", "Color.black.opacity", "Color.white.opacity",
                               "Color.gray", "Color(white:", ".quaternary", ".quinary", ".tertiary",
                               "controlBackgroundColor", "separatorColor", ".fill(.white)", ".fill(Color.white)",
                               ".fill(.gray)", "PanelSurface.border", "PanelSurface.controlFill",
                               "PanelSurface.hoverFill", "PanelSurface.pressedFill", "PanelSurface.cardFill"]
    static let systemGreys = ["Divider()", ".buttonStyle(.bordered)", ".textFieldStyle(.roundedBorder)"]

    /// Lines that draw a flat neutral on the glass, as "file:line: text".
    static func violations(in source: String, file: String) -> [String] {
        let lines = source.components(separatedBy: "\n")
        var found: [String] = []
        for (index, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("//") || line.hasPrefix("///") || raw.contains("glass-fill:") { continue }
            var code = line
            if let comment = code.range(of: "//") { code = String(code[..<comment.lowerBound]) }
            // A draw call whose argument runs onto the next line is read with it.
            let opens = code.filter { $0 == "(" }.count, closes = code.filter { $0 == ")" }.count
            if opens > closes, index + 1 < lines.count, !lines[index + 1].contains("glass-fill:") {
                code += " " + lines[index + 1].trimmingCharacters(in: .whitespaces)
            }
            let draws = drawCalls.contains { code.contains($0) }
            let flat = draws && flatNeutrals.contains { code.contains($0) }
            let bare = code.replacingOccurrences(of: "GlassDivider(", with: "")
            let system = systemGreys.contains { bare.contains($0) }
            if flat || system { found.append("\(file):\(index + 1): \(line)") }
        }
        return found
    }

    static func run(_ suite: TestSuite) {
        let fm = FileManager.default
        let panelDirectory = "Sources/Vorssaint/UI/MenuPanel"
        let files = ((try? fm.contentsOfDirectory(atPath: panelDirectory)) ?? [])
            .filter { $0.hasSuffix(".swift") }
            .map { "\(panelDirectory)/\($0)" }
        suite.expect(files.count > 20, "the menu panel sources are readable from the repo root (found \(files.count))")

        var all: [String] = []
        for file in files.sorted() {
            let source = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
            all += violations(in: source, file: file)
        }
        suite.expect(all.isEmpty,
                     "no flat grey, black or white fill on the menu panel's glass (use GlassFill):\n  "
                        + all.prefix(20).joined(separator: "\n  "))

        let glass = (try? String(contentsOfFile: "Sources/Vorssaint/UI/GlassFill.swift", encoding: .utf8)) ?? ""
        let theme = (try? String(contentsOfFile: "Sources/Vorssaint/UI/Theme.swift", encoding: .utf8)) ?? ""
        suite.expect(glass.contains(".plusDarker") && glass.contains(".plusLighter"),
                     "GlassFill blends with plus-darker in light mode and plus-lighter in dark mode")
        suite.expect(!theme.contains("static func cardFill") && !theme.contains("static func hoverFill"),
                     "PanelSurface no longer hands out flat fill colours")

        // The checker itself: catches a flat fill, lets a blended one and a marked exception through.
        suite.expect(violations(in: "Capsule().fill(Color.primary.opacity(0.07))", file: "f").count == 1,
                     "a flat primary fill is caught")
        suite.expect(violations(in: ".background(\n    Color.black.opacity(0.1))", file: "f").count == 1,
                     "a flat fill split over two lines is caught")
        suite.expect(violations(in: "Divider()", file: "f").count == 1, "a system divider is caught")
        suite.expect(violations(in: "Capsule().glassFill(.primary(0.07))", file: "f").isEmpty,
                     "a blended glass fill passes")
        suite.expect(violations(in: "GlassDivider(vertical: true)", file: "f").isEmpty, "a glass divider passes")
        suite.expect(violations(in: "Divider()  // glass-fill: a menu separator", file: "f").isEmpty,
                     "a marked exception passes")
    }
}
