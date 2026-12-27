import CoreAudio
import Foundation

struct BoothAudioDevice: Identifiable, Hashable {
    let id: String          // UID
    let objectID: AudioObjectID
    let name: String
    let inputChannels: Int
    let outputChannels: Int
}

/// Thin helpers over the Core Audio HAL property API.
enum BoothCA {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    /// UID of the hidden output side of the Booth driver ("Booth Output"); what's written there comes out of "Booth Mic".
    static let boothOutputUID = "Booth_2_UID"
    static let boothMicUID = "Booth_UID"
    /// Unique per process: two copies (the app and its test copy) can't share one aggregate UID.
    static let aggregatePrefix = "com.marcustoure.booth.engine"
    static let aggregateUID = "\(aggregatePrefix).\(ProcessInfo.processInfo.processIdentifier)"

    static func address(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func get<T: BitwiseCopyable>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, default d: T) -> T {
        var addr = address(sel, scope)
        var value = d
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &value) == noErr ? value : d
    }

    @discardableResult
    static func set<T: BitwiseCopyable>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ value: T, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> OSStatus {
        var addr = address(sel, scope)
        var v = value
        return AudioObjectSetPropertyData(obj, &addr, 0, nil, UInt32(MemoryLayout<T>.size), &v)
    }

    static func string(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var addr = address(sel)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    static func objects(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var addr = address(sel, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(obj, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func channels(_ dev: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(dev, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func device(uid: String) -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var cfUID = uid as CFString
        var dev = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { p in
            AudioObjectGetPropertyData(system, &addr, UInt32(MemoryLayout<CFString>.size), p, &size, &dev)
        }
        return status == noErr && dev != kAudioObjectUnknown ? dev : nil
    }

    static func devices() -> [BoothAudioDevice] {
        objects(system, kAudioHardwarePropertyDevices).compactMap { id in
            guard let uid = string(id, kAudioDevicePropertyDeviceUID),
                  let name = string(id, kAudioObjectPropertyName) else { return nil }
            return BoothAudioDevice(id: uid, objectID: id, name: name,
                               inputChannels: channels(id, kAudioObjectPropertyScopeInput),
                               outputChannels: channels(id, kAudioObjectPropertyScopeOutput))
        }
    }

    static var defaultOutput: AudioObjectID {
        return BoothCA.get(system, kAudioHardwarePropertyDefaultOutputDevice, default: AudioObjectID(kAudioObjectUnknown))
    }

    static func watchDefaultOutput(_ handler: @escaping () -> Void) {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(system, &addr, .main) { _, _ in handler() }
    }

    static var driverInstalled: Bool { device(uid: boothOutputUID) != nil }

    /// Calls `handler` on the main queue whenever devices are added or removed. Returns a token to keep alive.
    static func watchDevices(_ handler: @escaping () -> Void) {
        var addr = address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(system, &addr, .main) { _, _ in handler() }
    }
}
