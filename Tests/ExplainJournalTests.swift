// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AVFoundation
import CoreGraphics
import Foundation

/// Explain crash protection: an hour-long take written to the journal reads
/// back whole and still turns into a capped recording.md fast, and a take
/// cut off mid-write (voice file still open, half a line, a missing frame)
/// is recovered with everything that reached the disk.
enum ExplainJournalTests {
    static func run(_ suite: TestSuite) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("vorssaint-explain-journal-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        longTake(suite, root: root)
        interruptedTake(suite, root: root)
        housekeeping(suite, root: root)
    }

    private static func signature(_ value: UInt8) -> [UInt8] {
        [UInt8](repeating: value, count: ExplainSupport.signatureSize.width * ExplainSupport.signatureSize.height)
    }

    // MARK: - An hour

    private static func longTake(_ suite: TestSuite, root: URL) {
        let started = Date(timeIntervalSince1970: 1_765_000_000)
        guard let folder = try? ExplainJournal.makeTakeFolder(in: root),
              let writer = try? ExplainJournal.Writer(
                folder: folder, session: .init(started: started, language: "en-US", voice: nil)) else {
            suite.expect(false, "a take folder and journal can be made")
            return
        }
        suite.expect(folder.path.contains("/\(ExplainJournal.unfinishedFolderName)/"),
                     "takes record under the hidden unfinished folder")

        // Five frames a second for an hour, a new screen every 30 s, a click
        // every 7 s; a place change every 2 minutes; a click note per click.
        let hour = 3_600.0
        let count = Int(hour * 5)
        for index in 0..<count {
            let time = Double(index) * 0.2
            let file = folder.appendingPathComponent(String(format: "raw-%05d.jpg", index))
            FileManager.default.createFile(atPath: file.path, contents: Data([0xFF, 0xD8]))
            let isClick = index % 35 == 0
            let frame = ExplainSupport.Frame(time: time, pointer: CGPoint(x: Double(index % 1_900), y: 500),
                                             isClick: isClick, signature: signature(UInt8((index / 150) % 250)),
                                             isDrawing: index % 997 == 0)
            writer.frame(frame, file: file, scale: 2)
            if isClick { writer.click(.init(time: time, description: "button “\(index)”", app: "Aside")) }
            if index % 600 == 0 {
                writer.place(.init(time: time, place: .init(app: "Aside", window: "Board \(index)",
                                                            url: "https://example.com/\(index / 600)")))
            }
            if index % 5 == 0 { writer.progress(time) }
        }
        writer.progress(hour, force: true)
        writer.close()

        let loadStarted = ProcessInfo.processInfo.systemUptime
        guard let take = ExplainJournal.load(folder) else {
            suite.expect(false, "an hour-long take reads back")
            return
        }
        let loadTime = ProcessInfo.processInfo.systemUptime - loadStarted
        suite.expect(take.frames.count == count, "every frame of an hour reads back (\(take.frames.count)/\(count))")
        suite.expect(take.clicks.count == (count + 34) / 35, "every click note reads back")
        suite.expect(take.places.count == count / 600, "every place change reads back")
        suite.expect(take.duration == hour, "the duration is the last progress written")
        suite.expect(take.session.started == started && take.session.language == "en-US",
                     "the session keeps its start time and language")
        suite.expect(take.frames[123].frame.signature == signature(0) && take.frames[123].scale == 2
                     && take.frames[123].frame.pointer == CGPoint(x: 123, y: 500),
                     "a frame keeps its pointer, scale and screen signature")
        suite.expect(take.frames.filter(\.frame.isDrawing).count == (count + 996) / 997, "drawing frames keep their mark")
        suite.expect(loadTime < 5, "an hour of journal reads back in under 5 s (took \(String(format: "%.2f", loadTime)) s)")

        // An hour of talking: a sentence every 6 s.
        var words: [ExplainSupport.Word] = []
        var time = 0.5
        while time < hour - 5 {
            words.append(.init(start: time, end: time + 0.4, text: " Look"))
            words.append(.init(start: time + 0.4, end: time + 0.8, text: " here."))
            time += 6
        }
        let buildStarted = ProcessInfo.processInfo.systemUptime
        let segments = ExplainSupport.sentences(from: words)
        let plain = take.frames.map(\.frame)
        let entries = ExplainSupport.withPlaces(ExplainSupport.entries(frames: plain, segments: segments),
                                                frames: plain, places: take.places)
        let text = ExplainSupport.markdown(entries: entries, frames: plain, duration: take.duration,
                                           framePath: { "/x/\($0).jpg" }, noSpeechNote: nil,
                                           clicks: take.clicks, places: take.places)
        let buildTime = ProcessInfo.processInfo.systemUptime - buildStarted
        let kept = entries.filter { if case .frame = $0 { return true }; return false }.count
        let marked = plain.filter(\.isMarked).count
        suite.expect(segments.count == words.count / 2, "an hour of speech splits into its sentences")
        suite.expect(kept <= max(ExplainSupport.maximumFrames, marked), "an hour still keeps a capped number of frames")
        suite.expect(text.hasPrefix(String(format: ExplainSupport.header, "60:00")), "the header says 60:00 long")
        suite.expect(text.contains("[59:"), "the text runs to the last minute")
        suite.expect(buildTime < 20, "an hour-long take is laid out in under 20 s (took \(String(format: "%.2f", buildTime)) s)")
    }

