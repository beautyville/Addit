import Metal
import simd

/// Mirrors `FluidParams` in `PlasmaFluid.metal`, field for field.
nonisolated struct PlasmaFluidParams {
    var dt: Float = 1.0 / 60.0
    var time: Float = 0
    var h: Float = 2.0 / Float(PlasmaFluidSim.gridSize)
    var gravity: Float = 250
    var damping: Float = 1.6
    var vorticity: Float = 0.22
    var swirl: Float = 0
    var bodyRadius: Float = 0.375
    var bodyFeed: Float = 3.0
    var bodyErode: Float = 1.2
    var tintDecay: Float = 1.4
    var heatDecay: Float = 5.0
    var airDamping: Float = 9.0
    var relaxation: Float = 1.85
    var splatCount: UInt32 = 0
    var sweeps: UInt32 = 10
}

/// Mirrors `FluidSplat`: one gaussian push and/or one gaussian of dye.
nonisolated struct PlasmaFluidSplat {
    /// xy where (domain units), zw the push at its centre (domain units/s).
    var placeForce: SIMD4<Float>
    /// Dye added at its centre: r kick tint, g snare tint, b phase, a heat.
    var dye: SIMD4<Float>
    /// x the push's radius, y the dye's (0 for none).
    var radii: SIMD4<Float>
}

/// Mirrors `OrbStyle`.
nonisolated struct PlasmaOrbStyle {
    var time: Float = 0
    var playing: Float = 1
    var halo: Float = 1
    var texel: Float = 1.0 / Float(PlasmaFluidSim.gridSize)
    var kick = PlasmaOrbColors.standard.kick
    var snare = PlasmaOrbColors.standard.snare
    var body = PlasmaOrbColors.standard.body
}

