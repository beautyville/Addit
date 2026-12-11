import Metal
import QuartzCore
import SwiftUI
import UIKit

/// The playing track's mark in an album's tracklist, standing in for its
/// number: a drop of the toolbar orb's glass with plasma inside, in the
/// album's own colours, simulated as a fluid and struck by the music —
/// kick-like hits throw it out sideways, snare-like hits up and down, hats
/// glint on its rim — folding back together between hits. Paused, it settles
/// and greys, as the pixel meter it replaced did.
///
/// The layout box is 40pt — twice the meter's 20, at the user's ask
/// (2026-12-04) — and the drawing is a 96pt canvas centred on it, so a hit can
/// throw the plasma well clear of the box without moving anything. Nothing on
/// it takes a touch.
///
/// The physics and the look are `PlasmaFluid.metal`; the hits are
/// `AudioTransients`, timed to when they're heard; `OrbFrameLoop` runs the
/// frames, on a thread of their own.
struct PlasmaBeatOrb: View {
    let isPlaying: Bool
    /// The album's colours (`PlasmaOrbColors(cover:)`), or `nil` for the
    /// orb's own magenta and cyan.
    var colors: PlasmaOrbColors?
    var diameter: CGFloat = 40

    /// The canvas's side over `diameter`. The fluid's domain is the canvas,
    /// and the orb at rest is 0.9 × `diameter` across: 18pt of the canvas's
    /// 48pt half-width is `PlasmaFluidParams.bodyRadius`'s 0.375.
    static let canvasRatio: CGFloat = 2.4

    @Environment(AudioAnalyzerService.self) private var analyzer
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Unique per orb, so two can never register under one consumer key.
    @State private var consumerId = UUID().uuidString

    var body: some View {
        if PlasmaBeatOrbDriver.shared.isAvailable {
            Color.clear
                .frame(width: diameter, height: diameter)
                .overlay {
                    PlasmaBeatOrbCanvas(isPlaying: isPlaying, halo: colorScheme == .dark, calm: reduceMotion,
                                        colors: colors ?? .standard, feed: analyzer.transients)
                        .frame(width: diameter * Self.canvasRatio, height: diameter * Self.canvasRatio)
                        .allowsHitTesting(false)
                }
                .accessibilityHidden(true)
                .onAppear { analyzer.addTransientConsumer(consumerId) }
                .onDisappear { analyzer.removeTransientConsumer(consumerId) }
                // The engine may not have been producing audio when this
                // appeared (nothing to listen to yet); try again on play.
                .onChange(of: isPlaying) { _, playing in
                    if playing { analyzer.addTransientConsumer(consumerId) }
                }
        } else {
            // No Metal: the meter that was here before, at its own size.
            PixelEQGrid(isPlaying: isPlaying, size: 20)
        }
    }
}

private struct PlasmaBeatOrbCanvas: UIViewRepresentable {
    let isPlaying: Bool
    let halo: Bool
    let calm: Bool
    let colors: PlasmaOrbColors
    let feed: AudioTransients

    func makeUIView(context: Context) -> PlasmaBeatOrbView {
        PlasmaBeatOrbView()
    }

    func updateUIView(_ view: PlasmaBeatOrbView, context: Context) {
        view.configure(isPlaying: isPlaying, halo: halo, calm: calm, colors: colors, feed: feed)
    }
}

/// One orb's layer. The fluid behind it is shared (`OrbFrameLoop`): there is
/// one playing track, and if two orbs ever show at once — a navigation
/// transition — they draw the same plasma, each in its own album's colours.
///
/// Everything the frame thread needs to know about it is handed over as an
/// `OrbTarget` whenever it changes; the frame thread never touches the view.
final class PlasmaBeatOrbView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    private var isPlaying = false
    private var halo = true
    private var calm = false
    private var colors = PlasmaOrbColors.standard
    private var feed: AudioTransients?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        metalLayer.pixelFormat = PlasmaBeatOrbDriver.pixelFormat
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(isPlaying: Bool, halo: Bool, calm: Bool, colors: PlasmaOrbColors, feed: AudioTransients) {
        let started = isPlaying != self.isPlaying
        guard started || halo != self.halo || calm != self.calm || colors != self.colors || feed !== self.feed
        else { return }
        self.isPlaying = isPlaying
        self.halo = halo
        self.calm = calm
        self.colors = colors
        self.feed = feed
        publish(wake: started)
    }

    /// What the frame thread draws this layer with.
    var target: OrbTarget {
        OrbTarget(layer: metalLayer, isPlaying: isPlaying, halo: halo, calm: calm, colors: colors, feed: feed,
                  hasSize: metalLayer.drawableSize.width > 0)
    }

    private func publish(wake: Bool) {
        guard window != nil else { return }
        PlasmaBeatOrbDriver.shared.update(self, wake: wake)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            PlasmaBeatOrbDriver.shared.attach(self)
        } else {
            PlasmaBeatOrbDriver.shared.detach(self)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = traitCollection.displayScale
        metalLayer.contentsScale = scale
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        if size.width > 0, size.height > 0, metalLayer.drawableSize != size {
            metalLayer.drawableSize = size
            publish(wake: true)
        }
    }
}

