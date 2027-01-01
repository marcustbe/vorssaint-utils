// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AVFoundation
import AppKit
import Combine

/// Booth Mic, carried over from Marcus's Booth app: a MOTIV-style voice chain
/// on the XLR mic (Audient iD14), written to the virtual "Booth Mic" that
/// OBS, Riverside or Zoom record from. The driver is a renamed BlackHole
/// (`Resources/Booth.driver`, installed to /Library/Audio/Plug-Ins/HAL).
/// The engine runs while the tool is installed and switched on, with or
/// without the Settings page open.
enum BoothTone: Int32, CaseIterable, Identifiable {
    case dark = 0, natural, bright
    var id: Int32 { rawValue }
    var title: String { ["Dark", "Natural", "Bright"][Int(rawValue)] }
}

enum BoothCompression: Int32, CaseIterable, Identifiable {
    case off = 0, light, medium, heavy
    var id: Int32 { rawValue }
    var title: String { ["Off", "Light", "Medium", "Heavy"][Int(rawValue)] }
}

// Control sets copied from MOTIV's MV7 support (enums in MOTIV Mix's app.asar).
enum BoothMicPosition: Int32, CaseIterable, Identifiable {
    case near = 0, far
    var id: Int32 { rawValue }
    var title: String { ["Near", "Far"][Int(rawValue)] }
}

enum BoothLoudness: Int32, CaseIterable, Identifiable {
    case quiet = 0, normal, loud
    var id: Int32 { rawValue }
    var title: String { ["Quiet", "Normal", "Loud"][Int(rawValue)] }
}

enum BoothAdaptRate: Int32, CaseIterable, Identifiable {
    case slow = 0, fast
    var id: Int32 { rawValue }
    var title: String { ["Slow", "Fast"][Int(rawValue)] }
}

enum BoothEQContour: Int32, CaseIterable, Identifiable {
    case off = 0, highPass, presence, highPassAndPresence
    var id: Int32 { rawValue }
    var title: String { ["Off", "High pass", "Presence boost", "High pass + presence boost"][Int(rawValue)] }
}

@MainActor
final class BoothService: ObservableObject {
    static let shared = BoothService()

    /// Settings live under `booth.` in Vorssaint's own defaults.
    private static func key(_ name: String) -> String { "booth.\(name)" }

    let engine = BoothAudioEngine()
    private let d = UserDefaults.standard
    private var started = false
    private var available = false
    /// Recordings (Explain) that need Booth Mic to carry sound while it's
    /// switched off; the engine runs while there is one, `isOn` untouched.
    private var recordingHolds = 0
    private var wantsRun: Bool { (isOn && available) || recordingHolds > 0 }

    @Published var devices: [BoothAudioDevice] = []
    @Published var driverInstalled = BoothCA.driverInstalled
    @Published var micAccess: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published var running = false
    @Published var problem: String?
    @Published var installing = false

    @Published var isOn: Bool { didSet { d.set(isOn, forKey: Self.key("isOn")); applyRunState() } }
    @Published var inputUID: String { didSet { d.set(inputUID, forKey: Self.key("inputUID")); restartIfOn() } }
    @Published var inputChannel: Int { didSet { d.set(inputChannel, forKey: Self.key("inputChannel")); restartIfOn() } }

