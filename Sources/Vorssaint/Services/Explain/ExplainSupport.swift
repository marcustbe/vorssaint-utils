// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import CoreAudio
import CoreGraphics
import Foundation

/// The pure half of Explain recording: which frames to keep, how speech is
/// cut into sentences, and the Markdown that gets pasted. Kept apart from the
/// capture code so the tests can call it directly.
enum ExplainSupport {

    /// Where the recording bar goes on another screen: the same share of the
    /// way across, the same distance from the bottom, always whole on screen.
    static func barOrigin(bar: CGRect, from: CGRect, to: CGRect) -> CGPoint {
        let share = from.width > 0 ? (bar.midX - from.minX) / from.width : 0.5
        let x = to.minX + share * to.width - bar.width / 2
        let y = to.minY + (bar.minY - from.minY)
        return CGPoint(x: min(max(x, to.minX), max(to.minX, to.maxX - bar.width)).rounded(),
                       y: min(max(y, to.minY), max(to.minY, to.maxY - bar.height)).rounded())
    }

    /// How many samples at the start of a buffer were heard before
    /// `silentUntil`, for a buffer that ends at `end` (both uptime).
    static func silentSamples(count: Int, rate: Double, endingAt end: TimeInterval, silentUntil: TimeInterval) -> Int {
        let seconds = silentUntil - (end - Double(count) / rate)
        guard seconds > 0 else { return 0 }
        return seconds * rate >= Double(count) ? count : Int((seconds * rate).rounded(.up))
    }

    // MARK: - New chat in Ghost

    struct ChatProject: Codable, Equatable {
        var id: String
        var title: String
        /// The project's folder; missing in lists saved before 2026-12-28.
        var workspaceRoot: String?

        /// Ghost's own place for chats without a project.
        var isNoProject: Bool { title == "No project" || workspaceRoot?.hasSuffix("/.t3/scratch") == true }
    }

    /// A chat being worked on in Ghost (`t3 thread active --json`).
    struct OpenChat: Codable, Equatable {
        struct Message: Codable, Equatable {
            var role: String
            var text: String
        }
        var threadId: String
        var projectId: String
        var title: String
        var status: String
        /// It waits for his answer to a question; a recording isn't that.
        var waitingForInput: Bool
        var messages: [Message]
    }

    enum Destination: Equatable {
        case chat(OpenChat)
        case project(ChatProject)
    }

