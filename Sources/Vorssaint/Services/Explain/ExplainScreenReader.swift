// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ImageIO
import Vision
import VisionKit

/// Reads words off a saved frame where Accessibility gives none: Google Docs
/// draws its page on a canvas, so neither the selected text nor the line under
/// the pointer is in its accessibility tree (checked 2026-12-29). Runs after
/// the recording, on the unmarked frames. All blocking or async, off the main
/// thread.
enum ExplainScreenReader {
    /// Turns a small picture into text.
    typealias Recognizer = @Sendable (CGImage) async throws -> String

    /// Live Text, which runs in the system's own process: Vision's accurate
    /// mode in this one can stall for half a minute (see `CaptureOCR`).
    static let liveText: Recognizer = { image in
        let analyzer = await MainActor.run { ImageAnalyzer() }
        return try await analyzer.analyze(image, orientation: .up, configuration: .init([.text])).transcript
    }

    // MARK: - A whole take

    /// Reading stops here, however much is left, so saving never waits long.
    private static let timeLimit: Duration = .seconds(8)

    /// Runs `read` for each index, a few at a time, and returns what was
    /// found before the time limit.
    static func readAll(_ indices: [Int], read: @escaping @Sendable (Int) async -> String?) async -> [Int: String] {
        guard !indices.isEmpty else { return [:] }
        let found = Found()
        let work = Task.detached(priority: .userInitiated) {
            await withTaskGroup(of: Void.self) { group in
                for (position, index) in indices.enumerated() {
                    if position >= 4 { await group.next() }
                    guard !Task.isCancelled else { break }
                    group.addTask { if let text = await read(index) { found.set(index, text) } }
                }
            }
        }
        // Not a task group: that would wait for a read that hangs.
        await withCheckedContinuation { continuation in
            let once = Once(continuation)
            Task.detached { await work.value; once.finish() }
            Task.detached { try? await Task.sleep(for: timeLimit); once.finish() }
        }
        work.cancel()
        return found.all
    }

