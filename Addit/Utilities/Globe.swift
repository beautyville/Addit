import Foundation
import Metal
import simd

// The playing-track globe's geometry, motion and drawing (`GlobeBeatOrb`): a
// wire globe in the track numbers' weight and grey whose lines ripple like a
// liquid surface when the music hits, around a small core of plasma in the
// album's colours. No UIKit here, so the Mac harness (`tools/globeorb`) runs
// the same code.

// MARK: - The lines

/// The globe's lines on the unit sphere, in its own frame: X right, Y up
/// (the poles), Z straight out of the glass. The outline is the ring around
/// Z; the rest are on the face toward the glass — the middle meridian and the
/// equator, and two more of each either side (2026-12-10, at the user's ask:
/// "give it 2 lines either side of the middle for each axis"), placed to
/// cross the middle a third of the radius apart, evenly spaced as a globe
/// icon's are. Only the near face, as on a globe icon: drawn right through,
/// nearly every line would have its far twin a point or two off it, and
/// from above the parallels curve one way and from below the other.
nonisolated enum GlobeLines {
    /// Chords per meridian or parallel (half a circle each) — a ripple's
    /// wavelength gets eight or nine — and for the outline, where every line
    /// ends: dense enough that a ripple carrying a line's end and the outline
    /// past it keeps the two together, rather than leaving a nub poking out.
    static let segments = 32
    static let outlineSegments = 112
    /// Five meridians, five parallels, the outline.
    static let count = 11
    static let pointCount = 10 * (segments + 1) + outlineSegments + 1

    /// Where line `line`'s points start in `points`, and how many chords it has.
    static func span(of line: Int) -> (first: Int, chords: Int) {
        line < 10 ? (line * (segments + 1), segments) : (10 * (segments + 1), outlineSegments)
    }

    /// The sines of the meridians' longitudes and of the parallels' latitudes.
    static let offsets: [Float] = [-2 / 3, -1 / 3, 0, 1 / 3, 2 / 3]

    static let points: [SIMD3<Float>] = {
        var points: [SIMD3<Float>] = []
        points.reserveCapacity(pointCount)
        // Meridians, pole to pole.
        for offset in offsets {
            let longitude = asin(offset)
            for i in 0...segments {
                let latitude = -Float.pi / 2 + Float.pi * Float(i) / Float(segments)
                points.append(SIMD3(sin(longitude) * cos(latitude), sin(latitude), cos(longitude) * cos(latitude)))
            }
        }
        // Parallels, across the face from one side of the outline to the other.
        for offset in offsets {
            let latitude = asin(offset)
            for i in 0...segments {
                let longitude = -Float.pi / 2 + Float.pi * Float(i) / Float(segments)
                points.append(SIMD3(cos(latitude) * sin(longitude), sin(latitude), cos(latitude) * cos(longitude)))
            }
        }
        // The outline.
        for i in 0...outlineSegments {
            let t = 2 * Float.pi * Float(i) / Float(outlineSegments)
            points.append(SIMD3(cos(t), sin(t), 0))
        }
        return points
    }()
}

// MARK: - How the music moves it

/// One ripple running over the globe's surface from where a hit landed.
nonisolated struct GlobeRipple {
    /// Where it started, on the unit sphere.
    var source: SIMD3<Float>
    /// Its height when it starts, in radii.
    var amplitude: Float
    var age: Float = 0
}

