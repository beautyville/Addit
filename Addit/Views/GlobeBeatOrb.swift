import Metal
import QuartzCore
import simd
import SwiftUI
import UIKit

/// The playing track's mark in an album's tracklist, standing in for its
/// number: a wire globe — its outline, and five meridians and five parallels
/// across its near face — the weight and grey of the numbers, with a small
/// core of plasma glowing inside it in the album's colours (2026-12-10, at
/// the user's ask, replacing the fluid orb, `PlasmaBeatOrb`). The music
/// ripples its surface like a liquid's — a kick's ring out of the core, a
/// snare's splash from the side, a faint shimmer between — and flares and
/// swirls the core (`GlobeMotion`). It never turns or squashes.
///
/// Which way it faces is the row's place on the screen, seen from an eye in
/// front of the screen's middle (`globeOrientation(seenAt:)`): high, it's
/// seen a little from below; low, from above; and, sitting left of the
/// middle, a little from the left. That's read off the list's own scroll
/// view in UIKit — a key-value observation of its offset, a point converted
/// to the window — so the scroll never runs a SwiftUI update for it, and the
/// frames are drawn on a thread of their own (`GlobeFrameLoop`).
///
/// 24pt across. Only the ripples and the wire's edge need room past it.
/// Nothing on it takes a touch.
struct GlobeBeatOrb: View {
    let isPlaying: Bool
    /// The album's colours (`PlasmaOrbColors(primary:secondary:)`), or `nil`
    /// for the orb's own magenta and cyan.
    var colors: PlasmaOrbColors?
    var diameter: CGFloat = 24

    /// Inter Regular's stems at the numbers' 12pt — 1.08pt, measured off the
    /// font — scaled with Dynamic Type as the numbers are.
    @ScaledMetric(relativeTo: .caption) private var stroke: CGFloat = 1.08

    @Environment(AudioAnalyzerService.self) private var analyzer
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Unique per globe, so two can never register under one consumer key.
    @State private var consumerId = UUID().uuidString

    /// The canvas's side: the globe, its outline carried out by the hardest
    /// ripple (under 10%), and the wire's edge.
    static func canvas(diameter: CGFloat, stroke: CGFloat) -> CGFloat {
        (diameter * 1.12 + stroke + 2).rounded(.up)
    }

    var body: some View {
        if GlobeBeatDriver.shared.isAvailable {
            let side = Self.canvas(diameter: diameter, stroke: stroke)
            GlobeBeatCanvas(isPlaying: isPlaying, calm: reduceMotion, dark: colorScheme == .dark,
                            colors: colors ?? .standard, diameter: diameter, stroke: stroke,
                            feed: analyzer.transients)
                .frame(width: side, height: side)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .onAppear { analyzer.addTransientConsumer(consumerId) }
                .onDisappear { analyzer.removeTransientConsumer(consumerId) }
                // The engine may not have been producing audio when this
                // appeared (nothing to listen to yet); try again on play.
                .onChange(of: isPlaying) { _, playing in
                    if playing { analyzer.addTransientConsumer(consumerId) }
                }
        } else {
            // No Metal: the meter that was here before the orbs, at its own size.
            PixelEQGrid(isPlaying: isPlaying, size: 20)
        }
    }
}

private struct GlobeBeatCanvas: UIViewRepresentable {
    let isPlaying: Bool
    let calm: Bool
    let dark: Bool
    let colors: PlasmaOrbColors
    let diameter: CGFloat
    let stroke: CGFloat
    let feed: AudioTransients

    func makeUIView(context: Context) -> GlobeBeatOrbView {
        GlobeBeatOrbView()
    }

    func updateUIView(_ view: GlobeBeatOrbView, context: Context) {
        view.configure(isPlaying: isPlaying, calm: calm, dark: dark, colors: colors, diameter: diameter,
                       stroke: stroke, feed: feed)
    }
}