    /// A recording's text without the reading help at the top (it names all
    /// his apps, which would sway the sorting), the pictures and their marks.
    static func content(of markdown: String) -> String {
        markdown.split(separator: "\n")
            .drop { line in !["In: ", "[", "(", "![", "Clicked", "Highlighted: ", "Pointer near: ", "Explain: "].contains { line.hasPrefix($0) } }
            .filter { !$0.hasPrefix("![") }.joined(separator: "\n")
            .replacingOccurrences(of: #" ?\{[0-9]+\}"#, with: "", options: .regularExpression)
    }

    /// The names in `t3 thread list --json`, newest first, each once.
    static func recentTitles(json: Data, limit: Int = 30) -> [String] {
        struct Chat: Decodable { var title: String }
        var seen = Set<String>()
        let names = ((try? JSONDecoder().decode([Chat].self, from: json)) ?? []).map { String($0.title.prefix(80)) }
        return Array(names.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(limit))
    }

    /// Asks a model where a recording belongs: in an open chat that is
    /// already on it, else in which project, and what a new chat about it is
    /// called. `about` describes a project: what is in its folder and what was
    /// worked on lately.
    static func routingPrompt(markdown: String, projects: [(project: ChatProject, about: String)],
                              chats: [OpenChat], titleRules: String) -> String {
        let recording = content(of: markdown)
        let chatTexts = chats.enumerated().map { index, chat in
            let project = projects.first { $0.project.id == chat.projectId }?.project.title ?? "another project"
            let state = chat.status == "completed" ? "finished its turn" : "working now"
            // How it began, then where it is now.
            let first = chat.messages.firstIndex { $0.role == "user" }
            let rest = chat.messages.indices.filter { $0 != first }.suffix(7)
            let lines = (first.map { [$0] } ?? []) + rest
            return "## Chat \(index + 1), in \(project), \(state)\nTitle: \(chat.title)\n" + lines.map {
                let message = chat.messages[$0]
                let text = message.text.replacingOccurrences(of: "\n", with: " ").prefix(500)
                return (message.role == "user" ? "He asked: " : "The agent: ") + text
            }.joined(separator: "\n")
        }
        let answers = chats.indices.map { "Chat \($0 + 1)" } + projects.map(\.project.title) + ["Unsure"]
        let chatRule = chats.isEmpty ? "" : """
        First: is one of the open chats already on this? It is when the recording continues, corrects or adds to the \
        very feature, video, page or document that chat is making, so its agent would have to change the same thing. \
        Being about the same app or client is not enough, and neither is that the chat was on screen. A wrong message \
        disturbs running work, so when in doubt it is not. If it is, answer with that chat.

        Otherwise:\u{20}
        """
        return """
        <projects>
        \(projects.map { "## \($0.project.title)\n\($0.about)" }.joined(separator: "\n\n"))
        </projects>

        <open_chats>
        \(chatTexts.joined(separator: "\n\n"))
        </open_chats>

        <recording>
        \(recording.prefix(6000))
        </recording>

        \(chatRule)Which project does the work he asks for belong in? Judge by what has to be changed, mostly from his \
        words. Speech-to-text garbles names (Ghost, Vorssaint, Explain, Intent, Timeline). Apps, windows and pages in \
        front are only hints: he often has an unrelated page or chat open. A bug or a change to how an app, extension \
        or website of his looks or works belongs with its code, also when he points at it inside another project's \
        content. So does a complaint about how something on an ordinary website behaves: he has his own browser \
        extensions that change those sites. Work on the content itself (a video or its edit, a script, what a board \
        says or shows, a thumbnail, a client) belongs with that content. If his words don't say what to work on, use \
        the chat or page he is looking at. Answer Unsure only when neither tells you.

        Answer in two lines and nothing else.
        Line 1, exactly one of: \(answers.joined(separator: " | ")). A folder is not a project: answer with the \
        project it is in.
        Line 2, always: a title for a chat about this recording, in the language he speaks, without emoji or quotes. \
        Name what the work is about, with garbled names corrected, never his first words. \(titleRules)
        """
    }

    /// The chat or project the model named, nil when it wasn't sure or said
    /// something else.
    static func destination(answer: String, projects: [ChatProject], chats: [OpenChat]) -> Destination? {
        let line = answer.split(separator: "\n").first.map(String.init) ?? ""
        let name = line.trimmingCharacters(in: CharacterSet(charactersIn: " \n\t.*\"“”")).lowercased()
        if let project = projects.first(where: { $0.title.lowercased() == name }) { return .project(project) }
        guard name.hasPrefix("chat "), let number = Int(name.dropFirst(5)), chats.indices.contains(number - 1) else {
            return nil
        }
        return .chat(chats[number - 1])
    }

    /// The title on the answer's second line, nil if there is none.
    static func title(answer: String) -> String? {
        let lines = answer.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard lines.count == 2 else { return nil }
        var title = lines[1]
        if title.lowercased().hasPrefix("title:") { title = String(title.dropFirst(6)) }
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: " .*#\"“”"))
        return title.isEmpty || title.count > 80 ? nil : title
    }

    /// A line such as "[0:03] Make it blue".
    static func hasSpeech(_ markdown: String) -> Bool {
        markdown.split(separator: "\n").contains { $0.range(of: #"^\[[0-9:]+\] \S"#, options: .regularExpression) != nil }
    }

    /// Without a title from Claude: the first thing said that is more than a
    /// word or two, since the attached file's name says nothing.
    static func chatTitle(markdown: String, fallback: String) -> String {
        for line in markdown.split(separator: "\n") {
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]"),
                  line[line.index(after: line.startIndex)..<close].allSatisfy({ $0.isNumber || $0 == ":" }) else { continue }
            let words = line[line.index(after: close)...].split(separator: " ").filter { !$0.hasPrefix("{") }
            guard words.count >= 4 else { continue }
            var title = ""
            for word in words {
                guard title.count + word.count < 60 else { return title + "…" }
                title += (title.isEmpty ? "" : " ") + word
            }
            return title
        }
        return fallback
    }

    /// `t3`'s words for a Ghost that is closed or still starting.
    static func isGhostNotRunning(_ message: String) -> Bool {
        message.contains("No running Ghost server") || message.contains("Could not reach the Ghost server")
    }

    /// What went wrong, short enough for a notification.
    static func ghostError(_ message: String) -> String {
        // The tool's own complaint about a command or option it doesn't know.
        if message.contains("ERRORS") || message.localizedCaseInsensitiveContains("unrecognized") {
            return "This version of Ghost can’t take recordings yet."
        }
        let line = message.split(separator: "\n").last.map(String.init) ?? ""
        return line.isEmpty ? "Ghost refused it." : String(line.prefix(200))
    }

    /// A picture taken while recording, before it is chosen or marked.
    struct Frame: Equatable {
        /// Seconds since the recording started.
        var time: Double
        /// Where the pointer was, in the picture's own pixels (top-left
        /// origin). Nil when it sat on another display.
        var pointer: CGPoint?
        var isClick: Bool
        /// A tiny greyscale thumbnail (`signatureSize`), to tell whether the
        /// screen changed between two frames without decoding either.
        var signature: [UInt8]
        /// Taken just after a pen stroke, so the drawing is in it.
        var isDrawing = false
        /// Lines were cleared since the drawing before this one, so it doesn't show them.
        var inkCleared = false

        /// Taken just after a drag or a double click, which may have selected text.
        var selecting: Selecting?
        /// The text that turned out to be selected, read after the recording.
        var highlight: String?
        /// The line of text at the pointer, read off the picture.
        var nearby: String?

        struct Selecting: Equatable {
            /// When the mouse went down for it.
            var since: Double
            /// Where, in the picture's own pixels.
            var from: CGPoint
        }

        var isHighlight: Bool { highlight != nil }
        /// Clicks, drawings and highlights are always kept.
        var isMarked: Bool { isClick || isDrawing || isHighlight }
    }

    /// One spoken sentence.
    struct Segment: Equatable {
        var start: Double
        var end: Double
        var text: String
        /// Its words with their times, to place a picture at the word it goes with.
        var words: [Word] = []
    }

    /// A word with its place in the audio, as the transcriber gives it.
    struct Word: Equatable {
        var start: Double
        var end: Double
        var text: String
    }

    /// Which app, window and web page were in front.
    struct Place: Equatable {
        var app: String
        var window: String?
        /// Only for browsers.
        var url: String?
    }

    /// The front app, window or page changed to `place` at `time`.
    struct PlaceChange: Equatable {
        var time: Double
        var place: Place
    }

    /// What a click landed on, as the app describes it through Accessibility.
    struct ClickTarget: Equatable {
        var time: Double
        /// "button “Send”", "link “Pricing” (https://…)".
        var description: String
        /// The app that owns what was clicked.
        var app: String?
    }

    /// Text that was selected with the mouse, as the app reports it.
    struct Selection: Equatable {
        var time: Double
        var text: String
    }

    /// A color picked with Vorssaint's color picker while recording.
    struct ColorPick: Equatable {
        var time: Double
        /// "#E4FF8B".
        var hex: String
        /// What the picker copied, when its format isn't plain hex ("rgb(…)").
        var copied: String?
        /// The app whose window was under the pointer.
        var app: String?
    }

    /// A line another app added at this moment (Timeline: which video and
    /// playhead time was on screen), sent over `ExplainBridge`.
    struct AppNote: Equatable {
        var time: Double
        /// "Timeline".
        var app: String
        var text: String
    }

    /// A moment where Explain recording itself was paused (and optionally resumed).
    struct PauseEvent: Equatable {
        /// Recording time when it paused (paused wall-clock time is skipped).
        var time: Double
        /// Wall-clock seconds it stayed paused before resuming; nil if stopped while paused.
        var duration: Double?
    }

    /// What the Markdown is made of, in order.
    enum Entry: Equatable {
        case speech(Segment)
        case frame(index: Int)
        case place(PlaceChange)
        case color(ColorPick)
        case note(AppNote)
        case pause(PauseEvent)
        /// A click whose picture isn't listed.
        case click(ClickTarget)
    }

    /// The loupe of the system color picker, as a click names it.
    static let colorSamplerApp = "ColorSampler"

    /// Fine enough to notice a page of text scrolling: at 16 × 9 a scrolled
    /// Google Doc differed by 2–3, no more than a menu opening.
    static let signatureSize = (width: 48, height: 27)
    /// Mean difference (0–255) above which two frames show different screens.
    /// A scrolled document gives 5–6.5, a pointer or caret moving under 2.5.
    static let changeThreshold = 4.0
    /// A pointer that moved less than this (pixels) still points at the same thing.
    static let samePointerDistance: CGFloat = 60
    /// Pictures listed in the text. Agents open two to seven of them, however
    /// many there are, so only the telling ones are listed; the others are
    /// saved in `more/`.
    static let maximumFrames = 40
    /// Other pictures saved in `more/` at most.
    static let maximumExtraFrames = 80
    /// In `more/`, a pointer that only moved earns a frame this long after the last one.
    static let pointerFrameSpacing = 0.5
    /// A pointer that stays put this long is pointing, not passing by.
    static let pointerRest = 0.6
    /// Rests and moving screens (video, scrolling) get a picture this far apart at most.
    static let quietSpacing = 2.5
    /// Pen lines stay on screen for 3 s (unless letting go of Shift clears them, `inkCleared`), so the last stroke's frame shows the ones just before it.
    static let strokeStays = 2.5

    // MARK: - Speech

    /// Words joined into sentences, each with the time its first word starts
    /// and its last word ends. A sentence also ends at a pause of over a
    /// second and a half, since dictation drops full stops.
    static func sentences(from words: [Word]) -> [Segment] {
        var segments: [Segment] = []
        var current: [Word] = []

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            let text = current.map(\.text).joined()
                .replacingOccurrences(of: "  ", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                segments.append(Segment(start: first.start, end: last.end, text: text, words: current))
            }
            current.removeAll()
        }

        for word in words {
            if let last = current.last, word.start - last.end > 1.5 { flush() }
            current.append(word)
            let trimmed = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let end = trimmed.last, ".?!".contains(end) { flush() }
        }
        flush()
        return segments
    }

    // MARK: - Frames

    static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        var total = 0
        for index in a.indices { total += abs(Int(a[index]) - Int(b[index])) }
        return Double(total) / Double(a.count)
    }

    /// True when `frame` adds nothing to `kept`: the same screen with the
    /// pointer in about the same place, and not a click.
    static func repeats(_ frame: Frame, of kept: Frame) -> Bool {
        guard !frame.isMarked else { return false }
        guard difference(frame.signature, kept.signature) <= changeThreshold else { return false }
        switch (frame.pointer, kept.pointer) {
        case let (a?, b?): return hypot(a.x - b.x, a.y - b.y) < samePointerDistance
        case (nil, nil): return true
        default: return false
        }
    }

    /// True when `frame` shows something `last` doesn't: a click, a new
    /// screen, or the pointer somewhere else a moment later.
    static func adds(_ frame: Frame, after last: Frame) -> Bool {
        guard !repeats(frame, of: last) else { return false }
        if frame.isMarked || difference(frame.signature, last.signature) > changeThreshold { return true }
        return frame.time - last.time >= pointerFrameSpacing
    }

    private static func sameSpot(_ a: Frame, _ b: Frame) -> Bool {
        switch (a.pointer, b.pointer) {
        case let (a?, b?): return hypot(a.x - b.x, a.y - b.y) < samePointerDistance
        case (nil, nil): return true
        default: return false
        }
    }

    private static func sameScreen(_ a: Frame, _ b: Frame) -> Bool {
        difference(a.signature, b.signature) <= changeThreshold
    }

    /// "this", "here": said while pointing at something.
    static func isPointingWord(_ word: String, language: ExplainLanguage = .english) -> Bool {
        let plain = word.lowercased().trimmingCharacters(in: CharacterSet.letters.inverted)
        switch language {
        case .english: return ["this", "here", "these", "those"].contains(plain)
        case .danish: return ["her", "denne", "dette", "disse", "herover", "hernede", "heroppe"].contains(plain)
        }
    }

    /// The pictures worth listing, by index: drawings, clicks, the moment he
    /// says "this" or "here", each new screen once it stands still, and where
    /// the pointer rests. A pointer passing by isn't one.
    static func telling(_ frames: [Frame], segments: [Segment], language: ExplainLanguage = .english) -> [Int] {
        guard !frames.isEmpty else { return [] }
        var chosen = Set<Int>()
        for index in frames.indices.reversed() where frames[index].isMarked {
            let frame = frames[index]
            // The last of a few quick strokes shows them all; the last of a
            // double click is enough. From the end, so a stroke is only left
            // out when a listed picture still shows it.
            let covered = chosen.map { frames[$0] }.contains { later in
                // The clicks and drag that selected text show less than the picture after them.
                if later.isHighlight, !frame.isDrawing, let since = later.selecting?.since,
                   frame.time >= since - 0.1 { return true }
                guard later.time - frame.time <= strokeStays, sameScreen(frame, later) else { return false }
                if frame.isHighlight { return false }
                if frame.isDrawing {
                    return later.isDrawing && !frames[(index + 1)...].contains {
                        $0.inkCleared && $0.time <= later.time
                    }
                }
                return later.isClick && later.time - frame.time <= 1 && sameSpot(frame, later)
            }
            if !covered { chosen.insert(index) }
        }
        for word in segments.flatMap(\.words) where isPointingWord(word.text, language: language) {
            // Said a moment after the pointer arrives, so the end of the word.
            guard let index = frames.indices.min(by: {
                abs(frames[$0].time - word.end) < abs(frames[$1].time - word.end)
            }), abs(frames[index].time - word.end) <= 2.2 else { continue }
            let near = chosen.contains { abs(frames[$0].time - frames[index].time) <= 1.5 && sameScreen(frames[$0], frames[index])
                && (frames[$0].isDrawing || sameSpot(frames[$0], frames[index])) }
            if !near { chosen.insert(index) }
        }

        // New screens and rests, compared with the picture listed before them.
        var last: Int?
        for index in frames.indices {
            if chosen.contains(index) { last = index; continue }
            let frame = frames[index]
            guard let previous = last else {
                // The first screen, unless a marked picture of it comes right after.
                if chosen.contains(where: { frames[$0].time - frame.time <= strokeStays && sameScreen(frames[$0], frame) }) {
                    continue
                }
                chosen.insert(index)
                last = index
                continue
            }
            let next = index + 1 < frames.count ? frames[index + 1] : nil
            let waited = frame.time - frames[previous].time >= quietSpacing
            if !sameScreen(frame, frames[previous]) {
                guard waited || next.map({ sameScreen(frame, $0) }) ?? true else { continue }
            } else {
                guard waited, !sameSpot(frame, frames[previous]) else { continue }
                // Nothing is stored while nothing moves, so the next frame's time tells how long it stayed.
                let left = frames[(index + 1)...].first { !sameSpot($0, frame) }
                guard (left?.time ?? .infinity) - frame.time >= pointerRest else { continue }
            }
            // One is coming up that shows the same.
            if let coming = frames[(index + 1)...].prefix(while: { $0.time - frame.time <= 0.5 }).indices
                .first(where: { chosen.contains($0) }), sameScreen(frames[coming], frame) { continue }
            chosen.insert(index)
            last = index
        }

        var kept: [Int] = []
        for index in chosen.sorted() {
            if let before = kept.last, repeats(frames[index], of: frames[before]) { continue }
            kept.append(index)
        }
        return thinned(kept, to: maximumFrames, frames: frames)
    }

    /// The sentences with their pictures: each picture after the sentence
    /// being said (or said last) when it was taken.
    static func entries(frames: [Frame], segments: [Segment], language: ExplainLanguage = .english) -> [Entry] {
        var ordered = segments.map { (order: $0.start, entry: Entry.speech($0)) }
        for index in telling(frames, segments: segments, language: language) {
            let time = frames[index].time
            let said = segments.last { $0.start - 0.3 <= time }
            ordered.append((max(time, (said?.start ?? 0) + 0.0001 + time / 100_000), .frame(index: index)))
        }
        return ordered.sorted { $0.order < $1.order }.map(\.entry)
    }

    /// What else was on screen, for `more/`: every new screen and pointer
    /// move that isn't listed.
    static func extraFrames(_ frames: [Frame], listed: Set<Int>) -> [Int] {
        var last: Frame?
        var extra: [Int] = []
        for (index, frame) in frames.enumerated() {
            if listed.contains(index) { last = frame; continue }
            if let last, !adds(frame, after: last) { continue }
            extra.append(index)
            last = frame
        }
        return thinned(extra, to: maximumExtraFrames, frames: frames)
    }

    /// Thins evenly past `limit`: the quiet pictures go first, then clicks.
    /// Drawings and highlights always stay.
    private static func thinned(_ indices: [Int], to limit: Int, frames: [Frame]) -> [Int] {
        guard indices.count > limit else { return indices }
        var kept = indices.filter { frames[$0].isDrawing || frames[$0].isHighlight }
        for group in [indices.filter { frames[$0].isClick && !frames[$0].isDrawing && !frames[$0].isHighlight },
                      indices.filter { !frames[$0].isMarked }] where !group.isEmpty {
            let room = min(max(0, limit - kept.count), group.count)
            let step = Double(group.count) / Double(max(room, 1))
            kept += (0..<room).map { group[Int(Double($0) * step)] }
        }
        return kept.sorted()
    }

    /// What was clicked, as a line of its own, where the click's picture
    /// isn't listed. Names once what a double click hit.
    static func withClicks(_ entries: [Entry], frames: [Frame], clicks: [ClickTarget]) -> [Entry] {
        let named = entries.compactMap { entry -> ClickTarget? in
            guard case .frame(let index) = entry else { return nil }
            return clickTarget(for: frames[index], in: clicks)
        }
        var result = entries
        var last: ClickTarget?
        for click in clicks.sorted(by: { $0.time < $1.time }) where click.app != colorSamplerApp {
            func same(_ other: ClickTarget) -> Bool {
                abs(other.time - click.time) <= 1 && other.description == click.description
            }
            guard !named.contains(where: { $0 == click || same($0) }), last.map(same) != true else { continue }
            last = click
            let before = result.lastIndex { (time(of: $0, frames: frames) ?? .infinity) <= click.time + 0.05 }
            result.insert(.click(click), at: before.map { $0 + 1 } ?? 0)
        }
        return result
    }

    /// The sentence with "{3}" after the word being said when picture 3 was taken.
    static func anchored(_ segment: Segment, pictures: [(number: Int, time: Double)]) -> String {
        guard !segment.words.isEmpty, !pictures.isEmpty else { return segment.text }
        var pieces = segment.words.map(\.text)
        for picture in pictures {
            // After the whole sentence it needs no mark: it is listed right below.
            guard picture.time < segment.end + 0.3 else { continue }
            let at = segment.words.lastIndex { $0.start <= picture.time } ?? 0
            pieces[at] += " {\(picture.number)}"
        }
        return pieces.joined().replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Window titles without the browser's own additions, addresses filled
    /// in where the first look came too early, and no change that isn't one.
    static func tidied(_ places: [PlaceChange]) -> [PlaceChange] {
        var result = places.sorted { $0.time < $1.time }
        for index in result.indices {
            guard var window = result[index].place.window else { continue }
            let app = result[index].place.app
            for dash in [" - ", " – ", " — "] where window.hasSuffix(dash + app) {
                window = String(window.dropLast(dash.count + app.count))
            }
            if let memory = window.range(of: #"\s[–-]\s(Højt hukommelsesforbrug|High memory usage).*$"#, options: .regularExpression) {
                window.removeSubrange(memory)
            }
            result[index].place.window = window
        }
        for index in result.indices where result[index].place.url == nil {
            let place = result[index].place
            let known = result.compactMap {
                $0.place.app == place.app && $0.place.window == place.window ? $0.place.url : nil
            }
            // Two documents can share a title: then neither address is a safe guess.
            guard Set(known.map(document)).count == 1 else { continue }
            result[index].place.url = known.first
        }
        var kept: [PlaceChange] = []
        for change in result where change.place != kept.last?.place { kept.append(change) }
        return kept
    }

    /// An address without the spot in the page, which Google Docs keeps changing.
    private static func document(_ url: String) -> String {
        let page = url.prefix { $0 != "#" }
        return String(page.contains("//docs.google.com/") ? page.prefix { $0 != "?" } : page)
    }

    // MARK: - Highlights

    /// Text on one line, without the invisible characters editors put in
    /// empty fields; a long text keeps its start and end. Nil when nothing is left.
    static func selectedText(_ text: String) -> String? {
        let visible = text.unicodeScalars.filter { !["\u{200B}", "\u{200C}", "\u{200D}", "\u{FEFF}", "\u{FFFC}"].contains($0) }
        let flat = String(String.UnicodeScalarView(visible)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard flat.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        return flat.count > 600 ? flat.prefix(400) + " […] " + flat.suffix(180) : flat
    }

    /// The selection an app reported when `frame` was taken.
    static func selection(for frame: Frame, in selections: [Selection]) -> String? {
        guard frame.selecting != nil else { return nil }
        return selections.filter { abs($0.time - frame.time) <= 0.35 }
            .min { abs($0.time - frame.time) < abs($1.time - frame.time) }?.text
    }

    /// Notes which text each frame shows highlighted. The same text again is
    /// an old selection seen during another drag, not a new one, unless it is
    /// the end of the same double or triple click.
    static func withHighlights(_ frames: [Frame], texts: [Int: String]) -> [Frame] {
        var result = frames
        var last: Int?
        for index in frames.indices {
            guard let text = texts[index], let selecting = frames[index].selecting else { continue }
            if let last, result[last].highlight == text, selecting.since > result[last].time { continue }
            result[index].highlight = text
            last = index
        }
        return result
    }

    /// The clicks that weren't just part of selecting text.
    static func clicks(_ clicks: [ClickTarget], outsideHighlightsIn frames: [Frame]) -> [ClickTarget] {
        let spans = frames.compactMap { frame in
            frame.isHighlight ? frame.selecting.map { $0.since - 0.1...max(frame.time, $0.since) } : nil
        }
        return clicks.filter { click in !spans.contains { $0.contains(click.time) } }
    }

    /// Whether the line of text at the pointer says more than is known: not
    /// for a click on something with a name, a drawing or a highlight.
    static func wantsNearby(_ frame: Frame, clicks: [ClickTarget]) -> Bool {
        guard frame.pointer != nil, !frame.isDrawing, !frame.isHighlight else { return false }
        guard let target = clickTarget(for: frame, in: clicks) else { return true }
        return target.app != colorSamplerApp && !target.description.contains("“")
    }

    // MARK: - Context

    /// Puts each change of app, window or page just before the first frame
    /// taken at or after it, so the line reads as a heading for what
    /// follows. The place at the start goes first. Changes with no frame
    /// between them collapse into the latest; the rest go at the end.
    static func withPlaces(_ entries: [Entry], frames: [Frame], places: [PlaceChange]) -> [Entry] {
        guard !places.isEmpty else { return entries }
        var pending = places.sorted { $0.time < $1.time }
        var result: [Entry] = []
        var lastPlace: Place?

        func emit(upTo time: Double) {
            var latest: PlaceChange?
            while let next = pending.first, next.time <= time + 0.1 {
                latest = next
                pending.removeFirst()
            }
            if let latest, latest.place != lastPlace {
                // A sentence said just before the change stays above it only
                // when it started before; otherwise the heading goes over it.
                var insertAt = result.endIndex
                while insertAt > result.startIndex, case .speech(let segment) = result[insertAt - 1],
                      segment.start >= latest.time {
                    insertAt -= 1
                }
                result.insert(.place(latest), at: insertAt)
                lastPlace = latest.place
            }
        }

        if let first = pending.first {
            result.append(.place(first))
            lastPlace = first.place
            pending.removeFirst()
        }
        for entry in entries {
            switch entry {
            case .frame(let index): emit(upTo: frames[index].time)
            // What he says next is about the new place, with or without a picture of it.
            case .speech(let segment): emit(upTo: segment.start - 0.5)
            default: break
            }
            result.append(entry)
        }
        emit(upTo: .infinity)
        return result
    }

    /// The click a frame shows, if one was read near that moment.
    static func clickTarget(for frame: Frame, in targets: [ClickTarget]) -> ClickTarget? {
        guard frame.isClick else { return nil }
        return targets
            .filter { abs($0.time - frame.time) <= 0.35 }
            .min { abs($0.time - frame.time) < abs($1.time - frame.time) }
    }

    static func placeLine(_ place: Place) -> String {
        var line = "In: \(place.app)"
        if let window = place.window, !window.isEmpty, window != place.app { line += " — “\(window)”" }
        if let url = place.url, !url.isEmpty { line += " — \(url)" }
        return line
    }

    /// Every web page that was in front, in the order first seen.
    static func visitedPages(_ places: [PlaceChange]) -> [String] {
        var seen = Set<String>()
        var pages: [String] = []
        for change in places.sorted(by: { $0.time < $1.time }) {
            guard let url = change.place.url, !url.isEmpty, seen.insert(url).inserted else { continue }
            pages.append(url)
        }
        return pages
    }

    // MARK: - Colors

    /// "#E4FF8B" from sRGB components (0–1).
    static func hex(red: Double, green: Double, blue: Double) -> String {
        func byte(_ value: Double) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    /// Puts each picked color right after the last thing that came before
    /// it (usually the frame of the click that picked it), so it reads next
    /// to what was being said.
    static func withColors(_ entries: [Entry], frames: [Frame], picks: [ColorPick]) -> [Entry] {
        var result = entries
        for pick in picks.sorted(by: { $0.time < $1.time }) {
            let before = result.lastIndex { (time(of: $0, frames: frames) ?? .infinity) <= pick.time + 0.05 }
            result.insert(.color(pick), at: before.map { $0 + 1 } ?? 0)
        }
        return result
    }

    /// Puts each app's note right after the last thing that came before it,
    /// like a picked color.
    static func withNotes(_ entries: [Entry], frames: [Frame], notes: [AppNote]) -> [Entry] {
        var result = entries
        for note in notes.sorted(by: { $0.time < $1.time }) {
            let before = result.lastIndex { (time(of: $0, frames: frames) ?? .infinity) <= note.time + 0.05 }
            result.insert(.note(note), at: before.map { $0 + 1 } ?? 0)
        }
        return result
    }

    /// Puts each Explain pause right where recording stopped and resumed:
    /// after everything before the pause, and before any sentence spoken after resuming.
    static func withPauses(_ entries: [Entry], frames: [Frame], pauses: [PauseEvent]) -> [Entry] {
        var result = entries
        for pause in pauses.sorted(by: { $0.time < $1.time }) {
            let before = result.lastIndex { entry in
                switch entry {
                case .speech(let segment):
                    return (segment.start + segment.end) / 2 < pause.time
                default:
                    return (time(of: entry, frames: frames) ?? .infinity) <= pause.time + 0.05
                }
            }
            result.insert(.pause(pause), at: before.map { $0 + 1 } ?? 0)
        }
        return result
    }

    private static func time(of entry: Entry, frames: [Frame]) -> Double? {
        switch entry {
        case .speech(let segment): return segment.start
        case .frame(let index): return frames[index].time
        case .place(let change): return change.time
        case .color(let pick): return pick.time
        case .note(let note): return note.time
        case .pause(let pause): return pause.time
        case .click(let click): return click.time
        }
    }

    static func pauseDuration(_ seconds: Double) -> String {
        let whole = max(1, Int(seconds.rounded()))
        if whole < 60 { return "\(whole)s" }
        let minutes = whole / 60
        let rest = whole % 60
        return rest == 0 ? "\(minutes)m" : "\(minutes)m \(rest)s"
    }

    static func pauseLine(_ pause: PauseEvent) -> String {
        guard let duration = pause.duration else { return "Explain: paused recording" }
        return "Explain: paused recording for \(pauseDuration(duration)), then resumed"
    }

    static func clickLine(_ target: ClickTarget, currentApp: String?) -> String {
        guard let app = target.app, app != currentApp else { return "Clicked: \(target.description)" }
        return "Clicked: \(target.description) — in \(app)"
    }

    static func colorLine(_ pick: ColorPick, currentApp: String?) -> String {
        var line = "Picked color: \(pick.hex)"
        if let copied = pick.copied, copied.caseInsensitiveCompare(pick.hex) != .orderedSame,
           copied.caseInsensitiveCompare(String(pick.hex.dropFirst())) != .orderedSame {
            line += " (copied as \(copied))"
        }
        if let app = pick.app, app != currentApp { line += " — in \(app)" }
        return line
    }

    // MARK: - Output

    // MARK: - Silent mic

    /// The bar warns once the mic has sent only silence for this long.
    static let silentMicWarningDelay: TimeInterval = 3

    /// AVAudioRecorder's peak meter: digital silence reads -120 dB or lower
    /// (-160 at worst); any real mic, even in a quiet room, sits far above.
    static func isAboveSilence(peakDecibels: Float) -> Bool { peakDecibels > -100 }

    static func silentMicWarning(_ mic: String?) -> String {
        "No sound is coming from \(mic.map { "“\($0)”" } ?? "the microphone")."
    }

    /// In the text when the mic sent only silence the whole take.
    static func silentMicNote(_ mic: String?) -> String {
        "(No sound came from the microphone\(mic.map { " (“\($0)”)" } ?? ""): the voice track is silent, "
            + "so nothing I said was recorded.)"
    }

    static func timestamp(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    /// `~/Pictures/Explain/2026-11-27_14.32.05`. No spaces, so the paths
    /// stay plain in Markdown and in a chat.
    static func folderName(for date: Date) -> String {
        folderFormatter.string(from: date)
    }

    /// `recording-2026-11-27_14.32.05.md`: the take's date and time, so the
    /// file says which recording it is once pasted or attached on its own.
    static func recordingFileName(folder: String) -> String {
        "recording-\(folder).md"
    }

    /// `more/0.07-3.jpg`: 0:07, the third extra picture.
    static func extraFileName(number: Int, time: Double) -> String {
        "\(timestamp(time).replacingOccurrences(of: ":", with: "."))-\(number).jpg"
    }

    static func frameFileName(index: Int, time: Double) -> String {
        let whole = max(0, Int(time.rounded(.down)))
        return String(format: "%02d-%d.%02d.jpg", index, whole / 60, whole % 60)
    }

    /// Written for the agent that gets the file.
    static let header = """
        Screen recording with my voice, %@ long. This is a message from me to you: what I say is what I want, and the \
        pictures show what I mean by it.

        How to read it:
        - Find everything I ask for in my words first; there is often more than one thing, and I may correct myself \
        later on.
        """
    static let picturesHeader = """
        - {3} in a sentence marks the word I was saying when picture 3 was taken. A red ring shows my pointer, a filled \
        ring a click.
        - Before you start, open the pictures labelled drawing, highlight, click or pointing that go with what I ask for. The \
        others only show what was on screen.
        - What is on screen can have nothing to do with what I'm saying. Then go by my words. Explain's own recording \
        bar (the pill at the bottom) is never in the pictures.
        """
    /// What Whisper is told to expect: that both languages are spoken, the
    /// names in Settings, the windows he had in front and the words he typed on
    /// the screen. It only reads the end of a long prompt, so what matters most
    /// comes last and the windows are kept short.
    static func speechPrompt(names: String, windows: [String], typed: [AppNote], language: ExplainLanguage) -> String {
        func flat(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        var titles: [String] = []
        for title in windows.reversed().map(flat) where (3...60).contains(title.count) && !titles.contains(title) {
            titles.append(title)
            if titles.count == 6 { break }
        }
        let lead = language == .danish
            ? "Jeg taler dansk med engelske ord ind imellem, som timeline, hook, review, cut."
            : "I speak English with Danish words in between, like på dansk, virksomhed, ikke, også."
        let named = names.split { $0 == "," || $0.isNewline }.map { flat(String($0)) }.filter { !$0.isEmpty }
        let written = typed.filter { $0.app == typedLabel }.suffix(12).map { $0.text.trimmingCharacters(in: ["“", "”"]) }
        return ([lead] + [titles.reversed(), named, written].filter { !$0.isEmpty }.map { $0.joined(separator: ", ") + "." })
            .joined(separator: " ")
    }

    /// Apple's speech model takes no word list (tried 2026-12-28 and 2026-12-29), and Whisper misses some too, so the reader gets it.
    static let namesHeader = """
        - Speech-to-text gets names wrong. My apps are Vorssaint (often “Versan”, “Versant”), its Explain, Ghost, \
        Intent, Timeline, Outlier, Aside and Capture; I also talk about Claude and Codex.
        """
    static let drawingHeader = "- Red lines are marks I drew on the screen to point at something."
    static let contextHeader = "- “In:” is the app, window and web page in front from then on; “Clicked:” is what I clicked, as the app reports it."
    static let highlightHeader = "- “Highlighted:” is text I selected with the mouse: usually exactly what I'm talking about. It can be read off the picture, so a letter may be wrong."
    static let nearbyHeader = "- “Clicked near:” and “Pointer near:” give the line of text at my pointer, read off the picture. A pointer can also just be resting there."
    static let colorHeader = "- “Picked color:” lines are colors I picked off the screen with a color picker at that moment."
    static let pauseHeader = "- “Explain: paused recording …” marks where I paused Explain itself (time and voice skipped that stretch)."

    /// The "app" of a note that holds words he typed on the screen.
    static let typedLabel = "Typed on the screen"
    static let typedHeader = "- “\(typedLabel):” is what I wrote on the screen myself with Explain's text tool (the red box in the picture). It is spelled the way I mean it, so trust it over the speech-to-text."

    static func typedNote(_ words: String, at time: Double) -> AppNote {
        AppNote(time: time, app: typedLabel, text: "“\(words.replacingOccurrences(of: "\n", with: " "))”")
    }

    /// " “Timeline:” lines are what Timeline noted at that moment." for the apps that added notes.
    static func notesHeader(apps: [String]) -> String {
        guard !apps.isEmpty else { return "" }
        let labels = apps.map { "“\($0):”" }
        let names = apps.count == 1 ? apps[0] : "those apps"
        return "- \(labels.joined(separator: " and ")) lines are what \(names) noted at that moment."
    }

    /// The text that is pasted: what was said, with the frames in between as
    /// Markdown pictures pointing at their files.
    static func markdown(entries: [Entry], frames: [Frame], duration: Double,
                         framePath: (Int) -> String, noSpeechNote: String?,
                         clicks: [ClickTarget] = [], places: [PlaceChange] = [],
                         morePictures: String? = nil, language: ExplainLanguage = .english) -> String {
        let hasContext = !clicks.isEmpty || !places.isEmpty
        let hasColors = entries.contains { if case .color = $0 { return true }; return false }
        let hasPauses = entries.contains { if case .pause = $0 { return true }; return false }
        let hasDrawing = entries.contains { entry in
            if case .frame(let index) = entry { return frames[index].isDrawing }
            return false
        }
        let listed = entries.compactMap { entry -> Frame? in
            if case .frame(let index) = entry { return frames[index] }
            return nil
        }
        var noteApps: [String] = []
        for entry in entries {
            if case .note(let note) = entry, note.app != typedLabel, !noteApps.contains(note.app) { noteApps.append(note.app) }
        }
        // Pictures are numbered as their files are.
        let shown = entries.compactMap { entry -> Int? in
            if case .frame(let index) = entry { return index }
            return nil
        }
        let hasSpeech = entries.contains { if case .speech = $0 { return true }; return false }
        let spokenWords = entries.flatMap { entry -> [Word] in
            if case .speech(let segment) = entry { return segment.words }
            return []
        }
        var lines = [String(format: header, timestamp(duration))]
        if !shown.isEmpty { lines.append(picturesHeader) }
        if hasDrawing { lines.append(drawingHeader) }
        if hasContext { lines.append(contextHeader) }
        if listed.contains(where: \.isHighlight) { lines.append(highlightHeader) }
        if listed.contains(where: { $0.nearby != nil }) { lines.append(nearbyHeader) }
        if hasColors { lines.append(colorHeader) }
        if entries.contains(where: { if case .note(let note) = $0 { return note.app == typedLabel }; return false }) {
            lines.append(typedHeader)
        }
        if !noteApps.isEmpty { lines.append(notesHeader(apps: noteApps)) }
        if hasPauses { lines.append(pauseHeader) }
        if hasSpeech { lines.append(namesHeader) }
        if let morePictures { lines.append("- In-between moments, if you need one: \(morePictures) (named by their time).") }
        if let noSpeechNote { lines += ["", noSpeechNote] }
        lines.append("")
        var lastWasSpeech = false
        var currentApp: String?
        var lastNearby: String?
        for (position, entry) in entries.enumerated() {
            switch entry {
            case .speech(let segment):
                let next = entries[(position + 1)...].firstIndex { if case .speech = $0 { return true }; return false }
                let pictures = entries[position..<(next ?? entries.endIndex)].compactMap { entry -> (Int, Double)? in
                    guard case .frame(let index) = entry, let number = shown.firstIndex(of: index) else { return nil }
                    return (number + 1, frames[index].time)
                }
                if !lastWasSpeech, lines.last != "" { lines.append("") }
                lines.append("[\(timestamp(segment.start))] \(anchored(segment, pictures: pictures))")
                lastWasSpeech = true
            case .frame(let index):
                let frame = frames[index]
                let isPointing = spokenWords.contains {
                    isPointingWord($0.text, language: language) && abs($0.end - frame.time) <= 0.6
                }
                let label = "\((shown.firstIndex(of: index) ?? 0) + 1), \(timestamp(frame.time))"
                    + (frame.isHighlight ? " highlight" : frame.isClick ? " click" : frame.isDrawing ? " drawing" : isPointing ? " pointing" : "")
                lines.append("![\(label)](\(framePath(index)))")
                // The picker's loupe says nothing; its "Picked color:" line does.
                if let highlight = frame.highlight {
                    lines.append("Highlighted: “\(highlight)”")
                } else if let nearby = frame.nearby {
                    if frame.isClick || nearby != lastNearby {
                        lines.append("\(frame.isClick ? "Clicked" : "Pointer") near: “\(nearby)”")
                    }
                } else if let target = clickTarget(for: frame, in: clicks), target.app != colorSamplerApp {
                    lines.append(clickLine(target, currentApp: currentApp))
                }
                lastNearby = frame.nearby
                lines.append("")
                lastWasSpeech = false
            case .color(let pick):
                if lastWasSpeech { lines.append("") }
                if lines.last == "" , let previous = lines.dropLast().last, previous.hasPrefix("![") || previous.hasPrefix("Clicked:") {
                    lines.removeLast()
                }
                lines.append(colorLine(pick, currentApp: currentApp))
                lines.append("")
                lastWasSpeech = false
            case .click(let target):
                if lastWasSpeech { lines.append("") }
                if lines.last == "", lines.dropLast().last?.hasPrefix("Clicked:") == true { lines.removeLast() }
                lines.append(clickLine(target, currentApp: currentApp))
                lines.append("")
                lastWasSpeech = false
            case .note(let note):
                if lines.last != "" { lines.append("") }
                lines.append("\(note.app): \(note.text)")
                lines.append("")
                lastWasSpeech = false
            case .pause(let pause):
                if lines.last != "" { lines.append("") }
                lines.append(pauseLine(pause))
                lines.append("")
                lastWasSpeech = false
            case .place(let change):
                if lines.last != "" { lines.append("") }
                lines.append(placeLine(change.place))
                lines.append("")
                currentApp = change.place.app
                lastWasSpeech = false
            }
        }
        let pages = visitedPages(places)
        if !pages.isEmpty {
            while lines.last == "" { lines.removeLast() }
            lines.append("")
            lines.append("Pages I had open:")
            lines.append(contentsOf: pages.map { "- \($0)" })
        }
        while lines.last == "" { lines.removeLast() }
        return lines.joined(separator: "\n") + "\n"
    }

    private static let folderFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH.mm.ss"
        return formatter
    }()
}

/// How long one pen line stays on screen: it fades 3 s after it is drawn. Drawn
/// with Shift down it sticks until Shift is let go; that clears every line at
/// once, but never before the picture taken just after a stroke.
struct ExplainInk {
    static let holdTime: TimeInterval = 3
    static let fadeTime: TimeInterval = 0.5
    /// Quicker when Shift is let go.
    static let letGoFadeTime: TimeInterval = 0.2
    /// The picture of a stroke is taken 0.25 s after it ends.
    static let captureTime: TimeInterval = 0.3

    private var sticks: Bool
    private var letGoAt: TimeInterval?
    /// Nil while the line is still being drawn.
    var ended: TimeInterval?

    init(sticks: Bool = false) { self.sticks = sticks }

    /// Waits for Shift to be let go.
    var isStuck: Bool { sticks && letGoAt == nil }
    var isLetGo: Bool { letGoAt != nil }

    /// Shift is down while the line is being drawn.
    mutating func stick() {
        sticks = true
        letGoAt = nil
    }

    mutating func letGo(at now: TimeInterval) {
        if letGoAt == nil { letGoAt = now }
    }

    /// When it starts to fade; nil while it is drawn or sticks.
    var fadeStart: TimeInterval? {
        guard let ended else { return nil }
        let own = sticks ? nil : ended + Self.holdTime
        guard let letGoAt else { return own }
        return min(own ?? .infinity, max(letGoAt, ended + Self.captureTime))
    }

    func alpha(at now: TimeInterval) -> Double {
        guard let fadeStart else { return 1 }
        return min(1, max(0, 1 - (now - fadeStart) / (isLetGo ? Self.letGoFadeTime : Self.fadeTime)))
    }
}

/// What the mouse does while Explain records, when it isn't just clicking.
enum ExplainTool: Equatable { case pen, text }

/// Which tool is on. Pausing the recording puts it away, and it comes back by
/// itself when the recording goes on (2026-12-29: he pauses Explain to watch
/// the video, then draws on).
struct ExplainTools: Equatable {
    private(set) var current: ExplainTool?
    private var kept: ExplainTool?

    /// A button or shortcut: on, off, or over from the other tool.
    mutating func tap(_ tool: ExplainTool) { current = current == tool ? nil : tool }
    mutating func putAway() { current = nil }
    mutating func pause() {
        kept = current
        current = nil
    }
    mutating func resume() {
        current = kept
        kept = nil
    }
}

/// The key held to draw on the screen while Explain records, or none.
/// Never Option unless he picks it: ⌥-drag duplicates in Figma. Control's only
/// job with the left button is ⌃-click, which the right button does too.
enum ExplainPenKey: String, CaseIterable, Identifiable {
    case control
    case shift
    case command
    case option
    case off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .option: return "⌥ Option"
        case .control: return "⌃ Control"
        case .command: return "⌘ Command"
        case .shift: return "⇧ Shift"
        case .off: return "Off"
        }
    }

    /// The modifier that must be held; nil when hold-to-draw is off.
    var flags: NSEvent.ModifierFlags? {
        switch self {
        case .option: return .option
        case .control: return .control
        case .command: return .command
        case .shift: return .shift
        case .off: return nil
        }
    }

    /// Whether these keys draw: the pen key alone, or with Shift (lines that
    /// stick). Any other modifier goes to the app underneath.
    func isHeld(in flags: NSEvent.ModifierFlags) -> Bool {
        guard let key = self.flags else { return false }
        let held = flags.intersection([.option, .command, .control, .shift])
        return held == key || held == key.union(.shift)
    }

    /// Short modifier glyph for tooltips; nil when Off.
    var symbol: String? {
        switch self {
        case .option: return "⌥"
        case .control: return "⌃"
        case .command: return "⌘"
        case .shift: return "⇧"
        case .off: return nil
        }
    }

    static func saved(_ value: String?) -> ExplainPenKey {
        value.flatMap(ExplainPenKey.init(rawValue:)) ?? .control
    }

    /// `⇧D` turns the pen on and off while recording.
    static let toggleKeyCode: Int64 = 2 // kVK_ANSI_D
    /// How the toggle is shown in the recording bar and Settings.
    static let toggleShortcut = "⇧D"
    /// `⇧T` turns the text tool on and off while recording.
    static let textKeyCode: Int64 = 17 // kVK_ANSI_T
    /// How the text shortcut is shown in the recording bar and Settings.
    static let textShortcut = "⇧T"
    /// `⇧S` pauses and resumes while recording.
    static let pauseKeyCode: Int64 = 1 // kVK_ANSI_S
    /// How the pause shortcut is shown in the recording bar and Settings.
    static let pauseShortcut = "⇧S"

    enum KeyAction: Equatable {
        /// Not an Explain shortcut: let it through.
        case pass
        /// Turn the pen on or off (and take the key, if that worked).
        case toggle
        /// Turn the text tool on or off.
        case text
        /// Pause or resume the recording.
        case pause
        /// A held shortcut's repeat: take it again only if the press was taken.
        case repeatLast
    }

    /// ⇧D / ⇧T / ⇧S (Shift and nothing else) fire their action; the plain letter, with ⌘ ⌃
    /// or ⌥, or while typing in a text box is an ordinary key. Caps Lock doesn't matter.
    static func action(code: Int64, flags: CGEventFlags, isRepeat: Bool, typing: Bool) -> KeyAction {
        let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        guard flags.intersection(modifiers) == .maskShift, !typing else { return .pass }
        if code == toggleKeyCode { return isRepeat ? .repeatLast : .toggle }
        if code == textKeyCode { return isRepeat ? .repeatLast : .text }
        if code == pauseKeyCode { return isRepeat ? .repeatLast : .pause }
        return .pass
    }

    /// How recently a key must have been typed for ⇧D to type too.
    static let typingWindow: TimeInterval = 1.5

    /// ⇧D types only while he is typing in a text box: the caret is in one
    /// and a key went into it in the last 1.5 s. Chat apps and browsers keep
    /// a composer focused all the time, so the caret alone isn't enough.
    static func isTyping(textBoxFocused: Bool, sinceLastKey: TimeInterval) -> Bool {
        textBoxFocused && sinceLastKey >= 0 && sinceLastKey < typingWindow
    }

    /// Whether a key that went through counts as typing (⌘ and ⌃ shortcuts don't).
    static func countsAsTyping(flags: CGEventFlags) -> Bool {
        flags.intersection([.maskCommand, .maskControl]).isEmpty
    }
}

/// Speech languages offered for Explain recording. English uses Apple's
/// on-device speech model; languages it lacks (Danish) use the dictation model.
enum ExplainLanguage: String, CaseIterable, Identifiable {
    case english = "en-US"
    case danish = "da-DK"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .english: return "English"
        case .danish: return "Danish"
        }
    }

    static func saved(_ value: String?) -> ExplainLanguage {
        value.flatMap(ExplainLanguage.init(rawValue:)) ?? .english
    }
}

