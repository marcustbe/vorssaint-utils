import Foundation

/// Settings the audio thread reads once per block. Written by the main thread through a shared pointer;
/// `version` tells the audio thread to redesign its filters.
struct BoothDSPSettings {
    var version: UInt64 = 0
    var bypass = false
    var mute = false
    var tone: Int32 = 1            // 0 dark, 1 natural, 2 bright
    var warmthDB: Float = 0        // added to the low shelf
    var clarityDB: Float = 0       // added to the presence bell
    var compression: Int32 = 2     // manual mode: 0 off, 1 light, 2 medium, 3 heavy
    var autoLevel = true           // MOTIV "Auto level" mode vs "Manual"
    var position: Int32 = 0        // auto: 0 near, 1 far
    var loudness: Int32 = 1        // auto: 0 quiet, 1 normal, 2 loud
    var adaptRate: Int32 = 0       // auto: 0 slow, 1 fast
    var contour: Int32 = 1         // manual EQ: 0 off, 1 high pass, 2 presence boost, 3 both
    var limiter = true             // manual only; auto always limits
    var gainDB: Float = 12         // used when auto level is off
    var gate = true
    var monitor = false
}

/// BoothMeter slots shared with the UI (written by the audio thread, read by the meter's display link).
enum BoothMeter: Int, CaseIterable {
    case inputPeak, outputPeak, compressionDB, limiterDB, levelGainDB, noiseFloorDB
}

/// RBJ biquad in transposed direct form II, double-precision state.
struct BoothBiquad {
    var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    var z1 = 0.0, z2 = 0.0