    // MARK: - Cut off

    private static func interruptedTake(_ suite: TestSuite, root: URL) {
        let started = Date(timeIntervalSince1970: 1_765_100_000)
        guard let folder = try? ExplainJournal.makeTakeFolder(in: root),
              let writer = try? ExplainJournal.Writer(
                folder: folder, session: .init(started: started, language: "da-DK", voice: ExplainJournal.voiceFile))
        else {
            suite.expect(false, "an interrupted take's journal can be made")
            return
        }

        // The voice as the recorder writes it (PCM in CAF), copied while the
        // writer still has it open: exactly what is on disk if the app dies.
        let voice = folder.appendingPathComponent(ExplainJournal.voiceFile)
        let sampleRate = 24_000.0
        let seconds = 3.0
        let scratch = root.appendingPathComponent("open-voice.caf")
        do {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            ]
            let open = try AVAudioFile(forWriting: scratch, settings: settings,
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = AVAudioPCMBuffer(pcmFormat: open.processingFormat, frameCapacity: 2_400)!
            buffer.frameLength = 2_400
            for index in 0..<2_400 { buffer.floatChannelData![0][index] = sin(Float(index) * 0.05) * 0.3 }
            for _ in 0..<Int(seconds * sampleRate / 2_400) { try open.write(from: buffer) }
            try FileManager.default.copyItem(at: scratch, to: voice)
            withExtendedLifetime(open) {}
        } catch {
            suite.expect(false, "the open voice file can be written: \(error)")
        }

        // Frames and notes up to 0:41; the progress file last saw 0:40.
        for index in 0..<200 {
            let file = folder.appendingPathComponent(String(format: "raw-%05d.jpg", index))
            FileManager.default.createFile(atPath: file.path, contents: Data([0xFF, 0xD8]))
            writer.frame(.init(time: 1 + Double(index) * 0.2, pointer: CGPoint(x: 10, y: 10), isClick: index == 50,
                               signature: signature(UInt8(index / 20))), file: file, scale: 1)
        }
        writer.click(.init(time: 11, description: "link “Pricing”", app: "Safari"))
        writer.place(.init(time: 0.5, place: .init(app: "Safari", window: "Pricing", url: "https://example.com")))
        writer.selection(.init(time: 19, text: "My favorite line"))
        writer.color(.init(time: 20, hex: "#E4FF8B", copied: "#E4FF8B", app: "Aside"))
        writer.note(.init(time: 21, app: "Timeline", text: "“Short 3” v5, paused at 1:23.40"))
        writer.pause(at: 25)
        writer.resume(at: 25, pausedFor: 14.5)
        writer.pause(at: 35)
        writer.progress(40, force: true)
        // Logged, but its picture never made it to disk.
        writer.frame(.init(time: 41, pointer: nil, isClick: false, signature: signature(9)),
                     file: folder.appendingPathComponent("raw-99999.jpg"), scale: 1)
        // The crash: no close, and the last line cut in half.
        if let handle = try? FileHandle(forWritingTo: folder.appendingPathComponent(ExplainJournal.framesFile)) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data("{\"file\":\"raw-00200.jpg\",\"ti".utf8))
            try? handle.close()
        }

        let found = ExplainJournal.unfinished(in: root)
        suite.expect(found.map(\.lastPathComponent).contains(folder.lastPathComponent),
                     "an interrupted take is found at the next launch")
        guard let take = ExplainJournal.load(folder) else {
            suite.expect(false, "an interrupted take reads back")
            return
        }
        suite.expect(take.frames.count == 200, "every frame that reached the disk is recovered, the cut line and missing picture skipped")
        suite.expect(take.frames.contains { $0.frame.isClick }, "the click frame is recovered")
        suite.expect(take.clicks.first?.description == "link “Pricing”" && take.places.first?.place.app == "Safari",
                     "clicks and places are recovered")
        suite.expect(take.selections == [.init(time: 19, text: "My favorite line")], "a selection survives")
        suite.expect(take.colors == [.init(time: 20, hex: "#E4FF8B", copied: "#E4FF8B", app: "Aside")],
                     "picked colors are recovered")
        suite.expect(take.notes == [.init(time: 21, app: "Timeline", text: "“Short 3” v5, paused at 1:23.40")],
                     "other apps' notes are recovered")
        suite.expect(take.pauses == [.init(time: 25, duration: 14.5), .init(time: 35, duration: nil)],
                     "pauses and resumes are recovered")
        suite.expect(take.duration >= 40 && take.duration <= 41, "the duration is what the take reached")
        suite.expect(take.session.language == "da-DK", "the recovered take keeps its speech language")
        let frames = take.voice.flatMap { try? AVAudioFile(forReading: $0) }?.length ?? 0
        suite.expect(abs(Double(frames) / sampleRate - seconds) < 0.05,
                     "the voice cut off mid-write plays to the end (\(Double(frames) / sampleRate) s)")

        // A writer that left the chunk size at 0 and half a sample at the end.
        let stale = root.appendingPathComponent("stale.caf")
        if var bytes = try? Data(contentsOf: voice), let data = bytes.range(of: Data("data".utf8)) {
            bytes.replaceSubrange(data.upperBound..<data.upperBound + 8, with: Data(repeating: 0, count: 8))
            bytes.append(0x01)
            try? bytes.write(to: stale)
        }
        suite.expect(ExplainJournal.repairCAF(at: stale), "a CAF with a stale size is repaired")
        let staleFrames = (try? AVAudioFile(forReading: stale))?.length ?? 0
        suite.expect(abs(Double(staleFrames) / sampleRate - seconds) < 0.05,
                     "a repaired CAF plays to the end (\(Double(staleFrames) / sampleRate) s)")
        let before = try? Data(contentsOf: stale)
        ExplainJournal.repairCAF(at: stale)
        suite.expect(before == (try? Data(contentsOf: stale)), "repairing twice changes nothing")

        // The recovered text says it was recovered and how far it got.
        let note = "(Vorssaint stopped while this was recording, so it was saved afterwards: everything up to \(ExplainSupport.timestamp(take.duration)).)"
        let plain = take.frames.map(\.frame)
        let text = ExplainSupport.markdown(entries: ExplainSupport.entries(frames: plain, segments: []), frames: plain,
                                           duration: take.duration, framePath: { "/x/\($0).jpg" },
                                           noSpeechNote: note, clicks: take.clicks, places: take.places)
        suite.expect(text.contains("everything up to 0:40") && text.contains(", 0:11 click]"),
                     "the recovered recording.md says how far it got and keeps the click")
    }

    // MARK: - Housekeeping

    private static func housekeeping(_ suite: TestSuite, root: URL) {
        let empty = ExplainJournal.unfinishedRoot(in: root).appendingPathComponent("never-started", isDirectory: true)
        try? FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        _ = ExplainJournal.unfinished(in: root)
        suite.expect(!FileManager.default.fileExists(atPath: empty.path), "a folder a take never started in is cleared")
        let dates = ExplainJournal.unfinished(in: root).compactMap { ExplainJournal.readSession($0)?.started }
        suite.expect(dates == dates.sorted(), "unfinished takes are recovered oldest first")
        guard let folder = try? ExplainJournal.makeTakeFolder(in: root) else { return }
        suite.expect(ExplainJournal.noteAttempt(in: folder) == 1 && ExplainJournal.noteAttempt(in: folder) == 2,
                     "recovery tries are counted, so a take can't crash every launch")
        let notCAF = folder.appendingPathComponent("x.caf")
        try? Data("not audio".utf8).write(to: notCAF)
        suite.expect(!ExplainJournal.repairCAF(at: notCAF), "a file that isn't CAF is left alone")
    }
}
