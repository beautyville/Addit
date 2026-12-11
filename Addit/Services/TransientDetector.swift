import Accelerate
import Foundation

/// A drum-like hit in what's playing: what kind, when, how hard.
nonisolated struct TransientEvent: Sendable {
    nonisolated enum Kind: UInt8, Sendable {
        /// A sudden rise below ~130 Hz: kicks, and bass notes struck hard.
        case kick
        /// A sudden rise across ~1.4–5.5 kHz that isn't a kick's beater click
        /// or a hat: snares, claps, rimshots, strums.
        case snare
        /// A sudden rise above ~8 kHz: hats, shakers, the tick of a ride.
        case hat
    }
    var kind: Kind
    /// Seconds on the host clock (`CACurrentMediaTime`'s).
    var time: Double
    /// 0…1, relative to how this song's hits of the same kind usually land.
    var strength: Float
}

/// Kick-, snare- and hat-like onsets in a mono stream, a few milliseconds after
/// they're rendered, for a few microseconds of CPU per frame of video.
///
/// No FFT: three filter bands, each band's power read every 128 samples
/// (~2.7 ms), and an onset where a band's level jumps above its own recent
/// envelope by more than this song usually jumps (`OnsetBand`). The analyzer's
/// FFT tap can't do this job — taps deliver 100–400 ms at a time, so every hit
/// would land late — and a band's sudden rise is what a drum *is*; the
/// spectrum's shape is beside the point.
///
/// The per-sample work — the bands' filters and the power sums — is vDSP's,
/// over a whole buffer at a time (`BiquadCascade`): Accelerate is built
/// optimised in every configuration, so a Debug build pays a seventh of what a
/// Swift loop per sample cost it, and a Release build less still. Only the
/// steps, ~375 a second, are Swift.
///
/// A class, because its filters' state is: one detector per stream, run
/// on one thread at a time (the orb's frame thread, in the app).
///
/// Fed by `AudioTransients` (the render thread's samples) in the app, and by
/// synthetic or decoded audio in `tools/plasmaorb`, where its hits are checked
/// against the beats that made them.
nonisolated final class TransientDetector {
    let sampleRate: Double
    /// Samples per analysis step.
    static let hop = 128
    /// Samples filtered at a time; a longer buffer is taken in pieces.
    private static let block = 1024

    /// 0…1, how loud the output is right now (a ~150 ms envelope).
    private(set) var loudness: Float = 0

    private let kickLow: BiquadCascade, kickSmoother: BiquadCascade
    private let snareBand: BiquadCascade, hatHigh: BiquadCascade
    /// Each block's samples through each band (the kick band's as smoothed power).
    private let kickSquared = UnsafeMutablePointer<Float>.allocate(capacity: TransientDetector.block)
    private let kickSmoothed = UnsafeMutablePointer<Float>.allocate(capacity: TransientDetector.block)
    private let snareSamples = UnsafeMutablePointer<Float>.allocate(capacity: TransientDetector.block)
    private let hatSamples = UnsafeMutablePointer<Float>.allocate(capacity: TransientDetector.block)
    private var kick: OnsetBand, snare: OnsetBand, hat: OnsetBand
    /// The kick band's power at the end of the step, smoothed per sample.
    private var kickPower: Float = 0
    private var snarePower: Float = 0, hatPower: Float = 0, fullPower: Float = 0
    private var filled = 0
    private var fullLevel: Float = -100

    /// Snares are held back before they're let out, in case the "snare" was a
    /// kick's beater click or a hat's spill (see `step`).
    private var heldSnares: [(event: TransientEvent, level: Float)] = []
    /// Every band's rise over the last ~40 ms, for judging held snares.
    private var recentRises = [(time: Double, low: Float, mid: Float, high: Float)](repeating: (-1, 0, 0, 0), count: 16)
    private var recentIndex = 0

    /// Four-pole low-pass at this, for kicks.
    static let kickCorner = 130.0
    /// How long a kick's band power is smoothed over. An analysis step is a
    /// seventh of a 55 Hz cycle, so its power alone swings ±10 dB with the
    /// wave's phase — each swing up a "kick". Smoothing over most of a cycle
    /// flattens that and costs a few ms, which `kickDelay` gives back.
    static let kickSmoothingTime = 0.006
    /// How late a kick's band reads a kick: the low-pass's group delay near DC
    /// (a Butterworth's 2.61/ω) plus a little of the smoothing's — the hit is
    /// timed where it crosses the threshold, which the smoothing delays far
    /// less than its peak (measured against the harness's loop). Taken off a
    /// kick's time so it lands when it was heard.
    private let kickDelay: Double
    /// How long a snare is held before it's judged: past when a kick at the
    /// same moment shows in its band.
    static let snareHold = 0.018

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        let f = sampleRate
        kickLow = BiquadCascade([.lowPass(Self.kickCorner, q: 0.5412, sampleRate: f),
                                 .lowPass(Self.kickCorner, q: 1.3066, sampleRate: f)])
        // A one-pole low-pass on the squared signal, as a biquad section.
        let smoothing = Float(1 - exp(-1 / (Self.kickSmoothingTime * f)))
        kickSmoother = BiquadCascade([Biquad(b0: smoothing, b1: 0, b2: 0, a1: smoothing - 1, a2: 0)])
        snareBand = BiquadCascade([.highPass(1400, q: 0.7071, sampleRate: f),
                                   .lowPass(5500, q: 0.7071, sampleRate: f)])
        hatHigh = BiquadCascade([.highPass(8000, q: 0.5412, sampleRate: f),
                                 .highPass(8000, q: 1.3066, sampleRate: f)])
        let stepDuration = Float(Double(Self.hop) / f)
        // Release times: how fast each band's envelope lets go after a hit.
        // The kick band's is short, so the second of two kicks a quarter of a
        // second apart still rises well clear of it over a sustained bass.
        // Attack times: how closely each envelope follows a rise. The kick
        // band's is the shortest, so a bass that swells over tens of ms (a
        // wobble, a slow pluck) stays close under it and only a kick's few-ms
        // rise clears it.
        // Minimum jumps: what a kick over a held bass note clears. Measured
        // on mixes with known hits (Logic's kits over Apple Loops stems, raw
        // and limited, `tools/plasmaorb`'s mix test): 4.5 dB finds three
        // kicks in four for the odd bass note taken for one; 5.5 found two
        // in three and left whole songs of the phone's library nearly still.
        kick = OnsetBand(step: stepDuration, minJump: 4.5, spread: 2.6, attack: 0.02, release: 0.10,
                         refractory: 0.09, gate: -26)
        snare = OnsetBand(step: stepDuration, minJump: 6.0, spread: 2.8, attack: 0.025, release: 0.20,
                          refractory: 0.09, gate: -26)
        hat = OnsetBand(step: stepDuration, minJump: 5.0, spread: 2.6, attack: 0.025, release: 0.12,
                        refractory: 0.05, gate: -32)
        kickDelay = 2.61 / (2 * .pi * Self.kickCorner) + Self.kickSmoothingTime * 0.13
    }

    deinit {
        for buffer in [kickSquared, kickSmoothed, snareSamples, hatSamples] { buffer.deallocate() }
    }

    /// Runs `count` samples starting at host time `start`, handing every hit
    /// it settles on to `emit`. Kicks and hats come out as they're found,
    /// snares `snareHold` later, so a caller that needs time order sorts.
    func process(_ samples: UnsafePointer<Float>, count: Int, start: Double,
                 emit: (TransientEvent) -> Void) {
        let dt = 1.0 / sampleRate
        var done = 0
        while done < count {
            let n = min(count - done, Self.block)
            let input = samples + done
            kickLow.run(input, into: kickSquared, count: n)
            vDSP_vsq(kickSquared, 1, kickSquared, 1, vDSP_Length(n))
            kickSmoother.run(kickSquared, into: kickSmoothed, count: n)
            snareBand.run(input, into: snareSamples, count: n)
            hatHigh.run(input, into: hatSamples, count: n)
            // Sum each step's power, a step at a time; a step can straddle
            // two blocks, or two calls.
            var i = 0
            while i < n {
                let take = min(Self.hop - filled, n - i)
                var sum: Float = 0
                vDSP_svesq(snareSamples + i, 1, &sum, vDSP_Length(take))
                snarePower += sum
                vDSP_svesq(hatSamples + i, 1, &sum, vDSP_Length(take))
                hatPower += sum
                vDSP_svesq(input + i, 1, &sum, vDSP_Length(take))
                fullPower += sum
                filled += take
                i += take
                if filled == Self.hop {
                    kickPower = kickSmoothed[i - 1]
                    // The step's middle: its power is an average over it.
                    step(at: start + (Double(done + i) - Double(Self.hop) * 0.5) * dt, emit: emit)
                }
            }
            done += n
        }
    }

    private func step(at time: Double, emit: (TransientEvent) -> Void) {
        let scale = 1 / Float(Self.hop)
        let full = decibels(fullPower * scale)
        let low = decibels(kickPower)
        let mid = decibels(snarePower * scale)
        let high = decibels(hatPower * scale)
        snarePower = 0; hatPower = 0; fullPower = 0; filled = 0

        // Loudness: fast up, slower down, over a −50…−8 dBFS window.
        let rising = full > fullLevel
        let coefficient = exp(-Float(Self.hop) / Float(sampleRate) / (rising ? 0.03 : 0.25))
        fullLevel = coefficient * fullLevel + (1 - coefficient) * full
        loudness = min(1, max(0, (fullLevel + 50) / 42))

        let kickHit = kick.step(level: low, full: full, time: time)
        let hatHit = hat.step(level: high, full: full, time: time)
        let snareHit = snare.step(level: mid, full: full, time: time)
        recentRises[recentIndex] = (time, kick.lastRise, snare.lastRise, hat.lastRise)
        recentIndex = (recentIndex + 1) % recentRises.count

        // A kick is let out unless the snare band gained far more around it:
        // a snare's shell and room carry plenty below 130 Hz, and on drums
        // alone a quarter of the "kicks" were snares. A kick under a snare
        // still brings its own band more than this.
        if let hit = kickHit {
            var snareRise: Float = 0
            for entry in recentRises where entry.time > hit.time - 0.012 {
                snareRise = max(snareRise, entry.mid)
            }
            if hit.rise >= 0.3 * snareRise {
                emit(TransientEvent(kind: .kick, time: hit.time - kickDelay, strength: hit.strength))
            }
        }
        if let hit = hatHit {
            emit(TransientEvent(kind: .hat, time: hit.time, strength: hit.strength * 0.8))
        }
        if let hit = snareHit {
            heldSnares.append((TransientEvent(kind: .snare, time: hit.time, strength: hit.strength), hit.level))
        }

        // A held snare is let out if it's still ringing and the power it
        // brought into its own band holds up against what the kick and hat
        // bands gained around it.
        //
        // Ringing: snare wires sound for 50–200 ms, a beater click for under
        // 10, so a "snare" that has fallen 20 dB by the time it's judged was a
        // click. Not less: a struck snare's crack alone falls 10–15 dB in
        // those 18 ms, and at 9 half of Logic's sampled snares read as clicks.
        // Power: linear, not dB — a band that starts from near silence
        // (the hat band, between hats) jumps tens of dB on anything at all,
        // so jumps don't compare across bands, but the energy that arrived
        // does. A snare or clap brings 1.4–5.5 kHz at least half of what it
        // and any hat on it bring above 8 kHz, where a hat alone brings far
        // less; and a fifth of
        // what a kick at the same moment brings its band — which a real snare
        // landing on a kick usually clears and a click doesn't.
        while let held = heldSnares.first, time - held.event.time > Self.snareHold {
            heldSnares.removeFirst()
            // Each band's biggest rise around the hit: a step's power isn't
            // all of it — a snare's keeps climbing for a step or two after
            // its sharpest jump.
            var low: Float = 0, own: Float = 0, high: Float = 0
            for entry in recentRises {
                let offset = entry.time - held.event.time
                // The kick band reads late (smoothing), so look further after.
                if offset > -0.008, offset < 0.016 { low = max(low, entry.low) }
                if abs(offset) < 0.008 {
                    own = max(own, entry.mid)
                    high = max(high, entry.high)
                }
            }
            let ringing = mid > held.level - 20
            if ringing, own >= 0.2 * low, own >= 0.5 * high { emit(held.event) }
        }
    }

    private func decibels(_ power: Float) -> Float {
        10 * log10(max(power, 1e-12))
    }
}

