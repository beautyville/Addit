// The drum detector on realistic mixes, scored against where the drums really
// are. `main.swift`'s synthetic loop says whether the detector works; this says
// how well it does on music: real sampled kits played in genre patterns over
// real instrument stems, so every miss and every false hit can be counted.
//
// The kits are Logic's (Drum Kit Designer's Studio, Modern Maple and Pawn Shop
// kits, many velocities each, and the 808 Flex kit); the backing is Apple
// Loops stems — bass, keys, guitars, synths, never their drums — from seven
// songs in seven styles, each with the kit and pattern its style would have.
// Each song is mixed drums-forward and drums-buried, raw and through a loud
// master (3:1 compression, then a limiter driven 6 dB into the ceiling): 28
// mixes of 24 s. Then the drums alone, and the backing alone.
//
// Needs Logic Pro's (or GarageBand's full) sound library installed.
// Development only; see mixtest.sh.
//
//   mixtest [-v]   -v adds a line per mix
//
// What it prints, per kind: R, the share of real hits found (within 30 ms);
// P, the share of hits found that were real; the found hits' mean timing
// error; and where the false ones came from — at a snare (s), kick (k) or hat
// (h), near a real hit of the same kind but outside 30 ms (~), or the backing
// (b). Ghost notes and soft hats count neither way.

import AVFoundation
import Foundation

let sr = 48_000.0
let loopsDir = "/Library/Audio/Apple Loops/Apple/"
let kitsDir = "/Library/Application Support/Logic/EXS Factory Samples/"
let verbose = CommandLine.arguments.contains("-v")

guard FileManager.default.fileExists(atPath: kitsDir + "Drum Kit Designer Consolidated"),
      FileManager.default.fileExists(atPath: loopsDir + "01 Hip Hop") else {
    print("Needs Logic Pro's sound library (Drum Kit Designer kits and Apple Loops).")
    exit(1)
}

/// A file, mono, at 48 kHz.
func load(_ path: String) -> [Float] {
    let file = try! AVAudioFile(forReading: URL(fileURLWithPath: path))
    let inFormat = file.processingFormat
    let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try! file.read(into: input)
    let outFormat = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1)!
    let converter = AVAudioConverter(from: inFormat, to: outFormat)!
    converter.downmix = true
    let capacity = AVAudioFrameCount(Double(input.frameLength) * sr / inFormat.sampleRate) + 8192
    let output = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity)!
    var fed = false
    var error: NSError?
    _ = converter.convert(to: output, error: &error) { _, status in
        if fed { status.pointee = .endOfStream; return nil }
        fed = true
        status.pointee = .haveData
        return input
    }
    return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
}

/// One strike of a kit piece: its samples, where it starts sounding, its peak.
struct Hit { var samples: [Float]; var onset: Int; var peak: Float }

/// A consolidated kit-piece file is every velocity of every strike back to
/// back; split it on silence and keep the clean single strikes, quietest
/// first. Rolls, flams and bounces come out as one "hit" whose loudest strike
/// is long after its first — a hit the detector rightly finds late — so a hit
/// whose peak isn't right after its onset, or that strikes again, is dropped.
/// `window` is how finely a re-strike is looked for: a kick's low cycles need
/// 25 ms, or its own waveform reads as one.
func split(_ x: [Float], window: Int = 240) -> [Hit] {
    let w = 48
    var env = [Float](repeating: 0, count: x.count / w)
    for b in env.indices {
        var m: Float = 0
        for j in b * w..<(b + 1) * w { m = max(m, abs(x[j])) }
        env[b] = m
    }
    let top = env.max() ?? 1
    var starts: [Int] = []
    var quiet = 1000
    for (b, e) in env.enumerated() {
        if e > top * 0.01, quiet >= 25 { starts.append(max(0, b - 2) * w) }
        quiet = e < top * 0.003 ? quiet + 1 : 0
    }
    var hits: [Hit] = []
    for (i, s) in starts.enumerated() {
        var seg = Array(x[s..<(i + 1 < starts.count ? starts[i + 1] : x.count)])
        let peak = seg.reduce(0) { max($0, abs($1)) }
        guard peak > top * 0.02 else { continue }
        let onset = seg.firstIndex { abs($0) > peak * 0.1 } ?? 0
        if let last = seg.lastIndex(where: { abs($0) > peak * 0.001 }) { seg = Array(seg[...last]) }
        let peakAt = seg.indices.max { abs(seg[$0]) < abs(seg[$1]) }!
        guard peakAt - onset < Int(0.03 * sr), seg.count < Int(1.5 * sr) else { continue }
        var previous: Float = .infinity, restruck = false
        var k = onset + Int(0.015 * sr)
        while k + window < seg.count {
            var m: Float = 0
            for j in k..<k + window { m = max(m, abs(seg[j])) }
            if m > previous * 1.5, m > peak * 0.25 { restruck = true; break }
            previous = m
            k += window
        }
        if !restruck { hits.append(Hit(samples: seg, onset: onset, peak: peak)) }
    }
    return hits.sorted { $0.peak < $1.peak }
}

