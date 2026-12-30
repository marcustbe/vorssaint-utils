// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AVFoundation
import Foundation

/// Whisper large-v3-turbo on this Mac, for Explain's speech: unlike Apple's
/// models it keeps Danish words in an English sentence and takes a list of
/// names. It runs as its own process (`Tools/explain-speech`), so its memory
/// (about 2 GB) is gone when the text is there. Nothing leaves the Mac.
enum ExplainWhisper {
    struct Failure: LocalizedError {
        var errorDescription: String?
    }

    private struct Answer: Decodable {
        struct Word: Decodable { var start: Double, end: Double, text: String }
        var words: [Word]
    }

    /// Where `Tools/explain-speech/setup.sh` puts it.
    private static let home = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/com.vorssaint.utils/Explain Speech", isDirectory: true)

    static var isInstalled: Bool {
        ["venv/bin/python", "transcribe.py", "model/config.json"].allSatisfy {
            FileManager.default.fileExists(atPath: home.appendingPathComponent($0).path)
        }
    }

    static func words(in audio: URL, language: ExplainLanguage, prompt: String) async throws -> [ExplainSupport.Word] {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("explain-speech-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let wav = folder.appendingPathComponent("voice.wav")
        let length = try AVAudioFile(forReading: audio)
        let seconds = Double(length.length) / length.processingFormat.sampleRate
        _ = try await run("/usr/bin/afconvert", ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", audio.path, wav.path],
                          input: "", in: folder, limit: 60)
        let data = try await run(home.appendingPathComponent("venv/bin/python").path,
                                 ["-I", home.appendingPathComponent("transcribe.py").path, wav.path,
                                  home.appendingPathComponent("model").path, language == .danish ? "da" : "en"],
                                 input: prompt, in: folder, limit: 60 + seconds)
        return try JSONDecoder().decode(Answer.self, from: data).words
            .map { ExplainSupport.Word(start: $0.start, end: $0.end, text: $0.text) }
    }

    /// Output goes to a file, so a long answer can't fill a pipe.
    private static func run(_ tool: String, _ arguments: [String], input: String, in folder: URL,
                            limit: TimeInterval) async throws -> Data {
        let output = folder.appendingPathComponent("output"), errors = folder.appendingPathComponent("errors")
        let question = folder.appendingPathComponent("input")
        try Data(input.utf8).write(to: question)
        for file in [output, errors] { try Data().write(to: file) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8",
                               "HF_HUB_OFFLINE": "1"]
        process.standardInput = try FileHandle(forReadingFrom: question)
        process.standardOutput = try FileHandle(forWritingTo: output)
        process.standardError = try FileHandle(forWritingTo: errors)
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
                return
            }
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + limit) { [weak process] in
                if process?.isRunning == true { kill(pid, SIGKILL) }
            }
        }
        guard status == 0 else {
            let said = (try? String(contentsOf: errors, encoding: .utf8))?.suffix(400) ?? ""
            throw Failure(errorDescription: "\((tool as NSString).lastPathComponent) stopped with \(status): \(said)")
        }
        return try Data(contentsOf: output)
    }
}