/// One band's onset finder. Each step's level is compared with a slow
/// envelope of itself (fast to rise, slow to fall, in dB); the jump above it
/// is the onset strength. A hit is a jump that clears both an absolute floor
/// and this band's own running mean plus `spread` mean deviations — so a
/// song that's all hits needs bigger ones to count. It's timed where it
/// crosses that threshold and measured at its peak, a step or two later.
nonisolated struct OnsetBand {
    let step: Float
    let minJump: Float
    let spread: Float
    /// The envelope's rise and fall time constants, s.
    let attack: Float
    let release: Float
    let refractory: Double
    /// How far below the whole signal this band may sit and still count, dB.
    let gate: Float

    /// This step's jump above the envelope, dB.
    private(set) var lastJump: Float = 0
    /// This step's power above the envelope's, linear.
    private(set) var lastRise: Float = 0
    /// The jump this step had to clear, dB.
    private(set) var lastThreshold: Float = 0

    private var envelope: Float = -100
    private var mean: Float = 1
    private var deviation: Float = 1.5
    private var armed = false
    /// After a hit, the band has to fall back below half its threshold before
    /// it can fire again — or the tail of one big hit, still above the
    /// envelope as it rises to meet it, reads as a second hit the moment the
    /// refractory period ends.
    private var released = true
    private var peak: Float = 0
    private var peakRise: Float = 0
    private var peakLevel: Float = 0
    /// When the jump crossed the threshold: the hit's time. The peak comes a
    /// step or more later, and later still in a smoothed band.
    private var onsetTime: Double = 0
    private var peakThreshold: Float = 0
    private var stepsSincePeak = 0
    private var lastFire: Double = -10

    init(step: Float, minJump: Float, spread: Float, attack: Float, release: Float, refractory: Double, gate: Float) {
        self.step = step
        self.minJump = minJump
        self.spread = spread
        self.attack = attack
        self.release = release
        self.refractory = refractory
        self.gate = gate
    }

    mutating func step(level: Float, full: Float, time: Double)
        -> (time: Double, strength: Float, rise: Float, level: Float)? {
        let jump = max(0, level - envelope)
        lastJump = jump
        lastRise = max(0, pow(10, level / 10) - pow(10, envelope / 10))
        let rising = level > envelope
        let k = exp(-step / (rising ? attack : release))
        envelope = k * envelope + (1 - k) * level

        let threshold = max(minJump, mean + spread * deviation)
        lastThreshold = threshold
        if !released, jump < threshold * 0.5 { released = true }
        // Running statistics of the jump, ~2 s, with big ones clipped so a
        // single slam can't deafen the band for the next bar.
        let a = step / 2.0
        let clipped = min(jump, mean + 6 * deviation)
        mean += a * (clipped - mean)
        deviation += a * (abs(clipped - mean) - deviation)

        let audible = level > -62 && level > full + gate
        if armed {
            if jump > peak {
                peak = jump
                peakRise = lastRise
                peakLevel = level
                stepsSincePeak = 0
            } else {
                stepsSincePeak += 1
            }
            if jump < peak * 0.85 || stepsSincePeak >= 3 {
                armed = false
                released = false
                lastFire = onsetTime
                let over = peak - peakThreshold
                let strength = min(1, max(0.15, 1 - exp(-(over + 2) / 7)))
                return (onsetTime, strength, peakRise, peakLevel)
            }
        } else if jump > threshold, released, audible, time - lastFire > refractory {
            armed = true
            peak = jump
            peakRise = lastRise
            peakLevel = level
            onsetTime = time
            peakThreshold = threshold
            stepsSincePeak = 0
        }
        return nil
    }
}

