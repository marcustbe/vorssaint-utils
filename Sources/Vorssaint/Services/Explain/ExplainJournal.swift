// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation

/// Crash protection for Explain. While a take records, everything it needs
/// is written into its folder as it happens: the voice (`voice.caf`, plain
/// PCM in a CAF file, which stays readable however the app ends; an `.m4a`
/// being written is unreadable until it is closed), every frame (JPEG plus
/// one line in `frames.jsonl`), every app/page change and click
/// (`notes.jsonl`) and, once a second, how long it has run (`progress.json`).
/// If Vorssaint quits, crashes or is killed mid-take, the next launch finds
/// the folder under `~/Pictures/Explain/.unfinished/` and turns it into a
/// normal `recording.md` (`ExplainRecorder.recoverUnfinished`).
enum ExplainJournal {
    static let unfinishedFolderName = ".unfinished"
    static let sessionFile = "session.json"
    static let framesFile = "frames.jsonl"
    static let notesFile = "notes.jsonl"
    static let progressFile = "progress.json"
    static let attemptsFile = "recovery-attempts"
    /// The voice while recording.
    static let voiceFile = "voice.caf"

    /// What a take is, written once when it starts.
    struct Session: Codable, Equatable {
        var started: Date
        var language: String
        /// The voice's file name inside the folder, if there is one.
        var voice: String?
    }

    /// A frame as the sampler took it, before it is chosen or marked.
    struct LoggedFrame {
        var frame: ExplainSupport.Frame
        var file: URL
        /// The frame's pixels per screen point.
        var scale: CGFloat
    }

    /// Everything a take left in its folder.
    struct Take {
        var folder: URL
        var session: Session
        var frames: [LoggedFrame]
        var places: [ExplainSupport.PlaceChange]
        var clicks: [ExplainSupport.ClickTarget]
        var selections: [ExplainSupport.Selection] = []
        var colors: [ExplainSupport.ColorPick] = []
        var notes: [ExplainSupport.AppNote] = []
        var pauses: [ExplainSupport.PauseEvent] = []
        /// Recording time reached (paused time left out).
        var duration: Double
        /// Nil when there is no voice, or it was never written.
        var voice: URL?
    }

    private struct FrameLine: Codable {
        var file: String
        var time: Double
        var x: Double?
        var y: Double?
        var click: Bool
        var drawing: Bool
        /// Missing in takes from before 2026-12-29.
        var inkCleared: Bool?
        /// Set when a drag or double click ended just before it.
        var selectingSince: Double?
        var fromX: Double?
        var fromY: Double?
        var scale: Double
        var signature: String
    }

    private struct NoteLine: Codable {
        /// "place", "click", "selection", "color", "app", "pause" or "resume".
        var kind: String
        var time: Double
        var app: String?
        var window: String?
        var url: String?
        var description: String?
        var hex: String?
        var duration: Double?
    }

    private struct Progress: Codable {
        var duration: Double
    }

    // MARK: - Folders

    static func unfinishedRoot(in outputRoot: URL) -> URL {
        outputRoot.appendingPathComponent(unfinishedFolderName, isDirectory: true)
    }