func single(_ path: String) -> [Hit] {
    let x = load(path)
    let peak = x.reduce(0) { max($0, abs($1)) }
    return [Hit(samples: x, onset: x.firstIndex { abs($0) > peak * 0.1 } ?? 0, peak: peak)]
}

/// `layered`: many velocities per piece (picked by velocity) rather than one
/// sample turned up and down.
struct Kit { var kick: [Hit]; var snare: [Hit]; var hat: [Hit]; var openHat: [Hit]; var layered: Bool }

func acousticKit(_ name: String) -> Kit {
    let base = kitsDir + "Drum Kit Designer Consolidated/Drum Kit Designer/" + name
    let hats = split(load(base + " HiHat_Mono_consolidated.caf"))
    return Kit(kick: split(load(base + " Kick_Mono_consolidated.caf"), window: 1200),
               snare: split(load(base + " Snare_Mono_consolidated.caf")), hat: hats, openHat: hats, layered: true)
}

let flex = kitsDir + "03 Drums & Percussion/02 Electronic Drum Kits/808 Flex Kit/"
let kit808 = Kit(kick: single(flex + "Kick_1_808Flex.aif"), snare: single(flex + "Snare_1_808Flex.aif"),
                 hat: single(flex + "Hi-Hat_808Flex.aif"), openHat: single(flex + "Hi-Hat_Open_808Flex.aif"), layered: false)
// Its long kick (a 2 s boom) and clap: four on the floor with a boom this long
// is the one mix nothing here finds the kicks of — each lands on the last's tail.
let clap808 = Kit(kick: single(flex + "Kick_2_808Flex.aif"), snare: single(flex + "Clap_1_808Flex.aif"),
                  hat: single(flex + "Hi-Hat_808Flex.aif"), openHat: single(flex + "Hi-Hat_Open_808Flex.aif"), layered: false)
let studio = acousticKit("Studio Kit"), maple = acousticKit("Modern Maple Kit"), pawn = acousticKit("Pawn Shop Kit")

enum Style { case boomBap, halfTime, disco, fourFloor, rock }
struct Note { var kind: TransientEvent.Kind; var step: Int; var velocity: Float; var open = false }

/// One bar of sixteenths. Velocities under 0.45 (0.5 for hats) are ghost
/// notes and soft hats, which count neither way.
func pattern(_ style: Style, bar: Int) -> [Note] {
    var notes: [Note] = []
    func k(_ s: Int, _ v: Float = 1) { notes.append(Note(kind: .kick, step: s, velocity: v)) }
    func s(_ s: Int, _ v: Float = 1) { notes.append(Note(kind: .snare, step: s, velocity: v)) }
    func h(_ s: Int, _ v: Float, open: Bool = false) { notes.append(Note(kind: .hat, step: s, velocity: v, open: open)) }
    switch style {
    case .boomBap:
        k(0); k(7, 0.75); k(10, 0.9); if bar % 2 == 1 { k(14, 0.7) }
        s(4); s(12); if bar % 2 == 1 { s(9, 0.25) }
        for e in stride(from: 0, to: 16, by: 2) { h(e, e % 4 == 0 ? 0.8 : 0.6) }
        h(13, 0.35); h(15, 0.35)
    case .halfTime:
        k(0); k(3, 0.7); k(10, 0.85)
        s(8); s(14, 0.3)
        for e in stride(from: 0, to: 16, by: 2) { h(e, 0.7, open: e == 14 && bar % 2 == 0) }
    case .disco:
        for b in stride(from: 0, to: 16, by: 4) { k(b) }
        s(4); s(12)
        for e in 0..<16 { if e % 4 == 2 { h(e, 0.8, open: true) } else { h(e, 0.4) } }
    case .fourFloor:
        for b in stride(from: 0, to: 16, by: 4) { k(b) }
        s(4); s(12)
        for e in stride(from: 2, to: 16, by: 4) { h(e, 0.75, open: true) }
    case .rock:
        k(0); k(8); k(10, 0.8); if bar % 4 == 3 { k(14, 0.8) }
        s(4); s(12)
        for e in stride(from: 0, to: 16, by: 2) { h(e, e % 4 == 0 ? 0.8 : 0.6) }
    }
    return notes.sorted { $0.step < $1.step }
}