/// What Explain changed on a sound output to mute it while recording, so it
/// can be put back after the take, on quit, or at the next launch after a
/// crash. Only what Explain changed is undone: an output that was muted
/// already stays muted, and a level he moved during the take is left alone.
struct ExplainMutedOutput: Codable, Equatable {
    /// The output device's Core Audio UID (stable across launches).
    var uid: String
    /// The device's mute switch before the take; nil when it has none.
    var wasMuted: Bool?
    /// Levels turned to 0 instead, for outputs without a mute switch:
    /// Core Audio element (0 = main, 1, 2 = channels) and its level before.
    var levels: [Level] = []

    struct Level: Codable, Equatable {
        var element: UInt32
        var volume: Float
    }

    /// Whether ending the take turns the mute switch back off.
    var unmutesSwitch: Bool { wasMuted == false }

    /// The level to put back on `element`, given what it is now: only while
    /// it is still at Explain's 0.
    func restoredVolume(element: UInt32, current: Float) -> Float? {
        guard current <= 0.0001, let level = levels.first(where: { $0.element == element }) else { return nil }
        return level.volume
    }

    static func encode(_ outputs: [ExplainMutedOutput]) -> Data? {
        outputs.isEmpty ? nil : try? JSONEncoder().encode(outputs)
    }