/// How the music moves the globe: in ripples, like a liquid's surface — never
/// a turn or a squash (the user asked for "more of a ripply fluid plasma
/// effect"; a squash of the whole sphere read as "this bouncy ball effect").
///
/// Every hit starts a ripple: a short train of waves running out over the
/// surface at `speed`, carrying the lines along with it as water carries what
/// floats on it — round in little loops, up and along, so it shows on the
/// face (where up is toward the viewer) and at the outline (where along is)
/// alike — and dying away as it goes. A kick's starts at the middle of the
/// face, out of the core, and spreads to the outline in a ring; a snare's
/// lands somewhere off to the side; a hat's is a fleck. While the music plays,
/// faint ripples keep landing, more and stronger the louder it is, so the
/// surface is never quite still. The core flares on every hit and swirls
/// faster with the music; paused, the ripples run out, the core greys, and
/// it's still.
nonisolated struct GlobeMotion {
    /// Over the surface, radians a second: the near face in under half a
    /// second.
    static let speed: Float = 3.6
    /// From crest to crest, radians of the surface: long, gentle swells. At
    /// 0.5 (the first cut) a ripple was as steep as it was tall, and the
    /// lines kinked like scribbles instead of rolling like water.
    static let wavelength: Float = 0.85
    /// The train's half-length, radians: about one swell either side of its
    /// middle.
    static let width: Float = 0.45
    /// How soon a ripple dies away: its height's e-folding time, seconds.
    static let fade: Float = 0.55
    /// How much of the motion is up off the surface, against along it.
    static let lift: Float = 0.7
    /// A ripple's height at the start, in radii: `base` for the softest hit,
    /// plus `strength` × its strength (0…1). A kick's tops out at a tenth of
    /// the radius — just over a point at the globe's 24pt, a third of the way
    /// between two lines.
    static let kickRipple = (base: Float(0.05), strength: Float(0.06))
    static let snareRipple = (base: Float(0.045), strength: Float(0.05))
    static let hatRipple: Float = 0.014
    /// The faint ripples that keep landing while it plays, at full loudness.
    static let shimmer: Float = 0.02
    static let maxRipples = 16

    private(set) var ripples: [GlobeRipple] = []
    /// The core's plasma clock: runs while playing, faster when it's loud or
    /// just struck.
    private(set) var time: Float = 0
    /// The core's flare from the last hits.
    private(set) var heat: Float = 0
    /// 1 playing … 0 paused, eased; the core greys as it goes.
    private(set) var play: Float = 0
    private var playing = false
    private var loudness: Float = 0
    private var shimmerIn: Float = 0
    private var seed: UInt32 = 0x2545_F491

    init() {}

    /// `dt` seconds on, with the hits heard in them. `calm` (Reduce Motion)
    /// keeps the core's flare on every hit but starts no ripples and stills
    /// the swirl.
    mutating func advance(elapsed dt: Float, playing: Bool, calm: Bool, hits: [TransientEvent], loudness heard: Float) {
        self.playing = playing
        play = approach(play, playing ? 1 : 0, rate: 4, dt: dt)
        loudness = approach(loudness, playing ? heard : 0, rate: 6, dt: dt)
        heat *= exp(-5 * dt)
        if heat < 0.002 { heat = 0 }
        for i in ripples.indices { ripples[i].age += dt }
        ripples.removeAll { $0.age * Self.speed > .pi + 3 * Self.width || $0.age > 5 * Self.fade }
        guard playing else { return }
        for hit in hits { strike(hit, calm: calm) }
        guard !calm else { return }
        time += dt * (0.7 + loudness + 1.6 * min(heat, 1))
        shimmerIn -= dt
        if shimmerIn <= 0 {
            shimmerIn = 0.2 + 0.2 * random()
            add(GlobeRipple(source: randomOnFace(from: 0, to: 1.3), amplitude: Self.shimmer * (0.2 + 0.8 * loudness)))
        }
    }

    /// Paused, the ripples run out and the core gone grey: nothing left to draw.
    var isSettled: Bool { !playing && ripples.isEmpty && heat == 0 && play < 0.002 }

    /// The ripples as the GPU moves the lines with them (`globeCarry` in
    /// `Globe.metal`): where each started, how high it is now and how far
    /// it's run.
    var waves: [GlobeWave] {
        ripples.map { ripple in
            let height = ripple.amplitude * exp(-ripple.age / Self.fade) * min(1, ripple.age / 0.04)
            return GlobeWave(source: SIMD4(ripple.source, height), front: SIMD4(Self.speed * ripple.age, 0, 0, 0))
        }
    }

    private mutating func strike(_ hit: TransientEvent, calm: Bool) {
        let s = hit.strength
        switch hit.kind {
        case .kick:
            heat += 0.55 + 0.45 * s
            if !calm {
                add(GlobeRipple(source: randomOnFace(from: 0, to: 0.12),
                                amplitude: Self.kickRipple.base + Self.kickRipple.strength * s))
            }
        case .snare:
            heat += 0.35 + 0.35 * s
            if !calm {
                add(GlobeRipple(source: randomOnFace(from: 0.6, to: 1.25),
                                amplitude: Self.snareRipple.base + Self.snareRipple.strength * s))
            }
        case .hat:
            heat += 0.05 * s
            if !calm {
                add(GlobeRipple(source: randomOnFace(from: 0, to: 1.3), amplitude: Self.hatRipple * (0.5 + 0.5 * s)))
            }
        }
        heat = min(heat, 1.6)
    }

    private mutating func add(_ ripple: GlobeRipple) {
        ripples.append(ripple)
        if ripples.count > Self.maxRipples { ripples.removeFirst() }
    }

    /// A point on the face, between `from` and `to` radians from its middle.
    private mutating func randomOnFace(from: Float, to: Float) -> SIMD3<Float> {
        let theta = from + (to - from) * random()
        let around = 2 * Float.pi * random()
        return SIMD3(sin(theta) * cos(around), sin(theta) * sin(around), cos(theta))
    }

    /// Uniform in 0..<1; the same sequence every run, for the harness.
    private mutating func random() -> Float {
        seed = seed &* 1_664_525 &+ 1_013_904_223
        return Float(seed >> 8) / Float(1 << 24)
    }

    private func approach(_ value: Float, _ target: Float, rate: Float, dt: Float) -> Float {
        target + (value - target) * exp(-rate * dt)
    }
}