/// One globe's layer. The motion behind it is shared (`GlobeFrameLoop`):
/// there is one playing track, and if two globes ever show at once — a
/// navigation transition — they ripple together, each seen from its own
/// place on screen.
///
/// Everything the frame thread needs is handed over as a `GlobeTarget`
/// whenever it changes; the frame thread never touches the view.
final class GlobeBeatOrbView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    private var isPlaying = false
    private var calm = false
    private var dark = true
    private var colors = PlasmaOrbColors.standard
    private var diameter: CGFloat = 24
    private var stroke: CGFloat = 1.08
    private var feed: AudioTransients?
    /// The numbers' grey: `UIColor.secondaryLabel`, as the numbers'
    /// `.secondary` is, for this scheme and contrast.
    private var ink = SIMD4<Float>(0.92, 0.92, 0.96, 0.6)
    /// Its centre's place from the window's middle, in points, y up
    /// (`globeOrientation(seenAt:)`).
    private var offset = SIMD2<Float>.zero
    /// Anywhere near the window: off it, there's nothing to draw.
    private var onScreen = true
    private var scrollWatch: NSKeyValueObservation?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        metalLayer.pixelFormat = GlobeBeatDriver.pixelFormat
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = false
        registerForTraitChanges([UITraitAccessibilityContrast.self]) { (view: GlobeBeatOrbView, _) in
            view.resolveInk()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(isPlaying: Bool, calm: Bool, dark: Bool, colors: PlasmaOrbColors, diameter: CGFloat,
                   stroke: CGFloat, feed: AudioTransients) {
        guard isPlaying != self.isPlaying || calm != self.calm || dark != self.dark || colors != self.colors
                || diameter != self.diameter || stroke != self.stroke || feed !== self.feed
        else { return }
        self.isPlaying = isPlaying
        self.calm = calm
        self.dark = dark
        self.colors = colors
        self.diameter = diameter
        self.stroke = stroke
        self.feed = feed
        resolveInk()
        followScroll(publishing: false)
        publish()
    }

    /// What the frame thread draws this layer with.
    var target: GlobeTarget {
        let scale = Float(metalLayer.contentsScale)
        let side = metalLayer.drawableSize
        return GlobeTarget(layer: metalLayer, isPlaying: isPlaying, calm: calm, feed: feed, ink: ink,
                           colors: colors, halo: dark,
                           radius: Float(diameter / 2) * scale, halfWidth: Float(stroke / 2) * scale,
                           center: SIMD2(Float(side.width) / 2, Float(side.height) / 2),
                           offset: offset, onScreen: onScreen, hasSize: side.width > 0)
    }

    private func publish() {
        guard window != nil else { return }
        GlobeBeatDriver.shared.update(self)
    }

    private func resolveInk() {
        let traits = traitCollection.modifyingTraits { $0.userInterfaceStyle = dark ? .dark : .light }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor.secondaryLabel.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
        let ink = SIMD4(Float(r), Float(g), Float(b), Float(a))
        guard ink != self.ink else { return }
        self.ink = ink
        publish()
    }

    // MARK: Where it is on screen

    override func didMoveToWindow() {
        super.didMoveToWindow()
        scrollWatch = nil
        guard window != nil else {
            GlobeBeatDriver.shared.detach(self)
            return
        }
        followScroll(publishing: false)
        GlobeBeatDriver.shared.attach(self)
        // The nearest scroll view is the tracklist's. Its offset is the only
        // thing that moves the row on screen while it's up, and watching it
        // in UIKit costs the scroll a point conversion a frame, not a
        // SwiftUI update.
        var ancestor = superview
        while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
        if let scrollView = ancestor as? UIScrollView {
            scrollWatch = scrollView.observe(\.contentOffset) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.followScroll() }
            }
        }
        // A cell isn't always where it'll be on the pass that adds it.
        DispatchQueue.main.async { [weak self] in self?.followScroll() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = traitCollection.displayScale
        metalLayer.contentsScale = scale
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        if size.width > 0, size.height > 0, metalLayer.drawableSize != size {
            metalLayer.drawableSize = size
            followScroll(publishing: false)
            publish()
        } else {
            followScroll()
        }
    }

    /// The row's place in the window, handed over when it's moved a point —
    /// a thirtieth of a degree of the eye's line to it, well under what shows.
    private func followScroll(publishing: Bool = true) {
        guard let window else { return }
        #if DEBUG
        let began = CACurrentMediaTime()
        defer { GlobeScrollLog.note(CACurrentMediaTime() - began) }
        #endif
        let middle = convert(CGPoint(x: bounds.midX, y: bounds.midY), to: window)
        let height = window.bounds.height, width = window.bounds.width
        guard height > 0 else { return }
        // Reduce Motion: nothing that moves with the scroll; straight ahead.
        let offset = calm ? .zero : SIMD2(Float(middle.x - width / 2), Float(height / 2 - middle.y))
        let onScreen = middle.y > -bounds.height && middle.y < height + bounds.height
            && middle.x > -bounds.width && middle.x < width + bounds.width
        guard simd_distance(offset, self.offset) >= 1 || onScreen != self.onScreen else { return }
        self.offset = offset
        self.onScreen = onScreen
        if publishing { publish() }
    }
}

#if DEBUG
/// `[Orb]`: what following the scroll costs the main thread, every 4 s of
/// scrolling — the one thing the globe does there per frame.
private enum GlobeScrollLog {
    private static var calls = 0
    private static var time = 0.0
    private static var since = CACurrentMediaTime()