    /// A new, empty folder for a take under `.unfinished`.
    static func makeTakeFolder(in outputRoot: URL) throws -> URL {
        let folder = unfinishedRoot(in: outputRoot)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Takes left behind, oldest first. Folders a take never started in
    /// (no `session.json`) hold nothing worth keeping and are removed.
    static func unfinished(in outputRoot: URL) -> [URL] {
        let manager = FileManager.default
        let root = unfinishedRoot(in: outputRoot)
        guard let folders = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                            options: [.skipsHiddenFiles]) else { return [] }
        var found: [(Date, URL)] = []
        for folder in folders {
            guard let session = readSession(folder) else {
                try? manager.removeItem(at: folder)
                continue
            }
            found.append((session.started, folder))
        }
        return found.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// Counts a recovery try and returns how many there have been, so a
    /// take that crashes the app while being saved can't do it forever.
    @discardableResult
    static func noteAttempt(in folder: URL) -> Int {
        let file = folder.appendingPathComponent(attemptsFile)
        let count = ((try? String(contentsOf: file, encoding: .utf8))
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0) + 1
        try? String(count).write(to: file, atomically: true, encoding: .utf8)
        return count
    }

    // MARK: - Writing

    /// Appends to a take's journal; safe from any thread. Each line is
    /// handed to the system as it is written, so it survives the app dying
    /// (only a power cut or kernel panic can lose the last moments).
    final class Writer: @unchecked Sendable {
        let folder: URL
        private let lock = NSLock()
        private var frames: FileHandle?
        private var notes: FileHandle?
        private var lastProgress = -1.0
        private let encoder = JSONEncoder()

        init(folder: URL, session: Session) throws {
            self.folder = folder
            let data = try ExplainJournal.datedEncoder.encode(session)
            try data.write(to: folder.appendingPathComponent(sessionFile), options: .atomic)
            frames = try Self.openForAppending(folder.appendingPathComponent(framesFile))
            notes = try Self.openForAppending(folder.appendingPathComponent(notesFile))
        }

        private static func openForAppending(_ url: URL) throws -> FileHandle {
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            return handle
        }

        func frame(_ frame: ExplainSupport.Frame, file: URL, scale: CGFloat) {
            let line = FrameLine(file: file.lastPathComponent, time: frame.time,
                                 x: frame.pointer.map { Double($0.x) }, y: frame.pointer.map { Double($0.y) },
                                 click: frame.isClick, drawing: frame.isDrawing,
                                 inkCleared: frame.inkCleared ? true : nil,
                                 selectingSince: frame.selecting?.since,
                                 fromX: frame.selecting.map { Double($0.from.x) },
                                 fromY: frame.selecting.map { Double($0.from.y) }, scale: Double(scale),
                                 signature: Data(frame.signature).base64EncodedString())
            append(line, to: \.frames)
        }

        func place(_ change: ExplainSupport.PlaceChange) {
            append(NoteLine(kind: "place", time: change.time, app: change.place.app,
                            window: change.place.window, url: change.place.url), to: \.notes)
        }

        func click(_ target: ExplainSupport.ClickTarget) {
            append(NoteLine(kind: "click", time: target.time, app: target.app,
                            description: target.description), to: \.notes)
        }

        func selection(_ selection: ExplainSupport.Selection) {
            append(NoteLine(kind: "selection", time: selection.time, description: selection.text), to: \.notes)
        }

        func color(_ pick: ExplainSupport.ColorPick) {
            append(NoteLine(kind: "color", time: pick.time, app: pick.app,
                            description: pick.copied, hex: pick.hex), to: \.notes)
        }

        func note(_ note: ExplainSupport.AppNote) {
            append(NoteLine(kind: "app", time: note.time, app: note.app, description: note.text), to: \.notes)
        }

        func pause(at time: Double) {
            append(NoteLine(kind: "pause", time: time), to: \.notes)
        }

        func resume(at time: Double, pausedFor duration: Double) {
            append(NoteLine(kind: "resume", time: time, duration: duration), to: \.notes)
        }

        /// How long the take has run; written at most once a second.
        func progress(_ duration: Double, force: Bool = false) {
            lock.lock()
            defer { lock.unlock() }
            guard force || duration - lastProgress >= 1 else { return }
            lastProgress = duration
            guard let data = try? ExplainJournal.datedEncoder.encode(Progress(duration: duration)) else { return }
            try? data.write(to: folder.appendingPathComponent(progressFile), options: .atomic)
        }

        func close() {
            lock.lock()
            defer { lock.unlock() }
            try? frames?.close()
            try? notes?.close()
            frames = nil
            notes = nil
        }

        private func append<Line: Encodable>(_ line: Line, to handle: ReferenceWritableKeyPath<Writer, FileHandle?>) {
            lock.lock()
            defer { lock.unlock() }
            guard let file = self[keyPath: handle], var data = try? encoder.encode(line) else { return }
            data.append(0x0A)
            try? file.write(contentsOf: data)
        }
    }

    // MARK: - Reading

    static func readSession(_ folder: URL) -> Session? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(sessionFile)) else { return nil }
        return try? ExplainJournal.datedDecoder.decode(Session.self, from: data)
    }

    /// Reads back what a take left behind. A line cut off by the crash and
    /// frames whose picture never reached the disk are skipped.
    static func load(_ folder: URL) -> Take? {
        guard let session = readSession(folder) else { return nil }
        let decoder = JSONDecoder()
        let manager = FileManager.default

        var frames: [LoggedFrame] = []
        for line in lines(of: folder.appendingPathComponent(framesFile)) {
            guard let logged = try? decoder.decode(FrameLine.self, from: line) else { continue }
            let file = folder.appendingPathComponent(logged.file)
            guard manager.fileExists(atPath: file.path) else { continue }
            let pointer = logged.x.flatMap { x in logged.y.map { CGPoint(x: x, y: $0) } }
            let selecting = logged.selectingSince.map {
                ExplainSupport.Frame.Selecting(since: $0, from: CGPoint(x: logged.fromX ?? 0, y: logged.fromY ?? 0))
            }
            let frame = ExplainSupport.Frame(time: logged.time, pointer: pointer, isClick: logged.click,
                                             signature: Data(base64Encoded: logged.signature).map { [UInt8]($0) } ?? [],
                                             isDrawing: logged.drawing,
                                             inkCleared: logged.inkCleared ?? false,
                                             selecting: selecting)
            frames.append(LoggedFrame(frame: frame, file: file, scale: CGFloat(logged.scale)))
        }
        frames.sort { $0.frame.time < $1.frame.time }

        var places: [ExplainSupport.PlaceChange] = []
        var clicks: [ExplainSupport.ClickTarget] = []
        var selections: [ExplainSupport.Selection] = []
        var colors: [ExplainSupport.ColorPick] = []
        var appNotes: [ExplainSupport.AppNote] = []
        var pauses: [ExplainSupport.PauseEvent] = []
        for line in lines(of: folder.appendingPathComponent(notesFile)) {
            guard let note = try? decoder.decode(NoteLine.self, from: line) else { continue }
            if note.kind == "place", let app = note.app {
                places.append(.init(time: note.time, place: .init(app: app, window: note.window, url: note.url)))
            } else if note.kind == "click", let description = note.description {
                clicks.append(.init(time: note.time, description: description, app: note.app))
            } else if note.kind == "selection", let text = note.description {
                selections.append(.init(time: note.time, text: text))
            } else if note.kind == "color", let hex = note.hex {
                colors.append(.init(time: note.time, hex: hex, copied: note.description, app: note.app))
            } else if note.kind == "app", let app = note.app, let text = note.description {
                appNotes.append(.init(time: note.time, app: app, text: text))
            } else if note.kind == "pause" {
                pauses.append(.init(time: note.time, duration: nil))
            } else if note.kind == "resume" {
                if let last = pauses.indices.last, pauses[last].duration == nil {
                    pauses[last].duration = note.duration
                } else {
                    pauses.append(.init(time: note.time, duration: note.duration))
                }
            }
        }

        var duration = 0.0
        if let data = try? Data(contentsOf: folder.appendingPathComponent(progressFile)),
           let progress = try? ExplainJournal.datedDecoder.decode(Progress.self, from: data) {
            duration = progress.duration
        }
        let lastNoted = max(frames.last?.frame.time ?? 0, places.map(\.time).max() ?? 0,
                            clicks.map(\.time).max() ?? 0, colors.map(\.time).max() ?? 0,
                            appNotes.map(\.time).max() ?? 0, pauses.map(\.time).max() ?? 0)
        duration = max(duration, lastNoted)

        var voice: URL?
        if let name = session.voice {
            let url = folder.appendingPathComponent(name)
            if manager.fileExists(atPath: url.path) {
                if url.pathExtension.lowercased() == "caf" { repairCAF(at: url) }
                voice = url
            }
        }
        return Take(folder: folder, session: session, frames: frames, places: places,
                    clicks: clicks, selections: selections, colors: colors, notes: appNotes, pauses: pauses,
                    duration: duration, voice: voice)
    }

    private static func lines(of file: URL) -> [Data] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return data.split(separator: 0x0A, omittingEmptySubsequences: true).map { Data($0) }
    }

    // MARK: - Voice

    /// Makes a CAF file that was still being written when the app died
    /// readable: its audio chunk is set to run to the end of the file (the
    /// size CAF allows for a chunk of unknown length) and a half-written
    /// last sample is cut off. Returns false if it isn't a CAF file.
    @discardableResult
    static func repairCAF(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forUpdating: url) else { return false }
        defer { try? handle.close() }
        guard let length = try? handle.seekToEnd(), length >= 8 else { return false }
        func read(_ offset: UInt64, _ count: Int) -> Data? {
            guard (try? handle.seek(toOffset: offset)) != nil,
                  let data = try? handle.read(upToCount: count), data.count == count else { return nil }
            return data
        }
        guard read(0, 4) == Data("caff".utf8) else { return false }
        var offset: UInt64 = 8
        var bytesPerPacket: UInt64 = 0
        while offset + 12 <= length {
            guard let header = read(offset, 12) else { return false }
            let type = String(decoding: header.prefix(4), as: UTF8.self)
            let size = header.dropFirst(4).reduce(Int64(0)) { $0 << 8 | Int64($1) }
            let body = offset + 12
            if type == "desc", let desc = read(body, 32) {
                // mBytesPerPacket, big-endian, after the sample rate, format id and flags.
                bytesPerPacket = UInt64(desc[desc.startIndex + 16..<desc.startIndex + 20].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            }
            if type == "data" {
                if size >= 0, body + UInt64(size) <= length {
                    let end = body + UInt64(size)
                    // Closed properly: the chunk ends the file, or another chunk follows it.
                    if end == length, size > 4 { return true }
                    if end < length, let next = read(end, 4),
                       next.allSatisfy({ (0x20...0x7E).contains($0) }) { return true }
                }
                // Edit count (4 bytes), then whole samples to the end.
                if bytesPerPacket > 0, length > body + 4 {
                    let audio = length - body - 4
                    let whole = audio - audio % bytesPerPacket
                    if whole != audio { try? handle.truncate(atOffset: body + 4 + whole) }
                }
                guard (try? handle.seek(toOffset: offset + 4)) != nil else { return false }
                try? handle.write(contentsOf: Data(repeating: 0xFF, count: 8))
                return true
            }
            guard size >= 0 else { return false }
            offset = body + UInt64(size)
        }
        return false
    }

    /// Dates as seconds since 1970, so the journal reads the same everywhere.
    static var datedEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    static var datedDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
