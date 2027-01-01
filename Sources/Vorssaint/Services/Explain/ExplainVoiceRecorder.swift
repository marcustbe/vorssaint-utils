// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AudioToolbox
import CoreAudio
import Foundation
import os

/// The microphone an Explain take records from.
///
/// Opening the AirPods mic switches the AirPods to call mode (24 kHz mono)
/// until about three seconds after it closes, which makes all sound bad.
/// So when the default input is a Bluetooth one, the first other mic in the
/// Audio priority list is used instead. Any other default input is left alone.
enum ExplainMicrophone {
    struct Choice {
        /// Nil records from the default input, whatever that is.
        var pinnedUID: String?
        var name: String?
        /// The take opens a Bluetooth mic, so its output goes into call mode.
        var isBluetooth: Bool
    }

    /// The mic he picked in the bar's menu while it is connected, else automatic.
    static func choose() -> Choice {
        let connected = inputs()
        let picked = UserDefaults.standard.string(forKey: DefaultsKey.captureExplainMic) ?? ""
        if let mic = connected.first(where: { $0.uid == picked }) {
            return Choice(pinnedUID: mic.uid, name: mic.name, isBluetooth: mic.kind == .bluetooth)
        }
        return automatic(connected)
    }

    /// What the bar's microphone menu lists: the mics, the picked one (nil:
    /// automatic) and the one automatic would use.
    static func menu() -> (mics: [ExplainMic], picked: String?, automatic: String?) {
        let connected = inputs()
        let picked = UserDefaults.standard.string(forKey: DefaultsKey.captureExplainMic) ?? ""
        return (connected, connected.contains { $0.uid == picked } ? picked : nil, automatic(connected).name)
    }

    private static func automatic(_ connected: [ExplainMic]) -> Choice {
        let current = defaultInputUID().flatMap { uid in connected.first { $0.uid == uid } }
        let priority = Defaults.sanitizedAudioPriorityUIDs(
            UserDefaults.standard.array(forKey: DefaultsKey.audioPriorityInputUIDs) ?? [])
        if let pick = ExplainMic.pinned(insteadOf: current, connected: connected, priority: priority,
                                        lidClosed: BrightnessService.lidClosed() ?? false) {
            return Choice(pinnedUID: pick.uid, name: pick.name, isBluetooth: false)
        }
        return Choice(pinnedUID: nil, name: current?.name, isBluetooth: current?.kind == .bluetooth)
    }