    static func decode(_ data: Data?) -> [ExplainMutedOutput] {
        data.flatMap { try? JSONDecoder().decode([ExplainMutedOutput].self, from: $0) } ?? []
    }
}

/// A connected microphone, as far as choosing one for Explain goes.
struct ExplainMic: Equatable {
    enum Kind: Equatable {
        case builtIn, wired, bluetooth
        /// Virtual and combined devices, and the iPhone: only used when
        /// they are the default input themselves.
        case other

        init(transportType: UInt32) {
            switch transportType {
            case kAudioDeviceTransportTypeBuiltIn: self = .builtIn
            case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: self = .bluetooth
            case kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeThunderbolt,
                 kAudioDeviceTransportTypeFireWire, kAudioDeviceTransportTypePCI,
                 kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeHDMI: self = .wired
            default: self = .other
            }
        }
    }

    var uid: String
    var name: String
    var kind: Kind

    /// The mic to record from when the default input is a Bluetooth one: the
    /// first built-in or wired mic in the Audio priority list, else the
    /// built-in one. Nil keeps the default input. The built-in mic hears
    /// nothing with the lid closed.
    static func pinned(insteadOf current: ExplainMic?, connected: [ExplainMic],
                       priority: [String], lidClosed: Bool) -> ExplainMic? {
        guard current?.kind == .bluetooth else { return nil }
        let usable = connected.filter { $0.kind == .wired || ($0.kind == .builtIn && !lidClosed) }
        for uid in priority {
            if let mic = usable.first(where: { $0.uid == uid }) { return mic }
        }
        return usable.first { $0.kind == .builtIn }
    }
}