/// The GPU half of the playing-track orb: an 88² stable-fluids simulation of a
/// drop held together by its own gravity, and the pass that draws it
/// (`PlasmaFluid.metal` has the physics and the look).
///
/// Knows nothing about audio, views or clocks — it's handed a step length and
/// that step's hits, and a texture to draw into — so it runs the same on a Mac
/// (`tools/plasmaorb`) as in the app.
///
/// A step is six dispatches in one compute encoder — the pressure solve is
/// one of them, a single threadgroup holding the grid in its own memory — and
/// one blit for the dye's mips, which the drawing reads.
/// Nothing here allocates per frame beyond Metal's own encoders.
nonisolated final class PlasmaFluidSim {
    /// Cells across. The pressure solve keeps the whole grid in threadgroup
    /// memory as floats — 88² is 31 KB of the 32 KB a threadgroup gets — and
    /// needs it even.
    static let gridSize = 88

    let device: MTLDevice
    var params = PlasmaFluidParams()

    private let seedPipeline: MTLComputePipelineState
    private let curlPipeline: MTLComputePipelineState
    private let forcesPipeline: MTLComputePipelineState
    private let solvePipeline: MTLComputePipelineState
    private let advectVelocityPipeline: MTLComputePipelineState
    private let advectDyePipeline: MTLComputePipelineState
    private let correctDyePipeline: MTLComputePipelineState
    private let renderPipeline: MTLRenderPipelineState
    private let solveThreads: Int

    private var velocity: [MTLTexture]
    private var dye: [MTLTexture]
    private var pressure: [MTLTexture]
    private let dyeAhead: MTLTexture
    private let curl: MTLTexture
    private var needsSeed = true

    init?(device: MTLDevice, library: MTLLibrary, pixelFormat: MTLPixelFormat) {
        self.device = device
        func compute(_ name: String) -> MTLComputePipelineState? {
            guard let function = library.makeFunction(name: name) else { return nil }
            return try? device.makeComputePipelineState(function: function)
        }
        let n = Self.gridSize
        guard let seed = compute("fluidSeed"),
              let curl = compute("fluidCurl"),
              let forces = compute("fluidForces"),
              let solve = compute("fluidSolve"),
              let advectVelocity = compute("fluidAdvectVelocity"),
              let advectDye = compute("fluidAdvectDye"),
              let correctDye = compute("fluidCorrectDye"),
              let vertex = library.makeFunction(name: "plasmaOrbVertex"),
              let fragment = library.makeFunction(name: "plasmaOrbFragment"),
              // The solve's threads each own at most 8 cells of each colour
              // (`kSolveCellsPerThread`), and the grid has to fit beside them.
              solve.maxTotalThreadsPerThreadgroup * 8 >= n * n / 2,
              device.maxThreadgroupMemoryLength >= n * n * MemoryLayout<Float>.stride
        else { return nil }

        let render = MTLRenderPipelineDescriptor()
        render.vertexFunction = vertex
        render.fragmentFunction = fragment
        render.colorAttachments[0].pixelFormat = pixelFormat
        guard let renderPipeline = try? device.makeRenderPipelineState(descriptor: render) else { return nil }

        func texture(_ format: MTLPixelFormat, mipmapped: Bool = false) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: n, height: n, mipmapped: mipmapped)
            descriptor.usage = mipmapped ? [.shaderRead, .shaderWrite, .renderTarget] : [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            return device.makeTexture(descriptor: descriptor)
        }
        guard let v0 = texture(.rg16Float), let v1 = texture(.rg16Float),
              let d0 = texture(.rgba16Float, mipmapped: true), let d1 = texture(.rgba16Float, mipmapped: true),
              let p0 = texture(.r32Float), let p1 = texture(.r32Float),
              let ahead = texture(.rgba16Float), let vorticity = texture(.r32Float)
        else { return nil }

        seedPipeline = seed
        curlPipeline = curl
        forcesPipeline = forces
        solvePipeline = solve
        advectVelocityPipeline = advectVelocity
        advectDyePipeline = advectDye
        correctDyePipeline = correctDye
        self.renderPipeline = renderPipeline
        solveThreads = min(1024, solve.maxTotalThreadsPerThreadgroup)
        velocity = [v0, v1]
        dye = [d0, d1]
        pressure = [p0, p1]
        dyeAhead = ahead
        self.curl = vorticity
    }

    /// Back to a still, freshly formed drop on the next step.
    func reset() { needsSeed = true }

    /// One step of `params.dt`, with this step's hits (at most `maxSplats`;
    /// the rest are dropped).
    func encodeStep(_ commandBuffer: MTLCommandBuffer, splats: [PlasmaFluidSplat]) {
        if needsSeed {
            needsSeed = false
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
            encoder.setComputePipelineState(seedPipeline)
            encoder.setTexture(velocity[0], index: 0)
            encoder.setTexture(pressure[0], index: 1)
            encoder.setTexture(dye[0], index: 2)
            encoder.setBytes(&params, length: MemoryLayout<PlasmaFluidParams>.stride, index: 0)
            dispatch(encoder)
            encoder.endEncoding()
            generateDyeMips(commandBuffer)
        }
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
        let used = Array(splats.prefix(Self.maxSplats))
        params.splatCount = UInt32(used.count)
        // A binding is needed even with nothing in it.
        let splatBytes = used.isEmpty ? [PlasmaFluidSplat(placeForce: .zero, dye: .zero, radii: .zero)] : used
        encoder.setBytes(&params, length: MemoryLayout<PlasmaFluidParams>.stride, index: 0)
        splatBytes.withUnsafeBytes { raw in
            encoder.setBytes(raw.baseAddress!, length: raw.count, index: 1)
        }

        // Vorticity, then every force, into velocity[1].
        encoder.setComputePipelineState(curlPipeline)
        encoder.setTexture(velocity[0], index: 0)
        encoder.setTexture(curl, index: 1)
        dispatch(encoder)

        encoder.setComputePipelineState(forcesPipeline)
        encoder.setTexture(velocity[0], index: 0)
        encoder.setTexture(dye[0], index: 1)
        encoder.setTexture(curl, index: 2)
        encoder.setTexture(velocity[1], index: 3)
        dispatch(encoder)
        velocity.swapAt(0, 1)

        // Divergence-free, in one threadgroup.
        encoder.setComputePipelineState(solvePipeline)
        encoder.setTexture(velocity[0], index: 0)
        encoder.setTexture(pressure[0], index: 1)
        encoder.setTexture(pressure[1], index: 2)
        encoder.setTexture(velocity[1], index: 3)
        let n = Self.gridSize
        encoder.setThreadgroupMemoryLength((n * n * MemoryLayout<Float>.stride + 15) & ~15, index: 0)
        encoder.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: solveThreads, height: 1, depth: 1))
        pressure.swapAt(0, 1)
        velocity.swapAt(0, 1)

        // Dye rides the divergence-free field, then the field carries itself.
        encoder.setComputePipelineState(advectDyePipeline)
        encoder.setTexture(dye[0], index: 0)
        encoder.setTexture(velocity[0], index: 1)
        encoder.setTexture(dyeAhead, index: 2)
        dispatch(encoder)

        encoder.setComputePipelineState(correctDyePipeline)
        encoder.setTexture(dye[0], index: 0)
        encoder.setTexture(dyeAhead, index: 1)
        encoder.setTexture(velocity[0], index: 2)
        encoder.setTexture(dye[1], index: 3)
        dispatch(encoder)
        dye.swapAt(0, 1)

        encoder.setComputePipelineState(advectVelocityPipeline)
        encoder.setTexture(velocity[0], index: 0)
        encoder.setTexture(velocity[1], index: 1)
        dispatch(encoder)
        velocity.swapAt(0, 1)

        encoder.endEncoding()
        // The drawing reads blurred levels (the dome, the halo).
        generateDyeMips(commandBuffer)
        params.time += params.dt
    }

    /// Draws the drop into `target`, clearing it first.
    func encodeRender(_ commandBuffer: MTLCommandBuffer, into target: MTLTexture, style: PlasmaOrbStyle) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        var style = style
        encoder.setRenderPipelineState(renderPipeline)
        encoder.setFragmentTexture(dye[0], index: 0)
        encoder.setFragmentBytes(&style, length: MemoryLayout<PlasmaOrbStyle>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    static let maxSplats = 16

    private func generateDyeMips(_ commandBuffer: MTLCommandBuffer) {
        guard let blit = commandBuffer.makeBlitCommandEncoder() else { return }
        blit.generateMipmaps(for: dye[0])
        blit.endEncoding()
    }

    private func dispatch(_ encoder: MTLComputeCommandEncoder) {
        let n = Self.gridSize
        encoder.dispatchThreads(MTLSize(width: n, height: n, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
    }
}

/// One frame of the orb that isn't views or clocks: easing between playing and
/// paused, how loud it's been, and what each hit does to the fluid. The app's
/// frame loop (`OrbFrameLoop`) and the Mac harness (`tools/plasmaorb`) both
/// run frames through this, so what's tuned there is what ships.
nonisolated final class PlasmaBeatConductor {
    let sim: PlasmaFluidSim
    /// 1 playing … 0 paused, eased; the drawing greys with it.
    private(set) var playLevel: Float = 0
    private var loudness: Float = 0
    private var random = SplitMix64(seed: 0x0B1D_5EED)

    /// The push a full-strength kick gives each of its two jets, domain units/s.
    static let kickPush: Float = 9.0
    static let snarePush: Float = 8.5
    /// The ambient stir at full loudness.
    static let swirl: Float = 0.35
    /// Where the jets sit either side of the centre, and how wide they are.
    static let jetOffset: Float = 0.2
    static let jetRadius: Float = 0.12

    init(sim: PlasmaFluidSim) {
        self.sim = sim
    }

    /// Advances the fluid by `elapsed` seconds, with the hits heard in it.
    /// `calm` (Reduce Motion) keeps every hit's colour and flash but none of
    /// its push, and stills the stir: the orb glows with the music in place.
    func advance(_ commandBuffer: MTLCommandBuffer, elapsed: Float, playing: Bool, calm: Bool,
                 hits: [TransientEvent], loudness heard: Float) {
        playLevel = approach(playLevel, playing ? 1 : 0, rate: 3.0, dt: elapsed)
        loudness = approach(loudness, playing ? heard : 0, rate: 6.0, dt: elapsed)

        // Low Power Mode's 30 Hz gets two steps a frame, so the fluid keeps
        // its pace and its stability doesn't depend on the frame rate.
        let steps = elapsed > 1.5 / 60 ? 2 : 1
        sim.params.dt = elapsed / Float(steps)
        sim.params.swirl = calm ? 0 : Self.swirl * (0.25 + 0.75 * loudness) * playLevel
        let splats = playing ? hits.flatMap { self.splats(for: $0, calm: calm) } : []
        for step in 0..<steps {
            sim.encodeStep(commandBuffer, splats: step == 0 ? splats : [])
        }
    }

    func style(halo: Bool, colors: PlasmaOrbColors = .standard) -> PlasmaOrbStyle {
        PlasmaOrbStyle(time: sim.params.time, playing: playLevel, halo: halo ? 1 : 0,
                       texel: 1 / Float(PlasmaFluidSim.gridSize),
                       kick: colors.kick, snare: colors.snare, body: colors.body)
    }

    private func splats(for hit: TransientEvent, calm: Bool) -> [PlasmaFluidSplat] {
        let s = hit.strength
        switch hit.kind {
        case .kick:
            return burst(along: SIMD2(1, 0), strength: s, push: calm ? 0 : Self.kickPush, tint: SIMD4(0.8, 0, 0, 0))
        case .snare:
            return burst(along: SIMD2(0, 1), strength: s, push: calm ? 0 : Self.snarePush, tint: SIMD4(0, 0.8, 0, 0))
        case .hat:
            // A glint somewhere on the rim: heat only, no push.
            let angle = random.unit() * 2 * .pi
            let at = SIMD2(cos(angle), sin(angle)) * sim.params.bodyRadius * 0.8
            return [PlasmaFluidSplat(placeForce: SIMD4(at.x, at.y, 0, 0),
                                     dye: SIMD4(0, 0, 0, 0.35 * s), radii: SIMD4(0, 0.07, 0, 0))]
        }
    }

    /// Two jets out from the centre along `axis`, toward the drop's edge — the
    /// fluid can't compress, so it's drawn in along the other axis to feed
    /// them: the drop throws out two lobes and pinches a waist — with the
    /// hit's colour and a flash riding each jet out, to curl back as the drop
    /// falls together, and a softer flash at the centre.
    private func burst(along axis: SIMD2<Float>, strength s: Float, push: Float,
                       tint: SIMD4<Float>) -> [PlasmaFluidSplat] {
        // A little play in the angle, so no two hits throw quite the same shape.
        let wobble = (random.unit() - 0.5) * 0.4
        let direction = SIMD2(axis.x * cos(wobble) - axis.y * sin(wobble),
                              axis.x * sin(wobble) + axis.y * cos(wobble))
        let at = direction * Self.jetOffset
        let force = direction * push * (0.35 + 0.65 * s)
        let colour = tint * s + SIMD4(0, 0, 0, 0.5 * s)
        let radii = SIMD4<Float>(Self.jetRadius, 0.11, 0, 0)
        return [
            PlasmaFluidSplat(placeForce: SIMD4(at.x, at.y, force.x, force.y), dye: colour, radii: radii),
            PlasmaFluidSplat(placeForce: SIMD4(-at.x, -at.y, -force.x, -force.y), dye: colour, radii: radii),
            PlasmaFluidSplat(placeForce: .zero, dye: SIMD4(0, 0, 0, 0.35 * s), radii: SIMD4(0, 0.2, 0, 0)),
        ]
    }

    private func approach(_ value: Float, _ target: Float, rate: Float, dt: Float) -> Float {
        target + (value - target) * exp(-rate * dt)
    }
}

/// A tiny deterministic generator, so the harness's frames repeat exactly.
nonisolated struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in 0..<1.
    mutating func unit() -> Float {
        Float(next() >> 40) / Float(1 << 24)
    }
}
