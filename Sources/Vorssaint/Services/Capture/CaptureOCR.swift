// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import CoreImage
import CoreML
import Foundation
import ImageIO
import Vision
import VisionKit

/// Recognizes text from a captured PNG.
///
/// Primary path: `VisionKit.ImageAnalyzer` (`mediaanalysisd` Live Text XPC),
/// which runs Apple's accurate recognizer out-of-process in the system daemon
/// (~50–180 ms cold or warm). Unlike in-process / per-app `VNRecognizeTextRequest`
/// `.accurate`, it never compiles per-app E5 ANE bundles in
/// `~/Library/Caches/<bundle id>/com.apple.e5rt.e5bundlecache` and never stalls
/// for ~25–30 s whenever `com.apple.aned.modelCacheGC` evicts third-party ANE
/// models or Vorssaint is rebuilt (2026-12-18).
///
/// If Live Text finds nothing, a quick `.fast` Vision pass (which does not use
/// the ANE compiler) checks for very short text. If `ImageAnalyzer` is
/// unsupported or throws, OCR falls back to the fresh helper process
/// (`Vorssaint --capture-ocr <png>`) and then in-process Vision.
enum CaptureOCR {
    static let argument = "--capture-ocr"

    /// Called first thing in main.swift: in helper mode, prints the text to
    /// stdout and exits before any of the app starts.
    static func runHelperIfRequested(_ arguments: [String]) {
        guard arguments.count == 3, arguments[1] == argument else { return }
        do {
            let text = try CaptureTextRecognizer.recognize(from: URL(fileURLWithPath: arguments[2]))
            FileHandle.standardOutput.write(Data(text.utf8))
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }

    static func recognize(from url: URL) async throws -> String {
        if ImageAnalyzer.isSupported {
            do {
                return try await recognizeWithLiveText(from: url)
            } catch {
                CaptureLog.write("Live Text OCR failed (\(error)), falling back to Vision helper")
            }
        }
        do {
            return try await runInHelper(url)
        } catch {
            CaptureLog.write("OCR helper failed (\(error)), running in-process")
            return try await Task.detached(priority: .userInitiated) {
                try CaptureTextRecognizer.recognize(from: url)
            }.value
        }
    }

    /// Lightweight post-launch warm-up. With Live Text supported this only
    /// pings `mediaanalysisd` (~0.15 s when warm, no per-app E5 compilation).
    /// On Macs without Live Text it warms the helper process instead.
    static func warmUp() {
        guard !warmUpRunning else { return }
        warmUpRunning = true
        Task.detached(priority: .background) {
            defer { DispatchQueue.main.async { warmUpRunning = false } }
            let started = Date()
            if ImageAnalyzer.isSupported {
                guard let cgImage = warmUpCGImage() else { return }
                let analyzer = await MainActor.run { ImageAnalyzer() }
                let config = ImageAnalyzer.Configuration([.text])
                let text = try? await analyzer.analyze(cgImage, orientation: .up, configuration: config).transcript
                let seconds = Date().timeIntervalSince(started)
                if text == nil || seconds > 3 {
                    CaptureLog.write(String(format: "warm-up (live text): %.1f s%@", locale: nil, seconds, text == nil ? ", failed" : ""))
                }
                return
            }
            guard let url = warmUpImage() else { return }
            defer { try? FileManager.default.removeItem(at: url) }
            let text = try? await runInHelper(url)
            let seconds = Date().timeIntervalSince(started)
            if text == nil || seconds > 3 {
                CaptureLog.write(String(format: "warm-up: %.1f s%@", locale: nil, seconds, text == nil ? ", failed" : ""))
            }
        }
    }

    private static func recognizeWithLiveText(from url: URL) async throws -> String {
        let rawCGImage = try await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return image
        }.value

        let analyzer = await MainActor.run { ImageAnalyzer() }
        let config = ImageAnalyzer.Configuration([.text])

        let rawText = try await analyzer.analyze(rawCGImage, orientation: .up, configuration: config)
            .transcript
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !rawText.isEmpty { return rawText }

        let variants = try await Task.detached(priority: .userInitiated) {
            try CaptureTextRecognizer.preparedVariants(from: rawCGImage)
        }.value

        let preparedText = try await analyzer.analyze(variants.prepared, orientation: .up, configuration: config)
            .transcript
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !preparedText.isEmpty { return preparedText }

        let invertedText = try await analyzer.analyze(variants.inverted, orientation: .up, configuration: config)
            .transcript
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !invertedText.isEmpty { return invertedText }

        // Fast Vision pass catches very short text Live Text may skip, without
        // invoking the ANE E5 compiler.
        return await Task.detached(priority: .userInitiated) {
            CaptureTextRecognizer.recognizeFast(in: variants.prepared)
        }.value
    }