/// Where the bar shows that your voice is heard (Settings › Capture).
enum ExplainVoiceDisplay: String, CaseIterable, Identifiable {
    case both, background, button, off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .both: return "Behind the bar and as a button"
        case .background: return "Behind the bar"
        case .button: return "As a button"
        case .off: return "Off"
        }
    }

    var hasBackground: Bool { self == .both || self == .background }
    var hasButton: Bool { self == .both || self == .button }

    init(background: Bool, button: Bool) {
        self = background ? (button ? .both : .background) : (button ? .button : .off)
    }

    static func saved(_ raw: String?) -> ExplainVoiceDisplay { raw.flatMap(Self.init) ?? .both }
}

/// The loudness of the recorded voice's last moments, newest first, 0 (silent)
/// to 1. `ExplainVoiceWave` turns it into the movement on the bar.
struct ExplainVoiceMeter {
    /// One reading covers this long.
    static let interval: TimeInterval = 0.05
    /// More than the wave looks back.
    static let length = 12
    /// Readings come two at a time; more waiting than this are late.
    private static let maximumWaiting = 4
    /// Steps without a reading before the wave runs flat.
    private static let patience = 6
    private static let silence: Float = -100
    private static let loud: Float = -10

    private(set) var levels = [Float](repeating: 0, count: length)
    private var waiting: [Float] = []
    private var missed = 0
    /// The room's own noise (peak dB). Rooms and mics differ by 30 dB, so it
    /// is followed: down at once, up slowly so speech doesn't count as noise.
    private var noise: Float = -45

