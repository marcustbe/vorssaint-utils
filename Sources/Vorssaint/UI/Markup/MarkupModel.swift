// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Combine

/// Markup drawn over a picture: the scratchpad's pictures and screenshots
/// share it. Marks live in the picture's own pixels (top-left origin), so
/// they land in the same place at any window size and in the saved file.
enum MarkupTool: String, CaseIterable, Identifiable {
    case pen, highlighter, arrow, rectangle, ellipse, text, crop

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .pen: "pencil"
        case .highlighter: "highlighter"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .text: "textformat"
        case .crop: "crop"
        }
    }

    var title: String {
        switch self {
        case .pen: "Pen"
        case .highlighter: "Highlighter"
        case .arrow: "Arrow"
        case .rectangle: "Box"
        case .ellipse: "Oval"
        case .text: "Text"
        case .crop: "Crop"
        }
    }

    /// The letter that picks it while no text is being typed.
    var key: String {
        switch self {
        case .pen: "p"
        case .highlighter: "h"
        case .arrow: "a"
        case .rectangle: "r"
        case .ellipse: "o"
        case .text: "t"
        case .crop: "c"
        }
    }
}

enum MarkupWidth: Int, CaseIterable, Identifiable {
    case thin = 2, medium = 4, thick = 8

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .thin: "Thin"
        case .medium: "Medium"
        case .thick: "Thick"
        }
    }
}

struct MarkupColor: Identifiable, Equatable {
    let id: String
    let color: NSColor

    static let all: [MarkupColor] = [
        MarkupColor(id: "Red", color: NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)),
        MarkupColor(id: "Orange", color: NSColor(srgbRed: 1, green: 0.58, blue: 0, alpha: 1)),
        MarkupColor(id: "Yellow", color: NSColor(srgbRed: 1, green: 0.8, blue: 0, alpha: 1)),
        MarkupColor(id: "Green", color: NSColor(srgbRed: 0.2, green: 0.78, blue: 0.35, alpha: 1)),
        MarkupColor(id: "Blue", color: NSColor(srgbRed: 0, green: 0.48, blue: 1, alpha: 1)),
        MarkupColor(id: "Purple", color: NSColor(srgbRed: 0.69, green: 0.32, blue: 0.87, alpha: 1)),
        MarkupColor(id: "Black", color: .black),
        MarkupColor(id: "White", color: .white),
    ]
}

struct MarkupMark: Identifiable {
    let id = UUID()
    var tool: MarkupTool
    var color: NSColor
    /// Line width (or text size) in picture pixels.
    var width: CGFloat
    var points: [CGPoint]
    var text = ""
}

final class MarkupDocument: ObservableObject {
    let image: CGImage
    /// The picture's size in pixels.
    let pixelSize: CGSize
    /// Pixels per point of the picture, so a "4 pt" line looks the same on a
    /// Retina screenshot and on a 1x picture.
    let unit: CGFloat

    @Published var tool: MarkupTool = .pen
    @Published var color = MarkupColor.all[0]
    @Published var width: MarkupWidth = .medium
    @Published private(set) var marks: [MarkupMark] = []
    /// The part kept on save, in pixels; nil keeps the whole picture.
    @Published private(set) var crop: CGRect?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    private struct State { var marks: [MarkupMark]; var crop: CGRect? }
    private var undoStack: [State] = []
    private var redoStack: [State] = []

    var hasChanges: Bool { !marks.isEmpty || crop != nil }

    init?(url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        self.image = image
        pixelSize = CGSize(width: image.width, height: image.height)
        let pointWidth = NSImage(contentsOf: url)?.size.width ?? CGFloat(image.width)
        let perPoint = pointWidth > 0 ? CGFloat(image.width) / pointWidth : 1
        unit = max(1, perPoint, max(pixelSize.width, pixelSize.height) / 1600)
    }

    func strokeWidth(for tool: MarkupTool) -> CGFloat {
        let base = CGFloat(width.rawValue) * unit
        switch tool {
        case .highlighter: return base * 4
        case .text: return (12 + CGFloat(width.rawValue) * 2.5) * unit
        default: return base
        }
    }

    func add(_ mark: MarkupMark) {
        record()
        marks.append(mark)
    }