    @Published var tone: BoothTone { didSet { d.set(Int(tone.rawValue), forKey: Self.key("tone")); push() } }
    @Published var warmth: Double { didSet { d.set(warmth, forKey: Self.key("warmth")); push() } }
    @Published var clarity: Double { didSet { d.set(clarity, forKey: Self.key("clarity")); push() } }
    @Published var position: BoothMicPosition { didSet { d.set(Int(position.rawValue), forKey: Self.key("position")); push() } }
    @Published var loudness: BoothLoudness { didSet { d.set(Int(loudness.rawValue), forKey: Self.key("loudness")); push() } }
    @Published var adaptRate: BoothAdaptRate { didSet { d.set(Int(adaptRate.rawValue), forKey: Self.key("adaptRate")); push() } }
    @Published var contour: BoothEQContour { didSet { d.set(Int(contour.rawValue), forKey: Self.key("contour")); push() } }
    @Published var limiter: Bool { didSet { d.set(limiter, forKey: Self.key("limiter")); push() } }
    @Published var compression: BoothCompression { didSet { d.set(Int(compression.rawValue), forKey: Self.key("compression")); push() } }
    @Published var autoLevel: Bool { didSet { d.set(autoLevel, forKey: Self.key("autoLevel")); push() } }
    @Published var gain: Double { didSet { d.set(gain, forKey: Self.key("gain")); push() } }
    @Published var gate: Bool { didSet { d.set(gate, forKey: Self.key("gate")); push() } }
    @Published var monitor: Bool { didSet { d.set(monitor, forKey: Self.key("monitor")); applyMonitor() } }
    /// "" follows the Mac's sound output (AirPods when they're connected).
    @Published var monitorUID: String { didSet { d.set(monitorUID, forKey: Self.key("monitorUID")); applyMonitor() } }
    @Published var monitorProblem: String?
    @Published var bypass = false { didSet { push() } }

    private init() {
        Self.migrateFromBoothApp()
        let d = UserDefaults.standard
        d.register(defaults: [Self.key("isOn"): true, Self.key("inputChannel"): 0, Self.key("tone"): 1,
                              Self.key("warmth"): 0.0, Self.key("clarity"): 0.0, Self.key("position"): 0,
                              Self.key("loudness"): 1, Self.key("adaptRate"): 0, Self.key("contour"): 1,
                              Self.key("limiter"): true, Self.key("compression"): 2, Self.key("autoLevel"): true,
                              Self.key("gain"): 12.0, Self.key("gate"): true, Self.key("monitor"): false])
        isOn = d.bool(forKey: Self.key("isOn"))
        inputUID = d.string(forKey: Self.key("inputUID")) ?? ""
        inputChannel = d.integer(forKey: Self.key("inputChannel"))
        tone = BoothTone(rawValue: Int32(d.integer(forKey: Self.key("tone")))) ?? .natural
        warmth = d.double(forKey: Self.key("warmth"))
        clarity = d.double(forKey: Self.key("clarity"))
        position = BoothMicPosition(rawValue: Int32(d.integer(forKey: Self.key("position")))) ?? .near
        loudness = BoothLoudness(rawValue: Int32(d.integer(forKey: Self.key("loudness")))) ?? .normal
        adaptRate = BoothAdaptRate(rawValue: Int32(d.integer(forKey: Self.key("adaptRate")))) ?? .slow
        contour = BoothEQContour(rawValue: Int32(d.integer(forKey: Self.key("contour")))) ?? .highPass
        limiter = d.bool(forKey: Self.key("limiter"))
        compression = BoothCompression(rawValue: Int32(d.integer(forKey: Self.key("compression")))) ?? .medium
        autoLevel = d.bool(forKey: Self.key("autoLevel"))
        gain = d.double(forKey: Self.key("gain"))
        gate = d.bool(forKey: Self.key("gate"))
        monitor = d.bool(forKey: Self.key("monitor"))
        monitorUID = d.string(forKey: Self.key("monitorUID")) ?? ""
        push()
        engine.monitor.onRateChange = { [weak self] in Task { @MainActor in self?.applyMonitor() } }
    }