// MARK: - Which way it faces

/// The eye's distance from the screen, in points: ~32 cm, about where people
/// hold a phone to read, at an iPhone's 0.166 mm a point (460 ppi at 3×).
nonisolated let globeViewingDistance: Float = 1930

/// The globe's axes as an eye in front of the middle of the screen sees them,
/// for a globe `offset` points from that middle (y up): the globe itself
/// never turns — X right, Y up, Z straight out of the glass, wherever it is
/// (2026-12-10, at the user's ask: "the x and y axis should never move") —
/// only the line of sight to it does ("more realistic… average user face
/// distance from phone and phone length"). High on the screen it's seen from
/// below, so its Z looks up; low, from above, so down; left of the middle —
/// where the numbers are — a little left; dead ahead in the middle. About 10°
/// at the top and bottom of a list, 5° left.
///
/// Columns: X, Y and Z in view space (x right, y up, z toward the viewer).
nonisolated func globeOrientation(seenAt offset: SIMD2<Float>,
                                  distance: Float = globeViewingDistance) -> simd_float3x3 {
    // Looking from the eye at the globe: forward, then the view's right and up.
    let forward = simd_normalize(SIMD3(offset.x, offset.y, -distance))
    let right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0)))
    let up = simd_cross(right, forward)
    return simd_float3x3(rows: [right, up, -forward])
}

// MARK: - Drawing

/// What `Globe.metal` draws a frame with, laid out as its struct of the same
/// name. Pixels, from the canvas's centre, y up.
nonisolated struct GlobeUniforms: Equatable {
    var center: SIMD2<Float>
    var halfWidth: Float
    var coreRadius: Float
    /// The wire's colour: straight (not premultiplied) sRGB and alpha.
    var ink: SIMD4<Float>
    /// The core's three (`PlasmaOrbColors`): display values, tonemapped there.
    var kick: SIMD4<Float>
    var snare: SIMD4<Float>
    var body: SIMD4<Float>
    var time: Float
    var heat: Float
    var play: Float
    /// 1 in dark mode, where the core glows past its edge; 0 in light.
    var halo: Float
}

/// One ripple as the GPU reads it (`GlobeWave` in `Globe.metal`).
nonisolated struct GlobeWave: Equatable {
    /// Where it started (xyz, on the unit sphere) and its height now (w), in radii.
    var source: SIMD4<Float>
    /// How far it's run from there (x), radians.
    var front: SIMD4<Float>
}

/// How the GPU moves and projects the lines (`GlobeCarry` in `Globe.metal`).
nonisolated struct GlobeCarry: Equatable {
    /// The view's right and up, in the globe's frame: what a point's x and y
    /// on screen are made of.
    var right: SIMD4<Float>
    var up: SIMD4<Float>
    var radius: Float
    var wavenumber: Float
    var width: Float
    var lift: Float
    var waveCount: Int32
    private var padding0: Int32 = 0
    private var padding1: Int32 = 0
    private var padding2: Int32 = 0

    init(orientation r: simd_float3x3, radius: Float, waveCount: Int) {
        // Rows of the matrix whose columns are the globe's axes in view space.
        let rows = r.transpose
        right = SIMD4(rows.columns.0, 0)
        up = SIMD4(rows.columns.1, 0)
        self.radius = radius
        wavenumber = 2 * .pi / GlobeMotion.wavelength
        width = GlobeMotion.width
        lift = GlobeMotion.lift
        self.waveCount = Int32(waveCount)
    }
}

