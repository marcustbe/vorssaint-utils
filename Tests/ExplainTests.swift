// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import CoreAudio
import CoreGraphics
import Foundation

/// Explain recording: sentences from timed words, which frames are kept,
/// and the Markdown that gets pasted.
enum ExplainTests {
    typealias Frame = ExplainSupport.Frame

    static func screen(_ value: UInt8) -> [UInt8] {
        [UInt8](repeating: value, count: ExplainSupport.signatureSize.width * ExplainSupport.signatureSize.height)
    }

    static func highlights(_ suite: TestSuite) {
        func frame(_ time: Double, click: Bool = false, since: Double? = nil) -> Frame {
            Frame(time: time, pointer: CGPoint(x: 100, y: 100), isClick: click, signature: screen(40),
                  selecting: since.map { .init(since: $0, from: CGPoint(x: 10, y: 100)) })
        }
        // A triple click (its double click caught too), a window dragged with
        // that text still selected, then a drag over other text.
        let raw = [frame(1, click: true), frame(1.2, click: true), frame(1.5, since: 1), frame(1.7, since: 1),
                   frame(5, click: true), frame(6, since: 5), frame(9, click: true), frame(10, since: 9)]
        let read = ExplainSupport.withHighlights(raw, texts: [2: "line", 3: "My favorite line", 5: "My favorite line", 7: "Other"])
        suite.expect(read.map(\.highlight) == [nil, nil, "line", "My favorite line", nil, nil, nil, "Other"],
                     "an old selection seen in another drag isn't a new highlight")
        suite.expect(ExplainSupport.telling(read, segments: []) == [3, 4, 7],
                     "a highlight's picture stands for the clicks that made it")
        let clicks = [1.0, 1.2, 5, 9].map { ExplainSupport.ClickTarget(time: $0, description: "image", app: "Aside") }
        suite.expect(ExplainSupport.clicks(clicks, outsideHighlightsIn: read).map(\.time) == [5],
                     "clicks that selected text get no line of their own")
        suite.expect(ExplainSupport.wantsNearby(read[4], clicks: clicks) && !ExplainSupport.wantsNearby(read[3], clicks: [])
                     && !ExplainSupport.wantsNearby(read[4], clicks: [.init(time: 5, description: "button “Send”", app: nil)]),
                     "only a click without a name needs the text around it")

        var shown = [read[3], read[4], frame(12)]
        shown[1].nearby = "So here's how Linus thinks about it:"
        shown[2].nearby = "The last job"
        let text = ExplainSupport.markdown(entries: [.frame(index: 0), .frame(index: 1), .frame(index: 2)], frames: shown,
                                           duration: 13, framePath: { "/x/\($0).jpg" }, noSpeechNote: nil, clicks: clicks)
        suite.expect(text.contains("![1, 0:01 highlight](/x/0.jpg)\nHighlighted: “My favorite line”")
                     && text.contains("![2, 0:05 click](/x/1.jpg)\nClicked near: “So here's how Linus thinks about it:”")
                     && text.contains("Pointer near: “The last job”") && !text.contains("Clicked: image"),
                     "highlights and lines at the pointer are written out")
        suite.expect(text.contains(ExplainSupport.highlightHeader) && text.contains(ExplainSupport.nearbyHeader),
                     "and explained at the top")

        suite.expect(ExplainSupport.selectedText(" a\u{200B}\n b ") == "a b" && ExplainSupport.selectedText("\u{200B}\n") == nil,
                     "an editor's invisible characters aren't a selection")
        suite.expect((ExplainSupport.selectedText(String(repeating: "word ", count: 500)) ?? "").count < 600,
                     "a long selection keeps its start and end")
        let selections = [ExplainSupport.Selection(time: 1.71, text: "reported")]
        suite.expect(ExplainSupport.selection(for: raw[3], in: selections) == "reported"
                     && ExplainSupport.selection(for: raw[0], in: selections) == nil, "a selection finds its picture")
    }

