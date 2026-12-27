import AppKit
import QuartzCore
import SwiftUI

/// Input and output level bars plus a short readout, drawn with CALayers on a display link
/// so the meters never redraw SwiftUI.
struct BoothLevelMeters: NSViewRepresentable {
    let processor: BoothVoiceProcessor

    func makeNSView(context: Context) -> BoothMeterView { BoothMeterView(processor: processor) }
    func updateNSView(_ nsView: BoothMeterView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: BoothMeterView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 300, height: 58)
    }
}

final class BoothMeterView: NSView {
    private let processor: BoothVoiceProcessor
    private var bars: [(track: CALayer, fill: CALayer, label: CATextLayer, value: CATextLayer)] = []
    private var shown: [Float] = [0, 0]
    private var link: CADisplayLink?
    private var readout = CATextLayer()
    private var lastReadout = ""
    private var gr: Float = 0

    init(processor: BoothVoiceProcessor) {
        self.processor = processor
        super.init(frame: .zero)
        wantsLayer = true
        for title in ["In", "Out"] {
            let track = CALayer(), fill = CALayer(), label = CATextLayer(), value = CATextLayer()
            track.cornerRadius = 3; track.cornerCurve = .continuous
            fill.cornerRadius = 3; fill.cornerCurve = .continuous
            label.string = title; label.fontSize = 11; label.alignmentMode = .left
            value.fontSize = 11; value.alignmentMode = .right
            [track, fill, label, value].forEach { layer?.addSublayer($0) }
            bars.append((track, fill, label, value))
        }
        readout.fontSize = 11
        readout.alignmentMode = .left
        layer?.addSublayer(readout)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        if window != nil {
            let l = displayLink(target: self, selector: #selector(tick))
            l.add(to: .main, forMode: .common)
            link = l
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let scale = window?.backingScaleFactor ?? 2
        let labelColor = NSColor.secondaryLabelColor.cgColorIn(self)
        let trackColor = NSColor.quaternaryLabelColor.cgColorIn(self)
        for (i, bar) in bars.enumerated() {
            let y = bounds.height - CGFloat(i + 1) * 18
            bar.label.frame = CGRect(x: 0, y: y - 1, width: 30, height: 14)
            bar.value.frame = CGRect(x: bounds.width - 52, y: y - 1, width: 52, height: 14)
            bar.track.frame = CGRect(x: 32, y: y + 3, width: max(0, bounds.width - 32 - 58), height: 6)
            [bar.label, bar.value].forEach { $0.contentsScale = scale; $0.foregroundColor = labelColor }
            bar.track.backgroundColor = trackColor
        }
        readout.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 14)
        readout.contentsScale = scale
        readout.foregroundColor = labelColor
        CATransaction.commit()
        drawBars()
    }

    @objc private func tick() {
        let m = processor.takeMeters()
        for i in 0..<2 {
            let peak = m[i == 0 ? BoothMeter.inputPeak.rawValue : BoothMeter.outputPeak.rawValue]
            // Fast attack, ~20 dB/s fall.
            let db = 20 * log10(max(peak, 1e-6))
            let shownDB = 20 * log10(max(shown[i], 1e-6))
            shown[i] = db >= shownDB ? peak : pow(10, (shownDB - 0.4) / 20)
        }
        gr = min(gr * 0.9, m[BoothMeter.compressionDB.rawValue] + m[BoothMeter.limiterDB.rawValue])
        if gr > -0.05 { gr = 0 }
        let level = m[BoothMeter.levelGainDB.rawValue]
        let text = String(format: "Level %+.0f dB   Compression %.0f dB", locale: nil, level, gr)
        if text != lastReadout {
            lastReadout = text
            CATransaction.begin(); CATransaction.setDisableActions(true)
            readout.string = text
            CATransaction.commit()
        }
        drawBars()
    }

    private func drawBars() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            let db = 20 * log10(max(shown[i], 1e-6))
            let t = CGFloat(max(0, min(1, (db + 60) / 60)))
            var f = bar.track.frame
            f.size.width *= t
            bar.fill.frame = f
            let color: NSColor = db > -1.5 ? .systemRed : db > -9 ? .systemYellow : .systemGreen
            bar.fill.backgroundColor = color.cgColorIn(self)
            bar.value.string = db <= -59 ? "–∞" : String(format: "%.0f dB", locale: nil, db)
        }
        CATransaction.commit()
    }
}

private extension NSColor {
    func cgColorIn(_ view: NSView) -> CGColor {
        var c: CGColor = cgColor
        view.effectiveAppearance.performAsCurrentDrawingAppearance { c = self.cgColor }
        return c
    }
}
