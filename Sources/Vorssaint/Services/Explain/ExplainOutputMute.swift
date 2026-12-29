// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreAudio
import Foundation

/// Mutes the Mac's sound output while Explain records, so music and alert
/// sounds don't play over the explanation. The microphone isn't touched.
///
/// The default output and the alert-sound output are muted with their mute
/// switch, or turned down to 0 when they have none. An output that becomes
/// the default mid-take (headphones plugged in) is muted too. What was
/// changed is saved in the defaults before it is changed, so a crash is put
/// right at the next launch (`restoreLeftover`).
///
/// AirPods whose mic was in use stay muted until they are out of call mode,
/// so the sound comes back in full quality (`ExplainCallMode`).
@MainActor
final class ExplainOutputMute {
    static let defaultsKey = "explainMutedOutputs"

    private var outputs: [ExplainMutedOutput] = []
    private var listener: AudioObjectPropertyListenerBlock?
    /// Waits for Bluetooth outputs to leave call mode.
    private var waiting: Task<Void, Never>?
    private static let watched: [AudioObjectPropertySelector] = [
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioHardwarePropertyDefaultSystemOutputDevice,
    ]

    var isActive: Bool { listener != nil }

    /// Mutes the current outputs; again while active only mutes new ones.
    func mute() {
        if let waiting {
            // A new take before the last one's sound was back: what was saved
            // still holds, but he may have unmuted it himself meanwhile.
            waiting.cancel()
            self.waiting = nil
            for saved in outputs where saved.unmutesSwitch {
                if let device = Self.device(uid: saved.uid) { Self.setMute(true, of: device) }
            }
        }
        if listener == nil { startListening() }
        muteCurrentOutputs()
    }

    /// Puts back what `mute` changed. `usedBluetoothMic`: the take recorded
    /// from a Bluetooth mic, so that output is in call mode for a moment more.
    func restore(usedBluetoothMic: Bool = false) {
        stopListening()
        guard waiting == nil else { return }
        restoreReady(elapsed: 0, usedMic: usedBluetoothMic)
        guard !outputs.isEmpty else { return }
        let start = ProcessInfo.processInfo.systemUptime
        waiting = Task { @MainActor [weak self] in
            while true {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self else { return }
                self.restoreReady(elapsed: ProcessInfo.processInfo.systemUptime - start, usedMic: usedBluetoothMic)
                if self.outputs.isEmpty {
                    self.waiting = nil
                    return
                }
            }
        }
    }

    /// On quit: everything back at once, call mode or not.
    func restoreNow() {
        waiting?.cancel()
        waiting = nil
        stopListening()
        Self.restore(outputs)
        outputs = []
        save()
    }

    private func restoreReady(elapsed: TimeInterval, usedMic: Bool) {
        let ready = outputs.filter { saved in
            guard let device = Self.device(uid: saved.uid), Self.isBluetooth(device) else { return true }
            return ExplainCallMode.isOver(elapsed: elapsed, sampleRate: Self.sampleRate(of: device), usedMic: usedMic)
        }
        Self.restore(ready)
        outputs.removeAll { ready.contains($0) }
        save()
    }