    private final class Found: @unchecked Sendable {
        private let lock = NSLock()
        private var texts: [Int: String] = [:]
        var all: [Int: String] { lock.withLock { texts } }
        func set(_ index: Int, _ text: String) { lock.withLock { texts[index] = text } }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }
        func finish() {
            lock.withLock { () -> CheckedContinuation<Void, Never>? in
                defer { continuation = nil }
                return continuation
            }?.resume()
        }
    }

    static func image(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    // MARK: - Highlight

    /// The highlighted text next to `points` (the frame's own pixels), nil
    /// when nothing there has a highlight's colour.
    static func highlightedText(in image: CGImage, near points: [CGPoint], recognize: Recognizer) async -> String? {
        guard let pixels = Pixels(image),
              let spans = highlight(in: pixels, near: points),
              let cut = cutOut(spans, of: image) else { return nil }
        return await read(cut, recognize)
    }

    /// Cells of `cell` × `cell` pixels.
    private static let cell = 4

    /// The light blue browsers and Google Docs lay under selected text (Docs:
    /// 171, 200, 251). Stronger than the tint of a selected row or button.
    static func isHighlight(red: UInt8, green: UInt8, blue: UInt8) -> Bool {
        let r = Double(red), g = Double(green), b = Double(blue)
        guard b >= 236, b > g, g > r else { return false }
        let saturation = (b - r) / b
        let hue = 60 * (4 - (g - r) / (b - r))
        return (0.26...0.5).contains(saturation) && (205...225).contains(hue)
    }

    /// The highlighted stretch of each row of cells, for the patch at one of `points`.
    static func highlight(in pixels: Pixels, near points: [CGPoint]) -> [Int: ClosedRange<Int>]? {
        let columns = pixels.width / cell, rows = pixels.height / cell
        guard columns > 0, rows > 0 else { return nil }
        var filled = [Bool](repeating: false, count: columns * rows)
        for row in 0..<rows {
            for column in 0..<columns {
                var count = 0
                for y in 0..<cell {
                    for x in 0..<cell {
                        let (r, g, b) = pixels[column * cell + x, row * cell + y]
                        if isHighlight(red: r, green: g, blue: b) { count += 1 }
                    }
                }
                filled[row * columns + column] = count * 5 >= cell * cell * 2
            }
        }
        // Patches reach over the letters, which aren't blue.
        let reach = 3
        var seen = [Bool](repeating: false, count: filled.count)
        var best: (distance: CGFloat, spans: [Int: ClosedRange<Int>])?
        for start in filled.indices where filled[start] && !seen[start] {
            var stack = [start], spans: [Int: ClosedRange<Int>] = [:], count = 0
            var distance = CGFloat.infinity
            seen[start] = true
            while let index = stack.popLast() {
                count += 1
                let row = index / columns, column = index % columns
                spans[row] = min(spans[row]?.lowerBound ?? column, column)...max(spans[row]?.upperBound ?? column, column)
                for point in points {
                    distance = min(distance, hypot(CGFloat(column * cell + cell / 2) - point.x,
                                                   CGFloat(row * cell + cell / 2) - point.y))
                }
                for y in max(0, row - reach)...min(rows - 1, row + reach) {
                    for x in max(0, column - reach)...min(columns - 1, column + reach) {
                        let next = y * columns + x
                        if filled[next], !seen[next] {
                            seen[next] = true
                            stack.append(next)
                        }
                    }
                }
            }
            // At least a short word: two letters wide, a line high.
            guard spans.count >= 3, count >= 9, distance <= 60, distance < best?.distance ?? .infinity else { continue }
            best = (distance, spans)
        }
        return best.map { evened($0.spans) }
    }

    /// Letters at a line's ends cover the blue there, so a row that stops a
    /// little short of its neighbours is filled out to them.
    private static func evened(_ spans: [Int: ClosedRange<Int>]) -> [Int: ClosedRange<Int>] {
        var result = spans
        for row in spans.keys.min()!...spans.keys.max()! {
            let near = (row - 5...row + 5).compactMap { spans[$0] }
            guard let own = spans[row] ?? near.first else { continue }
            let lower = near.map(\.lowerBound).filter { own.lowerBound - $0 <= 14 }.min() ?? own.lowerBound
            let upper = near.map(\.upperBound).filter { $0 - own.upperBound <= 14 }.max() ?? own.upperBound
            result[row] = min(lower, own.lowerBound)...max(upper, own.upperBound)
        }
        return result
    }

    /// Only the highlighted part, black on white and twice as large: the blue
    /// is weakest in red, so red lifted to white leaves just the letters.
    private static func cutOut(_ spans: [Int: ClosedRange<Int>], of image: CGImage) -> CGImage? {
        guard let top = spans.keys.min(), let bottom = spans.keys.max(),
              let left = spans.values.map(\.lowerBound).min(), let right = spans.values.map(\.upperBound).max() else { return nil }
        let margin = 16
        let width = (right - left + 1) * cell + margin * 2, height = (bottom - top + 1) * cell + margin * 2
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // CoreGraphics counts y from the bottom.
        context.clip(to: spans.map { row, span in
            CGRect(x: margin + (span.lowerBound - left) * cell, y: height - margin - (row - top + 1) * cell,
                   width: span.count * cell, height: cell)
        })
        context.draw(image, in: CGRect(x: margin - left * cell, y: height - margin + top * cell - image.height,
                                       width: image.width, height: image.height))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for y in 0..<height {
            for x in 0..<width {
                let at = y * context.bytesPerRow + x * 4
                let value = UInt8(min(255, Int(data[at]) * 255 / 165))
                data[at] = value
                data[at + 1] = value
                data[at + 2] = value
            }
        }
        return context.makeImage().flatMap(doubled)
    }

    private static func doubled(_ image: CGImage) -> CGImage? {
        let width = image.width * 2, height = image.height * 2
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    // MARK: - Pointer

    /// The line of text under or right next to `pointer`. `scale` is the
    /// frame's pixels per screen point.
    static func line(in image: CGImage, at pointer: CGPoint, scale: CGFloat, recognize: Recognizer) async -> String? {
        let strip = CGRect(x: pointer.x - 1000, y: pointer.y - 60 * scale, width: 2000, height: 120 * scale)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
        guard strip.width > 40, strip.height > 20, let crop = image.cropping(to: strip) else { return nil }
        // Fast only says where the lines are: it doesn't need the Neural
        // Engine, which can take half a minute to get ready (see `CaptureOCR`).
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        guard (try? VNImageRequestHandler(cgImage: crop, options: [:]).perform([request])) != nil else { return nil }
        let boxes = (request.results ?? []).map { found -> CGRect in
            let box = found.boundingBox
            return CGRect(x: box.minX * strip.width, y: (1 - box.maxY) * strip.height,
                          width: box.width * strip.width, height: box.height * strip.height)
        }
        let spot = CGPoint(x: pointer.x - strip.minX, y: pointer.y - strip.minY)
        guard let box = nearest(boxes, to: spot, reach: 28 * scale),
              let cut = crop.cropping(to: box.insetBy(dx: -10, dy: -5).integral) else { return nil }
        return await read(cut, recognize)
    }

    /// The box holding `point`, else the closest one within `reach`.
    static func nearest(_ boxes: [CGRect], to point: CGPoint, reach: CGFloat) -> CGRect? {
        func distance(_ box: CGRect) -> CGFloat {
            hypot(max(box.minX - point.x, 0, point.x - box.maxX), max(box.minY - point.y, 0, point.y - box.maxY))
        }
        return boxes.filter { distance($0) <= reach }.min { distance($0) < distance($1) }
    }

    // MARK: - Reading

    private static func read(_ image: CGImage, _ recognize: Recognizer) async -> String? {
        guard let text = try? await recognize(image) else { return nil }
        return ExplainSupport.selectedText(text)
    }

    /// A picture's colours, by pixel from the top left.
    struct Pixels {
        let width: Int
        let height: Int
        private let bytes: [UInt8]

        init?(_ image: CGImage) {
            width = image.width
            height = image.height
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                              bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                return true
            }
            guard drawn else { return nil }
            self.bytes = bytes
        }

        subscript(x: Int, y: Int) -> (UInt8, UInt8, UInt8) {
            let at = (y * width + x) * 4
            return (bytes[at], bytes[at + 1], bytes[at + 2])
        }
    }
}
