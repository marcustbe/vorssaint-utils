// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// An SF Symbol as SVG, so it pastes into Figma as an editable vector.
/// macOS has no public way to read a symbol's outline: this walks the
/// symbol image's vector glyph (CoreUI) and its monochrome layers, unions
/// the filled ones and subtracts the eraser ones (the cut-out round a badge,
/// the checkmark inside it). Every private call is checked first, so on a
/// macOS where they change it returns nil instead of crashing.
enum SymbolOutline {
    /// The symbol's monochrome outline in glyph units, top-down, with the
    /// glyph's scale (outline units per point).
    static func outline(_ name: String, pointSize: CGFloat = 24) -> (path: CGPath, scale: CGFloat)? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                  .withSymbolConfiguration(config),
              let rep = image.representations.first as NSObject?,
              rep.responds(to: NSSelectorFromString("vectorGlyph")),
              let glyph = rep.value(forKey: "vectorGlyph") as? NSObject,
              glyph.responds(to: NSSelectorFromString("monochromeLayers")),
              let layers = glyph.value(forKey: "monochromeLayers") as? [NSObject]
        else { return nil }
        let scale = glyph.responds(to: NSSelectorFromString("scale"))
            ? (glyph.value(forKey: "scale") as? CGFloat ?? 1) : 1
        var result: CGPath?
        for layer in layers {
            guard let shape = path(layer, "shape"), !shape.isEmpty else { continue }
            let eraser = layer.responds(to: NSSelectorFromString("isEraserLayer"))
                && (layer.value(forKey: "isEraserLayer") as? Bool) == true
            if eraser {
                result = result?.subtracting(shape)
            } else {
                result = result.map { $0.union(shape) } ?? shape
            }
        }
        guard let result, !result.isEmpty, scale > 0 else { return nil }
        return (result, scale)
    }

    static func svg(_ name: String, pointSize: CGFloat = 24) -> String? {
        guard let outline = outline(name, pointSize: pointSize) else { return nil }
        return svg(outline.path, scale: outline.scale)
    }

    /// One black path, its box moved to the origin, in points.
    static func svg(_ path: CGPath, scale: CGFloat) -> String {
        let box = path.boundingBoxOfPath
        func number(_ value: CGFloat) -> String {
            var text = String(format: "%.3f", locale: nil, Double(value))
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
            return text == "-0" ? "0" : text
        }
        func point(_ p: CGPoint) -> String {
            number((p.x - box.minX) / scale) + " " + number((p.y - box.minY) / scale)
        }
        var d = ""
        path.applyWithBlock { element in
            let points = element.pointee.points
            switch element.pointee.type {
            case .moveToPoint: d += "M" + point(points[0])
            case .addLineToPoint: d += "L" + point(points[0])
            case .addQuadCurveToPoint: d += "Q" + point(points[0]) + " " + point(points[1])
            case .addCurveToPoint: d += "C" + point(points[0]) + " " + point(points[1]) + " " + point(points[2])
            case .closeSubpath: d += "Z"
            @unknown default: break
            }
        }
        let width = number(box.width / scale), height = number(box.height / scale)
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(width)\" height=\"\(height)\" "
            + "viewBox=\"0 0 \(width) \(height)\"><path d=\"\(d)\"/></svg>"
    }

    private static func path(_ object: NSObject, _ selector: String) -> CGPath? {
        let selector = NSSelectorFromString(selector)
        guard object.responds(to: selector),
              let value = object.perform(selector)?.takeUnretainedValue(),
              CFGetTypeID(value) == CGPath.typeID
        else { return nil }
        return (value as! CGPath)
    }
}