struct Truth { var kind: TransientEvent.Kind; var time: Double; var optional: Bool }

var random = SplitMix64(seed: 7)
func jitter(_ amount: Float) -> Float { (random.unit() * 2 - 1) * amount }

/// The drum track and where its hits are heard. A new kick cuts the last one
/// off, and any hat cuts an open hat, as a drum machine's voices do.
func drums(_ style: Style, kit: Kit, tempo: Double, seconds: Double) -> (x: [Float], truth: [Truth]) {
    let n = Int(seconds * sr)
    var x = [Float](repeating: 0, count: n)
    var truth: [Truth] = []
    let stepTime = 60 / tempo / 4
    var sounding: [Int: (first: Int, samples: [Float], gain: Float)] = [:]
    for bar in 0..<Int(seconds / (16 * stepTime)) {
        for note in pattern(style, bar: bar) {
            let pool: [Hit], level: Float
            switch note.kind {
            case .kick: pool = kit.kick; level = 1.0
            case .snare: pool = kit.snare; level = 0.85
            case .hat: pool = note.open ? kit.openHat : kit.hat; level = 0.3
            }
            let v = min(1, max(0.05, note.velocity + jitter(0.06)))
            let hit: Hit, gain: Float
            if kit.layered {
                hit = pool[min(pool.count - 1, max(0, Int((v * Float(pool.count - 1)).rounded()) + Int(jitter(1.4))))]
                gain = level / pool.last!.peak
            } else {
                hit = pool[0]
                gain = level * pow(v, 1.3) / hit.peak
            }
            let t = max(0, Double(bar * 16 + note.step) * stepTime + (kit.layered ? Double(jitter(0.004)) : 0) + 0.005)
            let first = Int(t * sr)
            let voice = note.kind == .kick ? 0 : note.kind == .hat ? 1 : 2
            if let last = sounding[voice], last.first <= first {
                let fade = Int(0.003 * sr)
                for j in first..<max(first, min(n, last.first + last.samples.count)) {
                    let k = j - first
                    x[j] -= last.samples[j - last.first] * last.gain * (k < fade ? Float(k) / Float(fade) : 1)
                }
            }
            for (j, y) in hit.samples.enumerated() where first + j < n { x[first + j] += y * gain }
            if voice < 2 { sounding[voice] = (first, hit.samples, gain) }
            truth.append(Truth(kind: note.kind, time: t + Double(hit.onset) / sr,
                               optional: note.velocity < (note.kind == .hat ? 0.5 : 0.45)))
        }
    }
    return (x, truth)
}

func rms(_ x: [Float]) -> Float { sqrt(x.reduce(0) { $0 + $1 * $1 } / Float(max(1, x.count))) }

/// A song's backing: its stems looped, bass forward, and its tempo — the bar
/// count (1…16) that puts the loop's length closest to 110 BPM.
func backing(_ stems: [String], seconds: Double) -> (x: [Float], tempo: Double) {
    let n = Int(seconds * sr)
    var mix = [Float](repeating: 0, count: n)
    var longest = 0.0
    for stem in stems {
        let y = load(loopsDir + stem + ".caf")
        longest = max(longest, Double(y.count) / sr)
        let g = (stem.lowercased().contains("bass") ? 0.14 : 0.08) / max(rms(y), 1e-6)
        for i in 0..<n { mix[i] += y[i % y.count] * g }
    }
    let tempo = [1.0, 2, 4, 8, 16].map { $0 * 4 * 60 / longest }.min { abs($0 - 110) < abs($1 - 110) }!
    return (mix, tempo)
}