    @inline(__always) mutating func process(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    private mutating func set(_ b0: Double, _ b1: Double, _ b2: Double, _ a0: Double, _ a1: Double, _ a2: Double) {
        self.b0 = b0 / a0; self.b1 = b1 / a0; self.b2 = b2 / a0
        self.a1 = a1 / a0; self.a2 = a2 / a0
    }

    mutating func bypass() { set(1, 0, 0, 1, 0, 0) }

    mutating func highPass(_ f: Double, q: Double, fs: Double) {
        let w = 2 * .pi * f / fs, c = cos(w), alpha = sin(w) / (2 * q)
        set((1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + alpha, -2 * c, 1 - alpha)
    }

    mutating func peak(_ f: Double, gainDB: Double, q: Double, fs: Double) {
        let A = pow(10, gainDB / 40), w = 2 * .pi * f / fs, c = cos(w), alpha = sin(w) / (2 * q)
        set(1 + alpha * A, -2 * c, 1 - alpha * A, 1 + alpha / A, -2 * c, 1 - alpha / A)
    }

    mutating func lowShelf(_ f: Double, gainDB: Double, fs: Double) {
        let A = pow(10, gainDB / 40), w = 2 * .pi * f / fs, c = cos(w)
        let alpha = sin(w) / 2 * sqrt(2.0), sA = 2 * sqrt(A) * alpha
        set(A * ((A + 1) - (A - 1) * c + sA), 2 * A * ((A - 1) - (A + 1) * c), A * ((A + 1) - (A - 1) * c - sA),
            (A + 1) + (A - 1) * c + sA, -2 * ((A - 1) + (A + 1) * c), (A + 1) + (A - 1) * c - sA)
    }

    mutating func highShelf(_ f: Double, gainDB: Double, fs: Double) {
        let A = pow(10, gainDB / 40), w = 2 * .pi * f / fs, c = cos(w)
        let alpha = sin(w) / 2 * sqrt(2.0), sA = 2 * sqrt(A) * alpha
        set(A * ((A + 1) + (A - 1) * c + sA), -2 * A * ((A - 1) + (A + 1) * c), A * ((A + 1) + (A - 1) * c - sA),
            (A + 1) - (A - 1) * c + sA, 2 * ((A - 1) - (A + 1) * c), (A + 1) - (A - 1) * c - sA)
    }
}

/// Voice chain modelled on what MOTIV does on the MV7's USB side:
/// high-pass → tone EQ → noise gate → auto level (or fixed gain) → compressor → look-ahead limiter at -1 dBFS.
/// Real-time safe: no allocation or locking in `process`.
final class BoothVoiceProcessor {
    let fs: Double
    let settings: UnsafeMutablePointer<BoothDSPSettings>
    let meters: UnsafeMutablePointer<Float>

    private var applied = BoothDSPSettings(version: .max)
    private var hpf = BoothBiquad(), hpf2 = BoothBiquad(), low = BoothBiquad(), harsh = BoothBiquad(), presence = BoothBiquad(), air = BoothBiquad()

    // Gate
    private var gateEnv = 0.0, gateGain = 1.0, noiseFloorDB = -70.0
    // Auto level
    private var levelRMS = 0.0, levelGainDB = 6.0
    // Compressor
    private var compGR = 0.0
    // Limiter
    private let lookahead: Int
    private let delay: UnsafeMutablePointer<Double>
    private var delayPos = 0
    private var limGain = 1.0
    private var holdMin = 1.0, holdCount = 0

    // Smoothed manual gain
    private var manualGain = 1.0

    // BoothMeter accumulators (per block)
    private var meterDecay: Float

    static let ceiling = pow(10.0, -1.0 / 20.0)   // -1 dBFS

    init(sampleRate: Double) {
        fs = sampleRate
        settings = .allocate(capacity: 1)
        settings.initialize(to: BoothDSPSettings())
        meters = .allocate(capacity: BoothMeter.allCases.count)
        meters.initialize(repeating: 0, count: BoothMeter.allCases.count)
        lookahead = max(1, Int(sampleRate * 0.0015))
        delay = .allocate(capacity: lookahead)
        delay.initialize(repeating: 0, count: lookahead)
        meterDecay = 0
    }

    deinit {
        settings.deallocate(); meters.deallocate(); delay.deallocate()
    }

    // MARK: Design

    private struct ToneCurve { var lowDB, harshDB, presenceDB, airDB: Double }
    private static let tones: [ToneCurve] = [
        ToneCurve(lowDB: 4.5, harshDB: -3.5, presenceDB: 0.0, airDB: -2.0),   // dark
        ToneCurve(lowDB: 3.0, harshDB: -2.5, presenceDB: 1.5, airDB: 0.5),    // natural
        ToneCurve(lowDB: 2.0, harshDB: -1.5, presenceDB: 3.0, airDB: 2.5),    // bright
    ]

    private func redesign(_ s: BoothDSPSettings) {
        // Auto level always cuts rumble; in manual mode the EQ contour decides (MOTIV's MV7 options).
        let highPass = s.autoLevel || s.contour == 1 || s.contour == 3
        if highPass {
            // 4th-order Butterworth at 75 Hz: two sections.
            hpf.highPass(75, q: 0.5412, fs: fs)
            hpf2.highPass(75, q: 1.3066, fs: fs)
        } else {
            hpf.bypass(); hpf2.bypass()
        }
        var t: ToneCurve
        if s.autoLevel {
            t = Self.tones[Int(max(0, min(2, s.tone)))]
            if s.position == 1 {
                // Far: no proximity bass, so add body and a little presence back.
                t.lowDB += 2.5; t.presenceDB += 1
            }
        } else {
            t = ToneCurve(lowDB: 0, harshDB: 0, presenceDB: (s.contour == 2 || s.contour == 3) ? 4 : 0, airDB: 0)
        }
        low.lowShelf(160, gainDB: t.lowDB + Double(s.warmthDB), fs: fs)
        harsh.peak(2800, gainDB: t.harshDB, q: 1.2, fs: fs)
        presence.peak(5500, gainDB: t.presenceDB + Double(s.clarityDB), q: 0.9, fs: fs)
        air.highShelf(10000, gainDB: t.airDB, fs: fs)
    }

    private struct CompPreset { var threshold, ratio, knee, attackMS, releaseMS, makeup: Double }
    private static let compPresets: [CompPreset] = [
        CompPreset(threshold: 0, ratio: 1, knee: 0, attackMS: 10, releaseMS: 100, makeup: 0),
        CompPreset(threshold: -18, ratio: 2, knee: 6, attackMS: 10, releaseMS: 120, makeup: 2),
        CompPreset(threshold: -22, ratio: 3, knee: 6, attackMS: 6, releaseMS: 100, makeup: 4),
        CompPreset(threshold: -26, ratio: 5, knee: 6, attackMS: 3, releaseMS: 80, makeup: 6),
    ]

    @inline(__always) private func coef(_ ms: Double) -> Double { exp(-1.0 / (fs * ms / 1000)) }

    @inline(__always) private static func db(_ x: Double) -> Double { 20 * log10(max(x, 1e-9)) }
    @inline(__always) private static func lin(_ db: Double) -> Double { pow(10, db / 20) }

    // MARK: Process

    /// Processes `frames` mono samples read from `input` (every `stride`-th float) into `output`.
    func process(input: UnsafePointer<Float>?, stride: Int, frames: Int, output: UnsafeMutablePointer<Float>) {
        let s = settings.pointee
        if s.version != applied.version {
            redesign(s)
            applied = s
        }
        guard let input else {
            output.update(repeating: 0, count: frames)
            decayMeters(frames)
            return
        }

        let compLevel = s.autoLevel ? 2 : Int(max(0, min(3, s.compression)))
        let comp = Self.compPresets[compLevel]
        let compOn = compLevel > 0
        let limiterOn = s.autoLevel || s.limiter
        let levelTarget = [-20.0, -17.0, -14.0][Int(max(0, min(2, s.loudness)))]
        let aAtt = coef(comp.attackMS), aRel = coef(comp.releaseMS)
        let gateAtt = coef(1), gateRel = coef(120)
        let gateOpen = coef(4), gateClose = coef(150)
        let rmsCoef = coef(400)
        let floorDown = coef(500), floorUpPerSample = 0.6 / fs  // floor rises 0.6 dB/s
        let levelUp = (s.adaptRate == 1 ? 8.0 : 3.0) / fs      // dB per sample
        let levelDown = (s.adaptRate == 1 ? 15.0 : 8.0) / fs
        let limRelease = coef(60)
        let manualTarget = Self.lin(Double(s.gainDB))
        let manualSmooth = coef(30)
        let makeup = Self.lin(comp.makeup)

        var inPeak = 0.0, outPeak = 0.0, maxComp = 0.0, minLim = 1.0

        for i in 0..<frames {
            let raw = Double(input[i * stride])
            inPeak = max(inPeak, abs(raw))

            if s.bypass {
                // Raw signal at the manual gain, still protected by the limiter below.
                manualGain = manualTarget + (manualGain - manualTarget) * manualSmooth
                output[i] = Float(limit(raw * manualGain, release: limRelease, minLim: &minLim, outPeak: &outPeak))
                continue
            }

            // 1. High-pass and tone.
            var x = hpf2.process(hpf.process(raw))
            x = air.process(presence.process(harsh.process(low.process(x))))

            // 2. Noise floor tracking and gate (on the pre-gain signal).
            let ax = abs(x)
            gateEnv = ax > gateEnv ? ax + (gateEnv - ax) * gateAtt : ax + (gateEnv - ax) * gateRel
            let envDB = Self.db(gateEnv)
            if envDB < noiseFloorDB { noiseFloorDB = envDB + (noiseFloorDB - envDB) * floorDown }
            else { noiseFloorDB += floorUpPerSample }
            noiseFloorDB = max(-96, min(-30, noiseFloorDB))
            let gateThreshold = noiseFloorDB + 9
            var gateTarget = 1.0
            if s.gate && envDB < gateThreshold {
                gateTarget = Self.lin(max(-12, (envDB - gateThreshold) * 1.5))
            }
            gateGain = gateTarget > gateGain ? gateTarget + (gateGain - gateTarget) * gateOpen
                                             : gateTarget + (gateGain - gateTarget) * gateClose
            x *= gateGain

            // 3. Level: auto (slow gain riding while talking) or fixed.
            if s.autoLevel {
                levelRMS = x * x + (levelRMS - x * x) * rmsCoef
                let speaking = envDB > noiseFloorDB + 14
                if speaking {
                    let rmsDB = 10 * log10(max(levelRMS, 1e-12))
                    let wanted = max(-12, min(s.position == 1 ? 42 : 36, levelTarget - rmsDB))
                    if wanted > levelGainDB { levelGainDB = min(wanted, levelGainDB + levelUp) }
                    else { levelGainDB = max(wanted, levelGainDB - levelDown) }
                }
                x *= Self.lin(levelGainDB)
            } else {
                manualGain = manualTarget + (manualGain - manualTarget) * manualSmooth
                x *= manualGain
            }

            // 4. Compressor (soft knee, feed-forward).
            if compOn {
                let xdB = Self.db(abs(x))
                let over = xdB - comp.threshold
                var ydB = xdB
                if 2 * over > comp.knee { ydB = comp.threshold + over / comp.ratio }
                else if 2 * abs(over) <= comp.knee {
                    let t = over + comp.knee / 2
                    ydB = xdB + (1 / comp.ratio - 1) * t * t / (2 * comp.knee)
                }
                let gr = ydB - xdB
                compGR = gr < compGR ? gr + (compGR - gr) * aAtt : gr + (compGR - gr) * aRel
                maxComp = min(maxComp, compGR)
                x *= Self.lin(compGR) * makeup
            }

            // 5. Mute, limiter.
            if s.mute { x = 0 }
            if limiterOn {
                output[i] = Float(limit(x, release: limRelease, minLim: &minLim, outPeak: &outPeak))
            } else {
                let y = max(-1, min(1, x))
                outPeak = max(outPeak, abs(y))
                output[i] = Float(y)
            }
        }

        publishMeters(inPeak: inPeak, outPeak: outPeak, comp: maxComp, lim: minLim, frames: frames, autoLevel: s.autoLevel)
    }

    /// Look-ahead peak limiter: the gain for a peak is reached before the peak leaves the delay line.
    @inline(__always) private func limit(_ x: Double, release: Double, minLim: inout Double, outPeak: inout Double) -> Double {
        let need = abs(x) > Self.ceiling ? Self.ceiling / abs(x) : 1.0
        // Hold the lowest required gain for the look-ahead window.
        if need <= holdMin { holdMin = need; holdCount = lookahead }
        else if holdCount > 0 { holdCount -= 1 }
        else { holdMin = need }
        let target = holdMin
        if target < limGain {
            // Ramp down over the look-ahead window.
            limGain += (target - limGain) / Double(max(1, holdCount))
            limGain = max(limGain, target)
        } else {
            limGain = target + (limGain - target) * release
        }
        let delayed = delay[delayPos]
        delay[delayPos] = x
        delayPos = (delayPos + 1) % lookahead
        var y = delayed * limGain
        y = max(-Self.ceiling, min(Self.ceiling, y))
        minLim = min(minLim, limGain)
        outPeak = max(outPeak, abs(y))
        return y
    }

    private func publishMeters(inPeak: Double, outPeak: Double, comp: Double, lim: Double, frames: Int, autoLevel: Bool) {
        meters[BoothMeter.inputPeak.rawValue] = max(Float(inPeak), meters[BoothMeter.inputPeak.rawValue])
        meters[BoothMeter.outputPeak.rawValue] = max(Float(outPeak), meters[BoothMeter.outputPeak.rawValue])
        meters[BoothMeter.compressionDB.rawValue] = min(Float(comp), meters[BoothMeter.compressionDB.rawValue])
        meters[BoothMeter.limiterDB.rawValue] = min(Float(Self.db(lim)), meters[BoothMeter.limiterDB.rawValue])
        meters[BoothMeter.levelGainDB.rawValue] = autoLevel ? Float(levelGainDB) : Float(Self.db(manualGain))
        meters[BoothMeter.noiseFloorDB.rawValue] = Float(noiseFloorDB)
    }

    private func decayMeters(_ frames: Int) {
        meters[BoothMeter.inputPeak.rawValue] = 0
        meters[BoothMeter.outputPeak.rawValue] = 0
    }

    /// The UI reads and resets the peak slots so each frame shows the peaks since the last read.
    func takeMeters() -> [Float] {
        let values = (0..<BoothMeter.allCases.count).map { meters[$0] }
        meters[BoothMeter.inputPeak.rawValue] = 0
        meters[BoothMeter.outputPeak.rawValue] = 0
        meters[BoothMeter.compressionDB.rawValue] = 0
        meters[BoothMeter.limiterDB.rawValue] = 0
        return values
    }
}