    static func note(_ spent: Double) {
        calls += 1
        time += spent
        let now = CACurrentMediaTime()
        guard now - since > 4 else { return }
        if calls > 1 {
            print(String(format: "[Orb] scroll: %d moves in 4 s, %.1f µs each on main", calls, time / Double(calls) * 1e6))
        }
        calls = 0
        time = 0
        since = now
    }
}
#endif

/// The main thread's side of the globe: sets the GPU up the first time one is
/// asked for, and hands the frame thread each globe's layer and state.
final class GlobeBeatDriver {
    static let shared = GlobeBeatDriver()
    static let pixelFormat: MTLPixelFormat = .bgra8Unorm

    private var device: MTLDevice?
    private var frames: GlobeFrameLoop?
    private var triedSetUp = false

    /// Whether this device can draw the globe (it has Metal and the shader
    /// built). Sets everything up the first time it's asked.
    var isAvailable: Bool {
        setUpIfNeeded()
        return frames != nil
    }

    func attach(_ view: GlobeBeatOrbView) {
        setUpIfNeeded()
        guard let frames, let device else { return }
        view.metalLayer.device = device
        frames.set(view.target)
    }

    func detach(_ view: GlobeBeatOrbView) {
        frames?.remove(view.metalLayer)
    }

    /// Hands over the view's state, waking the frames if they'd stopped.
    func update(_ view: GlobeBeatOrbView) {
        frames?.set(view.target)
    }

    private func setUpIfNeeded() {
        guard !triedSetUp else { return }
        triedSetUp = true
        guard let device = MTLCreateSystemDefaultDevice(),
              let library = device.makeDefaultLibrary(),
              let queue = device.makeCommandQueue(),
              let renderer = GlobeRenderer(device: device, library: library, pixelFormat: Self.pixelFormat)
        else { return }
        self.device = device
        frames = GlobeFrameLoop(renderer: renderer, queue: queue)
    }
}

/// One globe's layer and what to draw it with, as the main thread last saw
/// its view.
nonisolated struct GlobeTarget {
    let layer: CAMetalLayer
    var isPlaying: Bool
    var calm: Bool
    var feed: AudioTransients?
    var ink: SIMD4<Float>
    var colors: PlasmaOrbColors
    /// Dark mode: the core glows past its edge.
    var halo: Bool
    /// In the drawable's pixels.
    var radius: Float
    var halfWidth: Float
    var center: SIMD2<Float>
    /// From the window's middle, in points, y up.
    var offset: SIMD2<Float>
    var onScreen: Bool
    /// In a window, with a drawable size.
    var hasSize: Bool
}

