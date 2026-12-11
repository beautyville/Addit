// The playing-track orb, off the phone: checks `TransientDetector` against a
// drum loop whose hits are known, then runs the app's own `PlasmaBeatConductor`
// and `PlasmaFluidSim` over that loop's hits and writes contact sheets of what
// the orb draws — at its true 3x size, on the app's dark and light grounds —
// plus the GPU's time per frame. Development only; see preview.sh.
//
//   main <PlasmaFluid.metallib> <out dir> [audio file to run the detector on]

import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Metal
import QuartzCore
import UniformTypeIdentifiers

let arguments = CommandLine.arguments
let library = arguments[1]
let outDir = URL(fileURLWithPath: arguments[2])
let songPath = arguments.count > 3 ? arguments[3] : nil

// MARK: - A drum loop with decoys, and where its hits really are

struct Truth {
    var kind: TransientEvent.Kind
    var time: Double
}

func synthesizeLoop(sampleRate sr: Double, seconds: Double) -> (samples: [Float], truth: [Truth]) {
    let n = Int(sr * seconds)
    var x = [Float](repeating: 0, count: n)
    var truth: [Truth] = []
    var random = SplitMix64(seed: 42)
    func noise() -> Float { random.unit() * 2 - 1 }
    func add(at t: Double, length: Double, _ voice: (Double) -> Float) {
        let first = Int(t * sr)
        for i in 0..<Int(length * sr) where first + i < n {
            x[first + i] += voice(Double(i) / sr)
        }
    }
    let beat = 0.5   // 120 BPM

    func kick(_ t: Double, gain: Float = 0.9) {
        var phase = 0.0
        // A beater click around 3 kHz: the snare band's decoy.
        var clickHigh = Biquad.highPass(2000, q: 0.7, sampleRate: sr), clickLow = Biquad.lowPass(5000, q: 0.7, sampleRate: sr)
        add(at: t, length: 0.5) { s in
            phase += 2 * .pi * (50 + 110 * exp(-s / 0.03)) / sr
            let click = clickLow.run(clickHigh.run(noise())) * 0.5 * Float(exp(-s / 0.004))
            return gain * Float(sin(phase) * exp(-s / 0.18)) + click
        }
        truth.append(Truth(kind: .kick, time: t))
    }
    func snare(_ t: Double, gain: Float = 0.45) {
        // Wires: noise from ~1 to ~8 kHz. Shell: a 190 Hz knock.
        var wiresHigh = Biquad.highPass(1000, q: 0.7, sampleRate: sr), wiresLow = Biquad.lowPass(8000, q: 0.7, sampleRate: sr)
        add(at: t, length: 0.4) { s in
            let wires = wiresLow.run(wiresHigh.run(noise())) * 1.6 * Float(exp(-s / 0.11))
            return gain * (wires + 0.8 * Float(sin(2 * .pi * 190 * s) * exp(-s / 0.06)))
        }
        truth.append(Truth(kind: .snare, time: t))
    }
    func hat(_ t: Double, open: Bool = false) {
        var high1 = Biquad.highPass(7000, q: 0.54, sampleRate: sr), high2 = Biquad.highPass(7000, q: 1.31, sampleRate: sr)
        add(at: t, length: open ? 0.6 : 0.15) { s in
            0.22 * high2.run(high1.run(noise())) * Float(exp(-s / (open ? 0.25 : 0.035)))
        }
        truth.append(Truth(kind: .hat, time: t))
    }

    let bars = Int(seconds / (4 * beat))
    for bar in 0..<bars {
        let b = Double(bar) * 4 * beat
        kick(b); kick(b + 2 * beat); kick(b + 2.5 * beat, gain: 0.65)
        snare(b + beat); snare(b + 3 * beat, gain: bar % 2 == 0 ? 0.45 : 0.3)
        for e in 0..<8 { hat(b + Double(e) * beat / 2, open: e == 7) }
    }

    // Decoys: a bass line (soft attacks, under the kick's band), a pad, and
    // guitar-ish stabs on the off-beats of the middle bars.
    let bassNotes: [Double] = [55, 55, 73.4, 65.4]
    for i in 0..<Int(seconds / beat) {
        let f = bassNotes[i % 4]
        add(at: Double(i) * beat, length: beat) { s in
            0.22 * Float(sin(2 * .pi * f * s)) * Float(min(1, s / 0.025)) * Float(exp(-s / 0.6))
        }
    }
    add(at: 0, length: seconds) { s in
        let vibrato = 1 + 0.003 * sin(2 * .pi * 5 * s)
        let chord = sin(2 * .pi * 220 * vibrato * s) + sin(2 * .pi * 277.2 * s) + sin(2 * .pi * 329.6 * s)
        return 0.035 * Float(chord) * Float(0.6 + 0.4 * sin(2 * .pi * 0.25 * s))
    }
    for bar in 1..<min(3, bars) {
        for e in [1, 3, 5] {
            add(at: Double(bar) * 4 * beat + Double(e) * beat / 2 + 0.01, length: 0.3) { s in
                var y = 0.0
                for h in 1...8 { y += sin(2 * .pi * 196 * Double(h) * s) / Double(h) }
                return 0.08 * Float(y * exp(-s / 0.09))
            }
        }
    }

    let peak = x.reduce(0) { max($0, abs($1)) }
    if peak > 0.9 { x = x.map { $0 * 0.9 / peak } }
    return (x, truth)
}

