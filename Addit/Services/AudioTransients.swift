import AVFAudio
import AudioToolbox
import QuartzCore
import Synchronization

/// Drum hits in what the app is playing, timed to when they're *heard*: the
/// feed behind the playing-track globe (`GlobeBeatOrb`; the fluid orb,
/// `PlasmaBeatOrb`, before it).
///
/// The samples come straight off the engine's output unit, from a render
/// notification (`TransientTap`), not from a tap on a mixer. A node tap hands
/// over 100–400 ms at a time, so a hit is already over by the time it can be
/// seen; the output unit's notification fires every render cycle (5–23 ms)
/// with the buffer about to go to the hardware and the host time it will.
/// Adding the route's output latency to that is when it's heard — a few ms on
/// the speaker, ~0.2 s over Bluetooth, ~2 s over AirPlay — so hits are queued
/// until then and the orb moves *with* the sound on every route.
///
/// Owned by `AudioAnalyzerService`, which installs it on main while an orb is
/// on screen (the way its FFT tap is while a meter is), and read once a frame
/// on the globe's own thread (`GlobeFrameLoop`), where the detector runs. A lock
/// keeps the two apart; it's held for one frame's detection at most, a few
/// hundredths of a millisecond.
nonisolated final class AudioTransients: @unchecked Sendable {
    let tap = TransientTap()

    /// Guards everything below it but `observers`.
    private let lock = NSLock()
    private var installed = false
    private var unit: AudioUnit?
    private weak var engine: AVAudioEngine?
    private var detector = TransientDetector(sampleRate: 48_000)
    private var pending: [TransientEvent] = []
    private var readAnchor = 0
    private var outputLatency: Double = 0
    /// Main thread only.
    private var observers: [NSObjectProtocol] = []

    var isInstalled: Bool { lock.withLock { installed } }
    /// 0…1, how loud the output is right now.
    var loudness: Float { lock.withLock { detector.loudness } }

    /// Starts listening to `engine`'s output. False if its output isn't set up
    /// yet; the orb asks again when playback starts. Main thread.
    @discardableResult
    func install(on engine: AVAudioEngine) -> Bool {
        guard !isInstalled else { return true }
        guard let unit = engine.outputNode.audioUnit else { return false }
        let rate = engine.outputNode.inputFormat(forBus: 0).sampleRate
        guard rate > 0 else { return false }
        let status = AudioUnitAddRenderNotify(unit, TransientTap.renderNotify, tap.context)
        guard status == noErr else {
            #if DEBUG
            print("[Orb] couldn't listen to the output: \(status)")
            #endif
            return false
        }
        let latency = AVAudioSession.sharedInstance().outputLatency
        lock.withLock {
            self.unit = unit
            self.engine = engine
            installed = true
            detector = TransientDetector(sampleRate: rate)
            readAnchor = tap.anchors.load(ordering: .acquiring)
            pending.removeAll()
            outputLatency = latency
        }
        observe(engine)
        #if DEBUG
        print("[Orb] listening at \(Int(rate)) Hz, route latency \(Int(latency * 1000)) ms")
        #endif
        return true
    }

    /// Main thread.
    func uninstall() {
        let unit: AudioUnit? = lock.withLock {
            guard installed else { return nil }
            installed = false
            pending.removeAll()
            defer { self.unit = nil }
            return self.unit
        }
        guard let unit else { return }
        AudioUnitRemoveRenderNotify(unit, TransientTap.renderNotify, tap.context)
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }

    /// Every hit heard by `time` (host seconds), oldest first, dropping any
    /// that went by more than a quarter of a second ago (the orb wasn't
    /// drawing). Later hits stay queued for later frames.
    func events(through time: Double) -> [TransientEvent] {
        lock.withLock {
            drain()
            guard let first = pending.first, first.time <= time else { return [] }
            let due = pending.prefix { $0.time <= time }
            pending.removeFirst(due.count)
            return due.filter { time - $0.time < 0.25 }
        }
    }

    // MARK: - Reading the tap

    /// With `lock` held.
    private func drain() {
        guard installed else { return }
        let anchors = tap.anchors.load(ordering: .acquiring)
        // Behind by most of the ring (nothing drew for a while): keep only the
        // newest few buffers — older hits would be dropped anyway.
        if anchors - readAnchor > TransientTap.anchorCapacity / 2 {
            readAnchor = anchors - 4
        }
        let sizeBefore = pending.count
        while readAnchor < anchors {
            let slot = readAnchor & TransientTap.anchorMask
            readAnchor += 1
            let start = tap.anchorStart[slot]
            let frames = tap.anchorFrames[slot]
            let host = tap.anchorHost[slot]
            let written = tap.written.load(ordering: .acquiring)
            // Overwritten since (only possible after a long stall).
            guard frames > 0, written - start <= TransientTap.capacity else { continue }
            let begin = (host == 0 ? CACurrentMediaTime() : Self.seconds(host)) + outputLatency

            // The buffer may wrap the ring's end.
            let offset = start & TransientTap.mask
            let first = min(frames, TransientTap.capacity - offset)
            let rate = detector.sampleRate
            detector.process(tap.samples + offset, count: first, start: begin) { pending.append($0) }
            if first < frames {
                detector.process(tap.samples, count: frames - first,
                                 start: begin + Double(first) / rate) { pending.append($0) }
            }
        }
        // Snares are let out a few ms after the kicks beside them, so put
        // the queue back in time order.
        if pending.count > sizeBefore {
            pending.sort { $0.time < $1.time }
        }
        #if DEBUG
        logLead(newHits: pending[sizeBefore...])
        #endif
    }

    #if DEBUG
    /// How far ahead of being heard each hit reached the queue, every 4 s:
    /// negative means the orb can only show it late.
    private var leadLog: (count: Int, sum: Double, least: Double, since: Double) = (0, 0, .infinity, 0)

    private func logLead(newHits: ArraySlice<TransientEvent>) {
        let now = CACurrentMediaTime()
        for hit in newHits {
            let lead = hit.time - now
            leadLog.count += 1
            leadLog.sum += lead
            leadLog.least = min(leadLog.least, lead)
        }
        guard now - leadLog.since > 4 else { return }
        if leadLog.count > 0 {
            print(String(format: "[Orb] hits reach the queue %.0f ms before they're heard (least %.0f)",
                         leadLog.sum / Double(leadLog.count) * 1000, leadLog.least * 1000))
        }
        leadLog = (0, 0, .infinity, now)
    }
    #endif

    private static let timebase: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1_000_000_000
    }()

    private static func seconds(_ hostTime: UInt64) -> Double {
        Double(hostTime) * timebase
    }

    // MARK: - Route and format changes

    private func observe(_ engine: AVAudioEngine) {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(), queue: .main
        ) { [weak self] _ in
            self?.setLatency(AVAudioSession.sharedInstance().outputLatency)
        })
        // The hardware's rate can change under the engine (a call, a new
        // route). The player reconnects its graph in its own observer, so
        // read the new rate after that has run.
        observers.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async { self?.reattach() }
        })
    }

    private func setLatency(_ latency: Double) {
        lock.withLock { outputLatency = latency }
    }

    private func reattach() {
        guard let engine = lock.withLock({ installed ? self.engine : nil }) else { return }
        uninstall()
        install(on: engine)
    }
}