    func setCrop(_ rect: CGRect?) {
        record()
        crop = rect.map { $0.standardized.intersection(CGRect(origin: .zero, size: pixelSize)).integral }
            .flatMap { $0.width >= 4 && $0.height >= 4 ? $0 : nil }
    }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append(State(marks: marks, crop: crop))
        apply(last)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(State(marks: marks, crop: crop))
        apply(next)
    }

    private func record() {
        undoStack.append(State(marks: marks, crop: crop))
        redoStack.removeAll()
        refreshFlags()
    }

    private func apply(_ state: State) {
        marks = state.marks
        crop = state.crop
        refreshFlags()
    }

    private func refreshFlags() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    // MARK: - Output

    /// The picture with its marks, cropped, as PNG data.
    func renderedPNG() -> Data? {
        guard let image = renderedImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .png, properties: [:])
    }

    func renderedImage() -> CGImage? {
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Marks are kept top-down; flip so they draw the right way up.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        let graphics = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        for mark in marks { MarkupRenderer.draw(mark) }
        NSGraphicsContext.restoreGraphicsState()
        guard let full = context.makeImage() else { return nil }
        guard let crop else { return full }
        return full.cropping(to: crop) ?? full
    }
}

/// Draws one mark into the current (flipped) graphics context, in picture
/// pixels. The canvas sets a scale first; the saved file draws 1:1.
enum MarkupRenderer {
    static func draw(_ mark: MarkupMark) {
        switch mark.tool {
        case .pen, .highlighter:
            guard let first = mark.points.first else { return }
            let path = NSBezierPath()
            path.lineWidth = mark.width
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: first)
            if mark.points.count == 1 {
                path.line(to: first)
            } else {
                // Through the midpoints, so the line comes out smooth.
                for index in 1..<mark.points.count {
                    let previous = mark.points[index - 1], point = mark.points[index]
                    let mid = CGPoint(x: (previous.x + point.x) / 2, y: (previous.y + point.y) / 2)
                    path.curve(to: mid, controlPoint1: previous, controlPoint2: previous)
                }
                path.line(to: mark.points[mark.points.count - 1])
            }
            let color = mark.tool == .highlighter ? mark.color.withAlphaComponent(0.38) : mark.color
            color.setStroke()
            path.stroke()
        case .arrow:
            guard mark.points.count >= 2 else { return }
            drawArrow(from: mark.points[0], to: mark.points[mark.points.count - 1], width: mark.width, color: mark.color)
        case .rectangle, .ellipse:
            guard mark.points.count >= 2 else { return }
            let rect = CGRect(origin: mark.points[0], size: .zero)
                .union(CGRect(origin: mark.points[mark.points.count - 1], size: .zero))
            let path = mark.tool == .rectangle
                ? NSBezierPath(roundedRect: rect, xRadius: mark.width, yRadius: mark.width)
                : NSBezierPath(ovalIn: rect)
            path.lineWidth = mark.width
            path.lineJoinStyle = .round
            mark.color.setStroke()
            path.stroke()
        case .text:
            guard let origin = mark.points.first, !mark.text.isEmpty else { return }
            (mark.text as NSString).draw(at: origin, withAttributes: textAttributes(size: mark.width, color: mark.color))
        case .crop:
            return
        }
    }

    static func textAttributes(size: CGFloat, color: NSColor) -> [NSAttributedString.Key: Any] {
        let shadow = NSShadow()
        shadow.shadowColor = (color.brightnessComponentSafe > 0.6 ? NSColor.black : NSColor.white).withAlphaComponent(0.5)
        shadow.shadowBlurRadius = size * 0.12
        shadow.shadowOffset = .zero
        return [.font: NSFont.systemFont(ofSize: size, weight: .bold), .foregroundColor: color, .shadow: shadow]
    }

    private static func drawArrow(from start: CGPoint, to end: CGPoint, width: CGFloat, color: NSColor) {
        let dx = end.x - start.x, dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0.5 else { return }
        let angle = atan2(dy, dx)
        let head = min(length * 0.6, width * 3.2 + 8)
        let spread = CGFloat.pi / 7
        let left = CGPoint(x: end.x - head * cos(angle - spread), y: end.y - head * sin(angle - spread))
        let right = CGPoint(x: end.x - head * cos(angle + spread), y: end.y - head * sin(angle + spread))
        let base = CGPoint(x: end.x - head * 0.8 * cos(angle), y: end.y - head * 0.8 * sin(angle))
        color.set()
        let shaft = NSBezierPath()
        shaft.lineWidth = width
        shaft.lineCapStyle = .round
        shaft.move(to: start)
        shaft.line(to: base)
        shaft.stroke()
        let tip = NSBezierPath()
        tip.move(to: end)
        tip.line(to: left)
        tip.line(to: right)
        tip.close()
        tip.lineWidth = width * 0.5
        tip.lineJoinStyle = .round
        tip.fill()
        tip.stroke()
    }
}

private extension NSColor {
    var brightnessComponentSafe: CGFloat {
        (usingColorSpace(.sRGB) ?? self).brightnessComponent
    }
}
