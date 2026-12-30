// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AVFoundation
import Foundation
import Speech

/// Turns the recorded voice into timed words: with Whisper where it is
/// installed (`ExplainWhisper`), else with Apple's on-device speech
/// models (macOS 26+). Nothing leaves the Mac. English goes through
/// `SpeechTranscriber`; a language it lacks (Danish) through
/// `DictationTranscriber`. A missing model is downloaded the first time.
enum ExplainTranscriber {
    enum Failure: LocalizedError {
        case unavailable
        case unsupported(String)

        var errorDescription: String? {
            switch self {
            case .unavailable: return "Speech recognition needs macOS 26 or later."
            case .unsupported(let language): return "On-device speech doesn’t support \(language) on this Mac."
            }
        }
    }

    /// `prompt` holds the names and words to expect; only Whisper listens to it.
    static func words(in audio: URL, language: ExplainLanguage, prompt: String) async throws -> [ExplainSupport.Word] {
        if ExplainWhisper.isInstalled {
            do {
                return try await ExplainWhisper.words(in: audio, language: language, prompt: prompt)
            } catch {
                NSLog("Vorssaint Explain: Whisper failed, using Apple's speech model: %@", error.localizedDescription)
            }
        }
        guard #available(macOS 26, *) else { throw Failure.unavailable }
        return try await transcribe(audio, language: language)
    }

    @available(macOS 26, *)
    private static func transcribe(_ audio: URL, language: ExplainLanguage) async throws -> [ExplainSupport.Word] {
        let locale = Locale(identifier: language.rawValue)
        let file = try AVAudioFile(forReading: audio)

        if let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            let module = SpeechTranscriber(locale: supported, transcriptionOptions: [],
                                           reportingOptions: [], attributeOptions: [.audioTimeRange])
            try await install(module)
            let analyzer = SpeechAnalyzer(modules: [module])
            let collector = Task {
                var words: [ExplainSupport.Word] = []
                for try await result in module.results { words += timedWords(result.text) }
                return words
            }
            try await run(analyzer, on: file)
            return try await collector.value
        }

        guard let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) else {
            throw Failure.unsupported(language.title)
        }
        let module = DictationTranscriber(locale: supported, contentHints: [],
                                          transcriptionOptions: [.punctuation],
                                          reportingOptions: [], attributeOptions: [.audioTimeRange])
        try await install(module)
        let analyzer = SpeechAnalyzer(modules: [module])
        let collector = Task {
            var words: [ExplainSupport.Word] = []
            for try await result in module.results { words += timedWords(result.text) }
            return words
        }
        try await run(analyzer, on: file)
        return try await collector.value
    }

    @available(macOS 26, *)
    private static func install(_ module: any SpeechModule) async throws {
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
    }

    @available(macOS 26, *)
    private static func run(_ analyzer: SpeechAnalyzer, on file: AVAudioFile) async throws {
        if let last = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
    }

    /// Each run of the result that carries a time range is a word (with its
    /// leading space, so joining them gives back the sentence).
    @available(macOS 26, *)
    private static func timedWords(_ text: AttributedString) -> [ExplainSupport.Word] {
        text.runs.compactMap { run in
            guard let range = run.audioTimeRange else { return nil }
            let string = String(text[run.range].characters)
            guard !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return ExplainSupport.Word(start: range.start.seconds, end: range.end.seconds, text: string)
        }
    }
}