/// The render thread's half: a lock-free ring the output unit's render
/// notification writes the mono mix into, with one anchor per buffer (where
/// it starts in the ring, how long it is, and the host time it plays at).
///
/// One writer (the render thread), one reader (`AudioTransients`, on main).
/// The writer never allocates, locks, or touches Swift reference counts —
/// `renderNotify` reaches it through `_withUnsafeGuaranteedRef` — which is
/// what code on the render thread has to be.
nonisolated final class TransientTap: @unchecked Sendable {
    /// Samples kept: ~0.7 s at 48 kHz, many frames' worth of slack.
    static let capacity = 1 << 15
    static let mask = capacity - 1
    static let anchorCapacity = 256
    static let anchorMask = anchorCapacity - 1

    let samples = UnsafeMutablePointer<Float>.allocate(capacity: TransientTap.capacity)
    let anchorStart = UnsafeMutablePointer<Int>.allocate(capacity: TransientTap.anchorCapacity)
    let anchorFrames = UnsafeMutablePointer<Int>.allocate(capacity: TransientTap.anchorCapacity)
    let anchorHost = UnsafeMutablePointer<UInt64>.allocate(capacity: TransientTap.anchorCapacity)
    /// Samples ever written (the ring index is this, masked).
    let written = Atomic<Int>(0)
    /// Anchors ever published.
    let anchors = Atomic<Int>(0)

    init() {
        samples.initialize(repeating: 0, count: Self.capacity)
        anchorStart.initialize(repeating: 0, count: Self.anchorCapacity)
        anchorFrames.initialize(repeating: 0, count: Self.anchorCapacity)
        anchorHost.initialize(repeating: 0, count: Self.anchorCapacity)
    }

    /// What the render notification is registered with. The tap lives as long
    /// as the app (the analyzer owns it), so an unretained pointer is safe
    /// even for a callback already in flight when it's removed.
    var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    /// After the output unit renders bus 0, copy what it rendered.
    static let renderNotify: AURenderCallback = { context, flags, stamp, bus, frameCount, data in
        guard bus == 0,
              flags.pointee.contains(.unitRenderAction_PostRender),
              !flags.pointee.contains(.unitRenderAction_PostRenderError),
              let data else { return noErr }
        let host = stamp.pointee.mFlags.contains(.hostTimeValid) ? stamp.pointee.mHostTime : 0
        Unmanaged<TransientTap>.fromOpaque(context)._withUnsafeGuaranteedRef {
            $0.write(data, frames: Int(frameCount), hostTime: host)
        }
        return noErr
    }

    private func write(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int, hostTime: UInt64) {
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        guard frames > 0, frames < Self.capacity / 2, buffers.count > 0,
              let left = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return }
        let leftChannels = Int(buffers[0].mNumberChannels)
        // Float32 only: four bytes per sample per channel in the first buffer.
        guard leftChannels > 0, Int(buffers[0].mDataByteSize) == frames * 4 * leftChannels else { return }
        let right: UnsafeMutablePointer<Float>? = buffers.count > 1
            ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil

        let start = written.load(ordering: .relaxed)
        for i in 0..<frames {
            let sample: Float
            if leftChannels >= 2 {
                sample = 0.5 * (left[2 * i] + left[2 * i + 1])
            } else if let right {
                sample = 0.5 * (left[i] + right[i])
            } else {
                sample = left[i]
            }
            samples[(start + i) & Self.mask] = sample
        }
        let anchor = anchors.load(ordering: .relaxed)
        let slot = anchor & Self.anchorMask
        anchorStart[slot] = start
        anchorFrames[slot] = frames
        anchorHost[slot] = hostTime
        written.store(start + frames, ordering: .releasing)
        anchors.store(anchor + 1, ordering: .releasing)
    }
}