/// A loud master: 3:1 compression from −20 dB, then a lookahead limiter driven
/// 6 dB into a −1 dB ceiling. It squashes every hit's jump, as real ones do.
func master(_ x: [Float]) -> [Float] {
    let peak0 = x.reduce(0) { max($0, abs($1)) }
    var y = x.map { $0 / peak0 }
    let attack = Float(exp(-1 / (0.005 * sr))), release = Float(exp(-1 / (0.12 * sr)))
    var env: Float = 0
    for i in y.indices {
        let a = abs(y[i])
        env = a > env ? attack * env + (1 - attack) * a : release * env + (1 - release) * a
        if env > 0.1 { y[i] *= pow(env / 0.1, 1.0 / 3 - 1) }
    }
    let drive: Float = 2 / y.reduce(0) { max($0, abs($1)) }
    let ceiling: Float = 0.89, look = Int(0.0015 * sr)
    let need = y.map { min(1, ceiling / max(abs($0 * drive), 1e-9)) }
    // The least gain any sample in the next `look` needs (offline lookahead).
    var least = need, queue: [Int] = [], head = 0
    for i in stride(from: need.count - 1, through: 0, by: -1) {
        while queue.count > head, need[queue.last!] >= need[i] { queue.removeLast() }
        queue.append(i)
        while queue[head] > i + look { head += 1 }
        least[i] = need[queue[head]]
    }
    let recover = Float(1 - exp(-1 / (0.05 * sr)))
    var g: Float = 1
    for i in y.indices {
        g = min(least[i], g + (1 - g) * recover)
        y[i] = max(-1, min(1, y[i] * drive * g))
    }
    return y
}

struct Song { var name: String; var stems: [String]; var style: Style; var kit: Kit }
let songs = [
    Song(name: "afloat", stems: ["01 Hip Hop/Afloat Sub Bass", "01 Hip Hop/Afloat Pad", "01 Hip Hop/Afloat Synth Arp", "01 Hip Hop/Afloat Synth Lead"], style: .boomBap, kit: kit808),
    Song(name: "drift", stems: ["01 Hip Hop/Slow Drift Sub Bass", "01 Hip Hop/Slow Drift Bass Synth", "01 Hip Hop/Slow Drift Ambient Synth"], style: .halfTime, kit: studio),
    Song(name: "glitter", stems: ["09 Disco Funk/Glitter Nights Funk Bass 01", "09 Disco Funk/Glitter Nights Funk Guitar 01", "09 Disco Funk/Glitter Nights Synth Chords 01", "09 Disco Funk/Glitter Nights Synth Pad"], style: .disco, kit: studio),
    Song(name: "lounge", stems: ["09 Disco Funk/Sky Lounge Bass", "09 Disco Funk/Sky Lounge Electric Piano 01", "09 Disco Funk/Sky Lounge Wah Guitar"], style: .fourFloor, kit: clap808),
    Song(name: "angle", stems: ["08 Indie Disco/Right Angle Bass", "08 Indie Disco/Right Angle Lead Guitar", "08 Indie Disco/Right Angle Rhythm Guitar"], style: .rock, kit: maple),
    Song(name: "blues", stems: ["11 Blues Garage/British Blues Bass", "11 Blues Garage/British Blues Guitar 01", "11 Blues Garage/British Blues Guitar 02"], style: .rock, kit: pawn),
    Song(name: "waves", stems: ["07 Chillwave/Soft Waves Bass", "07 Chillwave/Soft Waves Harmonic Guitar", "07 Chillwave/Soft Waves Synth"], style: .halfTime, kit: maple),
]

struct Mix { var name: String; var x: [Float]; var truth: [Truth] }
enum Part { case mixed, drums, backing }

let seconds = 24.0
var mixes: [Part: [Mix]] = [:]
for song in songs {
    let (bed, tempo) = backing(song.stems, seconds: seconds)
    let (kit, truth) = drums(song.style, kit: song.kit, tempo: tempo, seconds: seconds)
    for (level, db) in [("fwd", Float(0)), ("low", Float(-6))] {
        let g = rms(bed) / rms(kit) * pow(10, db / 20)
        for part in [Part.mixed, .drums, .backing] {
            var x = zip(bed, kit).map { (part == .drums ? 0 : $0) + (part == .backing ? 0 : $1 * g) }
            let peak = x.reduce(0) { max($0, abs($1)) }
            x = x.map { $0 * 0.9 / peak }
            let t = part == .backing ? [] : truth
            mixes[part, default: []].append(Mix(name: "\(song.name)/\(level)/raw", x: x, truth: t))
            mixes[part, default: []].append(Mix(name: "\(song.name)/\(level)/loud", x: master(x), truth: t))
        }
    }
}