/// Runs the detector the way the app feeds it: render-sized buffers, each with
/// the host time its first sample plays at.
func detect(_ samples: [Float], sampleRate: Double, buffer: Int = 256) -> [TransientEvent] {
    let detector = TransientDetector(sampleRate: sampleRate)
    var events: [TransientEvent] = []
    samples.withUnsafeBufferPointer { all in
        var at = 0
        while at < all.count {
            let count = min(buffer, all.count - at)
            detector.process(all.baseAddress! + at, count: count, start: Double(at) / sampleRate) {
                events.append($0)
            }
            at += count
        }
    }
    return events.sorted { $0.time < $1.time }
}

func score(_ events: [TransientEvent], against truth: [Truth]) {
    for kind in [TransientEvent.Kind.kick, .snare, .hat] {
        let real = truth.filter { $0.kind == kind }.map(\.time)
        let found = events.filter { $0.kind == kind }
        var matched = Set<Int>()
        var errors: [Double] = []
        for t in real {
            if let (i, e) = found.enumerated()
                .filter({ !matched.contains($0.offset) && abs($0.element.time - t) < 0.025 })
                .min(by: { abs($0.element.time - t) < abs($1.element.time - t) }) {
                matched.insert(i)
                errors.append(e.time - t)
            }
        }
        let extra = found.indices.filter { !matched.contains($0) }.map { found[$0] }
        let missed = real.filter { t in !errors.indices.isEmpty && !found.contains { abs($0.time - t) < 0.025 } }
        let meanError = errors.isEmpty ? 0 : errors.reduce(0, +) / Double(errors.count) * 1000
        let worst = errors.map { abs($0) }.max().map { $0 * 1000 } ?? 0
        print(String(format: "  %-5@ found %2d of %2d   extra %2d   timing mean %+5.1f ms, worst %4.1f ms",
                     "\(kind)" as NSString, errors.count, real.count, extra.count, meanError, worst))
        if !missed.isEmpty {
            print("        missed " + missed.prefix(12).map { String(format: "%.3f", $0) }.joined(separator: " "))
        }
        if !extra.isEmpty {
            print("        extra at " + extra.prefix(12).map { String(format: "%.3f", $0.time) }.joined(separator: " "))
        }
    }
}

let sampleRate = 48_000.0
let loop = synthesizeLoop(sampleRate: sampleRate, seconds: 8)
let loopHits = detect(loop.samples, sampleRate: sampleRate)
print("▸ Detector on the synthetic loop (120 BPM, decoys in bars 2–3):")
score(loopHits, against: loop.truth)

if let songPath {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: songPath))
    let format = file.processingFormat
    let frames = AVAudioFrameCount(file.length)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    try file.read(into: buffer)
    let channels = Int(format.channelCount)
    var mono = [Float](repeating: 0, count: Int(buffer.frameLength))
    for c in 0..<channels {
        let data = buffer.floatChannelData![c]
        for i in 0..<mono.count { mono[i] += data[i] / Float(channels) }
    }
    let hits = detect(mono, sampleRate: format.sampleRate)
    let seconds = Double(mono.count) / format.sampleRate
    print("▸ Detector on \(URL(fileURLWithPath: songPath).lastPathComponent) (\(Int(seconds)) s):")
    for kind in [TransientEvent.Kind.kick, .snare, .hat] {
        let times = hits.filter { $0.kind == kind }.map(\.time)
        let gaps = zip(times.dropFirst(), times).map { $0 - $1 }.sorted()
        let median = gaps.isEmpty ? 0 : gaps[gaps.count / 2]
        print(String(format: "  %-5@ %4d hits, %4.1f/s, median gap %3.0f ms",
                     "\(kind)" as NSString, times.count, Double(times.count) / seconds, median * 1000))
    }
    // Four seconds from the middle, kicks and snares only, to read against
    // the groove by ear.
    let from = max(0, seconds / 2 - 2)
    let window = hits.filter { $0.kind != .hat && $0.time > from && $0.time < from + 4 }
    print(String(format: "  %.0f–%.0f s: ", from, from + 4)
        + window.map { String(format: "%@%.2f", $0.kind == .kick ? "K" : "S", $0.time) }.joined(separator: " "))
}

