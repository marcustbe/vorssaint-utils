// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Combine
import SwiftUI

/// The picture fitted into the view (never past its own size) with the marks
/// on top. Dragging draws with the chosen tool; the Text tool places a field
/// where clicked.
final class MarkupCanvasView: NSView, NSTextFieldDelegate {
    let document: MarkupDocument
    private var draft: MarkupMark?
    private var cropDraft: CGRect?
    private var cropStart: CGPoint?
    private var textField: NSTextField?
    private var textOrigin: CGPoint = .zero
    private var observation: AnyCancellable?

    init(document: MarkupDocument) {
        self.document = document
        super.init(frame: .zero)
        observation = document.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.window?.invalidateCursorRects(for: self)
                self.needsDisplay = true
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Geometry

    /// Points on screen per picture pixel.
    private var scale: CGFloat {
        let size = document.pixelSize
        guard size.width > 0, size.height > 0 else { return 1 }
        let fit = min(bounds.width / size.width, bounds.height / size.height)
        return min(fit, 1 / document.unit)
    }

    private var imageRect: CGRect {
        let size = CGSize(width: document.pixelSize.width * scale, height: document.pixelSize.height * scale)
        return CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(),
                      width: size.width, height: size.height)
    }

    private func picturePoint(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        let rect = imageRect
        let x = (point.x - rect.minX) / scale, y = (point.y - rect.minY) / scale
        return CGPoint(x: min(max(x, 0), document.pixelSize.width), y: min(max(y, 0), document.pixelSize.height))
    }

    private func viewRect(_ pictureRect: CGRect) -> CGRect {
        let rect = imageRect
        return CGRect(x: rect.minX + pictureRect.minX * scale, y: rect.minY + pictureRect.minY * scale,
                      width: pictureRect.width * scale, height: pictureRect.height * scale)
    }

    override func resetCursorRects() {
        discardCursorRects()
        addCursorRect(imageRect, cursor: document.tool == .text ? .iBeam : .crosshair)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        commitText()
        window?.invalidateCursorRects(for: self)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let rect = imageRect
        // Soft shadow under the picture, like a photo on the desk.
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: 4), blur: 18, color: NSColor.black.withAlphaComponent(0.28).cgColor)
        NSColor.black.setFill()
        rect.fill()
        context.restoreGState()

        context.saveGState()
        // CGImage draws bottom-up; the view is flipped.
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(document.image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        let transform = NSAffineTransform()
        transform.translateX(by: rect.minX, yBy: rect.minY)
        transform.scale(by: scale)
        transform.concat()
        for mark in document.marks { MarkupRenderer.draw(mark) }
        if let draft { MarkupRenderer.draw(draft) }
        NSGraphicsContext.restoreGraphicsState()

        if let crop = cropDraft ?? document.crop {
            let kept = viewRect(crop)
            let shade = NSBezierPath(rect: rect)
            shade.append(NSBezierPath(rect: kept))
            shade.windingRule = .evenOdd
            NSColor.black.withAlphaComponent(0.5).setFill()
            shade.fill()
            let border = NSBezierPath(rect: kept.insetBy(dx: 0.5, dy: 0.5))
            border.lineWidth = 1
            NSColor.white.setStroke()
            border.stroke()
        }
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if textField != nil {
            commitText()
            return
        }
        let point = picturePoint(event)
        switch document.tool {
        case .text:
            beginText(at: point)
        case .crop:
            cropStart = point
            cropDraft = CGRect(origin: point, size: .zero)
        default:
            draft = MarkupMark(tool: document.tool, color: document.color.color,
                               width: document.strokeWidth(for: document.tool), points: [point])
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = picturePoint(event)
        if let start = cropStart {
            cropDraft = CGRect(origin: start, size: .zero).union(CGRect(origin: point, size: .zero))
        } else if var mark = draft {
            switch mark.tool {
            case .pen, .highlighter:
                if let last = mark.points.last, hypot(last.x - point.x, last.y - point.y) < document.unit { return }
                mark.points.append(point)
            default:
                var end = point
                // Shift keeps arrows straight and boxes square.
                if event.modifierFlags.contains(.shift), let start = mark.points.first {
                    end = constrained(end, from: start, tool: mark.tool)
                }
                mark.points = [mark.points[0], end]
            }
            draft = mark
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if cropStart != nil {
            if let rect = cropDraft, rect.width * scale >= 8, rect.height * scale >= 8 {
                document.setCrop(rect)
            }
            cropStart = nil
            cropDraft = nil
        } else if let mark = draft {
            draft = nil
            let tiny = mark.points.count < 2
                || (mark.tool != .pen && mark.tool != .highlighter
                    && hypot(mark.points[0].x - mark.points[1].x, mark.points[0].y - mark.points[1].y) * scale < 4)
            if !tiny || mark.tool == .pen || mark.tool == .highlighter {
                document.add(mark)
            }
        }
        needsDisplay = true
    }

    private func constrained(_ point: CGPoint, from start: CGPoint, tool: MarkupTool) -> CGPoint {
        let dx = point.x - start.x, dy = point.y - start.y
        if tool == .rectangle || tool == .ellipse {
            let side = max(abs(dx), abs(dy))
            return CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
        }
        let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
        let length = hypot(dx, dy)
        return CGPoint(x: start.x + length * cos(angle), y: start.y + length * sin(angle))
    }

    // MARK: - Text

    var isEditingText: Bool { textField != nil }

    private func beginText(at point: CGPoint) {
        let size = document.strokeWidth(for: .text)
        let attributes = MarkupRenderer.textAttributes(size: size * scale, color: document.color.color)
        let field = NSTextField(string: "")
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = attributes[.font] as? NSFont
        field.textColor = document.color.color
        field.delegate = self
        field.cell?.isScrollable = true
        field.placeholderString = "Text"
        let rect = imageRect
        let origin = CGPoint(x: rect.minX + point.x * scale, y: rect.minY + point.y * scale)
        field.frame = CGRect(x: origin.x - 2, y: origin.y, width: max(120, rect.maxX - origin.x), height: ceil(size * scale * 1.3))
        addSubview(field)
        textOrigin = point
        textField = field
        window?.makeFirstResponder(field)
    }

    /// Places what was typed as a mark (nothing when it is empty).
    func commitText() {
        guard let field = textField else { return }
        textField = nil
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        field.removeFromSuperview()
        if !text.isEmpty {
            // The field draws its text 2pt in from its frame; NSString draws
            // from the point itself.
            document.add(MarkupMark(tool: .text, color: document.color.color,
                                    width: document.strokeWidth(for: .text),
                                    points: [CGPoint(x: textOrigin.x, y: textOrigin.y)], text: text))
        }
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func cancelText() {
        textField?.removeFromSuperview()
        textField = nil
        window?.makeFirstResponder(self)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            commitText()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancelText()
            return true
        default:
            return false
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        commitText()
    }
}

struct MarkupCanvas: NSViewRepresentable {
    let view: MarkupCanvasView

    func makeNSView(context: Context) -> MarkupCanvasView { view }
    func updateNSView(_ nsView: MarkupCanvasView, context: Context) {}
}
