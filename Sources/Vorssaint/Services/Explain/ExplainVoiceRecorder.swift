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

    static func choose() -> Choice {
        let connected = inputs()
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
            guard hasInput(device), let uid = string(device, kAudioDevicePropertyDeviceUID) else { return nil }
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
/// Used from the main thread; only `State` is shared with the audio thread.
final class ExplainVoiceRecorder {
    static let sampleRate = 24_000.0
    /// No sound data for this long means the mic is gone. Longer than a
    /// Bluetooth mic takes to open.
    static let stallLimit: TimeInterval = 3

    let url: URL
    private(set) var microphone: ExplainMicrophone.Choice
    /// A Bluetooth mic was opened at some point in the take.
    private(set) var usedBluetooth = false
    private let writer: Writer
    private var queue: AudioQueueRef?
    private var isPaused = false

    /// Starts recording; nil when no microphone could be opened. What it
    /// hears before `silentUntil` (uptime) is written as silence.
    init?(url: URL, microphone: ExplainMicrophone.Choice, silentUntil: TimeInterval = 0) {
        guard let writer = Writer(url: url) else { return nil }
        writer.setSilentUntil(silentUntil)
        self.url = url
        self.microphone = microphone
        self.writer = writer
        if open(microphone) { return }
        // The chosen mic wouldn't open: the default one, as before.
        if microphone.pinnedUID != nil,
           open(.init(pinnedUID: nil, name: nil, isBluetooth: true)) { return }
        writer.close()
        return nil
    }

    deinit { stop() }

    func pause() {
        guard let queue, !isPaused else { return }
        isPaused = true
        AudioQueuePause(queue)
    }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        writer.touch()
        if let queue { AudioQueueStart(queue, nil) }
    }

    /// See `init`: once it is known when the start tick is over.
    func setSilentUntil(_ uptime: TimeInterval) { writer.setSilentUntil(uptime) }

    func stop() {
        closeQueue()
        writer.close()
    }

    /// The loudest sample since the last call, in dB (-160 is digital silence).
    func takePeakDecibels() -> Float { writer.takePeak() }

    /// Call now and then while recording: moves to another mic when this one
    /// has gone quiet. Returns true when it did.
    func recoverIfStalled() -> Bool {
        guard !isPaused, writer.idleTime > Self.stallLimit else { return false }
        NSLog("Vorssaint Explain: no sound data from %@, opening the microphone again", microphone.name ?? "the microphone")
        closeQueue()
        writer.padGap()
        let next = ExplainMicrophone.choose()
        if !open(next), next.pinnedUID != nil {
            _ = open(.init(pinnedUID: nil, name: nil, isBluetooth: true))
        }
        return true
    }

    private func open(_ choice: ExplainMicrophone.Choice) -> Bool {
        var format = Writer.format
        var made: AudioQueueRef?
        let callback: AudioQueueInputCallback = { client, queue, buffer, _, _, _ in
            guard let client else { return }
            Unmanaged<Writer>.fromOpaque(client).takeUnretainedValue()
                .write(buffer.pointee.mAudioData, bytes: buffer.pointee.mAudioDataByteSize)
            // Fails once the queue is stopping, which is fine.
            AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
        }
        guard AudioQueueNewInput(&format, callback, Unmanaged.passUnretained(writer).toOpaque(),
                                 nil, nil, 0, &made) == noErr, let queue = made else { return false }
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
        writer.touch()
        if status == noErr { status = AudioQueueStart(queue, nil) }
        guard status == noErr else {
            NSLog("Vorssaint Explain: couldn’t record from %@ (%d)", choice.name ?? "the default microphone", status)
            AudioQueueDispose(queue, true)
            return false
        }
        self.queue = queue
        microphone = choice
        if choice.isBluetooth { usedBluetooth = true }
        return true
    }

    /// Waits for the last buffers, so nothing writes after it returns.
    private func closeQueue() {
        guard let queue else { return }
        self.queue = nil
        AudioQueueStop(queue, true)
        AudioQueueDispose(queue, true)
    }

    /// The file and the meter, written from the audio thread.
    private final class Writer: @unchecked Sendable {
        static let format = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
            mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)

        private struct State {
            var file: AudioFileID?
            var offset: Int64 = 0
            var peak = 0
            var silentUntil: TimeInterval = 0
            var lastData = ProcessInfo.processInfo.systemUptime
        }
        private let state: OSAllocatedUnfairLock<State>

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
            state.withLockUnchecked { $0.lastData = ProcessInfo.processInfo.systemUptime }
        }

        func setSilentUntil(_ uptime: TimeInterval) {
            state.withLockUnchecked { $0.silentUntil = uptime }
        }

        func write(_ data: UnsafeMutableRawPointer, bytes: UInt32) {
            guard bytes > 0 else { return }
            let samples = UnsafeMutableBufferPointer(start: data.assumingMemoryBound(to: Int16.self), count: Int(bytes) / 2)
            // The buffer ends about now, so its start lies its length back.
            let blank = ExplainSupport.silentSamples(count: samples.count, rate: sampleRate,
                                                     endingAt: ProcessInfo.processInfo.systemUptime,
                                                     silentUntil: state.withLockUnchecked { $0.silentUntil })
            for index in 0..<blank { samples[index] = 0 }
            var peak = 0
            for sample in samples { peak = max(peak, abs(Int(sample))) }
            state.withLockUnchecked { state in
                state.lastData = ProcessInfo.processInfo.systemUptime
                state.peak = max(state.peak, peak)
                Self.append(data, bytes: bytes, to: &state)
            }
        }

        /// Silence for the time since the last sound data.
        func padGap() {
            state.withLockUnchecked { state in
                let now = ProcessInfo.processInfo.systemUptime
                let silence = [Int16](repeating: 0, count: Int(max(0, now - state.lastData) * sampleRate))
                state.lastData = now
                silence.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    Self.append(base, bytes: UInt32(raw.count), to: &state)
                }
            }
        }

        func takePeak() -> Float {
            let peak = state.withLockUnchecked { state in
                defer { state.peak = 0 }
                return state.peak
            }
            return peak == 0 ? -160 : 20 * log10(Float(peak) / 32_768)
        }

        func close() {
            state.withLockUnchecked { state in
                if let file = state.file { AudioFileClose(file) }
                state.file = nil
            }
        }

        private static func append(_ data: UnsafeRawPointer, bytes: UInt32, to state: inout State) {
            guard let file = state.file else { return }
            var written = bytes
            if AudioFileWriteBytes(file, false, state.offset, &written, data) == noErr { state.offset += Int64(written) }
        }
    }
}