/// Fed the way the app feeds it: render-sized buffers.
func detect(_ samples: [Float]) -> [TransientEvent] {
    let detector = TransientDetector(sampleRate: sr)
    var events: [TransientEvent] = []
    samples.withUnsafeBufferPointer { all in
        var at = 0
        while at < all.count {
            let count = min(512, all.count - at)
            detector.process(all.baseAddress! + at, count: count, start: Double(at) / sr) { events.append($0) }
            at += count
        }
    }
    return events.sorted { $0.time < $1.time }
}

struct Tally { var found = 0, missed = 0, extra = 0, error = 0.0, extraFrom: [String: Int] = [:] }

func score(_ events: [TransientEvent], _ truth: [Truth], into tally: inout [TransientEvent.Kind: Tally]) {
    for kind in [TransientEvent.Kind.kick, .snare, .hat] {
        let real = truth.filter { $0.kind == kind }
        let found = events.filter { $0.kind == kind }
        var used = [Bool](repeating: false, count: found.count)
        var t = tally[kind] ?? Tally()
        // Required hits first, so a ghost note can't take a real hit's match.
        for optional in [false, true] {
            for r in real where r.optional == optional {
                var best = -1
                for (i, e) in found.enumerated() where !used[i] && abs(e.time - r.time) < 0.03 {
                    if best < 0 || abs(e.time - r.time) < abs(found[best].time - r.time) { best = i }
                }
                if best >= 0 {
                    used[best] = true
                    if !optional { t.found += 1; t.error += found[best].time - r.time }
                } else if !optional {
                    t.missed += 1
                }
            }
        }
        for (i, e) in found.enumerated() where !used[i] {
            t.extra += 1
            let near = truth.filter { $0.kind != kind && abs($0.time - e.time) < 0.03 }.map(\.kind)
            let from = near.contains(.snare) ? "s" : near.contains(.kick) ? "k" : near.contains(.hat) ? "h"
                : real.contains { abs($0.time - e.time) < 0.1 } ? "~" : "b"
            t.extraFrom[from, default: 0] += 1
        }
        tally[kind] = t
    }
}

func line(_ tally: [TransientEvent.Kind: Tally]) -> String {
    [TransientEvent.Kind.kick, .snare, .hat].map { kind in
        let t = tally[kind] ?? Tally()
        let r = Double(t.found) / Double(max(1, t.found + t.missed)), p = Double(t.found) / Double(max(1, t.found + t.extra))
        let from = t.extraFrom.sorted { $0.key < $1.key }.map { "\($0.key)\($0.value)" }.joined(separator: " ")
        return String(format: "%@ R%3.0f P%3.0f %+3.0f ms (false: %@)", "\(kind)" as NSString, r * 100, p * 100,
                      t.error / Double(max(1, t.found)) * 1000, from as NSString)
    }.joined(separator: "   ")
}

for (part, title) in [(Part.mixed, "Mixed (28 mixes)"), (.drums, "Drums alone")] {
    var all: [TransientEvent.Kind: Tally] = [:]
    print("▸ \(title)")
    for mix in mixes[part]! {
        var one: [TransientEvent.Kind: Tally] = [:]
        let events = detect(mix.x)
        score(events, mix.truth, into: &one)
        score(events, mix.truth, into: &all)
        if verbose { print("    \(mix.name.padding(toLength: 17, withPad: " ", startingAt: 0)) " + line(one)) }
    }
    print("  " + line(all))
}
var counts: [TransientEvent.Kind: Int] = [:]
for mix in mixes[.backing]! { for e in detect(mix.x) { counts[e.kind, default: 0] += 1 } }
let total = seconds * Double(mixes[.backing]!.count)
print(String(format: "▸ Backing alone (no drums): %.2f kicks, %.2f snares, %.2f hats a second",
             Double(counts[.kick] ?? 0) / total, Double(counts[.snare] ?? 0) / total, Double(counts[.hat] ?? 0) / total))