/// The main thread's side of the orb: sets the GPU up the first time an orb
/// is asked for, and hands the frame thread each orb's layer and state.
final class PlasmaBeatOrbDriver {
    static let shared = PlasmaBeatOrbDriver()
    static let pixelFormat: MTLPixelFormat = .bgra8Unorm

    private var device: MTLDevice?
    private var frames: OrbFrameLoop?
    private var triedSetUp = false

    /// Whether this device can draw the orb (it has Metal and the shaders
    /// built). Sets everything up the first time it's asked.
    var isAvailable: Bool {
        setUpIfNeeded()
        return frames != nil
    }

    func attach(_ view: PlasmaBeatOrbView) {
        setUpIfNeeded()
        guard let frames, let device else { return }
        view.metalLayer.device = device
        frames.set(view.target)
        frames.wake()
    }

    func detach(_ view: PlasmaBeatOrbView) {
        frames?.remove(view.metalLayer)
    }

    /// Hands over the view's state; `wake` restarts the frames if they'd
    /// stopped (play pressed, a new size).
    func update(_ view: PlasmaBeatOrbView, wake: Bool) {
        frames?.set(view.target)
        if wake { frames?.wake() }
    }

    private func setUpIfNeeded() {
        guard !triedSetUp else { return }
        triedSetUp = true
        guard let device = MTLCreateSystemDefaultDevice(),
              let library = device.makeDefaultLibrary(),
              let queue = device.makeCommandQueue(),
              let sim = PlasmaFluidSim(device: device, library: library, pixelFormat: Self.pixelFormat)
        else { return }
        self.device = device
        frames = OrbFrameLoop(conductor: PlasmaBeatConductor(sim: sim), queue: queue)
    }
}

/// One orb's layer and what to draw it with, as the main thread last saw its
/// view.
nonisolated struct OrbTarget {
    let layer: CAMetalLayer
    var isPlaying: Bool
    var halo: Bool
    var calm: Bool
    var colors: PlasmaOrbColors
    var feed: AudioTransients?
    /// In a window, with a drawable size.
    var hasSize: Bool
}