    static func newChat(_ suite: TestSuite) {
        func silent(_ until: TimeInterval) -> Int {
            ExplainSupport.silentSamples(count: 2_400, rate: 24_000, endingAt: 10, silentUntil: until)
        }
        suite.expect(silent(0) == 0 && silent(9.9) == 0, "sound after the start tick is kept")
        suite.expect(silent(9.95) == 1_200, "a buffer half inside the start tick is half silent")
        suite.expect(silent(10) == 2_400 && silent(.infinity) == 2_400, "a buffer inside the start tick is silent")

        let code = ExplainSupport.ChatProject(id: "1", title: "Code")
        let launch = ExplainSupport.ChatProject(id: "3", title: "Channel Launch")
        let none = ExplainSupport.ChatProject(id: "4", title: "Loose chats", workspaceRoot: "/Users/x/.t3/scratch")
        let chat = ExplainSupport.OpenChat(
            threadId: "t1", projectId: "1", title: "By the way", status: "running", waitingForInput: false,
            messages: [.init(role: "assistant", text: "older"), .init(role: "user", text: "Make the pill\nsmaller")]
                + (1...8).map { .init(role: "assistant", text: "step \($0)") })
        func routed(_ answer: String) -> ExplainSupport.Destination? {
            ExplainSupport.destination(answer: answer, projects: [code, launch], chats: [chat])
        }
        suite.expect(routed("Channel Launch\n") == .project(launch) && routed("**code**.") == .project(code),
                     "the named project is taken")
        suite.expect(routed("Chat 1\nExplain pill") == .chat(chat), "the numbered chat is taken")
        suite.expect(ExplainSupport.title(answer: "Code\n\nTitle: “Explain Timeline link”\n") == "Explain Timeline link"
                     && ExplainSupport.title(answer: "Unsure\nPill width") == "Pill width",
                     "the second line names a new chat, also when its place isn't clear")
        suite.expect(ExplainSupport.title(answer: "Code") == nil && ExplainSupport.title(answer: "") == nil
                     && ExplainSupport.title(answer: "a\nb\nc") == nil
                     && ExplainSupport.title(answer: "Code\n" + String(repeating: "x", count: 90)) == nil,
                     "an answer without a clear title gives none")
        suite.expect(routed("Unsure") == nil && routed("Vorssaint") == nil && routed("") == nil
                     && routed("Chat 2") == nil && routed("Chat 0") == nil && routed("Chat") == nil,
                     "anything else is not a guess")
        suite.expect(none.isNoProject && !code.isNoProject, "Ghost's place for loose chats is known by its folder")
        let recording = "In: Ghost — “Channel Launch / Shorts”\n\n[0:00] Fix the pill.\n![0:00](/a b/01.jpg)"
        let prompt = ExplainSupport.routingPrompt(
            markdown: recording, projects: [(code, "Folders: Vorssaint"), (launch, "")], chats: [chat],
            titleRules: "Four words at most.")
        suite.expect(prompt.contains("## Code\nFolders: Vorssaint") && prompt.contains("[0:00] Fix the pill.")
                     && prompt.contains("In: Ghost") && !prompt.contains("01.jpg")
                     && prompt.contains("Four words at most."),
                     "sorting reads the words, places and projects, not the frames")
        suite.expect(prompt.contains("## Chat 1, in Code, working now\nTitle: By the way\nHe asked: Make the pill smaller\n"
                                     + "The agent: step 2") && prompt.contains("step 8") && !prompt.contains("step 1\n")
                     && prompt.contains("Chat 1 | Code | Channel Launch | Unsure"),
                     "an open chat shows how it began and its latest messages")
        suite.expect(!ExplainSupport.routingPrompt(markdown: recording, projects: [(code, "")], chats: [], titleRules: "")
                        .contains("open chats already"), "without open chats only the project is asked for")

        let whole = ExplainSupport.markdown(
            entries: [.speech(.init(start: 0, end: 1, text: "Fix the bar", words: [.init(start: 0, end: 1, text: "Fix the bar")])),
                      .frame(index: 0)],
            frames: [Frame(time: 0.5, pointer: nil, isClick: false, signature: screen(1))], duration: 2,
            framePath: { _ in "/x.jpg" }, noSpeechNote: nil)
        suite.expect(ExplainSupport.content(of: whole) == "[0:00] Fix the bar",
                     "sorting reads the recording, not its reading help or pictures (\(ExplainSupport.content(of: whole)))")

        suite.expect(ExplainSupport.hasSpeech(recording)
                     && !ExplainSupport.hasSpeech("(No speech was heard.)\n\n![0:00](/a b/01.jpg)\nIn: Ghost"),
                     "a silent recording is told apart, so it never goes into a running chat")
        let listed = Data(#"[{"title":"Pill","status":"x"},{"title":"Shorts"},{"title":"Pill"},{"title":"Old"}]"#.utf8)
        suite.expect(ExplainSupport.recentTitles(json: listed, limit: 2) == ["Pill", "Shorts"]
                     && ExplainSupport.recentTitles(json: Data("Ghost is closed".utf8)).isEmpty,
                     "sorting gets each recent chat's name once, newest first")
        let saved = Data(#"[{"id":"1","title":"Code"}]"#.utf8)
        suite.expect((try? JSONDecoder().decode([ExplainSupport.ChatProject].self, from: saved)) == [code],
                     "a project list saved before folders were kept still opens")

        let text = "Screen recording\n\nIn: Ghost\n\n[0:00] Okay, so.\n![0:00](/a b/01.jpg)\n\n"
            + "[0:03] The bar at the bottom should have a much smaller shadow than it has now."
        suite.expect(ExplainSupport.chatTitle(markdown: text, fallback: "x")
                     == "The bar at the bottom should have a much smaller shadow than…",
                     "a new chat is named after the first real sentence")
        suite.expect(ExplainSupport.chatTitle(markdown: "[0:00] Fix.\n(No speech was heard.)", fallback: "recording-1")
                     == "recording-1", "without one it is named after the file")
        suite.expect(ExplainSupport.isGhostNotRunning("No running Ghost server uses /x. Start Ghost, then retry.")
                     && !ExplainSupport.isGhostNotRunning("No Ghost project matches 'x'."),
                     "only a closed Ghost is waited for")
    }

    static func run(_ suite: TestSuite) {
        newChat(suite)
        let words: [ExplainSupport.Word] = [
            .init(start: 0.0, end: 0.3, text: "So"),
            .init(start: 0.3, end: 0.6, text: " open"),
            .init(start: 0.6, end: 1.0, text: " this."),
            .init(start: 1.2, end: 1.5, text: " Then"),
            .init(start: 1.5, end: 1.9, text: " click"),
            .init(start: 4.0, end: 4.4, text: " Fix"),
            .init(start: 4.4, end: 4.8, text: " it?"),
        ]
        let sentences = ExplainSupport.sentences(from: words)
        suite.expect(sentences.map(\.text) == ["So open this.", "Then click", "Fix it?"],
                     "words split at full stops and at long pauses")
        suite.expect(sentences.first?.start == 0 && sentences.first?.end == 1.0,
                     "a sentence keeps its first word's start and last word's end")

        // Same screen, pointer still: one frame per sentence, no repeats.
        let still = (0..<10).map { Frame(time: Double($0) * 0.5, pointer: CGPoint(x: 100, y: 100),
                                         isClick: false, signature: screen(40)) }
        let stillEntries = ExplainSupport.entries(frames: still, segments: sentences)
        let stillFrames = stillEntries.filter { if case .frame = $0 { return true }; return false }
        suite.expect(stillFrames.count == 1, "an unchanged screen with a still pointer is shown once")
        suite.expect(stillEntries.first.map { if case .speech = $0 { return true }; return false } == true,
                     "the text comes before its frame")

        // A click in the second sentence is kept, and a new screen after it.
        var moving = still
        moving[3] = Frame(time: 1.5, pointer: CGPoint(x: 400, y: 300), isClick: true, signature: screen(40))
        for index in 4..<10 { moving[index].signature = screen(200) }
        let movingEntries = ExplainSupport.entries(frames: moving, segments: sentences)
        let kept = movingEntries.compactMap { entry -> Int? in
            if case .frame(let index) = entry { return index }
            return nil
        }
        suite.expect(kept.contains(3), "a click is always kept")
        suite.expect(kept.contains { $0 >= 4 }, "a new screen is kept")
        suite.expect(kept == kept.sorted(), "frames stay in time order")

        // No speech: first frame plus changes.
        let silent = ExplainSupport.entries(frames: moving, segments: [])
        suite.expect(silent.count >= 2 && silent.count < moving.count, "without speech only changes are kept")

        // The pointer moving over one screen is followed, but not faster than
        // the spacing allows.
        let pointing = (0..<10).map { Frame(time: Double($0) * 0.2, pointer: CGPoint(x: 100 + Double($0) * 100, y: 100),
                                            isClick: false, signature: screen(40)) }
        let pointed = ExplainSupport.entries(frames: pointing, segments: [])
        suite.expect(pointed == [.frame(index: 0)], "a pointer passing by isn't listed")
        suite.expect(ExplainSupport.extraFrames(pointing, listed: [0]).count == 3,
                     "but it is saved in more/, every half second")
        let atThis = ExplainSupport.entries(frames: pointing, segments: [sentences[0]])
        suite.expect(atThis.contains(.frame(index: 5)), "saying \u{201C}this\u{201D} lists where the pointer is right then")
        suite.expect(ExplainSupport.isPointingWord(" Here,") && !ExplainSupport.isPointingWord("there's")
                     && ExplainSupport.isPointingWord("denne", language: .danish), "pointing words are told apart")
        let thisText = ExplainSupport.markdown(entries: atThis, frames: pointing, duration: 2,
                                               framePath: { "/x/\($0).jpg" }, noSpeechNote: nil)
        suite.expect(thisText.contains("[0:00] So open this. {1}\n![1, 0:01 pointing](/x/5.jpg)"),
                     "each picture is marked at its word (\(thisText))")
        // A pointer that stops somewhere is pointing, also without a word for it.
        let resting = (0..<30).map { Frame(time: Double($0) * 0.2, pointer: CGPoint(x: $0 < 15 ? 100 : 700, y: 100),
                                           isClick: false, signature: screen(40)) }
        suite.expect(ExplainSupport.telling(resting, segments: []) == [0, 15], "a pointer at rest is listed once")
        // A video or scrolling page doesn't flood the list.
        let playing = (0..<50).map { Frame(time: Double($0) * 0.2, pointer: CGPoint(x: 100, y: 100), isClick: false,
                                           signature: screen($0 % 2 == 0 ? 0 : 255)) }
        suite.expect((3...5).contains(ExplainSupport.telling(playing, segments: []).count),
                     "a screen that keeps moving gets a picture every 2.5 s")
        // Quick strokes on one screen: the last picture shows them all.
        func strokes(every gap: Double) -> [Frame] { (0..<4).map { Frame(time: Double($0) * gap, pointer: CGPoint(x: 100 * $0, y: 100), isClick: false,
                                          signature: screen(40), isDrawing: true) } }
        suite.expect(ExplainSupport.telling(strokes(every: 0.7), segments: []) == [3], "quick strokes share one picture")
        suite.expect(ExplainSupport.telling(strokes(every: 1), segments: []) == [0, 3],
                     "a stroke that has faded by the last picture keeps its own")
        // Clicks past the limit stay as text.
        let clicking = (0..<100).map { Frame(time: Double($0) * 3, pointer: CGPoint(x: $0 * 100, y: 0), isClick: true,
                                             signature: screen(40)) }
        let hits = clicking.map { ExplainSupport.ClickTarget(time: $0.time, description: "button \($0.time)", app: nil) }
        let clickText = ExplainSupport.markdown(
            entries: ExplainSupport.withClicks(ExplainSupport.entries(frames: clicking, segments: []),
                                               frames: clicking, clicks: hits),
            frames: clicking, duration: 300, framePath: { "/x/\($0).jpg" }, noSpeechNote: nil, clicks: hits)
        suite.expect(clickText.components(separatedBy: "![").count - 1 == ExplainSupport.maximumFrames
                     && clickText.components(separatedBy: "\nClicked: ").count - 1 == 100,
                     "too many clicks lose pictures, never their names")

        // Titles lose the browser's additions, and a late address is filled in.
        let browsing = ExplainSupport.tidied([
            .init(time: 0, place: .init(app: "Aside", window: "Home / X - Aside", url: nil)),
            .init(time: 2, place: .init(app: "Aside", window: "Home / X - Aside", url: "https://x.com/home")),
            .init(time: 4, place: .init(app: "Aside", window: "Home / X – Højt hukommelsesforbrug –1,4 GB - Aside",
                                        url: "https://x.com/home")),
        ])
        suite.expect(browsing == [.init(time: 0, place: .init(app: "Aside", window: "Home / X", url: "https://x.com/home"))],
                     "one page is one place")

        // Two documents with one title: the missing address stays missing.
        let script = "https://docs.google.com/document/d/"
        func place(_ time: Double, _ url: String?) -> ExplainSupport.PlaceChange {
            .init(time: time, place: .init(app: "Aside", window: "Script - Google Docs", url: url))
        }
        suite.expect(ExplainSupport.tidied([place(0, nil), place(1, script + "a/edit"), place(2, script + "b/edit")])
            .first?.place.url == nil, "an address isn't guessed between two pages with one title")
        suite.expect(ExplainSupport.tidied([place(0, nil), place(1, script + "a/edit?tab=t.0"), place(2, script + "a/edit?tab=t.1")])
            .first?.place.url == script + "a/edit?tab=t.0", "one document's tabs are one document")
        highlights(suite)

        // Capped.
        var many: [Frame] = []
        for index in 0..<200 {
            let shade: UInt8 = index % 2 == 0 ? 0 : 255
            let pointer = CGPoint(x: Double(index) * 100, y: 0)
            many.append(Frame(time: Double(index), pointer: pointer, isClick: index % 50 == 0,
                              signature: screen(shade)))
        }
        let manyFrames = ExplainSupport.entries(frames: many, segments: []).count
        suite.expect(manyFrames <= ExplainSupport.maximumFrames, "frames are capped")

        let markdown = ExplainSupport.markdown(entries: movingEntries, frames: moving, duration: 65,
                                               framePath: { "/x/\($0).jpg" }, noSpeechNote: nil)
        suite.expect(markdown.hasPrefix("Screen recording with my voice, 1:05 long."), "the header gives the length")
        suite.expect(markdown.contains("[0:00] So open this.") && markdown.contains(", 0:01 click](/x/3.jpg)"),
                     "sentences are timed and clicks are labelled")
        // App, window and page changes become headings before the frame that shows them.
        let ghost = ExplainSupport.Place(app: "Ghost", window: "Explain", url: nil)
        let chrome = ExplainSupport.Place(app: "Google Chrome", window: "Pricing", url: "https://example.com/pricing")
        let docs = ExplainSupport.Place(app: "Google Chrome", window: "Docs", url: "https://example.com/docs")
        let places: [ExplainSupport.PlaceChange] = [
            .init(time: 0, place: ghost), .init(time: 1.4, place: chrome),
            .init(time: 1.45, place: docs), .init(time: 1.48, place: chrome),
        ]
        let placed = ExplainSupport.withPlaces(movingEntries, frames: moving, places: places)
        suite.expect(placed.first == .place(places[0]), "the starting place comes first")
        let headings = placed.compactMap { entry -> ExplainSupport.Place? in
            if case .place(let change) = entry { return change.place }
            return nil
        }
        suite.expect(headings == [ghost, chrome], "quick switches with no frame between collapse into the latest")
        if let heading = placed.firstIndex(of: .place(places[3])) {
            let next = placed[(heading + 1)...].first { if case .frame = $0 { return true }; return false }
            suite.expect(next == .frame(index: 3), "a change sits right before the frame taken after it")
        } else {
            suite.expect(false, "a change sits right before the frame taken after it")
        }
        let clicks = [ExplainSupport.ClickTarget(time: 1.6, description: "button “Buy”", app: "Google Chrome"),
                      ExplainSupport.ClickTarget(time: 1.55, description: "Dock item “Safari”", app: "Dock")]
        suite.expect(ExplainSupport.clickTarget(for: moving[3], in: clicks)?.description == "Dock item “Safari”",
                     "a click frame takes the nearest read click")
        suite.expect(ExplainSupport.clickTarget(for: moving[2], in: clicks) == nil, "only click frames name a click")

        // A mic sending only digital silence (Booth Mic switched off) is told apart from a quiet room.
        suite.expect(!ExplainSupport.isAboveSilence(peakDecibels: -160) && !ExplainSupport.isAboveSilence(peakDecibels: -120),
                     "digital silence counts as no sound")
        suite.expect(ExplainSupport.isAboveSilence(peakDecibels: -60), "room noise counts as sound")
        suite.expect(ExplainSupport.silentMicNote("Booth Mic").contains("“Booth Mic”")
                        && ExplainSupport.silentMicWarning(nil) == "No sound is coming from the microphone.",
                     "the silent-mic note names the mic")
        let contextText = ExplainSupport.markdown(entries: placed, frames: moving, duration: 65,
                                                  framePath: { "/x/\($0).jpg" }, noSpeechNote: nil,
                                                  clicks: [clicks[0]], places: places)
        suite.expect(contextText.contains("In: Ghost — “Explain”")
                     && contextText.contains("In: Google Chrome — “Pricing” — https://example.com/pricing"),
                     "place lines name the app, window and page")
        suite.expect(contextText.contains(", 0:01 click](/x/3.jpg)\nClicked: button “Buy”\n"),
                     "the click line sits under its frame, without the app when it is the one in front")
        suite.expect(contextText.hasSuffix("Pages I had open:\n- https://example.com/pricing\n- https://example.com/docs\n"),
                     "visited pages are listed once each at the end")
        suite.expect(!markdown.contains("\nIn:") && !markdown.contains("Pages I had open"),
                     "without context the text is as before")
        // A frame taken after a pen stroke is always kept and labelled.
        var drawn = still
        drawn[6].isDrawing = true
        let drawnEntries = ExplainSupport.entries(frames: drawn, segments: sentences)
        suite.expect(drawnEntries.contains(.frame(index: 6)), "a drawing frame is always kept")
        suite.expect(ExplainSupport.entries(frames: drawn, segments: []).contains(.frame(index: 6)),
                     "a drawing frame is kept without speech too")
        let drawnText = ExplainSupport.markdown(entries: drawnEntries, frames: drawn, duration: 5,
                                                framePath: { "/x/\($0).jpg" }, noSpeechNote: nil)
        suite.expect(drawnText.contains(", 0:03 drawing](/x/6.jpg)") && drawnText.contains(ExplainSupport.drawingHeader),
                     "drawing frames are labelled and the header explains the red lines")
        suite.expect(!markdown.contains(ExplainSupport.drawingHeader), "no drawing, no drawing note")
        // A color picked while talking sits under the picker's click frame,
        // in place of the loupe's empty "Clicked:" line.
        suite.expect(ExplainSupport.hex(red: 228 / 255, green: 1, blue: 139 / 255) == "#E4FF8B", "colors are written as hex")
        var picking = still
        picking[3] = Frame(time: 1.5, pointer: CGPoint(x: 400, y: 300), isClick: true, signature: screen(40))
        let loupe = [ExplainSupport.ClickTarget(time: 1.5, description: "vindue", app: ExplainSupport.colorSamplerApp)]
        let picks = [ExplainSupport.ColorPick(time: 1.6, hex: "#E4FF8B", copied: "#E4FF8B", app: "Aside"),
                     ExplainSupport.ColorPick(time: 4.3, hex: "#43211A", copied: "rgb(67, 33, 26)", app: "Safari")]
        let colorPlaces = [ExplainSupport.PlaceChange(time: 0, place: .init(app: "Aside", window: "Hims", url: nil))]
        let colorEntries = ExplainSupport.withColors(
            ExplainSupport.withPlaces(ExplainSupport.entries(frames: picking, segments: sentences),
                                      frames: picking, places: colorPlaces),
            frames: picking, picks: picks)
        let colorText = ExplainSupport.markdown(entries: colorEntries, frames: picking, duration: 5,
                                                framePath: { "/x/\($0).jpg" }, noSpeechNote: nil,
                                                clicks: loupe, places: colorPlaces)
        suite.expect(colorText.contains(", 0:01 click](/x/3.jpg)\nPicked color: #E4FF8B\n"),
                     "a picked color sits under the click that picked it (\(colorText))")
        suite.expect(!colorText.contains("Clicked: vindue"), "the picker's loupe isn't named as a click")
        suite.expect(colorText.contains("[0:04] Fix {3} it?\n![3, 0:04](/x/8.jpg)\nPicked color: #43211A (copied as rgb(67, 33, 26)) — in Safari"),
                     "a pick in another app names it and what was copied (\(colorText))")
        suite.expect(colorText.contains(ExplainSupport.colorHeader) && !markdown.contains(ExplainSupport.colorHeader),
                     "the header explains color lines only when there are some")
        // Another app's notes (Timeline's playhead) sit where they were sent and the header names them.
        let appNotes = [ExplainSupport.AppNote(time: 0.1, app: "Timeline", text: "“Short 3” v5, paused at 1:23.40"),
                        ExplainSupport.AppNote(time: 4.3, app: "Timeline", text: "“Short 3” v5, paused at 1:30.00")]
        let noteEntries = ExplainSupport.withNotes(ExplainSupport.entries(frames: still, segments: sentences),
                                                   frames: still, notes: appNotes)
        let noteText = ExplainSupport.markdown(entries: noteEntries, frames: still, duration: 5,
                                               framePath: { "/x/\($0).jpg" }, noSpeechNote: nil)
        suite.expect(noteText.contains("Timeline: “Short 3” v5, paused at 1:23.40")
                     && noteText.contains("[0:04] Fix it?\n\nTimeline: “Short 3” v5, paused at 1:30.00"),
                     "app notes sit at their moment (\(noteText))")
        suite.expect(noteText.contains(ExplainSupport.notesHeader(apps: ["Timeline"]))
                     && ExplainSupport.notesHeader(apps: ["Timeline"]).contains("“Timeline:” lines are what Timeline noted")
                     && !markdown.contains("noted at that moment"),
                     "the header explains app notes only when there are some")
        // Words typed on the screen sit under their picture and are explained on their own.
        let typedFrames = [ExplainSupport.Frame(time: 4.3, pointer: .zero, isClick: false, signature: screen(40), isDrawing: true)]
        let typedText = ExplainSupport.markdown(
            entries: ExplainSupport.withNotes(ExplainSupport.entries(frames: typedFrames, segments: sentences),
                                              frames: typedFrames, notes: [ExplainSupport.typedNote("får\nos", at: 4.3)]),
            frames: typedFrames, duration: 5, framePath: { "/x/\($0).jpg" }, noSpeechNote: nil)
        suite.expect(typedText.contains(" drawing](/x/0.jpg)\n\nTyped on the screen: “får os”"),
                     "typed words follow their picture (\(typedText))")
        suite.expect(typedText.contains(ExplainSupport.typedHeader) && !typedText.contains("noted at that moment")
                     && !noteText.contains(ExplainSupport.typedHeader),
                     "the header explains typed words only when there are some")
        // What the speech model is told to expect.
        let prompt = ExplainSupport.speechPrompt(
            names: "Vorssaint, Jeppe,\n Bob  Proctor,", windows: ["Hook 07 - Konkurs i morgen", "Hook 01", "Hook 07 - Konkurs i morgen", String(repeating: "x", count: 80)],
            typed: [ExplainSupport.typedNote("får", at: 1), appNotes[0]], language: .english)
        suite.expect(prompt.hasSuffix("ikke, også. Hook 01, Hook 07 - Konkurs i morgen. Vorssaint, Jeppe, Bob Proctor. får."),
                     "windows, names and typed words, most telling last, no repeats or other apps' notes (\(prompt))")
        suite.expect(ExplainSupport.speechPrompt(names: "", windows: [], typed: [], language: .danish).hasPrefix("Jeg taler dansk"),
                     "a Danish recording is told so")
        // Explain pause/resume markers sit between speech before and after the pause.
        let pauseEvents = [
            ExplainSupport.PauseEvent(time: 2.0, duration: 18.4),
            ExplainSupport.PauseEvent(time: 4.9, duration: nil),
        ]
        let pauseEntries = ExplainSupport.withPauses(
            ExplainSupport.entries(frames: still, segments: sentences),
            frames: still, pauses: pauseEvents)
        let pauseText = ExplainSupport.markdown(entries: pauseEntries, frames: still, duration: 5,
                                                framePath: { "/x/\($0).jpg" }, noSpeechNote: nil)
        suite.expect(pauseText.contains("![1, 0:01 pointing](/x/2.jpg)\n\nExplain: paused recording for 18s, then resumed\n\n[0:04] Fix it?"),
                     "a pause sits between what was said before and after (\(pauseText))")
        suite.expect(pauseText.contains("Explain: paused recording\n") && pauseText.contains(ExplainSupport.pauseHeader)
                     && !markdown.contains(ExplainSupport.pauseHeader),
                     "an unresumed pause is noted and the header explains pauses only when present")
        suite.expect(ExplainSupport.pauseDuration(0.2) == "1s" && ExplainSupport.pauseDuration(60) == "1m"
                     && ExplainSupport.pauseDuration(75) == "1m 15s",
                     "pause durations format cleanly")
        // Speech starting right on resume (even with tiny timestamp jitter) goes after the pause.
        let spliceSegments: [ExplainSupport.Segment] = [
            .init(start: 0.0, end: 1.8, text: "Before pause."),
            .init(start: 1.98, end: 3.5, text: "After resume."),
        ]
        let spliceEntries = ExplainSupport.withPauses(
            ExplainSupport.entries(frames: [], segments: spliceSegments),
            frames: [], pauses: [.init(time: 2.0, duration: 12)])
        let spliceText = ExplainSupport.markdown(entries: spliceEntries, frames: [], duration: 4,
                                                 framePath: { _ in "" }, noSpeechNote: nil)
        suite.expect(spliceText.contains("[0:00] Before pause.\n\nExplain: paused recording for 12s, then resumed\n\n[0:01] After resume."),
                     "speech starting right on resume lands after the pause line (\(spliceText))")
        suite.expect(!ExplainSupport.folderName(for: Date()).contains(" "), "folder names have no spaces")
        suite.expect(ExplainSupport.frameFileName(index: 3, time: 75.4) == "03-1.15.jpg", "frame files sort by number")
        suite.expect(ExplainSupport.recordingFileName(folder: "2026-11-27_14.32.05") == "recording-2026-11-27_14.32.05.md", "the recording file is named after the take's date and time")
        suite.expect(ExplainLanguage.saved("nope") == .english, "an unknown language falls back to English")
        suite.expect(ExplainPenKey.saved(nil) == .control && ExplainPenKey.saved("nope") == .control,
                     "the pen key falls back to Control")
        for held: NSEvent.ModifierFlags in [.option, [.option, .shift], [.option, .command], [.option, .control], .shift, []] {
            suite.expect(!ExplainPenKey.control.isHeld(in: held), "with the default key, \(held.rawValue) goes to the app underneath")
        }
        suite.expect(ExplainPenKey.control.isHeld(in: .control) && ExplainPenKey.control.isHeld(in: [.control, .shift]),
                     "Control draws, with Shift too (lines that stick)")
        suite.expect(ExplainPenKey.shift.isHeld(in: .shift) && !ExplainPenKey.shift.isHeld(in: [])
                     && !ExplainPenKey.shift.isHeld(in: [.shift, .option]), "Shift as the pen key draws only on its own")
        suite.expect(!ExplainPenKey.off.isHeld(in: []) && !ExplainPenKey.off.isHeld(in: .shift), "Off never draws")
        suite.expect(ExplainPenKey.off.flags == nil && ExplainPenKey.control.flags == .control,
                     "Off has no pen key; the others hold their own modifier")
        suite.expect(ExplainPenKey.option.symbol == "⌥" && ExplainPenKey.off.symbol == nil,
                     "pen key exposes its short modifier symbol")
        let d = ExplainPenKey.toggleKeyCode
        let s = ExplainPenKey.pauseKeyCode
        let t = ExplainPenKey.textKeyCode
        let action = { (code: Int64, flags: CGEventFlags, isRepeat: Bool, typing: Bool) in
            ExplainPenKey.action(code: code, flags: flags, isRepeat: isRepeat, typing: typing)
        }
        suite.expect(action(d, .maskShift, false, false) == .toggle, "Shift+D turns the pen on and off")
        suite.expect(action(t, .maskShift, false, false) == .text && action(t, .maskShift, true, false) == .repeatLast
                     && action(t, [], false, false) == .pass && action(t, .maskShift, false, true) == .pass
                     && action(t, [.maskShift, .maskCommand], false, false) == .pass,
                     "Shift+T turns the text tool on and off, and types while typing")
        var tools = ExplainTools()
        tools.tap(.pen)
        tools.pause()
        suite.expect(tools.current == nil, "a pause puts the pen away")
        tools.resume()
        suite.expect(tools.current == .pen, "the pen is back when the recording goes on")
        tools.tap(.text)
        suite.expect(tools.current == .text, "text takes over from the pen")
        tools.pause(); tools.resume()
        suite.expect(tools.current == .text, "text comes back after a pause too")
        tools.tap(.text)
        tools.pause(); tools.resume()
        suite.expect(tools.current == nil, "a tool he turned off stays off after a pause")
        suite.expect(action(s, .maskShift, false, false) == .pause, "Shift+S pauses and resumes recording")
        suite.expect(action(s, [], false, false) == .pass, "plain S is an ordinary key")
        suite.expect(action(s, [.maskShift, .maskAlphaShift], false, false) == .pause, "Caps Lock doesn't stop Shift+S")
        suite.expect(action(s, .maskShift, true, false) == .repeatLast, "a held Shift+S doesn't flicker pause")
        suite.expect(action(s, [.maskShift, .maskCommand], false, false) == .pass
                     && action(s, [.maskShift, .maskAlternate], false, false) == .pass
                     && action(s, [.maskShift, .maskControl], false, false) == .pass
                     && action(s, .maskCommand, false, false) == .pass, "Shift+S with another modifier is an ordinary key")
        suite.expect(action(s, .maskShift, false, true) == .pass, "Shift+S types while typing in a text box")
        suite.expect(action(d, [], false, false) == .pass, "plain D is an ordinary key, so typing a d doesn't draw")
        suite.expect(action(d, [.maskShift, .maskAlphaShift], false, false) == .toggle, "Caps Lock doesn't stop Shift+D")
        suite.expect(action(d, .maskAlphaShift, false, false) == .pass, "Caps Lock alone isn't Shift")
        suite.expect(action(d, .maskShift, true, false) == .repeatLast, "a held Shift+D doesn't flicker the pen")
        suite.expect(action(d, [.maskShift, .maskCommand], false, false) == .pass
                     && action(d, [.maskShift, .maskAlternate], false, false) == .pass
                     && action(d, [.maskShift, .maskControl], false, false) == .pass
                     && action(d, .maskCommand, false, false) == .pass, "Shift+D with another modifier is an ordinary key")
        suite.expect(action(d, .maskShift, false, true) == .pass, "Shift+D types while typing in a text box")
        suite.expect(action(0, .maskShift, false, false) == .pass, "other keys go through")
        suite.expect(ExplainPenKey.isTyping(textBoxFocused: true, sinceLastKey: 0.4),
                     "Shift+D types right after another key in a text box")
        suite.expect(!ExplainPenKey.isTyping(textBoxFocused: true, sinceLastKey: 5)
                     && !ExplainPenKey.isTyping(textBoxFocused: true, sinceLastKey: .infinity),
                     "a composer that just keeps the caret doesn't take Shift+D")
        suite.expect(!ExplainPenKey.isTyping(textBoxFocused: false, sinceLastKey: 0.2),
                     "typing outside a text box doesn't take Shift+D")
        suite.expect(ExplainPenKey.countsAsTyping(flags: .maskShift) && !ExplainPenKey.countsAsTyping(flags: .maskCommand)
                     && !ExplainPenKey.countsAsTyping(flags: .maskControl), "⌘ and ⌃ shortcuts aren't typing")

        // Pen lines fade; with Shift they stick until the pen goes off.
        var plain = ExplainInk()
        suite.expect(plain.alpha(at: 99) == 1, "a line being drawn doesn't fade")
        plain.ended = 10
        suite.expect(plain.alpha(at: 12.9) == 1 && plain.alpha(at: 13.25) == 0.5 && plain.alpha(at: 13.6) == 0,
                     "a plain line fades 3 s after it is drawn")
        var stuck = ExplainInk(sticks: true)
        stuck.ended = 10
        suite.expect(stuck.isStuck && stuck.alpha(at: 500) == 1, "a line drawn with Shift sticks")
        var early = stuck
        early.letGo(at: 10.1)
        suite.expect(early.fadeStart == 10.3, "letting go of Shift waits for the stroke's picture")
        stuck.letGo(at: 60)
        suite.expect(!stuck.isStuck && stuck.fadeStart == 60 && stuck.alpha(at: 60.3) == 0,
                     "it goes when Shift is let go")
        plain.letGo(at: 11)
        suite.expect(plain.fadeStart == 11, "letting go of Shift takes the plain lines too")
        var again = ExplainInk(sticks: true)
        again.letGo(at: 5)
        again.stick()
        again.ended = 6
        suite.expect(again.isStuck && again.fadeStart == nil, "Shift pressed again during the stroke sticks")

        // Two strokes 1 s apart share a picture, unless the first was cleared in between.
        var strokes = [1.0, 2.0].map {
            ExplainSupport.Frame(time: $0, pointer: .zero, isClick: false,
                                 signature: screen(40), isDrawing: true)
        }
        suite.expect(ExplainSupport.telling(strokes, segments: []) == [1], "quick strokes share the last picture")
        strokes[1].inkCleared = true
        suite.expect(ExplainSupport.telling(strokes, segments: []) == [0, 1], "a cleared stroke keeps its own picture")

        // The recording bar follows the pointer to another screen.
        let laptop = CGRect(x: 0, y: 0, width: 1500, height: 900)
        let monitor = CGRect(x: -2560, y: 200, width: 2560, height: 1400)
        let bar = CGRect(x: 650, y: 28, width: 200, height: 48)
        let moved = ExplainSupport.barOrigin(bar: bar, from: laptop, to: monitor)
        suite.expect(moved == CGPoint(x: -1380, y: 228), "a centred bar is centred on the other screen, same gap below")
        suite.expect(ExplainSupport.barOrigin(bar: CGRect(origin: moved, size: bar.size), from: monitor, to: laptop) == bar.origin,
                     "and comes back to where it was")
        let corner = ExplainSupport.barOrigin(bar: CGRect(x: -200, y: 1552, width: 200, height: 48), from: monitor, to: laptop)
        suite.expect(corner.x + 200 <= laptop.maxX && corner.y + 48 <= laptop.maxY, "a bar in the corner stays whole on a smaller screen")

        let unmuted = ExplainMutedOutput(uid: "speakers", wasMuted: false)
        let alreadyMuted = ExplainMutedOutput(uid: "airpods", wasMuted: true)
        let turnedDown = ExplainMutedOutput(uid: "hdmi", wasMuted: nil,
                                            levels: [.init(element: 1, volume: 0.6), .init(element: 2, volume: 0.4)])
        suite.expect(unmuted.unmutesSwitch && !alreadyMuted.unmutesSwitch && !turnedDown.unmutesSwitch,
                     "only an output that was on gets unmuted after the take")
        suite.expect(turnedDown.restoredVolume(element: 1, current: 0) == 0.6
                     && turnedDown.restoredVolume(element: 2, current: 0) == 0.4,
                     "an output without a mute switch gets each channel's level back")
        suite.expect(turnedDown.restoredVolume(element: 1, current: 0.3) == nil
                     && turnedDown.restoredVolume(element: 0, current: 0) == nil,
                     "a level he moved during the take, or one Explain didn't touch, is left alone")
        let saved = ExplainMutedOutput.encode([unmuted, turnedDown])
        suite.expect(ExplainMutedOutput.decode(saved) == [unmuted, turnedDown],
                     "the muted outputs survive a crash in the defaults")
        suite.expect(ExplainMutedOutput.encode([]) == nil && ExplainMutedOutput.decode(nil).isEmpty
                     && ExplainMutedOutput.decode(Data("nope".utf8)).isEmpty, "nothing saved means nothing to put back")

        let airPods = ExplainMic(uid: "airpods", name: "AirPods", kind: .bluetooth)
        let interface = ExplainMic(uid: "id14", name: "iD14", kind: .wired)
        let builtIn = ExplainMic(uid: "mac", name: "MacBook", kind: .builtIn)
        let virtual = ExplainMic(uid: "booth", name: "Booth Mic", kind: .other)
        func pinned(_ current: ExplainMic?, _ connected: [ExplainMic], lidClosed: Bool = false) -> String? {
            ExplainMic.pinned(insteadOf: current, connected: connected,
                              priority: ["airpods", "booth", "id14", "mac"], lidClosed: lidClosed)?.uid
        }
        suite.expect(pinned(airPods, [airPods, virtual, builtIn, interface]) == "id14",
                     "with AirPods as the input, Explain records from the first ranked mic that isn't Bluetooth or virtual")
        suite.expect(pinned(airPods, [airPods, builtIn]) == "mac"
                     && pinned(airPods, [airPods, builtIn], lidClosed: true) == nil
                     && pinned(airPods, [airPods, virtual]) == nil,
                     "the built-in mic is next, unless the lid is closed; with nothing else the AirPods record")
        suite.expect(ExplainMic.pinned(insteadOf: airPods, connected: [airPods, interface, builtIn],
                                       priority: [], lidClosed: false) == builtIn,
                     "without a priority list the built-in mic is used")
        suite.expect(pinned(builtIn, [airPods, builtIn, interface]) == nil && pinned(virtual, [virtual, interface]) == nil
                     && pinned(nil, [interface]) == nil,
                     "any other default input is left alone")
        suite.expect(ExplainMic.Kind(transportType: kAudioDeviceTransportTypeBluetooth) == .bluetooth
                     && ExplainMic.Kind(transportType: kAudioDeviceTransportTypeUSB) == .wired
                     && ExplainMic.Kind(transportType: kAudioDeviceTransportTypeContinuityCaptureWireless) == .other
                     && ExplainMic.Kind(transportType: kAudioDeviceTransportTypeAggregate) == .other,
                     "the kind comes from the transport type; the iPhone and combined devices are never picked")

        suite.expect(ExplainCallMode.isOver(elapsed: 0, sampleRate: 48_000, usedMic: false)
                     && !ExplainCallMode.isOver(elapsed: 0, sampleRate: 48_000, usedMic: true)
                     && !ExplainCallMode.isOver(elapsed: 4, sampleRate: 24_000, usedMic: true)
                     && ExplainCallMode.isOver(elapsed: 4, sampleRate: 48_000, usedMic: true),
                     "AirPods stay muted until call mode is over")
        suite.expect(ExplainCallMode.isOver(elapsed: 7, sampleRate: 24_000, usedMic: true)
                     && ExplainCallMode.isOver(elapsed: 0, sampleRate: nil, usedMic: false),
                     "a mic another app keeps open doesn't leave the sound muted")

        voice(suite)
    }

    static func voice(_ suite: TestSuite) {
        var meter = ExplainVoiceMeter()
        func hear(_ peak: Float, _ steps: Int) { for _ in 0..<steps { meter.step([peak]) } }
        hear(-160, 20)
        suite.expect(meter.levels.allSatisfy { $0 == 0 }, "digital silence is a flat wave")
        hear(-37, 100)
        suite.expect(meter.levels[0] == 0, "a noisy room's own sound is flat too")
        hear(-20, 1)
        let quiet = meter.levels[0]
        hear(-12, 1)
        suite.expect(quiet > 0.2 && meter.levels[0] > quiet && meter.levels[1] == quiet,
                     "speech rises above the room, louder higher, and the wave moves on")
        hear(-15, 200)
        suite.expect(meter.levels[0] > 0.5, "ten seconds without a pause still count as speech")
        hear(-70, 30)
        hear(-35, 1)
        suite.expect(meter.levels[0] > 0.3, "a soft voice shows in a quiet room")
        hear(-15, 1)
        let last = meter.levels[0]
        for _ in 0..<4 { meter.step([]) }
        suite.expect(meter.levels[0] == last, "a late buffer holds the wave")
        for _ in 0..<90 { meter.step([]) }
        suite.expect(meter.levels.allSatisfy { $0 == 0 }, "a mic that delivers nothing ends flat")
        meter.step([-15, -15, -15, -15, -15, -15, -15, -160])
        for _ in 0..<3 { meter.step([]) }
        suite.expect(meter.levels[0] == 0 && meter.levels[1] > 0, "the wave never falls behind the voice")

        meter.clear()
        meter.step([-12])
        meter.stepStill([-50, -12, -50])
        suite.expect(meter.levels[0] > 0.8, "Reduce Motion's slower readings keep the loudest sound")

        var wave = ExplainVoiceWave()
        let silent = [Float](repeating: 0, count: ExplainVoiceMeter.length)
        let loud = [Float](repeating: 1, count: ExplainVoiceMeter.length)
        func move(_ levels: [Float], _ seconds: Double, rate: Double = 60, still: Bool = false) -> Double {
            var jump = 0.0
            for _ in 0..<Int(seconds * rate) {
                let before = stride(from: -190.0, through: 190, by: 10).map { wave.height(at: $0, half: 190) }
                wave.step(toward: levels, by: 1 / rate, still: still)
                let after = stride(from: -190.0, through: 190, by: 10).map { wave.height(at: $0, half: 190) }
                jump = max(jump, zip(before, after).map { abs($0 - $1) }.max() ?? 0)
            }
            return jump
        }
        _ = move(silent, 0.5)
        suite.expect(wave.isFlat && wave.height(at: 0, half: 190) == 0, "without a voice the wave is flat")
        var jump = move(loud, 0.1)
        suite.expect(wave.swell[0] > 0.4 && wave.swell[0] > wave.swell[23] * 3, "a sound rises in the middle first")
        jump = max(jump, move(loud, 1))
        let filled = stride(from: -190.0, through: 190, by: 5).map { wave.height(at: $0, half: 190) }
        suite.expect(filled.allSatisfy { $0 > 0.2 && $0 < 0.9 }, "a voice fills the bar from end to end, never over it")
        jump = max(jump, move(silent, 0.5))
        suite.expect(jump < 0.13, "and never jumps from one frame to the next")
        _ = move(silent, 3)
        suite.expect(wave.isFlat, "it sinks away completely, so nothing keeps running")
        _ = move(loud, 0.5, still: true)
        let held = wave.height(at: 40, half: 190)
        _ = move(loud, 3, still: true)
        suite.expect(wave.swell[0] == wave.swell[23] && abs(wave.height(at: 40, half: 190) - held) < 0.03,
                     "Reduce Motion: it only grows and shrinks, nothing travels")

        // The old mic covered up to 10.0 s; buffers are a tenth long.
        func join(_ end: TimeInterval) -> [Int] {
            let join = ExplainMicSwitch.join(coveredUntil: 10, from: end - 0.1, count: 2_400, rate: 24_000)
            return [join.silence, join.skip]
        }
        suite.expect(join(10.04) == [0, 1_440] && join(10.1) == [0, 0] && join(10.35) == [6_000, 0]
                     && join(9.9) == [0, 2_400],
                     "a new mic's first sound joins at its own moment: overlap dropped, a gap filled")

        suite.expect(ExplainVoiceDisplay.saved(nil) == .both && ExplainVoiceDisplay.saved("off") == .off
                     && ExplainVoiceDisplay.allCases.allSatisfy {
                         ExplainVoiceDisplay(background: $0.hasBackground, button: $0.hasButton) == $0
                     }, "the waveform shows behind the bar and as a button unless he chose otherwise")
    }
}