    private static var warmUpRunning = false

    private static func warmUpCGImage() -> CGImage? {
        let size = NSSize(width: 240, height: 60)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            ("Capture" as NSString).draw(at: NSPoint(x: 16, y: 14), withAttributes: [
                .font: NSFont.systemFont(ofSize: 28, weight: .semibold),
                .foregroundColor: NSColor.black,
            ])
            return true
        }
        var rect = NSRect(origin: .zero, size: size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    private static func warmUpImage() -> URL? {
        guard let cgImage = warmUpCGImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vorssaint-capture-warmup-\(UUID().uuidString).png")
        return (try? png.write(to: url)) != nil ? url : nil
    }

    struct HelperError: Error, CustomStringConvertible {
        let description: String
    }

    /// A helper's first read after Vision's models were rebuilt took ~29 s
    /// once; anything past this is treated as stuck.
    private static let helperTimeout: TimeInterval = 90

    private static func runInHelper(_ url: URL) async throws -> String {
        guard let executable = Bundle.main.executableURL else {
            throw HelperError(description: "no executable")
        }
        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executable
            process.arguments = [argument, url.path]
            let output = Pipe()
            let errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            process.standardInput = FileHandle.nullDevice

            // Drain while it runs so a long result can't fill the pipe.
            let outputData = LockedData()
            let errorData = LockedData()
            output.fileHandleForReading.readabilityHandler = { outputData.append($0.availableData) }
            errors.fileHandleForReading.readabilityHandler = { errorData.append($0.availableData) }

            process.terminationHandler = { finished in
                output.fileHandleForReading.readabilityHandler = nil
                errors.fileHandleForReading.readabilityHandler = nil
                outputData.append(output.fileHandleForReading.readDataToEndOfFile())
                errorData.append(errors.fileHandleForReading.readDataToEndOfFile())
                let stderr = String(decoding: errorData.value, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !stderr.isEmpty { CaptureLog.write("OCR helper: \(stderr)") }
                if finished.terminationStatus == 0 {
                    continuation.resume(returning: String(decoding: outputData.value, as: UTF8.self))
                } else {
                    let detail = stderr.isEmpty ? "" : ": \(stderr)"
                    continuation.resume(throwing: HelperError(
                        description: "exit \(finished.terminationStatus)\(detail)"))
                }
            }
            do {
                try process.run()
                DispatchQueue.global().asyncAfter(deadline: .now() + helperTimeout) {
                    if process.isRunning { process.terminate() }
                }
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}

private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    var value: Data { lock.withLock { data } }
    func append(_ chunk: Data) { lock.withLock { data.append(chunk) } }
}

/// Capture's OCR, unchanged from the standalone app: a plain accurate pass,
/// then a padded and upscaled copy, its inverted copy (light text on dark),
/// and a fast pass last, which catches very short text the accurate model
/// drops. When Vision throws (the Neural Engine's `e5rtError … 13`), the
/// whole run is retried on the CPU.
enum CaptureTextRecognizer {
    static func recognize(from url: URL) throws -> String {
        guard let source = CIImage(contentsOf: url) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        do {
            return try recognize(source, cpuOnly: false)
        } catch {
            FileHandle.standardError.write(Data("Vision failed, retrying on CPU: \(error)\n".utf8))
            return try recognize(source, cpuOnly: true)
        }
    }

    private static func recognize(_ source: CIImage, cpuOnly: Bool) throws -> String {
        let prepared = prepare(source)
        let passes: [(CIImage, VNRequestTextRecognitionLevel)] = [
            (source, .accurate),
            (prepared, .accurate),
            (prepared.applyingFilter("CIColorInvert"), .accurate),
            (prepared, .fast),
        ]
        for (image, level) in passes {
            guard let cgImage = context.createCGImage(image, from: image.extent) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let text = try recognizeText(in: cgImage, level: level, cpuOnly: cpuOnly)
            if !text.isEmpty { return text }
        }
        return ""
    }

    private static func recognizeText(in image: CGImage,
                                      level: VNRequestTextRecognitionLevel,
                                      cpuOnly: Bool) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        request.minimumTextHeight = 0
        if cpuOnly { VisionCompute.useCPU(for: request) }

        try VNImageRequestHandler(cgImage: image).perform([request])

        return (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func preparedVariants(from cgImage: CGImage) throws -> (prepared: CGImage, inverted: CGImage) {
        let prepared = prepare(CIImage(cgImage: cgImage))
        let inverted = prepared.applyingFilter("CIColorInvert")
        guard let preparedCG = context.createCGImage(prepared, from: prepared.extent),
              let invertedCG = context.createCGImage(inverted, from: inverted.extent)
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return (preparedCG, invertedCG)
    }

    /// Runs Vision's `.fast` recognizer only (never compiles E5 ANE models).
    /// Drops low-confidence noise (< 0.4) and replacement characters so blank
    /// regions don't return hallucinated glyphs.
    static func recognizeFast(in image: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        request.minimumTextHeight = 0
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return "" }
        return (request.results ?? [])
            .compactMap { observation -> String? in
                guard let candidate = observation.topCandidates(1).first,
                      candidate.confidence >= 0.4
                else { return nil }
                let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, !trimmed.allSatisfy({ $0 == "\u{FFFD}" }) else { return nil }
                return trimmed
            }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let context = CIContext()

    private static func prepare(_ image: CIImage) -> CIImage {
        let minimumHeight: CGFloat = 400
        let scale = max(1, min(4, minimumHeight / max(image.extent.height, 1)))
        let scaled = image
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .samplingLinear()
        // Pad with the selection's corner color (its background, usually) so
        // the border doesn't read as a line and text never touches the edge.
        let padding = max(24, scaled.extent.height * 0.25)
        let corner = CGRect(origin: scaled.extent.origin, size: CGSize(width: 1, height: 1))
        let background = scaled.cropped(to: corner).clampedToExtent()
        return scaled
            .composited(over: background)
            .cropped(to: scaled.extent.insetBy(dx: -padding, dy: -padding))
    }
}

enum VisionCompute {
    /// Pins every stage of a Vision request to the CPU, away from the Neural
    /// Engine path that can fail inside a long-running process.
    static func useCPU(for request: VNRequest) {
        guard let stages = try? request.supportedComputeStageDevices else { return }
        for (stage, devices) in stages {
            if let cpu = devices.first(where: { if case .cpu = $0 { return true } else { return false } }) {
                request.setComputeDevice(cpu, for: stage)
            }
        }
    }
}

/// One line per text capture in ~/Library/Logs/Vorssaint/Capture.log, and
/// the last few failed selections kept beside it, so an empty capture can be
/// traced and re-run through OCR.
enum CaptureLog {
    private static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Vorssaint", isDirectory: true)
    private static let failures = folder.appendingPathComponent("Capture Failed OCR", isDirectory: true)
    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss.SSS"
        return formatter
    }()

    static func write(_ message: String, keeping image: URL? = nil) {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: failures, withIntermediateDirectories: true)
        let time = stamp.string(from: .now)
        var line = "\(time)  \(message)"

        if let image {
            let copy = failures.appendingPathComponent("\(time).png")
            if (try? fileManager.copyItem(at: image, to: copy)) != nil {
                line += "  → Capture Failed OCR/\(copy.lastPathComponent)"
            }
            let kept = (try? fileManager.contentsOfDirectory(at: failures, includingPropertiesForKeys: nil)) ?? []
            for old in kept.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }).dropFirst(10) {
                try? fileManager.removeItem(at: old)
            }
        }

        let log = folder.appendingPathComponent("Capture.log")
        let data = Data((line + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: log) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: log)
        }
    }
}
