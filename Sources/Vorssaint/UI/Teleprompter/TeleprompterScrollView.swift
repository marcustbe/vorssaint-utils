// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// The prompt: the script large, read-only, scrolled by a display link at
/// the chosen speed. The first line starts on the reading line and the last
/// one can reach it. A trackpad or wheel still moves it by hand, playing or
/// not, and the scroll carries on from wherever it was left.
final class TeleprompterScrollView: NSScrollView {
    private let textView: NSTextView
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    /// The scroll position kept as a float of its own: the clip view snaps
    /// to device pixels, which would swallow the slow speeds' small steps.
    private var position: CGFloat = 0
    private var shownText = ""
    private var shownSize: CGFloat = 0

    var pointsPerSecond: Double = 0
    var readingFraction: CGFloat = 0.33 { didSet { if readingFraction != oldValue { updateInsets() } } }
    var isPlaying = false {
        didSet {
            guard isPlaying != oldValue else { return }
            lastTimestamp = nil
            link?.isPaused = !isPlaying
        }
    }
    var onReachEnd: (() -> Void)?
    var onMove: ((Double) -> Void)?

    override init(frame frameRect: NSRect) {
        textView = NSTextView(frame: NSRect(origin: .zero, size: frameRect.size))
        super.init(frame: frameRect)
        drawsBackground = false
        hasVerticalScroller = false
        hasHorizontalScroller = false
        automaticallyAdjustsContentInsets = false
        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 28, height: 0)
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        documentView = textView
    }

    required init?(coder: NSCoder) { nil }

    func show(_ text: String, fontSize: CGFloat) {
        guard text != shownText || fontSize != shownSize else { return }
        // Keep the place in the script, as a share of its height, across a
        // size change or an edit.
        let share = maxPosition > minPosition ? (position - minPosition) / (maxPosition - minPosition) : 0
        shownText = text
        shownSize = fontSize
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = fontSize * 0.22
        textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph
        ]))
        updateInsets()
        position = minPosition + share * (maxPosition - minPosition)
        apply()
    }

    private var lineHeight: CGFloat {
        let font = NSFont.systemFont(ofSize: max(shownSize, 1), weight: .medium)
        return ceil(font.ascender - font.descender + font.leading) + shownSize * 0.22
    }

    /// The first line sits centred on the reading line at the start, and the
    /// last one can scroll up to it.
    private func updateInsets() {
        let line = readingLine
        let top = max(0, line - lineHeight / 2)
        let bottom = max(0, bounds.height - line - lineHeight / 2)
        contentInsets = NSEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
    }

    private var readingLine: CGFloat { bounds.height * readingFraction }

    override func layout() {
        super.layout()
        let atStart = abs(position - minPosition) < 0.5
        updateInsets()
        if atStart { position = minPosition }
        apply()
    }

    private var minPosition: CGFloat { -contentInsets.top }
    /// The last line's centre on the reading line.
    private var maxPosition: CGFloat {
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return minPosition }
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container).height
        return max(minPosition, used - readingLine - lineHeight / 2)
    }

    var isAtEnd: Bool { position >= maxPosition - 0.5 }

    func scrollToStart() {
        position = minPosition
        apply()
    }

    func jump(lines: Int) {
        position = min(max(position + CGFloat(lines) * lineHeight, minPosition), maxPosition)
        apply()
    }

    private func apply() {
        // On device pixels, so slow speeds step evenly.
        let scale = window?.backingScaleFactor ?? 2
        contentView.scroll(to: NSPoint(x: 0, y: (position * scale).rounded() / scale))
        reflectScrolledClipView(contentView)
        onMove?(Double(maxPosition - position))
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * lineHeight
        position = min(max(position - delta, minPosition), maxPosition)
        apply()
    }

    // MARK: - Display link

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        let link = displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        link.isPaused = !isPlaying
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard isPlaying else { return }
        defer { lastTimestamp = link.timestamp }
        guard let last = lastTimestamp else { return }
        let elapsed = min(link.timestamp - last, 0.1)
        position = min(position + CGFloat(pointsPerSecond * elapsed), maxPosition)
        apply()
        if isAtEnd {
            isPlaying = false
            onReachEnd?()
        }
    }

    deinit {
        link?.invalidate()
    }
}

/// The prompt in SwiftUI; the service drives play, pause and jumps.
struct TeleprompterPrompter: NSViewRepresentable {
    let text: String
    let fontSize: CGFloat
    let pointsPerSecond: Double
    let isPlaying: Bool
    let readingFraction: CGFloat

    func makeNSView(context: Context) -> TeleprompterScrollView {
        let view = TeleprompterScrollView(frame: .zero)
        view.onReachEnd = { TeleprompterService.shared.prompterDidReachEnd() }
        view.onMove = { remaining in
            DispatchQueue.main.async { TeleprompterService.shared.prompterDidMove(remaining: remaining) }
        }
        TeleprompterService.shared.registerPrompter(view)
        update(view)
        return view
    }

    func updateNSView(_ nsView: TeleprompterScrollView, context: Context) {
        update(nsView)
    }

    private func update(_ view: TeleprompterScrollView) {
        view.readingFraction = readingFraction
        view.show(text, fontSize: fontSize)
        view.pointsPerSecond = pointsPerSecond
        view.isPlaying = isPlaying
    }
}