    /// Every connected device with an input.
    private static func inputs() -> [ExplainMic] {
        var address = globalAddress(kAudioHardwarePropertyDevices)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return [] }
        return devices.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size).compactMap { device in
            guard hasInput(device), let uid = string(device, kAudioDevicePropertyDeviceUID),
                  // Combined devices that apps and macOS make for themselves.
                  !uid.hasPrefix("CADefaultDevice"), !uid.hasPrefix(BoothCA.aggregatePrefix) else { return nil }
            return ExplainMic(uid: uid, name: string(device, kAudioObjectPropertyName) ?? uid,
                              kind: .init(transportType: transportType(of: device)))
        }
    }

    private static func defaultInputUID() -> String? {
        var address = globalAddress(kAudioHardwarePropertyDefaultInputDevice)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                         &size, &device) == noErr, device != kAudioObjectUnknown else { return nil }
        return string(device, kAudioDevicePropertyDeviceUID)
    }

    static func transportType(of device: AudioDeviceID) -> UInt32 {
        var address = globalAddress(kAudioDevicePropertyTransportType)
        var type = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &type) == noErr else { return 0 }
        return type
    }

    private static func hasInput(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                 mScope: kAudioDevicePropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func string(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = globalAddress(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func globalAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
}

/// Records the voice to a 24 kHz mono PCM CAF file, like the
/// AVAudioRecorder it replaced, but from a chosen microphone: that one can
/// only use the default input. If the mic stops sending (unplugged mid-take),
/// it goes on in the same file from another one, with silence for the gap so
/// the voice stays in step with the frames.
///
/// Another mic can be picked while it records. The old one keeps recording
/// until the new one really sends sound (AirPods take a second or two), so no
/// word is lost; the new sound is joined on at its own moment.
///
/// Used from the main thread; only `State` is shared with the audio thread.
final class ExplainVoiceRecorder {
    static let sampleRate = 24_000.0
    /// No sound data for this long means the mic is gone. Longer than a
    /// Bluetooth mic takes to open.
    static let stallLimit: TimeInterval = 3
    /// A picked mic that sends nothing for this long isn't switched to.
    static let switchLimit: TimeInterval = 6

    /// One open microphone.
    private struct Input {
        let queue: AudioQueueRef
        /// Kept alive until its queue is disposed.
        let tap: Tap
        let choice: ExplainMicrophone.Choice
    }

    let url: URL
    private(set) var microphone: ExplainMicrophone.Choice
    /// A Bluetooth mic was opened at some point in the take.
    private(set) var usedBluetooth = false
    /// Another picked mic took over (true), or never sent anything (false).
    var onSwitch: ((Bool) -> Void)?
    private let writer: Writer
    private var input: Input?
    /// The picked mic while it opens.
    private var next: (input: Input, since: TimeInterval)?
    /// Picked while paused: opened on resume.
    private var wanted: ExplainMicrophone.Choice?
    private var isPaused = false

    /// Starts recording; nil when no microphone could be opened. What it
    /// hears before `silentUntil` (uptime) is written as silence.
    init?(url: URL, microphone: ExplainMicrophone.Choice, silentUntil: TimeInterval = 0) {
        guard let writer = Writer(url: url) else { return nil }
        writer.setSilentUntil(silentUntil)
        self.url = url
        self.microphone = microphone
        self.writer = writer
        writer.onJoin = { [weak self] in DispatchQueue.main.async { self?.finishSwitch() } }
        if record(from: microphone) { return }
        // The chosen mic wouldn't open: the default one, as before.
        if microphone.pinnedUID != nil,
           record(from: .init(pinnedUID: nil, name: nil, isBluetooth: true)) { return }
        writer.close()
        return nil
    }

    deinit { stop() }

    func pause() {
        finishSwitch()
        guard !isPaused else { return }
        isPaused = true
        if let next {
            wanted = next.input.choice
            dropNext()
        }
        if let input { AudioQueuePause(input.queue) }
    }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        writer.touch()
        if let input { AudioQueueStart(input.queue, nil) }
        if let choice = wanted {
            wanted = nil
            if !change(to: choice) { onSwitch?(false) }
        }
    }

    /// Records from another mic from now on, in the same file. False when it
    /// couldn't be opened: the old one goes on.
    func change(to choice: ExplainMicrophone.Choice) -> Bool {
        finishSwitch()
        if isPaused {
            wanted = choice
            return true
        }
        dropNext()
        guard let opened = open(choice, prepare: { self.writer.expect($0) }) else {
            writer.expect(nil)
            return false
        }
        next = (opened, ProcessInfo.processInfo.systemUptime)
        return true
    }

    /// See `init`: once it is known when the start tick is over.
    func setSilentUntil(_ uptime: TimeInterval) { writer.setSilentUntil(uptime) }

    func stop() {
        dropNext()
        close(input)
        input = nil
        writer.close()
    }

    /// The loudest sample since the last call, in dB (-160 is digital silence).
    func takePeakDecibels() -> Float { writer.takePeak() }

    /// The peaks (dB) recorded since the last call, one per
    /// `ExplainVoiceMeter.interval`: what the bar's waveform shows.
    func takeLevels() -> [Float] { writer.takeLevels() }

    /// Call now and then while recording: moves to another mic when this one
    /// has gone quiet. Returns true when it did.
    func recoverIfStalled() -> Bool {
        finishSwitch()
        if let next {
            guard ProcessInfo.processInfo.systemUptime - next.since > Self.switchLimit else { return false }
            NSLog("Vorssaint Explain: nothing came from %@, staying on %@",
                  next.input.choice.name ?? "the picked microphone", microphone.name ?? "the microphone")
            dropNext()
            onSwitch?(false)
        }
        guard !isPaused, writer.idleTime > Self.stallLimit else { return false }
        NSLog("Vorssaint Explain: no sound data from %@, opening the microphone again", microphone.name ?? "the microphone")
        close(input)
        input = nil
        writer.padGap()
        let choice = ExplainMicrophone.choose()
        if !record(from: choice), choice.pinnedUID != nil {
            _ = record(from: .init(pinnedUID: nil, name: nil, isBluetooth: true))
        }
        return true
    }

    /// Makes `choice` the mic the file is written from, straight away.
    private func record(from choice: ExplainMicrophone.Choice) -> Bool {
        guard let opened = open(choice, prepare: { self.writer.listen(to: $0) }) else { return false }
        input = opened
        microphone = choice
        return true
    }

    /// The new mic's sound is in the file: lets go of the old one.
    private func finishSwitch() {
        guard let next, writer.isListening(to: next.input.tap) else { return }
        let old = input
        input = next.input
        microphone = next.input.choice
        self.next = nil
        close(old)
        onSwitch?(true)
    }

    private func dropNext() {
        guard let next else { return }
        self.next = nil
        // It may have taken over a moment ago, so the old one must go instead.
        if writer.forget(next.input.tap) {
            close(next.input)
        } else {
            close(input)
            input = next.input
            microphone = next.input.choice
        }
    }

    /// Opens a mic and starts it; `prepare` tells the writer about it first.
    private func open(_ choice: ExplainMicrophone.Choice, prepare: (Tap) -> Void) -> Input? {
        var format = Writer.format
        var made: AudioQueueRef?
        let tap = Tap(writer: writer)
        let callback: AudioQueueInputCallback = { client, queue, buffer, start, _, _ in
            guard let client else { return }
            let tap = Unmanaged<Tap>.fromOpaque(client).takeUnretainedValue()
            tap.writer.write(buffer.pointee.mAudioData, bytes: buffer.pointee.mAudioDataByteSize,
                             startedAt: start.pointee, from: tap)
            // Fails once the queue is stopping, which is fine.
            AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
        }
        guard AudioQueueNewInput(&format, callback, Unmanaged.passUnretained(tap).toOpaque(),
                                 nil, nil, 0, &made) == noErr, let queue = made else { return nil }
        var status = noErr
        if let uid = choice.pinnedUID {
            var value = uid as CFString
            status = withUnsafePointer(to: &value) {
                AudioQueueSetProperty(queue, kAudioQueueProperty_CurrentDevice, $0, UInt32(MemoryLayout<CFString>.size))
            }
        }
        // Tenth-of-a-second buffers: little is lost if the app dies.
        let bytes = UInt32(Self.sampleRate / 10) * format.mBytesPerFrame
        for _ in 0..<4 where status == noErr {
            var buffer: AudioQueueBufferRef?
            status = AudioQueueAllocateBuffer(queue, bytes, &buffer)
            if status == noErr, let buffer { status = AudioQueueEnqueueBuffer(queue, buffer, 0, nil) }
        }
        prepare(tap)
        if status == noErr { status = AudioQueueStart(queue, nil) }
        guard status == noErr else {
            NSLog("Vorssaint Explain: couldn’t record from %@ (%d)", choice.name ?? "the default microphone", status)
            AudioQueueDispose(queue, true)
            return nil
        }
        if choice.isBluetooth { usedBluetooth = true }
        return Input(queue: queue, tap: tap, choice: choice)
    }

    /// Waits for the last buffers, so nothing writes after it returns.
    private func close(_ input: Input?) {
        guard let input else { return }
        AudioQueueStop(input.queue, true)
        AudioQueueDispose(input.queue, true)
    }

    /// What an open mic's callback is handed, so the writer knows which one
    /// the sound comes from.
    private final class Tap: Sendable {
        let writer: Writer
        init(writer: Writer) { self.writer = writer }
    }

    /// The file and the meter, written from the audio thread.
    private final class Writer: @unchecked Sendable {
        static let format = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
            mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        /// A new mic may send zeros while it wakes up. Past this they are
        /// taken as they are (a virtual mic nobody feeds).
        private static let wakeLimit: TimeInterval = 1.5
        private static let maximumLevels = 8

        private struct State {
            var file: AudioFileID?
            var offset: Int64 = 0
            var peak = 0
            var levels: [Float] = []
            var silentUntil: TimeInterval = 0
            var lastData = ProcessInfo.processInfo.systemUptime
            /// Up to when the file covers the sound, by the mic's own clock: a
            /// buffer arrives some time after it was heard. A new mic's first
            /// sound is joined on here.
            var heardUntil = ProcessInfo.processInfo.systemUptime
            /// When recording last went on (after a pause or a gap).
            var resumedAt: TimeInterval = 0
            /// The mic whose sound is written.
            var current: ObjectIdentifier?
            /// The picked mic, until its first sound.
            var coming: ObjectIdentifier?
            var comingSince: TimeInterval?
        }
        private let state: OSAllocatedUnfairLock<State>
        /// Called on the audio thread when the picked mic took over. Set
        /// before the first mic opens.
        var onJoin: (() -> Void)?

        init?(url: URL) {
            var format = Self.format
            var file: AudioFileID?
            guard AudioFileCreateWithURL(url as CFURL, kAudioFileCAFType, &format, .eraseFile, &file) == noErr,
                  let file else { return nil }
            state = OSAllocatedUnfairLock(uncheckedState: State(file: file))
        }

        var idleTime: TimeInterval {
            ProcessInfo.processInfo.systemUptime - state.withLockUnchecked { $0.lastData }
        }

        func touch() {
            state.withLockUnchecked { Self.goOn(&$0) }
        }

        func setSilentUntil(_ uptime: TimeInterval) {
            state.withLockUnchecked { $0.silentUntil = uptime }
        }

        func listen(to tap: Tap) {
            state.withLockUnchecked { state in
                state.current = ObjectIdentifier(tap)
                Self.goOn(&state)
            }
        }

        func isListening(to tap: Tap) -> Bool {
            state.withLockUnchecked { $0.current == ObjectIdentifier(tap) }
        }

        /// Takes over from the current mic with its first sound.
        func expect(_ tap: Tap?) {
            state.withLockUnchecked { state in
                state.coming = tap.map { ObjectIdentifier($0) }
                state.comingSince = nil
            }
        }

        /// False when it already took over.
        func forget(_ tap: Tap) -> Bool {
            state.withLockUnchecked { state in
                guard state.current != ObjectIdentifier(tap) else { return false }
                state.coming = nil
                return true
            }
        }

        private static func goOn(_ state: inout State) {
            let now = ProcessInfo.processInfo.systemUptime
            state.lastData = now
            state.heardUntil = now
            state.resumedAt = now
        }

        func write(_ data: UnsafeMutableRawPointer, bytes: UInt32, startedAt stamp: AudioTimeStamp, from tap: Tap) {
            guard bytes > 0 else { return }
            let samples = UnsafeMutableBufferPointer(start: data.assumingMemoryBound(to: Int16.self), count: Int(bytes) / 2)
            // The buffer ends about now, so its start lies its length back.
            let now = ProcessInfo.processInfo.systemUptime
            let length = Double(samples.count) / sampleRate
            let heard = stamp.mFlags.contains(.hostTimeValid)
                ? Double(AudioConvertHostTimeToNanos(stamp.mHostTime)) / 1e9 : now - length
            let isAwake = samples.contains { $0 != 0 }
            let blank = ExplainSupport.silentSamples(count: samples.count, rate: sampleRate, endingAt: now,
                                                     silentUntil: state.withLockUnchecked { $0.silentUntil })
            for index in 0..<blank { samples[index] = 0 }
            let levels = Self.levels(samples)
            var peak = 0
            for sample in samples { peak = max(peak, abs(Int(sample))) }
            let joined = state.withLockUnchecked { state -> Bool in
                let id = ObjectIdentifier(tap)
                var skip = 0
                let joins = id != state.current
                if joins {
                    guard id == state.coming else { return false }
                    let since = state.comingSince ?? now
                    state.comingSince = since
                    guard isAwake || now - since > Self.wakeLimit else { return false }
                    state.current = id
                    state.coming = nil
                    let join = ExplainMicSwitch.join(coveredUntil: state.heardUntil, from: min(heard, now),
                                                     count: samples.count, rate: sampleRate)
                    Self.appendSilence(join.silence, to: &state)
                    skip = join.skip
                    // The old mic's peak says nothing about this one.
                    state.peak = 0
                }
                state.lastData = now
                // A buffer begun before a pause says nothing about now.
                state.heardUntil = heard < state.resumedAt ? now : min(heard + length, now)
                state.peak = max(state.peak, peak)
                state.levels = (state.levels + levels).suffix(Self.maximumLevels)
                Self.append(data + skip * 2, bytes: bytes - UInt32(skip * 2), to: &state)
                return joins
            }
            if joined { onJoin?() }
        }

        /// Silence for the time since the last sound data.
        func padGap() {
            state.withLockUnchecked { state in
                let now = ProcessInfo.processInfo.systemUptime
                Self.appendSilence(Int(max(0, now - state.lastData) * sampleRate), to: &state)
                Self.goOn(&state)
            }
        }

        func takePeak() -> Float {
            Self.decibels(state.withLockUnchecked { state in
                defer { state.peak = 0 }
                return state.peak
            })
        }

        func takeLevels() -> [Float] {
            state.withLockUnchecked { state in
                defer { state.levels = [] }
                return state.levels
            }
        }

        func close() {
            state.withLockUnchecked { state in
                if let file = state.file { AudioFileClose(file) }
                state.file = nil
            }
        }

        private static func decibels(_ peak: Int) -> Float { peak == 0 ? -160 : 20 * log10(Float(peak) / 32_768) }

        private static func levels(_ samples: UnsafeMutableBufferPointer<Int16>) -> [Float] {
            let length = Int(ExplainVoiceMeter.interval * sampleRate)
            return stride(from: 0, to: samples.count, by: length).map { start in
                var peak = 0
                for index in start..<min(start + length, samples.count) { peak = max(peak, abs(Int(samples[index]))) }
                return decibels(peak)
            }
        }

        private static func appendSilence(_ count: Int, to state: inout State) {
            guard count > 0 else { return }
            [Int16](repeating: 0, count: count).withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                append(base, bytes: UInt32(raw.count), to: &state)
            }
        }

        private static func append(_ data: UnsafeRawPointer, bytes: UInt32, to state: inout State) {
            guard bytes > 0, let file = state.file else { return }
            var written = bytes
            if AudioFileWriteBytes(file, false, state.offset, &written, data) == noErr { state.offset += Int64(written) }
        }
    }
}
