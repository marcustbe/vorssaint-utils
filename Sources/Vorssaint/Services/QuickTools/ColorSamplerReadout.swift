// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ScreenCaptureKit

/// The live value under macOS's own color sampler: a small label that rides
/// just below the system loupe and shows, in the configured copy format, the
/// pixel a click would pick. The loupe itself is drawn by AppKit's
/// ColorSampler XPC service and reports nothing until the click, so the pixel
/// is read here with ScreenCaptureKit (the loupe's windows left out). Without
/// screen recording access there is nothing to read, and the label stays away.
final class ColorSamplerReadout {
    /// AppKit's ColorSampler.xpc: `magnifyingGlassRadius` is 60pt and the glass
    /// is centred on the pointer (`magnifyingGlassCenterPosition` = half its
    /// 153pt view), so the circle's lowest point is 60pt below the pointer.
    static let loupeRadius: CGFloat = 60
    static let gapBelowLoupe: CGFloat = 10
    static let samplerProcessName = "ColorSampler"
    static let samplerBundleID = "com.apple.appkit.xpc.ColorSampler"

    private struct DisplayCapture {
        let filter: SCContentFilter
        let frame: CGRect
        let scale: CGFloat
    }

    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    private var timer: Timer?
    private var active = false
    private var sampling = false
    private var generation: UInt64 = 0
    private var preparing = false
    private var lastPrepare = Date.distantPast
    private var captures: [CGDirectDisplayID: DisplayCapture] = [:]
    private var lastPointer: NSPoint?

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 80, height: 24),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered,
                        defer: true)
        panel.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        // Never part of a capture, so the readout can't sample itself.
        panel.sharingType = .none

        let content = NSView()
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        content.layer?.cornerCurve = .continuous
        content.layer?.borderWidth = 0.5
        content.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        label.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.lineBreakMode = .byClipping
        content.addSubview(label)
        panel.contentView = content
    }

    /// For the headless check: where the panel sits and what it reads.
    var panelForTesting: NSPanel { panel }

    func start() {
        guard !active else { return }
        active = true
        captures = [:]
        lastPointer = nil
        guard CGPreflightScreenCaptureAccess() else { return }
        prepareCaptures()
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        guard active else { return }
        active = false
        timer?.invalidate()
        timer = nil
        panel.orderOut(nil)
        label.stringValue = ""
    }

    private func tick() {
        let pointer = NSEvent.mouseLocation
        if pointer != lastPointer {
            lastPointer = pointer
            if panel.isVisible { place(below: pointer) }
        }
        sample()
    }

    // MARK: Sampling

    private func sample() {
        guard !sampling, active else { return }
        guard let quartz = CGEvent(source: nil)?.location,
              let displayID = Self.displayID(containing: quartz),
              let capture = captures[displayID]
        else {
            prepareCaptures()
            return
        }
        sampling = true
        generation &+= 1
        let requested = generation

        let configuration = SCStreamConfiguration()
        configuration.showsCursor = false
        if #available(macOS 15.0, *) { configuration.captureDynamicRange = .SDR }
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.sourceRect = CGRect(x: floor(quartz.x - capture.frame.minX),
                                          y: floor(quartz.y - capture.frame.minY),
                                          width: 1, height: 1)
        let pixels = max(1, Int(ceil(capture.scale)))
        configuration.width = pixels
        configuration.height = pixels

        SCScreenshotManager.captureImage(contentFilter: capture.filter,
                                         configuration: configuration) { [weak self] image, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.sampling = false
                guard self.active, requested == self.generation,
                      let image, let color = Self.centerColor(of: image)
                else { return }
                self.show(color)
            }
        }
    }

    private func show(_ color: NSColor) {
        guard let value = ColorSamplerService.shared.formattedValue(color) else { return }
        if label.stringValue != value {
            label.stringValue = value
            label.sizeToFit()
            let size = NSSize(width: ceil(label.frame.width) + 20, height: 24)
            panel.setContentSize(size)
            panel.contentView?.layer?.cornerRadius = size.height / 2
            label.frame = NSRect(x: 10,
                                 y: floor((size.height - label.frame.height) / 2),
                                 width: size.width - 20,
                                 height: label.frame.height)
            place(below: NSEvent.mouseLocation)
        }
        if !panel.isVisible {
            place(below: NSEvent.mouseLocation)
            panel.orderFrontRegardless()
        }
    }

    /// Centred under the loupe's circle; above it when the circle sits on the
    /// bottom of the screen; kept inside the screen sideways.
    func place(below pointer: NSPoint) {
        let size = panel.frame.size
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }
            ?? NSScreen.main
        let bounds = screen?.frame ?? .infinite
        let offset = Self.loupeRadius + Self.gapBelowLoupe
        var origin = NSPoint(x: pointer.x - size.width / 2,
                             y: pointer.y - offset - size.height)
        if origin.y < bounds.minY + 4 { origin.y = pointer.y + offset }
        origin.x = min(max(origin.x, bounds.minX + 4), bounds.maxX - size.width - 4)
        panel.setFrameOrigin(NSPoint(x: round(origin.x), y: round(origin.y)))
    }

    /// One filter per display that leaves out the loupe (its glass and the
    /// invisible shields the sampler lays over every screen). The loupe only
    /// exists once the sampler is up, so this retries until its windows show.
    private func prepareCaptures() {
        guard !preparing, Date().timeIntervalSince(lastPrepare) > 0.1 else { return }
        preparing = true
        lastPrepare = Date()
        let samplerPIDs = Self.samplerProcessIDs()
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { [weak self] content, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.preparing = false
                guard self.active, let content else { return }
                let loupeWindows = content.windows.filter { window in
                    guard let app = window.owningApplication else { return false }
                    return app.bundleIdentifier == Self.samplerBundleID
                        || samplerPIDs.contains(app.processID)
                }
                // Reading before the loupe's windows are known would read the
                // loupe itself, so wait for them.
                guard !loupeWindows.isEmpty else { return }
                var next: [CGDirectDisplayID: DisplayCapture] = [:]
                for display in content.displays {
                    let filter = SCContentFilter(display: display, excludingWindows: loupeWindows)
                    if #available(macOS 14.2, *) { filter.includeMenuBar = true }
                    next[display.displayID] = DisplayCapture(filter: filter,
                                                             frame: display.frame,
                                                             scale: CGFloat(filter.pointPixelScale))
                }
                self.captures = next
            }
        }
    }

    private static func samplerProcessIDs() -> Set<pid_t> {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        var pids: Set<pid_t> = []
        for info in list where (info[kCGWindowOwnerName as String] as? String) == samplerProcessName {
            if let pid = info[kCGWindowOwnerPID as String] as? pid_t { pids.insert(pid) }
        }
        return pids
    }

    private static func displayID(containing point: CGPoint) -> CGDirectDisplayID? {
        var displayID = CGDirectDisplayID()
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &displayID, &count) == .success, count > 0
        else { return nil }
        return displayID
    }

    /// The middle pixel of an 8-bit BGRA/RGBA capture, un-premultiplied.
    static func centerColor(of image: CGImage) -> NSColor? {
        guard image.bitsPerComponent == 8, image.bitsPerPixel == 32,
              let data = image.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data)
        else { return nil }
        let offset = (image.height / 2) * image.bytesPerRow + (image.width / 2) * 4
        guard offset + 3 < CFDataGetLength(data) else { return nil }
        let p = (bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
        let r, g, b, a: UInt8
        switch (image.byteOrderInfo, image.alphaInfo) {
        case (.order32Little, .premultipliedFirst), (.order32Little, .first), (.order32Little, .noneSkipFirst):
            (b, g, r, a) = p
        case (.order32Big, .premultipliedLast), (.order32Big, .last), (.order32Big, .noneSkipLast),
             (.orderDefault, .premultipliedLast), (.orderDefault, .last), (.orderDefault, .noneSkipLast):
            (r, g, b, a) = p
        default:
            return nil
        }
        let alpha = image.alphaInfo == .noneSkipFirst || image.alphaInfo == .noneSkipLast ? 255 : a
        guard alpha > 0 else { return nil }
        func channel(_ v: UInt8) -> CGFloat { min(1, CGFloat(v) / CGFloat(alpha)) }
        return NSColor(srgbRed: channel(r), green: channel(g), blue: channel(b), alpha: 1)
    }
}
