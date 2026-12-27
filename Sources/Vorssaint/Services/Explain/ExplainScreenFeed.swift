// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import CoreMedia
import ScreenCaptureKit
import VideoToolbox

/// A slow ScreenCaptureKit stream per display that only keeps the newest
/// picture of each. Explain asks for the picture of the display under the
/// pointer when it wants a frame, so the pointer can move between screens.
/// The system pointer is left out: the frames get their own, drawn exactly
/// where the ring is.
final class ExplainScreenFeed: NSObject, SCStreamOutput, SCStreamDelegate {
    struct Picture {
        let image: CGImage
        /// The display's bounds in global points (top-left origin).
        let displayBounds: CGRect
        var scale: CGFloat { CGFloat(image.width) / max(displayBounds.width, 1) }
    }

    /// Wide enough to read UI text, small enough for a chat.
    private static let maximumWidth = 1920
    private static let framesPerSecond: Int32 = 10

    private let queue = DispatchQueue(label: "com.vorssaint.explain.screen", qos: .userInitiated)
    private let lock = NSLock()
    private var streams: [CGDirectDisplayID: SCStream] = [:]
    private var latest: [CGDirectDisplayID: CVPixelBuffer] = [:]
    private var streamDisplays: [ObjectIdentifier: CGDirectDisplayID] = [:]

    /// Starts a stream on every display, leaving out the given windows (the
    /// ring that follows the pointer). Throws when none could start.
    func start(excludingWindowNumbers excluded: [Int]) async throws {
        // Off-screen windows too: the bar only just opened, and one missing
        // from this list would show in every frame.
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let hidden = content.windows.filter { excluded.contains(Int($0.windowID)) }
        var started = 0
        var lastError: Error?
        for display in content.displays {
            let filter = SCContentFilter(display: display, excludingWindows: hidden)
            let configuration = SCStreamConfiguration()
            let pointScale = CGFloat(filter.pointPixelScale)
            let pixelWidth = Int(CGFloat(display.width) * pointScale)
            let width = min(pixelWidth, Self.maximumWidth)
            configuration.width = width
            configuration.height = Int((CGFloat(display.height) * CGFloat(width) / CGFloat(max(display.width, 1))).rounded())
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: Self.framesPerSecond)
            configuration.pixelFormat = kCVPixelFormatType_32BGRA
            configuration.colorSpaceName = CGColorSpace.sRGB
            configuration.showsCursor = false
            configuration.queueDepth = 4
            let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
            do {
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
                try await stream.startCapture()
                lock.withLock {
                    streams[display.displayID] = stream
                    streamDisplays[ObjectIdentifier(stream)] = display.displayID
                }
                started += 1
            } catch {
                lastError = error
            }
        }
        if started == 0 { throw lastError ?? CocoaError(.featureUnsupported) }
    }

    func stop() async {
        let running = lock.withLock { () -> [SCStream] in
            let all = Array(streams.values)
            streams.removeAll()
            streamDisplays.removeAll()
            latest.removeAll()
            return all
        }
        for stream in running { try? await stream.stopCapture() }
    }

    /// The newest picture of the display holding `point` (global points,
    /// top-left origin).
    func picture(at point: CGPoint) -> Picture? {
        var displayID: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &displayID, &count) == .success, count > 0 else { return nil }
        guard let buffer = lock.withLock({ latest[displayID] }) else { return nil }
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
        guard let image else { return nil }
        return Picture(image: image, displayBounds: CGDisplayBounds(displayID))
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let statusValue = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: statusValue) == .complete,
              let buffer = sampleBuffer.imageBuffer else { return }
        lock.withLock {
            guard let displayID = streamDisplays[ObjectIdentifier(stream)] else { return }
            latest[displayID] = buffer
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        NSLog("Vorssaint Explain: screen stream stopped: %@", error.localizedDescription)
        lock.withLock {
            if let displayID = streamDisplays.removeValue(forKey: ObjectIdentifier(stream)) {
                streams.removeValue(forKey: displayID)
            }
        }
    }
}