    /// Moves on by one reading, with the newly heard peaks (dB).
    mutating func step(_ peaks: [Float]) {
        waiting += peaks
        if waiting.count > Self.maximumWaiting { waiting.removeFirst(waiting.count - Self.maximumWaiting) }
        guard !waiting.isEmpty else {
            missed += 1
            // A late buffer holds the wave still; a mic that is gone flattens it.
            if missed > Self.patience { push(0) }
            return
        }
        missed = 0
        push(level(waiting.removeFirst()))
    }

    /// As `step`, for a slower, calmer wave: the loudest of all that was heard.
    mutating func stepStill(_ peaks: [Float]) {
        waiting = []
        push(peaks.map { level($0) }.max() ?? 0)
    }

    mutating func clear() {
        levels = [Float](repeating: 0, count: Self.length)
        waiting = []
        missed = 0
    }

    private mutating func push(_ level: Float) {
        levels.removeLast()
        levels.insert(level, at: 0)
    }

    private mutating func level(_ peak: Float) -> Float {
        guard peak > Self.silence else { return 0 }
        noise = min(max(min(peak, noise + 0.1), -60), -34)
        let floor = noise + 6
        return min(max((peak - floor) / (Self.loud - floor), 0), 1)
    }
}

/// The movement between two readings, stepped once per screen frame: a swell
/// that rises with the voice in the middle of the bar and runs out to its
/// ends, and the button's bars. Everything eases, quick up and slow down, so
/// nothing ever jumps from one reading to the next.
struct ExplainVoiceWave {
    /// Points from the middle of the bar to either end.
    private static let points = 24
    /// Each point trails the one before it by this, so a sound reaches the
    /// ends after about 0.4 s, softer and rounder.
    private static let trail: TimeInterval = 0.017