    private func save() {
        if let data = ExplainMutedOutput.encode(outputs) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
        }
    }

    /// At launch: a take that ended in a crash left the sound muted.
    static func restoreLeftover() {
        let leftover = ExplainMutedOutput.decode(UserDefaults.standard.data(forKey: defaultsKey))
        guard !leftover.isEmpty else { return }
        restore(leftover)
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }

    // MARK: - Muting

    private func muteCurrentOutputs() {
        for selector in Self.watched {
            guard let device = Self.systemDevice(selector), let uid = Self.uid(of: device),
                  !outputs.contains(where: { $0.uid == uid }) else { continue }
            var saved = ExplainMutedOutput(uid: uid)
            if Self.canSet(device, Self.muteAddress()) {
                saved.wasMuted = Self.muteValue(of: device) ?? false
            } else {
                saved.levels = Self.volumeAddresses().compactMap { address in
                    guard Self.canSet(device, address), let volume = Self.volume(of: device, address) else { return nil }
                    return .init(element: address.mElement, volume: volume)
                }
                guard !saved.levels.isEmpty else {
                    NSLog("Vorssaint Explain: the sound output %@ can't be muted", uid)
                    continue
                }
            }
            // Saved before it is changed, so a crash right after is put back.
            outputs.append(saved)
            save()
            if saved.wasMuted != nil {
                if saved.wasMuted == false { Self.setMute(true, of: device) }
            } else {
                for level in saved.levels {
                    Self.setVolume(0, of: device, Self.volumeAddress(level.element))
                }
            }
        }
    }

    private static func restore(_ outputs: [ExplainMutedOutput]) {
        for saved in outputs {
            guard let device = device(uid: saved.uid) else { continue }
            if saved.unmutesSwitch { setMute(false, of: device) }
            for level in saved.levels {
                let address = volumeAddress(level.element)
                guard let current = volume(of: device, address),
                      let back = saved.restoredVolume(element: level.element, current: current) else { continue }
                setVolume(back, of: device, address)
            }
        }
    }

    // MARK: - Default output changes

    private func startListening() {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.muteCurrentOutputs() }
        }
        for selector in Self.watched {
            var address = Self.globalAddress(selector)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
        }
        listener = block
    }

    private func stopListening() {
        guard let listener else { return }
        for selector in Self.watched {
            var address = Self.globalAddress(selector)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
        }
        self.listener = nil
    }

    // MARK: - Core Audio

    nonisolated static var outputIsBluetooth: Bool {
        systemDevice(kAudioHardwarePropertyDefaultOutputDevice).map(isBluetooth) ?? false
    }

    /// Reported CoreAudio output latency (device + stream + safety + buffer) of
    /// the default output device, e.g. ~170 ms on AirPods Pro vs ~12 ms wired.
    nonisolated static var outputLatency: TimeInterval {
        guard let device = systemDevice(kAudioHardwarePropertyDefaultOutputDevice),
              let rate = sampleRate(of: device), rate > 0 else { return 0 }
        let devLat = propertyUInt32(device, kAudioDevicePropertyLatency, kAudioDevicePropertyScopeOutput) ?? 0
        let safety = propertyUInt32(device, kAudioDevicePropertySafetyOffset, kAudioDevicePropertyScopeOutput) ?? 0
        let buffer = propertyUInt32(device, kAudioDevicePropertyBufferFrameSize, kAudioDevicePropertyScopeOutput) ?? 0
        var streamLat: UInt32 = 0
        var streamsAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        if AudioObjectGetPropertyDataSize(device, &streamsAddress, 0, nil, &size) == noErr,
           size >= UInt32(MemoryLayout<AudioStreamID>.size) {
            var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
            if AudioObjectGetPropertyData(device, &streamsAddress, 0, nil, &size, &streams) == noErr,
               let first = streams.first {
                streamLat = propertyUInt32(first, kAudioStreamPropertyLatency, kAudioObjectPropertyScopeGlobal) ?? 0
            }
        }
        let seconds = Double(devLat + streamLat + safety + buffer) / rate
        return min(max(seconds, 0), 0.5)
    }

    nonisolated private static func propertyUInt32(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope
    ) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    nonisolated private static func globalAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func muteAddress() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func volumeAddress(_ element: UInt32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                   mScope: kAudioDevicePropertyScopeOutput, mElement: element)
    }

    /// Main level first; outputs without one have channels 1 and 2.
    private static func volumeAddresses() -> [AudioObjectPropertyAddress] {
        let main = volumeAddress(kAudioObjectPropertyElementMain)
        return [main, volumeAddress(1), volumeAddress(2)]
    }

    nonisolated private static func systemDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = globalAddress(selector)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                         &size, &device) == noErr, device != kAudioObjectUnknown else { return nil }
        return device
    }

    private static func uid(of device: AudioDeviceID) -> String? {
        var address = globalAddress(kAudioDevicePropertyDeviceUID)
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr,
              let value = uid?.takeRetainedValue() else { return nil }
        return value as String
    }

    private static func device(uid: String) -> AudioDeviceID? {
        var address = globalAddress(kAudioHardwarePropertyTranslateUIDToDevice)
        var cfUID = uid as CFString
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { pointer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), pointer, &size, &device)
        }
        guard status == noErr, device != kAudioObjectUnknown else { return nil }
        return device
    }

    nonisolated private static func isBluetooth(_ device: AudioDeviceID) -> Bool {
        ExplainMic.Kind(transportType: ExplainMicrophone.transportType(of: device)) == .bluetooth
    }

    nonisolated private static func sampleRate(of device: AudioDeviceID) -> Double? {
        var address = globalAddress(kAudioDevicePropertyNominalSampleRate)
        var rate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate) == noErr else { return nil }
        return rate
    }

    private static func canSet(_ device: AudioDeviceID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        var settable = DarwinBoolean(false)
        return AudioObjectHasProperty(device, &address)
            && AudioObjectIsPropertySettable(device, &address, &settable) == noErr
            && settable.boolValue
    }

    private static func muteValue(of device: AudioDeviceID) -> Bool? {
        var address = muteAddress()
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    private static func setMute(_ muted: Bool, of device: AudioDeviceID) {
        var address = muteAddress()
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }

    private static func volume(of device: AudioDeviceID, _ address: AudioObjectPropertyAddress) -> Float? {
        var address = address
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var volume = Float(0)
        var size = UInt32(MemoryLayout<Float>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &volume) == noErr else { return nil }
        return volume
    }

    private static func setVolume(_ volume: Float, of device: AudioDeviceID, _ address: AudioObjectPropertyAddress) {
        var address = address
        var value = volume
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float>.size), &value)
    }
}