    /// Once: the standalone Booth app's settings (its own defaults domain)
    /// become Booth Mic's, so the sound he tuned carries over.
    private static func migrateFromBoothApp() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: key("migrated")) else { return }
        d.set(true, forKey: key("migrated"))
        guard let old = UserDefaults(suiteName: "com.marcustoure.booth") else { return }
        for name in ["isOn", "inputUID", "inputChannel", "tone", "warmth", "clarity", "position", "loudness",
                     "adaptRate", "contour", "limiter", "compression", "autoLevel", "gain", "gate", "monitor",
                     "monitorUID"] {
            if let value = old.object(forKey: name) { d.set(value, forKey: key(name)) }
        }
    }

    // MARK: - Lifecycle

    /// Called whenever preferences change: runs the engine while the tool is
    /// installed, stops it when it is removed.
    func syncWithPreferences() {
        let wanted = AppFeature.boothMic.isAvailable
        // The hub turns Booth Mic on when it's added; pick that up here.
        let savedOn = d.bool(forKey: Self.key("isOn"))
        if savedOn != isOn { isOn = savedOn }
        guard wanted != available else { return }
        available = wanted
        if wanted { start() } else { suspend() }
    }

    func suspend() {
        available = false
        engine.monitor.stop()
        engine.stop()
        running = false
        if recordingHolds > 0 { applyRunState() }
    }

    // MARK: - Recording hold

    /// True when the Mac's default input is Booth Mic.
    static var isDefaultInput: Bool {
        let id: AudioObjectID = BoothCA.get(BoothCA.system, kAudioHardwarePropertyDefaultInputDevice,
                                            default: AudioObjectID(kAudioObjectUnknown))
        return id != kAudioObjectUnknown && BoothCA.string(id, kAudioDevicePropertyDeviceUID) == BoothCA.boothMicUID
    }

    /// A recording is about to read the default input. When that is Booth
    /// Mic and Booth Mic is switched off, nothing writes to it and it only
    /// gives silence (Explain takes on 2026-12-22 came out silent that way),
    /// so the processing runs for the recording. Returns true when it took
    /// a hold, which `releaseRecording` gives back. `uid`: the mic the
    /// recording picked itself, nil for the default input.
    func holdForRecording(from uid: String? = nil) -> Bool {
        // Already running (switched on): it carries sound by itself.
        guard uid.map({ $0 == BoothCA.boothMicUID }) ?? Self.isDefaultInput, !running else { return false }
        refreshDevices()
        pickInputIfNeeded()
        recordingHolds += 1
        applyRunState()
        if !running { NSLog("Vorssaint Booth Mic: couldn’t start for a recording: %@", problem ?? "unknown") }
        return true
    }

    func releaseRecording() {
        guard recordingHolds > 0 else { return }
        recordingHolds -= 1
        if recordingHolds == 0 { applyRunState() }
    }

    private func start() {
        refreshDevices()
        pickInputIfNeeded()
        if !started {
            started = true
            BoothCA.watchDevices { [weak self] in
                Task { @MainActor in self?.devicesChanged() }
            }
            BoothCA.watchDefaultOutput { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.refreshDevices()
                    if self.monitorUID.isEmpty { self.applyMonitor() }
                }
            }
        }
        if isOn { requestMicThenRun() }
    }

    /// Prefer an audio interface over built-in mics.
    private func pickInputIfNeeded() {
        guard inputUID.isEmpty || selectedInput == nil else { return }
        let candidates = inputDevices.filter {
            !$0.name.localizedCaseInsensitiveContains("MacBook") && !$0.name.localizedCaseInsensitiveContains("iPhone")
                && !$0.id.contains("Virtual")
        }
        if let pick = candidates.first(where: { $0.name.contains("iD14") }) ?? candidates.first, inputUID.isEmpty {
            inputUID = pick.id
        }
    }

    var inputDevices: [BoothAudioDevice] {
        devices.filter { $0.inputChannels > 0 && $0.id != BoothCA.boothMicUID && !$0.id.hasPrefix(BoothCA.aggregatePrefix) }
    }

    var selectedInput: BoothAudioDevice? { inputDevices.first { $0.id == inputUID } }

    var outputDevices: [BoothAudioDevice] {
        devices.filter { $0.outputChannels > 0 && !$0.id.hasPrefix("Booth") && !$0.id.hasPrefix(BoothCA.aggregatePrefix) }
    }

    var systemOutputName: String {
        let id = BoothCA.defaultOutput
        return devices.first { $0.objectID == id }?.name ?? "Mac sound output"
    }

    /// Starts or stops listening back on the chosen output.
    func applyMonitor() {
        let want = monitor && running && available && isOn
        engine.monitorOn = want
        guard want else { engine.monitor.stop(); monitorProblem = nil; return }
        let target: AudioObjectID? = monitorUID.isEmpty
            ? BoothCA.defaultOutput : outputDevices.first { $0.id == monitorUID }?.objectID
        guard let target, target != kAudioObjectUnknown else {
            engine.monitor.stop()
            monitorProblem = "Those headphones aren't connected."
            return
        }
        do {
            try engine.monitor.start(deviceID: target, inputRate: BoothAudioEngine.sampleRate)
            monitorProblem = nil
        } catch {
            monitorProblem = error.localizedDescription
        }
    }

    private func devicesChanged() {
        let before = selectedInput != nil
        refreshDevices()
        let now = selectedInput != nil
        if wantsRun && (before != now || !running) { applyRunState() } else { applyMonitor() }
    }

    func refreshDevices() {
        devices = BoothCA.devices()
        driverInstalled = BoothCA.driverInstalled
        micAccess = AVCaptureDevice.authorizationStatus(for: .audio)
    }

    private func push() {
        let p = engine.processor.settings
        var s = p.pointee
        s.bypass = bypass
        s.mute = false
        s.tone = tone.rawValue
        s.warmthDB = Float(warmth)
        s.clarityDB = Float(clarity)
        s.position = position.rawValue
        s.loudness = loudness.rawValue
        s.adaptRate = adaptRate.rawValue
        s.contour = contour.rawValue
        s.limiter = limiter
        s.compression = compression.rawValue
        s.autoLevel = autoLevel
        s.gainDB = Float(gain)
        s.gate = gate
        s.monitor = monitor
        s.version &+= 1
        p.pointee = s
    }

    private func restartIfOn() { if wantsRun { applyRunState() } }

    private func requestMicThenRun() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                Task { @MainActor in
                    self.micAccess = AVCaptureDevice.authorizationStatus(for: .audio)
                    self.applyRunState()
                }
            }
        default:
            applyRunState()
        }
    }

    func applyRunState() {
        micAccess = AVCaptureDevice.authorizationStatus(for: .audio)
        guard wantsRun else {
            engine.stop(); running = false; problem = nil
            applyMonitor()
            return
        }
        if micAccess == .notDetermined { requestMicThenRun(); return }
        do {
            try engine.start(inputUID: inputUID, channel: inputChannel)
            running = true
            applyMonitor()
            problem = micAccess == .denied
                ? "Vorssaint can't hear the mic. Allow it under Privacy & Security → Microphone." : nil
        } catch {
            running = false
            problem = error.localizedDescription
        }
    }

    // MARK: - Driver

    /// Copies the bundled Booth.driver into /Library/Audio/Plug-Ins/HAL (asks
    /// for an admin password) and restarts Core Audio.
    func installDriver() {
        guard let driver = Bundle.main.url(forResource: "Booth", withExtension: "driver") else {
            problem = "The Booth Mic driver is missing from Vorssaint."
            return
        }
        installing = true
        let src = driver.path.replacingOccurrences(of: "'", with: "'\\''")
        let shell = "rm -rf /Library/Audio/Plug-Ins/HAL/Booth.driver && cp -R '\(src)' /Library/Audio/Plug-Ins/HAL/ && killall -9 coreaudiod"
        let script = "do shell script \"\(shell.replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"
        Task.detached {
            var err: NSDictionary?
            NSAppleScript(source: script)?.executeAndReturnError(&err)
            let failed = err != nil
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await MainActor.run {
                self.installing = false
                self.refreshDevices()
                if failed && !self.driverInstalled { self.problem = "Booth Mic wasn't installed." }
                self.applyRunState()
            }
        }
    }

    func openMicPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }
}
