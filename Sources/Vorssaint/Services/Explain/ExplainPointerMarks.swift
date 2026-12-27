// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ImageIO
import QuartzCore
import UniformTypeIdentifiers

/// The red ring that follows the pointer while Explain records (it is also
/// the only sign that a recording runs), and the same ring drawn into the
/// saved frames so whoever reads them sees exactly what was pointed at.
final class ExplainPointerHalo {
    static let ringColor = NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)
    private static let size: CGFloat = 64
    private static let radius: CGFloat = 22

    private var panel: NSPanel?
    private var ring: CAShapeLayer?
    private var timer: Timer?

    var windowNumber: Int? { panel?.windowNumber }

    func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        setBusy(false)
        setPaused(false)
        follow()
        panel.orderFrontRegardless()
        timer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.follow() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// A turning arc instead of the full ring while the recording is turned
    /// into text, so it is clear something is still happening.
    func setBusy(_ busy: Bool) {
        guard let ring else { return }
        ring.removeAllAnimations()
        ring.strokeEnd = busy ? 0.3 : 1
        guard busy else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = -2 * Double.pi
        spin.duration = 0.8
        spin.repeatCount = .infinity
        ring.add(spin, forKey: "spin")
    }

    /// A faint red fill while holding Option turns the pointer into a pen.
    func setPen(_ on: Bool) {
        ring?.fillColor = on ? Self.ringColor.withAlphaComponent(0.3).cgColor : nil
    }

    /// Grey while the recording is paused.
    func setPaused(_ paused: Bool) {
        ring?.strokeColor = (paused ? NSColor.systemGray : Self.ringColor).cgColor
    }

    func hide() {
        timer?.invalidate()
        timer = nil
        ring?.removeAllAnimations()
        panel?.orderOut(nil)
    }

    private func follow() {
        guard let panel else { return }
        let location = NSEvent.mouseLocation
        let origin = NSPoint(x: (location.x - Self.size / 2).rounded(),
                             y: (location.y - Self.size / 2).rounded())
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.size, height: Self.size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .screenSaver
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let view = NSView(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
        view.wantsLayer = true
        let bounds = CGRect(x: 0, y: 0, width: Self.size, height: Self.size)
        let circle = CGPath(ellipseIn: bounds.insetBy(dx: Self.size / 2 - Self.radius,
                                                      dy: Self.size / 2 - Self.radius), transform: nil)
        // A white edge under the red keeps the ring visible on red content.
        let edge = CAShapeLayer()
        edge.frame = bounds
        edge.path = circle
        edge.fillColor = nil
        edge.strokeColor = NSColor.white.withAlphaComponent(0.9).cgColor
        edge.lineWidth = 6
        let ring = CAShapeLayer()
        ring.frame = bounds
        ring.path = circle
        ring.fillColor = nil
        ring.strokeColor = Self.ringColor.cgColor
        ring.lineWidth = 3.5
        ring.lineCap = .round
        view.layer?.addSublayer(edge)
        view.layer?.addSublayer(ring)
        panel.contentView = view
        self.ring = ring
        return panel
    }
}

/// Draws the pointer, its ring and a click mark onto a saved frame.
enum ExplainFrameMarker {
    /// The arrow, read once on the main thread (NSCursor wants it there).
    struct Arrow {
        let image: CGImage
        let size: CGSize
        let hotSpot: CGPoint

        @MainActor static func current() -> Arrow? {
            let cursor = NSCursor.arrow
            let image = cursor.image
            var rect = CGRect(origin: .zero, size: image.size)
            guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
            return Arrow(image: cgImage, size: image.size, hotSpot: cursor.hotSpot)
        }
    }

    /// Reads `source`, marks the pointer and writes a JPEG to `destination`.
    /// `scale` is the frame's pixels per screen point.
    static func write(source: URL, to destination: URL, pointer: CGPoint?, isClick: Bool,
                      scale: CGFloat, arrow: Arrow?) throws {
        guard let input = CGImageSourceCreateWithURL(source as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(input, 0, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw CocoaError(.fileWriteUnknown)
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        if let pointer {
            // CoreGraphics counts y from the bottom.
            let center = CGPoint(x: pointer.x, y: CGFloat(height) - pointer.y)
            let radius = 36 * scale
            let ring = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            if isClick {
                context.setFillColor(ExplainPointerHalo.ringColor.withAlphaComponent(0.35).cgColor)
                context.fillEllipse(in: ring)
            }
            context.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
            context.setLineWidth(11 * scale)
            context.strokeEllipse(in: ring)
            context.setStrokeColor(ExplainPointerHalo.ringColor.cgColor)
            context.setLineWidth(6.5 * scale)
            context.strokeEllipse(in: ring)

            if let arrow {
                // Drawn larger than life so it reads in a scaled-down chat preview.
                let arrowScale = scale * 1.6
                let size = CGSize(width: arrow.size.width * arrowScale, height: arrow.size.height * arrowScale)
                let rect = CGRect(x: center.x - arrow.hotSpot.x * arrowScale,
                                  y: center.y - size.height + arrow.hotSpot.y * arrowScale,
                                  width: size.width, height: size.height)
                context.draw(arrow.image, in: rect)
            }
        }

        guard let marked = context.makeImage(),
              let output = CGImageDestinationCreateWithURL(destination as CFURL,
                                                           UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(output, marked, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
    }
}