// MARK: - The orb, frame by frame

let device = MTLCreateSystemDefaultDevice()!
let metal = try device.makeLibrary(URL: URL(fileURLWithPath: library))
let queue = device.makeCommandQueue()!
guard let sim = PlasmaFluidSim(device: device, library: metal, pixelFormat: .bgra8Unorm) else {
    fatalError("PlasmaFluidSim didn't build")
}
let conductor = PlasmaBeatConductor(sim: sim)
let side = 288   // the 40pt orb's 96pt canvas, at 3x
let targetDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
targetDescriptor.usage = [.renderTarget, .shaderRead]
targetDescriptor.storageMode = .shared
let target = device.makeTexture(descriptor: targetDescriptor)!

/// The orb in its own colours, and in two albums' as `CoverColor.palette`
/// would hand them over: an orange sleeve with teal type, a navy one with pink.
let palettes: [PlasmaOrbColors] = [
    .standard,
    PlasmaOrbColors(primary: [0.93, 0.48, 0.16], secondary: [0.12, 0.58, 0.60]),
    PlasmaOrbColors(primary: [0.20, 0.27, 0.62], secondary: [0.91, 0.45, 0.62]),
]
/// Premultiplied BGRA frames, per palette, keyed by frame number.
var captured: [[Int: [UInt8]]] = Array(repeating: [:], count: palettes.count)
func read(_ texture: MTLTexture) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: side * side * 4)
    texture.getBytes(&bytes, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
    return bytes
}
let fps = 60.0
let pauseAt = 6.2
/// The frames the sheets show (frame numbers at 60 fps).
func frames(around t: Double, offsets: [Double]) -> [Int] { offsets.map { Int(((t + $0) * fps).rounded()) } }
let afterHit: [Double] = [-0.03, 0.017, 0.05, 0.083, 0.133, 0.2, 0.3, 0.45, 0.7]
let kickFrames = frames(around: 4.0, offsets: afterHit)          // a kick on its own (bar 3, beat 1)
let snareFrames = frames(around: 4.5, offsets: afterHit)         // a snare on its own
let pauseFrames = frames(around: pauseAt, offsets: [0, 0.1, 0.25, 0.4, 0.6, 0.9, 1.2, 1.6, 2.2])
let wanted = Set(kickFrames + snareFrames + pauseFrames)

var queued = loopHits
var gpuTimes: [Double] = []
let totalFrames = Int((pauseAt + 2.4) * fps)
for frame in 0...totalFrames {
    let shownAt = Double(frame) / fps
    let due = queued.prefix { $0.time <= shownAt + 0.5 / fps }
    queued.removeFirst(due.count)
    let playing = shownAt < pauseAt
    let commandBuffer = queue.makeCommandBuffer()!
    conductor.advance(commandBuffer, elapsed: Float(1 / fps), playing: playing, calm: false,
                      hits: Array(due), loudness: playing ? 0.7 : 0)
    sim.encodeRender(commandBuffer, into: target, style: conductor.style(halo: true))
    commandBuffer.commit()
    commandBuffer.waitUntilCompleted()
    if frame > 30 { gpuTimes.append(commandBuffer.gpuEndTime - commandBuffer.gpuStartTime) }
    if wanted.contains(frame) {
        captured[0][frame] = read(target)
        // The same fluid, drawn in each album's colours.
        for (i, colors) in palettes.enumerated().dropFirst() {
            let redraw = queue.makeCommandBuffer()!
            sim.encodeRender(redraw, into: target, style: conductor.style(halo: true, colors: colors))
            redraw.commit()
            redraw.waitUntilCompleted()
            captured[i][frame] = read(target)
        }
    }
}
gpuTimes.sort()
print(String(format: "▸ GPU per frame (step + draw, 288 px): median %.3f ms, 95th %.3f ms",
             gpuTimes[gpuTimes.count / 2] * 1000, gpuTimes[gpuTimes.count * 95 / 100] * 1000))