    /// The swell, from the middle outwards (0 to 1).
    private(set) var swell = [Double](repeating: 0, count: points)
    /// The button's bars: the middle one, the two beside it, the outer two.
    private(set) var marks = [Double](repeating: 0, count: 3)
    private var lead = 0.0
    private var time = 0.0

    /// Nothing left to draw or move.
    var isFlat: Bool { lead == 0 && swell.allSatisfy { $0 == 0 } && marks.allSatisfy { $0 == 0 } }

    /// `still` (Reduce Motion) only grows and shrinks: nothing travels.
    mutating func step(toward levels: [Float], by interval: TimeInterval, still: Bool) {
        guard levels.count > 4 else { return }
        if !still { time += interval }
        // A fifth of a second together: syllables, not every peak. Lifted, so
        // a normal voice fills the bar and a shout doesn't flood it.
        let voice = pow(Double(levels[0] + levels[1] + levels[2] + levels[3]) / 4, 0.7)
        lead = Self.eased(lead, to: voice, by: interval, up: 0.09, down: 0.3)
        var ahead = lead
        for index in swell.indices {
            swell[index] = still ? lead : Self.eased(swell[index], to: ahead, by: interval,
                                                     up: Self.trail, down: Self.trail)
            ahead = swell[index]
        }
        for index in marks.indices {
            marks[index] = Self.eased(marks[index], to: Double(levels[still ? 0 : index * 2]), by: interval,
                                      up: 0.05, down: 0.16)
        }
    }

