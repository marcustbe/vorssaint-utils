// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AVFoundation

/// The two soft ticks of the recording bar: two notes going up as it pops in,
/// the same two going down as it pops out. `start.wav` and `end.wav` in the
/// "Explain Sounds" folder take their place. Played off the main thread, so a sleeping sound output never holds up the start. The first is
/// over before the mic is listened to (`ExplainVoiceRecorder.setSilentUntil`)
/// and the second comes after it closed, so neither is in the recording.
final class ExplainSounds: @unchecked Sendable {
    static let shared = ExplainSounds()

    enum Tick { case start, end }

    /// Off in the headless probe.
    nonisolated(unsafe) static var isEnabled = true
    static let duration: TimeInterval = 0.15

    /// A sleeping output that takes longer than this to wake gets no tick.
    /// Cold CoreAudio / idle DAC wakeups routinely take ~0.45-0.6 s.
    private static let patience: TimeInterval = 1.2
    /// Never hold up the recording bar longer than this waiting for audio wake.
    private static let maxVisualSyncWait: TimeInterval = 0.45
    /// Measured AudioQueue prime time between `AVAudioPlayer.play()` returning
    /// and the first sample reaching CoreAudio.
    private static let audioQueuePrime: TimeInterval = 0.025

    private let queue = DispatchQueue(label: "com.vorssaint.explain.sounds", qos: .userInteractive)
    // Only touched on `queue`.
    private var players: [Tick: AVAudioPlayer] = [:]

    /// Preloads and prepares both sounds off the main thread so the first
    /// recording start doesn't pay file loading and AudioQueue setup cost.
    func warmUp() {
        guard Self.isEnabled else { return }
        queue.async {
            for tick in [Tick.start, .end] where self.players[tick] == nil {
                guard let player = Self.player(tick) else { continue }
                player.prepareToPlay()
                self.players[tick] = player
            }
        }
    }

    /// `onAudible` fires on the main queue right as the sound reaches the
    /// output (after `play()` returns + CoreAudio output latency, capped at
    /// `maxVisualSyncWait`), so the bar pops up in sync with the sound instead
    /// of beating Bluetooth / cold audio wakeups by 200-500 ms.
    ///
    /// `quietAt` gets the uptime from which nothing of the tick can be heard
    /// any more, on the main queue, once it is known (within `patience`, a
    /// moment after the tick started).
    func play(
        _ tick: Tick,
        onAudible: (@MainActor () -> Void)? = nil,
        quietAt: (@MainActor (TimeInterval) -> Void)? = nil
    ) {
        guard Self.isEnabled else {
            MainActor.assumeIsolated {
                onAudible?()
                quietAt?(0)
            }
            return
        }
        let asked = ProcessInfo.processInfo.systemUptime
        let audible = Once(onAudible)
        let answer = Answer(quietAt)
        if onAudible != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.maxVisualSyncWait) {
                MainActor.assumeIsolated { audible.fire() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience) {
            MainActor.assumeIsolated { answer.give(ProcessInfo.processInfo.systemUptime) }
        }
        queue.async {
            var player = self.players[tick] ?? Self.player(tick)
            player?.currentTime = 0
            if player?.play() != true {
                // Output route may have changed since warm-up; rebuild once.
                player = Self.player(tick)
                player?.prepareToPlay()
                player?.play()
            }
            self.players[tick] = player
            let now = ProcessInfo.processInfo.systemUptime
            if tick == .start, now - asked > Self.patience { player?.stop() }
            if onAudible != nil {
                let outputDelay = ExplainOutputMute.outputLatency + Self.audioQueuePrime
                let remainingCap = max(0, Self.maxVisualSyncWait - (now - asked))
                let wait = min(outputDelay, remainingCap)
                if wait <= 0.002 {
                    DispatchQueue.main.async { MainActor.assumeIsolated { audible.fire() } }
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                        MainActor.assumeIsolated { audible.fire() }
                    }
                }
            }
            let length = player?.duration ?? 0
            // The way through the output, the room and the mic.
            let tail = ExplainOutputMute.outputIsBluetooth ? 0.3 : 0.08
            DispatchQueue.main.async {
                MainActor.assumeIsolated { answer.give(now + length + tail) }
            }
        }
    }

    /// Runs a handler at most once on the main actor.
    private final class Once: @unchecked Sendable {
        private var handler: (@MainActor () -> Void)?
        init(_ handler: (@MainActor () -> Void)?) { self.handler = handler }
        @MainActor func fire() {
            let handler = self.handler
            self.handler = nil
            handler?()
        }
    }

    /// His own sound files, kept out of the app and its repository.
    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("com.vorssaint.utils/Explain Sounds", isDirectory: true)

    private static func player(_ tick: Tick) -> AVAudioPlayer? {
        let file = folder?.appendingPathComponent(tick == .start ? "start.wav" : "end.wav")
        // A long file would keep the voice silent for as long as it plays.
        if let file, let own = try? AVAudioPlayer(contentsOf: file), own.duration <= 1 { return own }
        return try? AVAudioPlayer(data: wave(tick))
    }

    /// Passes on the first answer only.
    private final class Answer: @unchecked Sendable {
        private var handler: (@MainActor (TimeInterval) -> Void)?
        init(_ handler: (@MainActor (TimeInterval) -> Void)?) { self.handler = handler }
        @MainActor func give(_ time: TimeInterval) {
            let handler = self.handler
            self.handler = nil
            handler?(time)
        }
    }

    /// Two short, warm notes (D4 to A4, or back), as 16-bit mono WAV.
    static func wave(_ tick: Tick) -> Data {
        let rate = 48_000.0
        let (low, high) = (293.66, 440.0)
        let notes: [(pitch: Double, at: Double, decay: Double, level: Double)] = tick == .start
            ? [(low, 0, 0.022, 0.7), (high, 0.035, 0.028, 1)]
            : [(high, 0, 0.022, 0.7), (low, 0.035, 0.032, 1.1)]
        let count = Int(rate * duration)
        var samples = Data(capacity: count * 2)
        for index in 0..<count {
            let time = Double(index) / rate
            var value = 0.0
            for note in notes where time >= note.at {
                let age = time - note.at
                let turn = 2 * Double.pi * note.pitch * age
                let tone = sin(turn) * exp(-age / note.decay) + 0.12 * sin(2 * turn) * exp(-2 * age / note.decay)
                value += note.level * min(1, age / 0.004) * tone
            }
            value *= 0.2 * min(1, (duration - time) / 0.02)
            withUnsafeBytes(of: Int16(value * Double(Int16.max)).littleEndian) { samples.append(contentsOf: $0) }
        }
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        append(UInt32(36 + samples.count))
        data.append(Data("WAVEfmt ".utf8))
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(rate)); append(UInt32(rate) * 2)
        append(UInt16(2)); append(UInt16(16))
        data.append(Data("data".utf8))
        append(UInt32(samples.count))
        return data + samples
    }
}