/// The orb's frames, on a thread of their own with its own display link:
/// reading the hits (the detector runs as they're read), stepping the fluid,
/// waiting for a drawable and drawing all happen off the main thread, which
/// only hands over each orb's state (`set`) behind a lock. On the phone, the
/// wait for a drawable alone was two-thirds of the ~1 ms a frame cost main.
///
/// It draws while the music plays and for a moment after it stops — long
/// enough for the plasma to settle and grey — then stops its display link
/// altogether, so a paused orb costs nothing; the layer keeps its last frame.
/// 60 Hz, as everything on its own clock in the app is (`.sixtyHertz`), and
/// 30 in Low Power Mode, where the conductor takes two steps a frame instead.
nonisolated final class OrbFrameLoop: NSObject, @unchecked Sendable {
    private static let lowPowerRate = CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)

    private let conductor: PlasmaBeatConductor
    private let queue: MTLCommandQueue

    /// Each orb's state, keyed by its layer — written on main, read by the
    /// frame thread.
    private let lock = NSLock()
    private var targets: [ObjectIdentifier: OrbTarget] = [:]

    // The rest is the frame thread's alone.
    private var runLoop: CFRunLoop?
    private var link: CADisplayLink?
    private var lastTarget: CFTimeInterval = 0
    private var lowPower = false
    private var powerCheckedAt: CFTimeInterval = 0
    /// When the orb stopped playing and finished greying.
    private var settledSince: CFTimeInterval?
    #if DEBUG
    /// The 4 s log's tallies; the times are where each frame went.
    private struct DebugLog {
        var kicks = 0, snares = 0, hats = 0, frames = 0
        var busy = 0.0, hitsTime = 0.0, fluidTime = 0.0, drawableTime = 0.0
        var since = 0.0
    }
    private var debugLog = DebugLog()
    #endif

    init(conductor: PlasmaBeatConductor, queue: MTLCommandQueue) {
        self.conductor = conductor
        self.queue = queue
        super.init()
        let started = DispatchSemaphore(value: 0)
        let thread = Thread { [unowned self] in
            self.runLoop = CFRunLoopGetCurrent()
            // Something for the run loop to wait on while no display link is
            // scheduled; without a source, `run()` returns at once.
            RunLoop.current.add(NSMachPort(), forMode: .default)
            started.signal()
            RunLoop.current.run()
        }
        thread.name = "Orb frames"
        thread.qualityOfService = .userInteractive
        thread.start()
        started.wait()
    }

    // MARK: From the main thread

    func set(_ target: OrbTarget) {
        lock.withLock { targets[ObjectIdentifier(target.layer)] = target }
    }

    /// The frame thread stops its display link when it next finds nothing to
    /// draw.
    func remove(_ layer: CAMetalLayer) {
        _ = lock.withLock { targets.removeValue(forKey: ObjectIdentifier(layer)) }
    }

    /// Draw from now on, at least until the orb has settled again.
    func wake() {
        guard let runLoop else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { [self] in startIfNeeded() }
        CFRunLoopWakeUp(runLoop)
    }

    // MARK: On the frame thread

    private func startIfNeeded() {
        settledSince = nil
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        powerCheckedAt = CACurrentMediaTime()
        link.preferredFrameRateRange = lowPower ? Self.lowPowerRate : .sixtyHertz
        link.add(to: .current, forMode: .default)
        self.link = link
        lastTarget = 0
    }

    private func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        #if DEBUG
        let began = CACurrentMediaTime()
        defer { logFrame(began: began) }
        #endif
        let live = lock.withLock { targets.values.filter(\.hasSize) }
        guard !live.isEmpty else { stop(); return }
        // Low Power Mode, looked at once a second.
        let now = CACurrentMediaTime()
        if now - powerCheckedAt > 1 {
            powerCheckedAt = now
            let low = ProcessInfo.processInfo.isLowPowerModeEnabled
            if low != lowPower {
                lowPower = low
                link.preferredFrameRateRange = low ? Self.lowPowerRate : .sixtyHertz
            }
        }

        let target = link.targetTimestamp
        let frame = lastTarget == 0 ? target - link.timestamp : target - lastTarget
        lastTarget = target
        let elapsed = Float(min(max(frame, 1.0 / 120), 1.0 / 20))

        let playing = live.contains { $0.isPlaying }
        let calm = live.contains { $0.calm }
        let feed = live.lazy.compactMap(\.feed).first
        // Everything heard by the time this frame is on screen. Drained even
        // while paused, so nothing stale is left queued for the next play.
        let hits = feed?.events(through: target + Double(elapsed) * 0.5) ?? []
        #if DEBUG
        let drained = CACurrentMediaTime()
        debugLog.hitsTime += drained - began
        for hit in hits where playing {
            switch hit.kind {
            case .kick: debugLog.kicks += 1
            case .snare: debugLog.snares += 1
            case .hat: debugLog.hats += 1
            }
        }
        #endif

        guard let commandBuffer = queue.makeCommandBuffer() else { return }
        conductor.advance(commandBuffer, elapsed: elapsed, playing: playing, calm: calm,
                          hits: hits, loudness: feed?.loudness ?? 0)
        #if DEBUG
        debugLog.fluidTime += CACurrentMediaTime() - drained
        #endif
        for orb in live {
            #if DEBUG
            let asked = CACurrentMediaTime()
            #endif
            guard let drawable = orb.layer.nextDrawable() else { continue }
            #if DEBUG
            debugLog.drawableTime += CACurrentMediaTime() - asked
            #endif
            conductor.sim.encodeRender(commandBuffer, into: drawable.texture,
                                       style: conductor.style(halo: orb.halo, colors: orb.colors))
            commandBuffer.present(drawable)
        }
        commandBuffer.commit()

        if playing {
            settledSince = nil
        } else if conductor.playLevel < 0.01 {
            if let since = settledSince {
                if target - since > 1.0 { stop() }
            } else {
                settledSince = target
            }
        }
    }

    #if DEBUG
    /// Every 4 s: what the orb was struck by, and where its frames' time went
    /// on its thread — reading the hits (the detector runs here), stepping
    /// the fluid, waiting for a drawable, and the rest (drawing, committing).
    private func logFrame(began: CFTimeInterval) {
        let now = CACurrentMediaTime()
        debugLog.frames += 1
        debugLog.busy += now - began
        guard now - debugLog.since > 4 else { return }
        if debugLog.frames > 1 {
            let each = 1000 / Double(debugLog.frames)
            let rest = debugLog.busy - debugLog.hitsTime - debugLog.fluidTime - debugLog.drawableTime
            print(String(format: "[Orb] 4 s: %d kicks, %d snares, %d hats; %d frames, %.3f ms each on the orb's thread "
                         + "(hits %.3f, fluid %.3f, drawable %.3f, draw %.3f)",
                         debugLog.kicks, debugLog.snares, debugLog.hats, debugLog.frames, debugLog.busy * each,
                         debugLog.hitsTime * each, debugLog.fluidTime * each, debugLog.drawableTime * each, rest * each))
        }
        debugLog = DebugLog(since: now)
    }
    #endif
}