/// The globe's frames, on a thread of their own with its own display link —
/// reading the hits (the detector runs as they're read), running the
/// ripples, waiting for a drawable and drawing — as the fluid orb's were
/// (`OrbFrameLoop`, whose numbers on the phone made the case: the drawable
/// wait alone was two-thirds of what a frame cost main).
///
/// While the music plays the core swirls, so every frame is new. Paused, the
/// ripples run out and the core greys; once it's settled and nothing's been
/// handed over for a moment, it stops its display link altogether, so a
/// paused globe costs nothing, and a scroll wakes it for as long as the
/// scroll lasts — drawing only the frames that differ from the one its layer
/// shows. 60 Hz, as everything on its own clock in the app is
/// (`.sixtyHertz`), and 30 in Low Power Mode.
nonisolated final class GlobeFrameLoop: NSObject, @unchecked Sendable {
    private static let lowPowerRate = CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)
    /// How long it keeps drawing after the last change, paused and settled,
    /// so a scroll's frames don't each start and stop a display link.
    private static let linger: CFTimeInterval = 0.4

    private let renderer: GlobeRenderer
    private let queue: MTLCommandQueue

    /// Each globe's state, keyed by its layer — written on main, read by the
    /// frame thread — with a count of the writes, and whether the frames are
    /// running (or have been asked to).
    private let lock = NSLock()
    private var targets: [ObjectIdentifier: GlobeTarget] = [:]
    private var generation = 0
    private var running = false

    // The rest is the frame thread's alone.
    private var runLoop: CFRunLoop?
    private var link: CADisplayLink?
    private var motion = GlobeMotion()
    private var lastTarget: CFTimeInterval = 0
    private var lowPower = false
    private var powerCheckedAt: CFTimeInterval = 0
    private var drawnGeneration = -1
    private var changedAt: CFTimeInterval = 0
    /// What each layer was last drawn with; forgotten whenever anything is
    /// handed over, so a new drawable size or a new layer always draws.
    private var lastDrawn: [ObjectIdentifier: GlobeFrame] = [:]
    #if DEBUG
    /// The 4 s log's tallies; the times are where each frame went.
    private struct DebugLog {
        var kicks = 0, snares = 0, frames = 0, drawn = 0
        var busy = 0.0, drawableTime = 0.0
        var since = 0.0
    }
    private var debugLog = DebugLog()
    #endif

    init(renderer: GlobeRenderer, queue: MTLCommandQueue) {
        self.renderer = renderer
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
        thread.name = "Globe frames"
        thread.qualityOfService = .userInteractive
        thread.start()
        started.wait()
    }

    // MARK: From the main thread

    /// Hands over a globe's state and, if the frames had stopped, starts them.
    func set(_ target: GlobeTarget) {
        let wake = lock.withLock {
            targets[ObjectIdentifier(target.layer)] = target
            generation += 1
            defer { running = true }
            return !running
        }
        if wake { self.wake() }
    }

    /// The frame thread stops its display link when it next finds nothing to
    /// draw.
    func remove(_ layer: CAMetalLayer) {
        lock.withLock {
            targets.removeValue(forKey: ObjectIdentifier(layer))
            generation += 1
        }
    }

    private func wake() {
        guard let runLoop else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { [self] in startIfNeeded() }
        CFRunLoopWakeUp(runLoop)
    }

    // MARK: On the frame thread

    private func startIfNeeded() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        powerCheckedAt = CACurrentMediaTime()
        link.preferredFrameRateRange = lowPower ? Self.lowPowerRate : .sixtyHertz
        link.add(to: .current, forMode: .default)
        self.link = link
        lastTarget = 0
    }

    /// Stops the display link — unless something was handed over since
    /// `seen`, in which case there's more to draw.
    private func stop(unlessChangedSince seen: Int) {
        let stopping = lock.withLock {
            guard generation == seen else { return false }
            running = false
            return true
        }
        guard stopping else { return }
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        #if DEBUG
        let began = CACurrentMediaTime()
        defer { logFrame(began: began) }
        #endif
        let (all, seen) = lock.withLock { (Array(targets.values), generation) }
        let target = link.targetTimestamp
        if seen != drawnGeneration {
            drawnGeneration = seen
            changedAt = target
            lastDrawn.removeAll()
        }
        let live = all.filter { $0.hasSize && $0.onScreen }
        guard !live.isEmpty else { stop(unlessChangedSince: seen); return }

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
        for hit in hits where playing {
            switch hit.kind {
            case .kick: debugLog.kicks += 1
            case .snare: debugLog.snares += 1
            case .hat: break
            }
        }
        #endif
        motion.advance(elapsed: elapsed, playing: playing, calm: calm, hits: hits, loudness: feed?.loudness ?? 0)

        var commandBuffer: MTLCommandBuffer?
        for globe in live {
            let key = ObjectIdentifier(globe.layer)
            let frame = GlobeFrame(motion: motion, orientation: globeOrientation(seenAt: globe.offset),
                                   radius: globe.radius, halfWidth: globe.halfWidth, center: globe.center,
                                   ink: globe.ink, colors: globe.colors, halo: globe.halo)
            // The layer is already showing this.
            guard lastDrawn[key] != frame else { continue }
            #if DEBUG
            let asked = CACurrentMediaTime()
            #endif
            guard let drawable = globe.layer.nextDrawable() else { continue }
            #if DEBUG
            debugLog.drawableTime += CACurrentMediaTime() - asked
            debugLog.drawn += 1
            #endif
            if commandBuffer == nil { commandBuffer = queue.makeCommandBuffer() }
            guard let commandBuffer else { break }
            renderer.encode(commandBuffer, into: drawable.texture, frame: frame)
            commandBuffer.present(drawable)
            lastDrawn[key] = frame
        }
        commandBuffer?.commit()

        if !playing, motion.isSettled, target - changedAt > Self.linger {
            stop(unlessChangedSince: seen)
        }
    }

    #if DEBUG
    /// Every 4 s: what the globe was struck by, and what its frames cost its
    /// thread — waiting for a drawable, and the rest (reading the hits,
    /// moving the ripples on, encoding the GPU's work).
    private func logFrame(began: CFTimeInterval) {
        let now = CACurrentMediaTime()
        debugLog.frames += 1
        debugLog.busy += now - began
        guard now - debugLog.since > 4 else { return }
        if debugLog.frames > 1 {
            let each = 1000 / Double(debugLog.frames)
            print(String(format: "[Orb] 4 s: %d kicks, %d snares; %d frames, %d drawn, %.3f ms each on the globe's "
                         + "thread (drawable %.3f, the rest %.3f)",
                         debugLog.kicks, debugLog.snares, debugLog.frames, debugLog.drawn, debugLog.busy * each,
                         debugLog.drawableTime * each, (debugLog.busy - debugLog.drawableTime) * each))
        }
        debugLog = DebugLog(since: now)
    }
    #endif
}
