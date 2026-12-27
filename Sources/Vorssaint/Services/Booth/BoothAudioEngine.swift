import CoreAudio
import Foundation

enum BoothEngineError: LocalizedError {
    case driverMissing, inputMissing, aggregate(OSStatus), ioProc(OSStatus), start(OSStatus)

    var errorDescription: String? {
        switch self {
        case .driverMissing: "Booth Mic isn't installed."
        case .inputMissing: "The input device isn't connected."
        case .aggregate(let s): "Couldn't connect the input to Booth Mic (\(s))."
        case .ioProc(let s), .start(let s): "Couldn't start audio (\(s))."
        }
    }
}

/// Runs the voice chain: one private aggregate device (the input device as clock, Booth Output drift-corrected)
/// with a single IO callback that reads the chosen input channel, processes it and writes it to Booth Mic,
/// and to the headphone monitor when listening is on.
final class BoothAudioEngine {
    static let sampleRate = 48_000.0
    let processor = BoothVoiceProcessor(sampleRate: BoothAudioEngine.sampleRate)
    let monitor = BoothMonitorOutput()
    /// Read by the IO thread: push processed audio to the headphone monitor.
    var monitorOn = false
    /// Probe only: keep Booth Output silent so the monitor path can be measured on its own.
    var writeBooth = true

    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 16_384)
    private var inputChannel = 0
    /// Output channels that belong to the input device; Booth Output's channels follow them.
    private var monitorChannels = 0

    private(set) var isRunning = false
    /// Test mode: replaces the input with a 1 kHz tone at -30 dBFS.
    var testTone = false
    private var tonePhase = 0.0
    private(set) var renderCount = 0

    deinit { stop(); scratch.deallocate() }

    func start(inputUID: String, channel: Int) throws {
        stop()
        guard let boothOut = BoothCA.device(uid: BoothCA.boothOutputUID) else { throw BoothEngineError.driverMissing }
        guard let input = BoothCA.device(uid: inputUID) else { throw BoothEngineError.inputMissing }
        _ = boothOut

        destroyLeftoverAggregate()

        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Booth Engine",
            kAudioAggregateDeviceUIDKey: BoothCA.aggregateUID,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceMainSubDeviceKey: inputUID,
            kAudioAggregateDeviceClockDeviceKey: inputUID,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: inputUID, kAudioSubDeviceDriftCompensationKey: 0],
                [kAudioSubDeviceUIDKey: BoothCA.boothOutputUID, kAudioSubDeviceDriftCompensationKey: 1],
            ],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &agg)
        guard status == noErr, agg != kAudioObjectUnknown else { throw BoothEngineError.aggregate(status) }
        aggregate = agg

        // The aggregate needs a moment before its streams are published.
        for _ in 0..<50 where BoothCA.channels(agg, kAudioObjectPropertyScopeOutput) == 0 {
            usleep(10_000)
        }

        BoothCA.set(agg, kAudioDevicePropertyNominalSampleRate, Float64(Self.sampleRate))
        BoothCA.set(agg, kAudioDevicePropertyBufferFrameSize, UInt32(256))

        inputChannel = max(0, min(channel, BoothCA.channels(input, kAudioObjectPropertyScopeInput) - 1))
        monitorChannels = BoothCA.channels(input, kAudioObjectPropertyScopeOutput)

        var proc: AudioDeviceIOProcID?
        let s1 = AudioDeviceCreateIOProcIDWithBlock(&proc, agg, nil) { [unowned self] _, inData, _, outData, _ in
            self.render(inData, outData)
        }
        guard s1 == noErr, let proc else { stop(); throw BoothEngineError.ioProc(s1) }
        procID = proc
        let s2 = AudioDeviceStart(agg, proc)
        guard s2 == noErr else { stop(); throw BoothEngineError.start(s2) }
        isRunning = true
    }

    func stop() {
        monitor.stop()
        if let procID, aggregate != kAudioObjectUnknown {
            AudioDeviceStop(aggregate, procID)
            AudioDeviceDestroyIOProcID(aggregate, procID)
        }
        procID = nil
        if aggregate != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregate)
            aggregate = AudioObjectID(kAudioObjectUnknown)
        }
        isRunning = false
    }

    private func destroyLeftoverAggregate() {
        if let old = BoothCA.device(uid: BoothCA.aggregateUID) { AudioHardwareDestroyAggregateDevice(old) }
    }

    // MARK: Real-time callback

    private func render(_ inData: UnsafePointer<AudioBufferList>, _ outData: UnsafeMutablePointer<AudioBufferList>) {
        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
        let outList = UnsafeMutableAudioBufferListPointer(outData)

        // Find the chosen input channel.
        var source: UnsafePointer<Float>?
        var stride = 1
        var frames = 0
        var base = 0
        for i in 0..<inList.count {
            let buf = inList[i]
            let n = Int(buf.mNumberChannels)
            if inputChannel < base + n, let data = buf.mData, n > 0 {
                source = UnsafePointer(data.assumingMemoryBound(to: Float.self)) + (inputChannel - base)
                stride = n
                frames = Int(buf.mDataByteSize) / (4 * n)
                break
            }
            base += n
        }
        if frames == 0, outList.count > 0 {
            let b = outList[0]
            frames = Int(b.mDataByteSize) / (4 * max(1, Int(b.mNumberChannels)))
        }
        frames = min(frames, 16_384)
        renderCount &+= 1
        if testTone {
            let step = 2 * Double.pi * 1000 / Self.sampleRate
            for f in 0..<frames { scratch[8192 + f] = Float(0.0316 * sin(tonePhase)); tonePhase += step }
            tonePhase = tonePhase.truncatingRemainder(dividingBy: 2 * .pi)
            source = UnsafePointer(scratch + 8192)
            stride = 1
            frames = min(frames, 8192)
        }

        processor.process(input: source, stride: stride, frames: frames, output: scratch)
        if monitorOn { monitor.push(scratch, frames) }

        // Booth Output's channels follow the input device's own outputs, which stay silent.
        base = 0
        for i in 0..<outList.count {
            let buf = outList[i]
            let n = Int(buf.mNumberChannels)
            guard let data = buf.mData, n > 0 else { base += n; continue }
            let out = data.assumingMemoryBound(to: Float.self)
            let count = min(frames, Int(buf.mDataByteSize) / (4 * n))
            for ch in 0..<n {
                if writeBooth && base + ch >= monitorChannels {
                    for f in 0..<count { out[f * n + ch] = scratch[f] }
                } else {
                    for f in 0..<count { out[f * n + ch] = 0 }
                }
            }
            base += n
        }
    }
}
