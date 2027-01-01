// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AVFoundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Explain recording (part of Capture, ⌘⇧6): record the screen and your voice
/// to show an AI something. Press once to start, again to stop. When it stops, the speech is turned
/// into text on the Mac, the frames worth keeping are picked (one per
/// sentence, every click, every new screen) with the pointer ringed in each,
/// and the result is saved to `~/Pictures/Explain/<date>/` as `recording-<date>.md`
/// plus the frames. That file goes on the clipboard (as a Finder copy would
/// put it) and is pasted straight into the text box you are in, if there is one. A small bar at the bottom
/// of the screen stops, pauses, draws, starts over or throws the take away.
@MainActor
final class ExplainRecorder {
    static let shared = ExplainRecorder()

    enum State { case idle, starting, recording, processing }
    private(set) var state: State = .idle {
        didSet { ExplainTakeGuard.set(state != .idle) }
    }

    /// Off only in the headless probe, which must never paste into Marcus's apps.
    var pastesIntoTextBox = true
    /// The probe copies to its own pasteboard, never Marcus's clipboard.
    var pasteboard = NSPasteboard.general
    /// The probe's stand-in for the microphone.
    var voiceFileOverride: URL?
    /// Called with the saved Markdown file once a recording is done (probe).
    var onFinish: ((URL?) -> Void)?
    /// Called with each recording.md a launch recovered (probe).
    var onRecover: ((URL?) -> Void)?
    /// Off in the probe: no notification when a take is recovered.
    var notifiesRecovery = true
    /// Off in the probe, which must never mute Marcus's sound.
    var mutesSound = true

    /// A recording stops on its own after this long. Was 15 minutes, and a
    /// long take stopping by itself looked like a crash (2026-12-12).
    static let maximumDuration: TimeInterval = 60 * 60
    /// The bar counts down for this long before the limit.
    static let limitWarning: TimeInterval = 60

    private let pen = ExplainPen()
    /// Pen or text, kept over a pause.
    private var tools = ExplainTools() {
        didSet {
            pen.tool = tools.current
            toolbar.model.isTextOn = tools.current == .text
        }
    }
    /// Mutes the sound output while recording (Settings › Capture).
    private let outputMute = ExplainOutputMute()
    let toolbar = ExplainToolbar()
    private let sounds = ExplainSounds.shared
    /// When the start tick can't be heard any more (uptime); nil until known.
    private var quietAt: TimeInterval?
    private var clock: ExplainClock?
    private var feed: ExplainScreenFeed?
    private var sampler: ExplainFrameSampler?
    private var context: ExplainContextTracker?
    private var audio: ExplainVoiceRecorder?
    /// Booth Mic was the default input but switched off, so its processing
    /// runs for this take (else the take records silence).
    private var holdsBoothMic = false
    /// The mic the voice comes from, named in the bar and the text when it
    /// sends only silence.
    private var micName: String?
    /// Any sample above digital silence this take.
    private var heardSound = false
    /// The same for the mic in use, and when (recording time) it took over.
    private var micHeard = false
    private var micSince: TimeInterval = 0
    private var clickMonitor: Any?
    private var tickTimer: Timer?
    private var workFolder: URL?
    /// Writes the take to disk as it records, for crash recovery.
    private var journal: ExplainJournal.Writer?
    private var language = ExplainLanguage.english
    /// Colors picked with the color picker during this take.
    private var colorPicks: [ExplainSupport.ColorPick] = []
    /// Lines other apps added during this take (`ExplainBridge`).
    private var appNotes: [ExplainSupport.AppNote] = []
    /// Moments Explain recording itself was paused and resumed.
    private var pauseEvents: [ExplainSupport.PauseEvent] = []
    /// Wall-clock uptime when the current pause began.
    private var pausedAtUptime: TimeInterval?
    private var startDate = Date()
    private var isRecovering = false

    /// This take's id for other apps (`ExplainBridge`): its work folder's name.
    private(set) var takeID: String?
    /// The app that asked for the next take (Timeline's video button).
    private var requestedBy: String?
    /// The app that takes this take's file (Timeline posts it as a comment),
    /// so it isn't pasted into the text box in front.
    private var claimedBy: String?

    /// Where recordings are saved; the probe points it at a scratch folder.
    var outputRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Pictures/Explain", isDirectory: true)

    // MARK: - Toggle

    /// Whether `shared` exists yet, so quitting never builds it.
    private static var isMade = false

    init() {
        Self.isMade = true
        toolbar.onAction = { [weak self] action in self?.handle(action) }
        toolbar.chatProjects = { (ExplainGhost.knownProjects, nil) }
        toolbar.microphones = { ExplainMicrophone.menu() }
        toolbar.voiceLevels = { [weak self] in self?.audio?.takeLevels() ?? [] }
    }