/// A second-order section, transposed direct form II (RBJ's cookbook).
nonisolated struct Biquad {
    var b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
    var z1: Float = 0, z2: Float = 0

    @inline(__always)
    mutating func run(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    static func lowPass(_ frequency: Double, q: Double, sampleRate: Double) -> Biquad {
        let w = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w) / (2 * q), c = cos(w), a0 = 1 + alpha
        return Biquad(b0: Float((1 - c) / 2 / a0), b1: Float((1 - c) / a0), b2: Float((1 - c) / 2 / a0),
                      a1: Float(-2 * c / a0), a2: Float((1 - alpha) / a0))
    }

    static func highPass(_ frequency: Double, q: Double, sampleRate: Double) -> Biquad {
        let w = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w) / (2 * q), c = cos(w), a0 = 1 + alpha
        return Biquad(b0: Float((1 + c) / 2 / a0), b1: Float(-(1 + c) / a0), b2: Float((1 + c) / 2 / a0),
                      a1: Float(-2 * c / a0), a2: Float((1 - alpha) / a0))
    }
}

/// Biquad sections in series, run over a buffer at a time by vDSP, keeping
/// their state from one buffer to the next.
nonisolated final class BiquadCascade {
    private let setup: vDSP_biquad_Setup
    /// vDSP's delay line: two values per section, plus two.
    private let delay: UnsafeMutablePointer<Float>

    init(_ sections: [Biquad]) {
        let coefficients = sections.flatMap { [Double($0.b0), Double($0.b1), Double($0.b2), Double($0.a1), Double($0.a2)] }
        // Fails only for a section count of zero.
        setup = vDSP_biquad_CreateSetup(coefficients, vDSP_Length(sections.count))!
        let delayCount = 2 * sections.count + 2
        delay = .allocate(capacity: delayCount)
        delay.initialize(repeating: 0, count: delayCount)
    }

    deinit {
        vDSP_biquad_DestroySetup(setup)
        delay.deallocate()
    }

    func run(_ input: UnsafePointer<Float>, into output: UnsafeMutablePointer<Float>, count: Int) {
        vDSP_biquad(setup, delay, input, 1, output, 1, vDSP_Length(count))
    }
}