    /// How high the bar is filled (0 to 1) at `x` points from its middle, in a
    /// bar that reaches `half` points to each side.
    func height(at x: Double, half: Double) -> Double {
        let place = min(abs(x) / max(half, 1), 1) * Double(swell.count - 1)
        let index = min(Int(place), swell.count - 2)
        let level = swell[index] + (swell[index + 1] - swell[index]) * (place - Double(index))
        // Two slow waves against each other, so it never repeats visibly.
        let crest = 0.62 * sin(x / 25 - time * 3.1) + 0.38 * sin(x / 15.5 + time * 2.2 + 1)
        return level * (0.56 + 0.3 * crest)
    }

    private static func eased(_ value: Double, to target: Double, by interval: TimeInterval,
                              up: TimeInterval, down: TimeInterval) -> Double {
        let next = value + (target - value) * (1 - exp(-interval / (target > value ? up : down)))
        return target == 0 && next < 0.003 ? 0 : next
    }
}

/// How the first sound of a newly picked mic joins the voice file, so the
/// file stays as long as the take.
enum ExplainMicSwitch {
    /// Zeros to add (the old mic stopped earlier) or samples to drop from the
    /// new buffer (the old mic already covered them).
    static func join(coveredUntil end: TimeInterval, from start: TimeInterval, count: Int, rate: Double)
        -> (silence: Int, skip: Int) {
        let gap = Int(((start - end) * rate).rounded())
        return gap >= 0 ? (gap, 0) : (0, min(-gap, count))
    }
}

/// When a Bluetooth output is back in full quality after its mic was used.
/// macOS keeps AirPods in call mode (24 kHz) for about three seconds after
/// the mic closes; sound put back before that comes back sounding bad.
enum ExplainCallMode {
    static let maximumRate = 24_000.0
    /// Call mode lasts at least this long after Explain closes the mic itself.
    static let minimumWait: TimeInterval = 3.2
    /// Another app may keep the mic open: the sound comes back anyway.
    static let maximumWait: TimeInterval = 7

    static func isOver(elapsed: TimeInterval, sampleRate: Double?, usedMic: Bool) -> Bool {
        if elapsed >= maximumWait { return true }
        if usedMic, elapsed < minimumWait { return false }
        guard let sampleRate else { return true }
        return sampleRate > maximumRate
    }
}