    /// At launch: recovers unfinished takes, if there are any.
    static func recoverAtLaunch() {
        // A developer copy started beside the installed app would take over
        // the recording that one is making.
        guard Bundle.main.bundleIdentifier?.hasSuffix(".dev") != true else { return }
        if let path = UserDefaults.standard.string(forKey: sendingKey) {
            UserDefaults.standard.removeObject(forKey: sendingKey)
            let file = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: path) {
                NSLog("Vorssaint Explain: a send was cut off: %@", path)
                Notifier.post(title: "Check that your recording reached Ghost",
                              body: "Vorssaint stopped while sending it. It’s saved in Pictures › Explain › "
                                  + "\(file.deletingLastPathComponent().lastPathComponent).")
            }
        }
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Pictures/Explain", isDirectory: true)
        guard FileManager.default.fileExists(atPath: ExplainJournal.unfinishedRoot(in: root).path) else { return }
        shared.recoverUnfinished()
    }

    static func prepareForTermination() {
        guard isMade else { return }
        shared.prepareForTermination()
    }

    /// The color picker picked `color` (and copied it as `copied`): while a
    /// take records, it goes into the text at this moment.
    static func colorPicked(_ color: NSColor, copied: String?) {
        guard isMade, shared.state == .recording, let srgb = color.usingColorSpace(.sRGB) else { return }
        let hex = ExplainSupport.hex(red: srgb.redComponent, green: srgb.greenComponent, blue: srgb.blueComponent)
        shared.notePick(hex: hex, copied: copied, at: CGEvent(source: nil)?.location ?? .zero)
    }

    private func notePick(hex: String, copied: String?, at point: CGPoint) {
        guard let time = clock?.time(at: ProcessInfo.processInfo.systemUptime) else { return }
        let pick = ExplainSupport.ColorPick(time: time, hex: hex, copied: copied, app: Self.appOwningWindow(at: point))
        colorPicks.append(pick)
        journal?.color(pick)
    }

    /// The app whose window is under `point` (global, top-left origin),
    /// skipping Vorssaint's own panels and the picker's loupe.
    private static func appOwningWindow(at point: CGPoint) -> String? {
        let own = ProcessInfo.processInfo.processIdentifier
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return nil }
        for window in windows {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  (window[kCGWindowOwnerPID as String] as? pid_t) != own,
                  let name = window[kCGWindowOwnerName as String] as? String,
                  name != ExplainSupport.colorSamplerApp,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.contains(point) else { continue }
            return name
        }
        return nil
    }

    /// `app` asked for it over `ExplainBridge` (nil: the shortcut or a menu).
    func toggle(from app: String? = nil) {
        if state == .idle { requestedBy = app }
        switch state {
        case .idle: start()
        case .recording: stop()
        case .starting, .processing: NSSound.beep()
        }
    }

    // MARK: - Start

    private func start() {
        claimedBy = nil
        guard CGPreflightScreenCaptureAccess() else {
            Permissions.shared.requestScreenRecording()
            NSSound.beep()
            return
        }
        state = .starting
        if voiceFileOverride == nil, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            Permissions.shared.requestMicrophone { [weak self] _ in self?.begin() }
        } else {
            begin()
        }
    }

    private func begin() {
        guard state == .starting else { return }
        let work: URL
        do {
            work = try ExplainJournal.makeTakeFolder(in: outputRoot)
        } catch {
            fail("Couldn’t make a folder for the recording: \(error.localizedDescription)")
            return
        }
        workFolder = work
        toolbar.prepare()
        playStartSound { [weak self] in
            guard let self, self.workFolder == work,
                  self.state == .starting || self.state == .recording else { return }
            self.toolbar.show(resetting: false)
        }
        ExplainGhost.refreshProjects()

        let feed = ExplainScreenFeed()
        self.feed = feed
        let excluded = toolbar.windowNumbers
        Task { @MainActor in
            do {
                try await feed.start(excludingWindowNumbers: excluded)
            } catch {
                self.toolbar.hide()
                self.feed = nil
                self.fail("Couldn’t record the screen: \(error.localizedDescription)")
                return
            }
            guard self.state == .starting else { return }
            self.startRecording(into: work, feed: feed)
        }
    }

    private func startRecording(into work: URL, feed: ExplainScreenFeed) {
        startDate = Date()
        language = ExplainLanguage.saved(UserDefaults.standard.string(forKey: DefaultsKey.captureExplainLanguage))
        let clock = ExplainClock(start: ProcessInfo.processInfo.systemUptime)
        self.clock = clock
        muteWhenQuiet()

        // The voice goes to disk as plain PCM in a CAF file: unlike an .m4a
        // being written, it can still be read if the app dies mid-take.
        var voiceName: String?
        if let voiceFileOverride {
            let name = "voice." + voiceFileOverride.pathExtension
            if (try? FileManager.default.copyItem(at: voiceFileOverride, to: work.appendingPathComponent(name))) != nil {
                voiceName = name
            }
        } else if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
            let microphone = ExplainMicrophone.choose()
            holdBoothMic(for: microphone)
            micName = microphone.name
            if let recorder = ExplainVoiceRecorder(url: work.appendingPathComponent(ExplainJournal.voiceFile),
                                                   microphone: microphone,
                                                   silentUntil: quietAt ?? .infinity) {
                recorder.onSwitch = { [weak self] switched in
                    MainActor.assumeIsolated { self?.microphoneSwitched(switched) }
                }
                audio = recorder
                micName = recorder.microphone.name
                voiceName = ExplainJournal.voiceFile
            }
        }
        heardSound = voiceFileOverride != nil
        micHeard = heardSound
        micSince = 0
        toolbar.model.micName = micName
        toolbar.model.micWarning = nil
        colorPicks = []
        appNotes = []
        pauseEvents = []
        pausedAtUptime = nil
        let journal = try? ExplainJournal.Writer(
            folder: work, session: .init(started: startDate, language: language.rawValue, voice: voiceName))
        if journal == nil { NSLog("Vorssaint Explain: couldn’t start the crash journal in %@", work.path) }
        self.journal = journal

        let sampler = ExplainFrameSampler(feed: feed, folder: work, clock: clock, journal: journal)
        sampler.start()
        self.sampler = sampler
        pen.onStroke = { point, inkCleared in
            sampler.drawing(at: point, uptime: ProcessInfo.processInfo.systemUptime, inkCleared: inkCleared)
        }
        pen.onArmed = { [weak self] armed in self?.toolbar.model.isPenOn = armed }
        pen.passesThrough = { [weak self] point in self?.toolbar.frame?.contains(point) == true }
        pen.onToggleKey = { [weak self] in
            guard let self, self.state == .recording, self.clock?.isPaused == false else { return }
            self.handle(.pen)
        }
        pen.onTextKey = { [weak self] in
            guard let self, self.state == .recording, self.clock?.isPaused == false else { return }
            self.handle(.text)
        }
        pen.onText = { [weak self] words, point in self?.typed(words, at: point, sampler: sampler) }
        pen.onTextCancelled = { [weak self] in self?.tools.putAway() }
        pen.onPauseKey = { [weak self] in
            guard let self, self.state == .recording else { return }
            self.handle(.pause)
        }
        tools = ExplainTools()
        pen.show()
        pen.toggleKeyEnabled = true
        pen.pauseKeyEnabled = true
        toolbar.model.canDraw = pen.isAvailable
        let context = ExplainContextTracker(clock: clock)
        context.journal = journal
        context.start()
        self.context = context
        // Mouse-only global monitors need no Accessibility grant.
        var press: (point: CGPoint, uptime: TimeInterval)?
        clickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .leftMouseUp]) { [pen] event in
            // A pen stroke, not a click in the app.
            if event.type == .leftMouseDown, pen.isArmed { return }
            let point = CGEvent(source: nil)?.location ?? .zero
            let uptime = ProcessInfo.processInfo.systemUptime
            if event.type == .leftMouseUp {
                // A drag or a double click may have selected text: one more
                // picture, once the highlight is drawn.
                guard let from = press, !pen.isArmed,
                      event.clickCount >= 2 || hypot(point.x - from.point.x, point.y - from.point.y) > 6 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    let uptime = ProcessInfo.processInfo.systemUptime
                    sampler.selected(from: from.point, since: from.uptime, to: point, uptime: uptime)
                    context.selection(uptime: uptime)
                }
                return
            }
            // A double click starts at its first click.
            if event.type == .leftMouseDown, event.clickCount < 2 || press == nil { press = (point, uptime) }
            sampler.click(at: point, uptime: uptime)
            context.click(at: point, uptime: uptime)
        }

        // Updates the bar's time and stops at the limit (paused time doesn't count).
        let tick = Timer(timeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated { ExplainRecorder.shared.tick() }
        }
        RunLoop.main.add(tick, forMode: .common)
        tickTimer = tick
        state = .recording
        takeID = work.lastPathComponent
        var info = ["take": work.lastPathComponent]
        info["requestedBy"] = requestedBy
        info["claimedBy"] = claimedBy
        requestedBy = nil
        ExplainBridge.post(ExplainBridge.started, info)
    }

    /// Music and alert sounds stay quiet while he explains (kept over pause
    /// and start over; put back when the take ends). Waits for the start tick.
    private func muteWhenQuiet() {
        guard mutesSound, UserDefaults.standard.bool(forKey: DefaultsKey.captureExplainMutesSound),
              let quietAt else { return }
        let wait = quietAt - ProcessInfo.processInfo.systemUptime
        guard wait > 0 else { return outputMute.mute() }
        let clock = self.clock
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated {
                // Not once this take has ended: nobody would unmute it.
                guard let self, let clock, self.clock === clock else { return }
                self.outputMute.mute()
            }
        }
    }

    // MARK: - Other apps

    /// `app` takes this take's file itself, so it isn't pasted.
    func claim(take: String, by app: String) {
        guard take == takeID, state == .recording || state == .processing else { return }
        claimedBy = app
    }

    /// `app` adds `text` to the take at this moment (dropped while paused).
    func addNote(take: String, app: String, text: String) {
        guard take == takeID, state == .recording,
              let time = clock?.time(at: ProcessInfo.processInfo.systemUptime) else { return }
        let note = ExplainSupport.AppNote(time: time, app: app, text: text)
        appNotes.append(note)
        journal?.note(note)
    }

    /// Words he typed on the screen: a line in the text and a picture with them.
    private func typed(_ words: String, at point: CGPoint, sampler: ExplainFrameSampler) {
        let uptime = ProcessInfo.processInfo.systemUptime
        guard state == .recording, let time = clock?.time(at: uptime) else { return }
        // After its picture.
        let note = ExplainSupport.typedNote(words, at: time)
        appNotes.append(note)
        journal?.note(note)
        sampler.typed(at: point, uptime: uptime)
    }

    /// Tells other apps the take ended: `outcome` is saved, discarded, restarted or failed.
    private func announceEnd(_ outcome: String, file: URL? = nil) {
        guard let takeID else { return }
        var info = ["take": takeID, "outcome": outcome]
        info["file"] = file?.path
        info["claimedBy"] = claimedBy
        self.takeID = nil
        ExplainBridge.post(ExplainBridge.ended, info)
    }

    private func tick() {
        guard state == .recording, let clock else { return }
        let elapsed = clock.elapsed(at: ProcessInfo.processInfo.systemUptime)
        journal?.progress(elapsed)
        if Int(elapsed) != Int(toolbar.model.elapsed) { toolbar.model.elapsed = elapsed }
        checkMicLevel(elapsed: elapsed)
        toolbar.follow(pointer: NSEvent.mouseLocation, buttonsHeld: NSEvent.pressedMouseButtons != 0)
        let left = Self.maximumDuration - elapsed
        toolbar.model.remaining = left <= Self.limitWarning ? max(0, left) : nil
        if elapsed >= Self.maximumDuration { stop() }
    }

    /// A mic that sends nothing but zeros (a virtual mic nobody feeds, a
    /// muted interface) is said in the bar after a few seconds, so a whole
    /// take isn't lost to it. Room noise alone counts as sound.
    private func checkMicLevel(elapsed: TimeInterval) {
        guard let audio, clock?.isPaused == false else { return }
        if audio.recoverIfStalled() {
            micName = audio.microphone.name
            toolbar.model.micName = micName
        }
        guard !micHeard else { return }
        if ExplainSupport.isAboveSilence(peakDecibels: audio.takePeakDecibels()) {
            heardSound = true
            micHeard = true
            toolbar.model.micWarning = nil
        } else if elapsed - micSince >= ExplainSupport.silentMicWarningDelay {
            toolbar.model.micWarning = ExplainSupport.silentMicWarning(micName)
        }
    }

    /// He picked a mic in the bar's menu (nil: automatic). It is kept for the
    /// next recordings too, and used while it is connected. Only Explain
    /// records from it: the Mac's own input stays as it is.
    private func pickMicrophone(_ uid: String?) {
        let before = UserDefaults.standard.string(forKey: DefaultsKey.captureExplainMic)
        UserDefaults.standard.set(uid ?? "", forKey: DefaultsKey.captureExplainMic)
        guard let audio else { return }
        micBeforePick = before
        let microphone = ExplainMicrophone.choose()
        holdBoothMic(for: microphone)
        if !audio.change(to: microphone) { microphoneSwitched(false) }
    }

    /// What to go back to when the picked mic sends nothing.
    private var micBeforePick: String?

    private func microphoneSwitched(_ switched: Bool) {
        guard let audio else { return }
        if switched {
            micName = audio.microphone.name
            toolbar.model.micName = micName
            toolbar.model.micWarning = nil
            micHeard = false
            micSince = clock?.elapsed(at: ProcessInfo.processInfo.systemUptime) ?? 0
        } else {
            UserDefaults.standard.set(micBeforePick ?? "", forKey: DefaultsKey.captureExplainMic)
            toolbar.showMicNotice("That microphone didn’t start. Still using \(micName ?? "the one before").")
        }
    }

    /// Booth Mic only carries sound while its processing runs.
    private func holdBoothMic(for microphone: ExplainMicrophone.Choice) {
        guard !holdsBoothMic else { return }
        holdsBoothMic = BoothService.shared.holdForRecording(from: microphone.pinnedUID)
    }

    // MARK: - Toolbar

    private func handle(_ action: ExplainToolbar.Action) {
        guard state == .recording else { return }
        switch action {
        case .stop: stop()
        case .newChat(let project): stop(sendingTo: .some(project))
        case .openingMenu: tools.putAway()
        case .microphone(let uid): pickMicrophone(uid)
        case .pause: setPaused(!(clock?.isPaused ?? false))
        case .pen: tools.tap(.pen)
        case .text: tools.tap(.text)
        case .restart: restart()
        case .discard: discard()
        }
    }

    /// Pausing stops the frames, the notes and the voice; the time in the
    /// text skips the paused stretch, like the voice file does.
    private func setPaused(_ paused: Bool) {
        guard let clock, clock.isPaused != paused else { return }
        // Before the clock stops, so the words land in the take.
        if paused { tools.pause() }
        let now = ProcessInfo.processInfo.systemUptime
        if paused {
            let recordingTime = clock.elapsed(at: now)
            clock.pause(at: now)
            pausedAtUptime = now
            pauseEvents.append(.init(time: recordingTime, duration: nil))
            journal?.pause(at: recordingTime)
            audio?.pause()
            pen.toggleKeyEnabled = false
        } else {
            let pausedFor = pausedAtUptime.map { max(0, now - $0) }
            pausedAtUptime = nil
            clock.resume(at: now)
            let recordingTime = clock.elapsed(at: now)
            if let last = pauseEvents.indices.last, pauseEvents[last].duration == nil {
                pauseEvents[last].duration = pausedFor
            } else {
                pauseEvents.append(.init(time: recordingTime, duration: pausedFor))
            }
            if let pausedFor { journal?.resume(at: recordingTime, pausedFor: pausedFor) }
            audio?.resume()
            pen.toggleKeyEnabled = true
            tools.resume()
        }
        toolbar.model.isPaused = paused
    }

    /// Ends the take without saving anything.
    private func discard() {
        guard state == .recording else { return }
        let ended = endCapture()
        if let work = workFolder { try? FileManager.default.removeItem(at: work) }
        workFolder = nil
        closeBar()
        state = .idle
        announceEnd("discarded")
        claimedBy = nil
        Task { @MainActor in await ended.feed?.stop() }
    }

    /// Throws the take away and starts a new one straight away, in place:
    /// the screen streams and the bar stay, only the time goes back to 0:00.
    private func restart() {
        guard state == .recording, let feed else { return }
        _ = endCapture(keepingFeed: true)
        announceEnd("restarted")
        if let work = workFolder { try? FileManager.default.removeItem(at: work) }
        let work: URL
        do {
            work = try ExplainJournal.makeTakeFolder(in: outputRoot)
        } catch {
            workFolder = nil
            outputMute.restore()
            releaseBoothMic()
            toolbar.hide()
            self.feed = nil
            Task { @MainActor in await feed.stop() }
            fail("Couldn’t make a folder for the recording: \(error.localizedDescription)")
            return
        }
        workFolder = work
        toolbar.model.elapsed = 0
        toolbar.model.remaining = nil
        toolbar.model.isPaused = false
        if outputMute.isActive { outputMute.restoreNow() }
        playStartSound()
        startRecording(into: work, feed: feed)
    }

    private func playStartSound(onAudible: (@MainActor () -> Void)? = nil) {
        quietAt = nil
        sounds.play(.start, onAudible: onAudible) { [weak self] time in
            guard let self else { return }
            self.quietAt = time
            self.audio?.setSilentUntil(time)
            if self.state == .recording { self.muteWhenQuiet() }
        }
    }

    /// Stops taking frames, notes and voice; shared by stop, discard and restart.
    private func endCapture(keepingFeed: Bool = false) -> (frames: [ExplainFrameSampler.RawFrame],
                                  noted: (places: [ExplainSupport.PlaceChange], clicks: [ExplainSupport.ClickTarget],
                                          selections: [ExplainSupport.Selection]),
                                  colors: [ExplainSupport.ColorPick],
                                  notes: [ExplainSupport.AppNote],
                                  pauses: [ExplainSupport.PauseEvent],
                                  voice: URL?, duration: TimeInterval, feed: ExplainScreenFeed?) {
        tickTimer?.invalidate()
        tickTimer = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        let duration = clock?.elapsed(at: ProcessInfo.processInfo.systemUptime) ?? 0
        clock = nil
        pen.hide()
        let frames = sampler?.stop() ?? []
        sampler = nil
        let noted = context?.stop() ?? (places: [], clicks: [], selections: [])
        context = nil
        var voice: URL?
        if let audio {
            audio.stop()
            voice = audio.url
        }
        // After the mic is closed, so nothing of it lands in the take and
        // AirPods can leave call mode.
        if !keepingFeed {
            outputMute.restore(usedBluetoothMic: audio?.usedBluetooth ?? false)
            releaseBoothMic()
        }
        audio = nil
        if voiceFileOverride != nil, let work = workFolder,
           let name = ExplainJournal.readSession(work)?.voice {
            voice = work.appendingPathComponent(name)
        }
        journal?.progress(duration, force: true)
        journal?.close()
        journal = nil
        let feed = self.feed
        if !keepingFeed { self.feed = nil }
        let colors = colorPicks
        colorPicks = []
        let notes = appNotes
        appNotes = []
        let pauses = pauseEvents
        pauseEvents = []
        pausedAtUptime = nil
        return (frames, noted, colors, notes, pauses, voice, duration, keepingFeed ? nil : feed)
    }

    // MARK: - Stop

    private func closeBar() {
        toolbar.hide()
        sounds.play(.end)
    }

    /// `newChat` set: the recording goes to a chat in Ghost instead of
    /// being pasted (inner nil: where it belongs).
    private func stop(sendingTo newChat: ExplainGhost.Project?? = nil) {
        guard state == .recording, let work = workFolder else { return }
        pen.finishTyping()
        state = .processing
        toolbar.model.isSaving = true
        // Not when he picked the project himself.
        let chats = newChat.map { $0 == nil } == true ? ExplainGhost.openChats() : nil
        if let takeID { ExplainBridge.post(ExplainBridge.stopped, ["take": takeID]) }
        let ended = endCapture()
        let (frames, noted, voice, duration, feed) = (ended.frames, ended.noted, ended.voice, ended.duration, ended.feed)
        let silentMic: String?? = heardSound ? nil : .some(micName)
        let arrow = ExplainFrameMarker.Arrow.current()
        let language = self.language
        let output = outputRoot.appendingPathComponent(ExplainSupport.folderName(for: startDate), isDirectory: true)

        Task { @MainActor in
            await feed?.stop()
            let markdown = await Self.finish(frames: frames, places: noted.places, clicks: noted.clicks,
                                             selections: noted.selections,
                                             colors: ended.colors, notes: ended.notes, pauses: ended.pauses,
                                             voice: voice, duration: duration,
                                             language: language, arrow: arrow, work: work, output: output,
                                             silentMic: silentMic)
            self.workFolder = nil
            guard let markdown else {
                self.toolbar.hide()
                self.state = .idle
                self.fail("Couldn’t save the recording.")
                self.announceEnd("failed")
                self.claimedBy = nil
                self.onFinish?(nil)
                return
            }
            if let newChat {
                self.announceEnd("saved", file: markdown.file)
                await self.sendToGhost(markdown, project: newChat, chats: chats)
            } else {
                self.deliver(file: markdown.file)
                self.closeBar()
                self.announceEnd("saved", file: markdown.file)
            }
            self.state = .idle
            self.claimedBy = nil
            self.onFinish?(markdown.file)
        }
    }

    /// Transcribes, picks and marks the frames, and writes the folder.
    /// Runs off the main actor.
    nonisolated private static func finish(frames: [ExplainFrameSampler.RawFrame],
                                           places: [ExplainSupport.PlaceChange],
                                           clicks: [ExplainSupport.ClickTarget],
                                           selections: [ExplainSupport.Selection] = [],
                                           colors: [ExplainSupport.ColorPick] = [],
                                           notes: [ExplainSupport.AppNote] = [],
                                           pauses: [ExplainSupport.PauseEvent] = [], voice: URL?,
                                           duration: TimeInterval, language: ExplainLanguage,
                                           arrow: ExplainFrameMarker.Arrow?, work: URL,
                                           output: URL, recoveredNote: String? = nil,
                                           transcribes: Bool = true,
                                           silentMic: String?? = nil) async -> (text: String, file: URL)? {
        var segments: [ExplainSupport.Segment] = []
        var note: String?
        if let voice, FileManager.default.fileExists(atPath: voice.path), !transcribes {
            note = "(My voice is in voice.m4a next to this file; it wasn’t turned into text.)"
        } else if let voice, FileManager.default.fileExists(atPath: voice.path) {
            do {
                let words = try await ExplainTranscriber.words(
                    in: voice, language: language,
                    prompt: ExplainSupport.speechPrompt(
                        names: UserDefaults.standard.string(forKey: DefaultsKey.captureExplainWords) ?? "",
                        windows: places.compactMap(\.place.window), typed: notes, language: language))
                segments = ExplainSupport.sentences(from: words)
                if segments.isEmpty {
                    // .some: the mic sent only digital silence the whole take.
                    note = silentMic.map { ExplainSupport.silentMicNote($0) } ?? "(No speech was heard.)"
                }
            } catch {
                note = "(My voice couldn’t be turned into text: \(error.localizedDescription))"
                NSLog("Vorssaint Explain: transcription failed: %@", String(describing: error))
            }
        } else {
            note = "(No microphone access, so there is no voice, only frames.)"
        }

        // Like the speech, only on a take's first recovery.
        var plain = frames.map(\.frame)
        if transcribes { plain = await highlighted(frames, selections: selections) }
        let clicks = ExplainSupport.clicks(clicks, outsideHighlightsIn: plain)
        let places = ExplainSupport.tidied(places)
        let entries = ExplainSupport.withPauses(
            ExplainSupport.withNotes(ExplainSupport.withColors(
                ExplainSupport.withClicks(
                    ExplainSupport.withPlaces(ExplainSupport.entries(frames: plain, segments: segments, language: language),
                                              frames: plain, places: places),
                    frames: plain, clicks: clicks),
                frames: plain, picks: colors), frames: plain, notes: notes),
            frames: plain, pauses: pauses)
        if transcribes {
            let listed = entries.compactMap { entry -> Int? in
                guard case .frame(let index) = entry,
                      ExplainSupport.wantsNearby(plain[index], clicks: clicks) else { return nil }
                return index
            }
            let lines = await ExplainScreenReader.readAll(listed) { index in
                guard let pointer = frames[index].frame.pointer,
                      let image = ExplainScreenReader.image(at: frames[index].file) else { return nil }
                return await ExplainScreenReader.line(in: image, at: pointer, scale: frames[index].scale,
                                                      recognize: ExplainScreenReader.liveText)
            }
            for (index, line) in lines { plain[index].nearby = line }
        }
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: output, withIntermediateDirectories: true)
        } catch {
            NSLog("Vorssaint Explain: %@", error.localizedDescription)
            return nil
        }

        var paths: [Int: String] = [:]
        var number = 0
        for entry in entries {
            guard case .frame(let index) = entry else { continue }
            number += 1
            let raw = frames[index]
            let file = output.appendingPathComponent(ExplainSupport.frameFileName(index: number, time: raw.frame.time))
            do {
                try ExplainFrameMarker.write(source: raw.file, to: file, pointer: raw.frame.pointer,
                                             isClick: raw.frame.isClick, scale: raw.scale, arrow: arrow)
                paths[index] = file.path
            } catch {
                NSLog("Vorssaint Explain: frame %d: %@", number, error.localizedDescription)
            }
        }
        let kept = entries.filter { entry in
            if case .frame(let index) = entry { return paths[index] != nil }
            return true
        }
        // The moments in between, for an agent that needs one.
        let more = output.appendingPathComponent("more", isDirectory: true)
        let extra = ExplainSupport.extraFrames(plain, listed: Set(paths.keys))
        if !extra.isEmpty { try? manager.createDirectory(at: more, withIntermediateDirectories: true) }
        var extraCount = 0
        for index in extra {
            let raw = frames[index]
            let name = ExplainSupport.extraFileName(number: extraCount + 1, time: raw.frame.time)
            if (try? ExplainFrameMarker.write(source: raw.file, to: more.appendingPathComponent(name),
                                              pointer: raw.frame.pointer, isClick: raw.frame.isClick,
                                              scale: raw.scale, arrow: arrow)) != nil { extraCount += 1 }
        }
        let notes = [recoveredNote, note].compactMap { $0 }
        let text = ExplainSupport.markdown(entries: kept, frames: plain, duration: duration,
                                           framePath: { paths[$0] ?? "" },
                                           noSpeechNote: notes.isEmpty ? nil : notes.joined(separator: "\n"),
                                           clicks: clicks, places: places,
                                           morePictures: extraCount > 0 ? more.path + "/" : nil, language: language)
        let file = output.appendingPathComponent(ExplainSupport.recordingFileName(folder: output.lastPathComponent))
        do {
            try text.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            NSLog("Vorssaint Explain: %@", error.localizedDescription)
            return nil
        }
        if let voice, voice.path.hasPrefix(work.path) {
            let m4a = output.appendingPathComponent("voice.m4a")
            try? manager.removeItem(at: m4a)
            if voice.pathExtension.lowercased() == "m4a" {
                try? manager.moveItem(at: voice, to: m4a)
            } else if !encodeVoice(voice, to: m4a) {
                // Keep the voice even if it couldn't be compressed.
                try? manager.removeItem(at: m4a)
                let kept = output.appendingPathComponent("voice." + voice.pathExtension)
                try? manager.removeItem(at: kept)
                try? manager.moveItem(at: voice, to: kept)
            }
        }
        try? manager.removeItem(at: work)
        return (text, file)
    }

    /// The frames with the text that was highlighted in them: as the app
    /// reported it, else read off the picture.
    nonisolated private static func highlighted(_ frames: [ExplainFrameSampler.RawFrame],
                                                selections: [ExplainSupport.Selection]) async -> [ExplainSupport.Frame] {
        let plain = frames.map(\.frame)
        var texts: [Int: String] = [:]
        var unread: [Int] = []
        for index in plain.indices where plain[index].selecting != nil {
            texts[index] = ExplainSupport.selection(for: plain[index], in: selections)
            if texts[index] == nil { unread.append(index) }
        }
        let read = await ExplainScreenReader.readAll(unread) { index in
            let frame = frames[index].frame
            guard let from = frame.selecting?.from,
                  let image = ExplainScreenReader.image(at: frames[index].file) else { return nil }
            return await ExplainScreenReader.highlightedText(in: image, near: [frame.pointer, from].compactMap { $0 },
                                                             recognize: ExplainScreenReader.liveText)
        }
        return ExplainSupport.withHighlights(plain, texts: texts.merging(read) { reported, _ in reported })
    }

    /// Compresses the recorded PCM voice into a small AAC `.m4a`.
    nonisolated static func encodeVoice(_ source: URL, to target: URL) -> Bool {
        do {
            let input = try AVAudioFile(forReading: source)
            let format = input.processingFormat
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: format.channelCount,
                AVEncoderBitRateKey: 64_000,
            ]
            var output: AVAudioFile? = try AVAudioFile(forWriting: target, settings: settings,
                                                       commonFormat: format.commonFormat,
                                                       interleaved: format.isInterleaved)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_768) else { return false }
            while input.framePosition < input.length {
                try input.read(into: buffer)
                if buffer.frameLength == 0 { break }
                try output?.write(from: buffer)
            }
            output = nil // closes the file
            return (try? AVAudioFile(forReading: target).length) ?? 0 > 0
        } catch {
            NSLog("Vorssaint Explain: couldn’t compress the voice: %@", error.localizedDescription)
            return false
        }
    }

    // MARK: - Crash recovery

    /// Turns takes a crash, kill or quit left half-written into normal
    /// recordings, at launch. Each take gets three tries: the second skips
    /// the speech-to-text (in case that is what brought the app down), and
    /// after the third the raw folder is moved where Marcus can see it.
    func recoverUnfinished() {
        guard !isRecovering else { return }
        let active = workFolder?.lastPathComponent
        let folders = ExplainJournal.unfinished(in: outputRoot).filter { $0.lastPathComponent != active }
        guard !folders.isEmpty else { return }
        isRecovering = true
        let arrow = ExplainFrameMarker.Arrow.current()
        let root = outputRoot
        Task { @MainActor in
            for folder in folders {
                let file = await Self.recover(folder, outputRoot: root, arrow: arrow)
                if let file, self.notifiesRecovery {
                    Notifier.post(title: "Explain recording recovered",
                                  body: "Vorssaint stopped while you were recording. What was saved is in "
                                      + "Pictures › Explain › \(file.deletingLastPathComponent().lastPathComponent).")
                }
                self.onRecover?(file)
            }
            self.isRecovering = false
        }
    }

    nonisolated private static func recover(_ folder: URL, outputRoot: URL,
                                            arrow: ExplainFrameMarker.Arrow?) async -> URL? {
        let attempt = ExplainJournal.noteAttempt(in: folder)
        guard attempt <= 3, let take = ExplainJournal.load(folder) else {
            giveUp(on: folder, outputRoot: outputRoot)
            return nil
        }
        let name = ExplainSupport.folderName(for: take.session.started)
        let output = outputRoot.appendingPathComponent(name, isDirectory: true)
        let note = "(Vorssaint stopped while this was recording, so it was saved afterwards: "
            + "everything up to \(ExplainSupport.timestamp(take.duration)).)"
        let result = await finish(frames: take.frames, places: take.places, clicks: take.clicks,
                                  selections: take.selections,
                                  colors: take.colors, notes: take.notes, pauses: take.pauses,
                                  voice: take.voice, duration: take.duration,
                                  language: ExplainLanguage.saved(take.session.language), arrow: arrow,
                                  work: folder, output: output, recoveredNote: note,
                                  transcribes: attempt == 1)
        if result == nil, attempt >= 3 { giveUp(on: folder, outputRoot: outputRoot) }
        return result?.file
    }

    /// Moves a take that can't be saved out of the hidden folder, so its
    /// voice and frames are still there to open by hand.
    nonisolated private static func giveUp(on folder: URL, outputRoot: URL) {
        let started = ExplainJournal.readSession(folder)?.started ?? Date()
        var target = outputRoot.appendingPathComponent(ExplainSupport.folderName(for: started) + " (unsaved)")
        if FileManager.default.fileExists(atPath: target.path) {
            target = outputRoot.appendingPathComponent(folder.lastPathComponent + " (unsaved)")
        }
        try? FileManager.default.moveItem(at: folder, to: target)
        NSLog("Vorssaint Explain: couldn’t recover a recording; its files are in %@", target.path)
    }

    /// On quit mid-take: close the voice file and the journal so the next
    /// launch recovers the take whole.
    func prepareForTermination() {
        outputMute.restoreNow()
        releaseBoothMic()
        guard state == .recording || state == .starting else { return }
        audio?.stop()
        audio = nil
        if let clock { journal?.progress(clock.elapsed(at: ProcessInfo.processInfo.systemUptime), force: true) }
        journal?.close()
        journal = nil
    }

    // MARK: - Deliver

    /// The saved recording being sent; still set at launch if the app went
    /// down before it knew how that ended.
    private static let sendingKey = "explainSendingFile"

    /// Sends the saved recording to Ghost. If that fails the
    /// file is copied, as after a normal stop, so it can be pasted by hand.
    private func sendToGhost(_ recording: (text: String, file: URL), project: ExplainGhost.Project?,
                             chats: Task<[ExplainSupport.OpenChat], Never>?) async {
        UserDefaults.standard.set(recording.file.path, forKey: Self.sendingKey)
        defer { UserDefaults.standard.removeObject(forKey: Self.sendingKey) }
        let title = ExplainSupport.chatTitle(
            markdown: recording.text, fallback: recording.file.deletingPathExtension().lastPathComponent)
        do {
            try await ExplainGhost.send(file: recording.file, markdown: recording.text, title: title, to: project,
                                        chats: chats) { [weak self] word in
                self?.toolbar.model.savingLabel = word
            }
            closeBar()
        } catch {
            deliver(file: recording.file, pastes: false)
            closeBar()
            NSSound.beep()
            Notifier.post(title: "Couldn’t start a Ghost chat",
                          body: "\(error.localizedDescription) Your recording is saved and copied: "
                              + "paste it into a chat with ⌘V.")
        }
    }

    /// Copies `recording.md` the way Finder copies a file (its URL, with
    /// the file name as the text), so a chat box such as Ghost's attaches it
    /// as one file instead of a wall of text; a terminal pastes its path.
    /// Then pastes it if the app in front has a text box with the caret in
    /// it. The file stays on the clipboard either way.
    private func deliver(file: URL, pastes: Bool = true) {
        pasteboard.clearContents()
        pasteboard.declareVorssaintSource()
        let filenames = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        pasteboard.addTypes([.fileURL, filenames, .string], owner: nil)
        guard pasteboard.setString(file.absoluteString, forType: .fileURL) else {
            fail("Couldn’t copy the recording.")
            return
        }
        pasteboard.setPropertyList([file.path], forType: filenames)
        pasteboard.setString(file.lastPathComponent, forType: .string)
        // Another app (Timeline) posts it itself: pasting would add it twice.
        guard pastes, claimedBy == nil, pastesIntoTextBox, let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let pid = app.processIdentifier
        let electron = ExplainPasteTarget.isElectron(app)
        Task.detached(priority: .userInitiated) {
            let hasTextBox = ExplainPasteTarget.hasFocusedTextInput(processID: pid, isElectron: electron)
            guard hasTextBox else { return }
            await MainActor.run { _ = TransientPaste.shared.pasteCurrentContents() }
        }
    }

    private func releaseBoothMic() {
        guard holdsBoothMic else { return }
        holdsBoothMic = false
        BoothService.shared.releaseRecording()
    }

    private func fail(_ message: String) {
        NSLog("Vorssaint Explain: %@", message)
        outputMute.restore()
        releaseBoothMic()
        state = .idle
        requestedBy = nil
        NSSound.beep()
        if takeID != nil { announceEnd("failed") }
        claimedBy = nil
    }
}