/// A frame of the globe, as its inputs: what the core and the wire are drawn
/// with, how the lines are seen, and the ripples on them. Two frames alike
/// draw alike, so a still globe draws nothing new.
nonisolated struct GlobeFrame: Equatable {
    var uniforms: GlobeUniforms
    var carry: GlobeCarry
    var waves: [GlobeWave]

    /// `motion`'s globe, seen as `orientation` says, `radius` pixels across
    /// from `center`.
    init(motion: GlobeMotion, orientation: simd_float3x3, radius: Float, halfWidth: Float,
         center: SIMD2<Float>, ink: SIMD4<Float>, colors: PlasmaOrbColors, halo: Bool) {
        waves = Array(motion.waves.prefix(GlobeMotion.maxRipples))
        carry = GlobeCarry(orientation: orientation, radius: radius, waveCount: waves.count)
        uniforms = GlobeUniforms(center: center, halfWidth: halfWidth, coreRadius: radius * Self.coreRatio,
                                 ink: ink, kick: colors.kick, snare: colors.snare, body: colors.body,
                                 time: motion.time, heat: motion.heat, play: motion.play, halo: halo ? 1 : 0)
    }

    /// The core's radius against the globe's: a small orb inside it, reaching
    /// a little past the lines either side of the middle ones, so it shows
    /// between them.
    static let coreRatio: Float = 0.42
}

/// The globe's GPU work, in one command buffer per frame: a compute pass
/// that carries every line's points with the ripples and projects them —
/// eleven threadgroups, one a line, each also finding its line's box — then
/// one triangle over the canvas whose every pixel works out how near it is
/// to the lines, skipping those whose box is nowhere near, and what of the
/// core is under it (`Globe.metal`). The CPU's part is a few dozen numbers.
nonisolated final class GlobeRenderer {
    private let carryPipeline: MTLComputePipelineState
    private let drawPipeline: MTLRenderPipelineState
    /// The lines on the unit sphere (`GlobeLines.points`), xyz and a pad.
    private let base: MTLBuffer
    /// Where the carry pass leaves them on screen, and each line's box. One
    /// of each, reused: Metal orders a frame's reads before the next frame's
    /// writes, as it tracks them.
    private let points: MTLBuffer
    private let bounds: MTLBuffer

    init?(device: MTLDevice, library: MTLLibrary, pixelFormat: MTLPixelFormat) {
        guard let carry = library.makeFunction(name: "globeCarry"),
              let vertex = library.makeFunction(name: "globeVertex"),
              let fragment = library.makeFunction(name: "globeFragment"),
              let carryPipeline = try? device.makeComputePipelineState(function: carry),
              carryPipeline.maxTotalThreadsPerThreadgroup >= Self.threads
        else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        let base = GlobeLines.points.map { SIMD4($0, 0) }
        guard let drawPipeline = try? device.makeRenderPipelineState(descriptor: descriptor),
              let baseBuffer = base.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }),
              let points = device.makeBuffer(length: GlobeLines.pointCount * MemoryLayout<SIMD2<Float>>.stride,
                                             options: .storageModePrivate),
              let bounds = device.makeBuffer(length: GlobeLines.count * MemoryLayout<SIMD4<Float>>.stride,
                                             options: .storageModePrivate)
        else { return nil }
        self.carryPipeline = carryPipeline
        self.drawPipeline = drawPipeline
        self.base = baseBuffer
        self.points = points
        self.bounds = bounds
    }

    /// Threads a line: enough for the outline's 113 points, a power of two
    /// for the box's reduction. Mirrors `kGlobeThreads`.
    static let threads = 128

    func encode(_ commandBuffer: MTLCommandBuffer, into target: MTLTexture, frame: GlobeFrame) {
        guard let compute = commandBuffer.makeComputeCommandEncoder() else { return }
        var carry = frame.carry
        compute.setComputePipelineState(carryPipeline)
        compute.setBytes(&carry, length: MemoryLayout<GlobeCarry>.stride, index: 0)
        if frame.waves.isEmpty {
            // Metal wants something bound at every index the kernel names.
            var none = GlobeWave(source: .zero, front: .zero)
            compute.setBytes(&none, length: MemoryLayout<GlobeWave>.stride, index: 1)
        } else {
            frame.waves.withUnsafeBytes { compute.setBytes($0.baseAddress!, length: $0.count, index: 1) }
        }
        compute.setBuffer(base, offset: 0, index: 2)
        compute.setBuffer(points, offset: 0, index: 3)
        compute.setBuffer(bounds, offset: 0, index: 4)
        compute.dispatchThreadgroups(MTLSize(width: GlobeLines.count, height: 1, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: Self.threads, height: 1, depth: 1))
        compute.endEncoding()

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        var uniforms = frame.uniforms
        encoder.setRenderPipelineState(drawPipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<GlobeUniforms>.stride, index: 0)
        encoder.setFragmentBuffer(points, offset: 0, index: 1)
        encoder.setFragmentBuffer(bounds, offset: 0, index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}