// Where it goes: the step alone, the draw alone, and frames sent back to back
// (the GPU kept busy, so its clock isn't idling between them).
func medianGPU(_ frames: Int, _ encode: (MTLCommandBuffer) -> Void) -> Double {
    var times: [Double] = []
    for _ in 0..<frames {
        let buffer = queue.makeCommandBuffer()!
        encode(buffer)
        buffer.commit()
        buffer.waitUntilCompleted()
        times.append(buffer.gpuEndTime - buffer.gpuStartTime)
    }
    return times.sorted()[frames / 2] * 1000
}
let stepOnly = medianGPU(120) { conductor.advance($0, elapsed: 1 / 60, playing: true, calm: false, hits: [], loudness: 0.7) }
let drawOnly = medianGPU(120) { sim.encodeRender($0, into: target, style: conductor.style(halo: true)) }
let burstStart = CACurrentMediaTime()
var last: MTLCommandBuffer?
for _ in 0..<600 {
    let buffer = queue.makeCommandBuffer()!
    conductor.advance(buffer, elapsed: 1 / 60, playing: true, calm: false, hits: [], loudness: 0.7)
    sim.encodeRender(buffer, into: target, style: conductor.style(halo: true))
    buffer.commit()
    last = buffer
}
last?.waitUntilCompleted()
let perFrame = (CACurrentMediaTime() - burstStart) / 600 * 1000
print(String(format: "  step alone %.3f ms, draw alone %.3f ms; back to back %.3f ms a frame", stepOnly, drawOnly, perFrame))

// MARK: - Contact sheets

/// Rows of frames (from `palette`'s captures) composited over `ground`, each
/// frame 1:1 or zoomed.
func sheet(_ rows: [[Int]], palette: Int = 0, ground: (UInt8, UInt8, UInt8), zoom: Int, name: String) {
    let cell = side * zoom, gap = 6
    let columns = rows.map(\.count).max() ?? 0
    let width = columns * (cell + gap) + gap, height = rows.count * (cell + gap) + gap
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    for i in 0..<(width * height) {
        pixels[i * 4] = ground.0; pixels[i * 4 + 1] = ground.1; pixels[i * 4 + 2] = ground.2; pixels[i * 4 + 3] = 255
    }
    for (r, row) in rows.enumerated() {
        for (c, frame) in row.enumerated() {
            guard let bgra = captured[palette][frame] else { continue }
            let ox = gap + c * (cell + gap), oy = gap + r * (cell + gap)
            for y in 0..<cell {
                for x in 0..<cell {
                    let s = ((y / zoom) * side + (x / zoom)) * 4
                    let a = Float(bgra[s + 3]) / 255
                    let d = ((oy + y) * width + (ox + x)) * 4
                    // Premultiplied over the ground; BGRA → RGBA.
                    pixels[d]     = UInt8(min(255, Float(bgra[s + 2]) + Float(ground.0) * (1 - a)))
                    pixels[d + 1] = UInt8(min(255, Float(bgra[s + 1]) + Float(ground.1) * (1 - a)))
                    pixels[d + 2] = UInt8(min(255, Float(bgra[s])     + Float(ground.2) * (1 - a)))
                }
            }
            // The 40pt layout box the orb sits in, as a faint mark at its corners.
            let box = 120 * zoom, start = (cell - box) / 2
            for k in 0..<(4 * zoom) {
                for (px, py) in [(start + k, start), (start, start + k), (start + box - 1 - k, start + box - 1), (start + box - 1, start + box - 1 - k)] {
                    let d = ((oy + py) * width + (ox + px)) * 4
                    pixels[d] = 128; pixels[d + 1] = 128; pixels[d + 2] = 128
                }
            }
        }
    }
    let provider = CGDataProvider(data: Data(pixels) as CFData)!
    let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let url = outDir.appendingPathComponent(name)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
    print("✓ \(url.path)")
}

// The album page's grounds: near-black, and white.
sheet([kickFrames, snareFrames, pauseFrames], ground: (18, 18, 18), zoom: 1, name: "orb-dark.png")
sheet([kickFrames, snareFrames], ground: (255, 255, 255), zoom: 1, name: "orb-light.png")
// The two albums, a kick and a snare each, on dark and on light.
let hits = [Array(kickFrames[1...5]), Array(snareFrames[1...5])]
sheet(hits, palette: 1, ground: (18, 18, 18), zoom: 1, name: "orb-album-orange.png")
sheet(hits, palette: 2, ground: (18, 18, 18), zoom: 1, name: "orb-album-navy.png")
sheet(hits, palette: 1, ground: (255, 255, 255), zoom: 1, name: "orb-album-orange-light.png")