/// Takes the frames while Explain records, on its own queue: five times a second
/// when the screen or pointer changed (or two seconds passed), and on every
/// click. Each is written to the work folder as a JPEG with the pointer's
/// place noted; marking and picking happen after the recording.
final class ExplainFrameSampler: @unchecked Sendable {
    typealias RawFrame = ExplainJournal.LoggedFrame

    /// Past this many, only frames of a changed screen are kept (2.5 a
    /// second over the hour limit; frames are only kept when something moved).
    private static let maximumFrames = 9_000

    private let feed: ExplainScreenFeed
    private let folder: URL
    private let clock: ExplainClock
    private let journal: ExplainJournal.Writer?
    private let queue = DispatchQueue(label: "com.vorssaint.explain.frames", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    // Only touched on `queue`.
    private var frames: [RawFrame] = []
    private var lastStored: TimeInterval = -.infinity
    private var lastGlobalPointer: CGPoint?

    init(feed: ExplainScreenFeed, folder: URL, clock: ExplainClock, journal: ExplainJournal.Writer?) {
        self.feed = feed
        self.folder = folder
        self.clock = clock
        self.journal = journal
    }

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.3, repeating: 0.2, leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in
            self?.capture(at: CGEvent(source: nil)?.location ?? .zero,
                          uptime: ProcessInfo.processInfo.systemUptime, isClick: false)
        }
        timer.resume()
        self.timer = timer
    }

    func click(at point: CGPoint, uptime: TimeInterval) {
        queue.async { self.capture(at: point, uptime: uptime, isClick: true) }
    }

    /// Just after a pen stroke, so the line is in the frame.
    func drawing(at point: CGPoint, uptime: TimeInterval, inkCleared: Bool) {
        queue.async { self.capture(at: point, uptime: uptime, isClick: false, isDrawing: true, inkCleared: inkCleared) }
    }

    /// Words were just typed on the screen. Waits for the picture: a pause may
    /// follow at once, and nothing is taken after it.
    func typed(at point: CGPoint, uptime: TimeInterval) {
        queue.sync { self.capture(at: point, uptime: uptime, isClick: false, isDrawing: true) }
    }

    /// Just after a drag or double click from `start`, which began at `since`.
    func selected(from start: CGPoint, since: TimeInterval, to point: CGPoint, uptime: TimeInterval) {
        queue.async { self.capture(at: point, uptime: uptime, isClick: false, selection: (start, since)) }
    }

    func stop() -> [RawFrame] {
        timer?.cancel()
        timer = nil
        return queue.sync { frames }
    }

    private func capture(at point: CGPoint, uptime: TimeInterval, isClick: Bool, isDrawing: Bool = false,
                         inkCleared: Bool = false, selection: (from: CGPoint, since: TimeInterval)? = nil) {
        guard let time = clock.time(at: uptime), let picture = feed.picture(at: point) else { return }
        let signature = Self.signature(of: picture.image)
        let bounds = picture.displayBounds
        let scale = picture.scale
        let pointer = CGPoint(x: (point.x - bounds.minX) * scale, y: (point.y - bounds.minY) * scale)

        if !isClick, !isDrawing, selection == nil, let last = frames.last {
            let moved = lastGlobalPointer.map { hypot($0.x - point.x, $0.y - point.y) > 20 } ?? true
            let changed = ExplainSupport.difference(signature, last.frame.signature) > 2
            let due = uptime - lastStored >= 2
            guard moved || changed || due else { return }
            if frames.count >= Self.maximumFrames, !changed { return }
        }

        let file = folder.appendingPathComponent(String(format: "raw-%05d.jpg", frames.count))
        guard Self.writeJPEG(picture.image, to: file) else { return }
        let selecting = selection.map {
            ExplainSupport.Frame.Selecting(since: clock.time(at: $0.since) ?? time,
                                           from: CGPoint(x: ($0.from.x - bounds.minX) * scale,
                                                         y: ($0.from.y - bounds.minY) * scale))
        }
        let frame = ExplainSupport.Frame(time: time, pointer: pointer,
                                         isClick: isClick, signature: signature, isDrawing: isDrawing,
                                         inkCleared: inkCleared, selecting: selecting)
        frames.append(RawFrame(frame: frame, file: file, scale: scale))
        journal?.frame(frame, file: file, scale: scale)
        lastStored = uptime
        lastGlobalPointer = point
    }

    static func signature(of image: CGImage) -> [UInt8] {
        let size = ExplainSupport.signatureSize
        var pixels = [UInt8](repeating: 0, count: size.width * size.height)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: size.width, height: size.height,
                                          bitsPerComponent: 8, bytesPerRow: size.width,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        }
        return pixels
    }

    private static func writeJPEG(_ image: CGImage, to url: URL) -> Bool {
        guard let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        return CGImageDestinationFinalize(output)
    }
}
