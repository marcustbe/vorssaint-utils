import CoreAudio
import Foundation

/// Plays the processed voice on any output device (AirPods, the Mac's speakers, the interface) so Marcus can listen back.
/// The engine pushes samples into a lock-free ring; this device's own IO callback pulls them with a linear resampler
/// whose speed is nudged to keep the ring at a fixed fill, which absorbs clock drift and sample-rate differences.
final class BoothMonitorOutput {
    private static let capacity = 1 << 16
    private let mask = BoothMonitorOutput.capacity - 1
    private let ring = UnsafeMutablePointer<Float>.allocate(capacity: BoothMonitorOutput.capacity)
    private let written = BoothWriteCounter()

    // Consumer state (device IO thread only after start).
    private var readPos = 0.0
    private var primed = false
    private var ratio = 1.0
    private var target = 1024.0

    private var device = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var rateListener: AudioObjectPropertyListenerBlock?
    /// Set by the engine's IO thread check; true while a device is playing.
    private(set) var isRunning = false
    /// Called on the main queue when the device changes sample rate (AirPods switching to call mode), so it can restart.
    var onRateChange: (() -> Void)?

    init() { ring.initialize(repeating: 0, count: Self.capacity) }
    deinit { stop(); ring.deallocate() }

    // MARK: Producer (engine IO thread)

    func push(_ src: UnsafePointer<Float>, _ n: Int) {
        let w = written.load()
        for i in 0..<n { ring[(w &+ i) & mask] = src[i] }
        written.store(w &+ n)
    }

    // MARK: Control (main thread)

    func start(deviceID: AudioObjectID, inputRate: Double) throws {
        stop()
        let rate = BoothCA.get(deviceID, kAudioDevicePropertyNominalSampleRate, default: Float64(48_000))
        ratio = inputRate / max(8_000, rate)
        let bufferFrames = Double(BoothCA.get(deviceID, kAudioDevicePropertyBufferFrameSize, default: UInt32(512)))
        target = max(768, bufferFrames * ratio * 2 + 512)
        readPos = Double(written.load())
        primed = false

        var proc: AudioDeviceIOProcID?
        let s1 = AudioDeviceCreateIOProcIDWithBlock(&proc, deviceID, nil) { [unowned self] _, _, _, out, _ in
            self.render(out)
        }
        guard s1 == noErr, let proc else { throw BoothEngineError.ioProc(s1) }
        let s2 = AudioDeviceStart(deviceID, proc)
        guard s2 == noErr else { AudioDeviceDestroyIOProcID(deviceID, proc); throw BoothEngineError.start(s2) }
        procID = proc
        device = deviceID
        isRunning = true

        var addr = BoothCA.address(kAudioDevicePropertyNominalSampleRate)
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.onRateChange?() }
        AudioObjectAddPropertyListenerBlock(deviceID, &addr, .main, listener)
        rateListener = listener
    }

    func stop() {
        if let rateListener, device != kAudioObjectUnknown {
            var addr = BoothCA.address(kAudioDevicePropertyNominalSampleRate)
            AudioObjectRemovePropertyListenerBlock(device, &addr, .main, rateListener)
        }
        rateListener = nil
        if let procID, device != kAudioObjectUnknown {
            AudioDeviceStop(device, procID)
            AudioDeviceDestroyIOProcID(device, procID)
        }
        procID = nil
        device = AudioObjectID(kAudioObjectUnknown)
        isRunning = false
    }

    // MARK: Consumer (output device IO thread)

    private func render(_ outData: UnsafeMutablePointer<AudioBufferList>) {
        let list = UnsafeMutableAudioBufferListPointer(outData)
        guard list.count > 0 else { return }
        let first = list[0]
        let frames = Int(first.mDataByteSize) / (4 * max(1, Int(first.mNumberChannels)))
        let w = Double(written.load())

        var fill = w - readPos
        if fill < 0 || fill > Double(Self.capacity) / 2 {
            readPos = w - target
            fill = target
        }
        if !primed {
            if fill >= target { primed = true } else { silence(list); return }
        }
        // Nudge playback speed (±0.5%) towards the target fill.
        let err = (fill - target) / target
        let step = ratio * (1 + max(-0.005, min(0.005, err * 0.01)))

        for f in 0..<frames {
            var sample: Float = 0
            if primed && readPos + 1 < w {
                let i = Int(readPos)
                let frac = Float(readPos - Double(i))
                let a = ring[i & mask], b = ring[(i + 1) & mask]
                sample = a + (b - a) * frac
                readPos += step
            } else {
                primed = false
            }
            for bi in 0..<list.count {
                let buf = list[bi]
                let n = Int(buf.mNumberChannels)
                guard let data = buf.mData, n > 0, f < Int(buf.mDataByteSize) / (4 * n) else { continue }
                let out = data.assumingMemoryBound(to: Float.self)
                for ch in 0..<n { out[f * n + ch] = sample }
            }
        }
    }

    private func silence(_ list: UnsafeMutableAudioBufferListPointer) {
        for bi in 0..<list.count {
            if let d = list[bi].mData { memset(d, 0, Int(list[bi].mDataByteSize)) }
        }
    }
}

/// The ring's write position, shared by the engine's IO thread (writer) and
/// the monitor device's IO thread (reader). Aligned word loads and stores are
/// atomic on Apple silicon and Intel; the barriers order the ring's samples
/// before the new position. (Swift's `Atomic` needs macOS 15; Vorssaint
/// still runs on 14.)
final class BoothWriteCounter {
    private let value = UnsafeMutablePointer<Int>.allocate(capacity: 1)

    init() { value.initialize(to: 0) }
    deinit { value.deallocate() }

    func load() -> Int {
        let current = value.pointee
        OSMemoryBarrier()
        return current
    }

    func store(_ newValue: Int) {
        OSMemoryBarrier()
        value.pointee = newValue
    }
}
