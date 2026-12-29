import Combine
import Foundation
import QuartzCore
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// The drawn cue elements of one frame (docs/core-contracts.md 13.2), grouped
/// from the held plan the way the desktop keys its elements: one instance per
/// element and copy (every-second cues) or per element and origin (a target's
/// emphasised one-shot). Values are the plan's units (opacity levels 0-1000,
/// translate / scale permille), NaN = not drawn. Reserved once, nothing
/// allocates per frame.
final class CueState {
    static let maxInstances = Customization.cueSampleLen

    private(set) var count = 0
    private(set) var element = [Int32](repeating: 0, count: maxInstances)
    private(set) var emphasised = [Bool](repeating: false, count: maxInstances)
    private var key = [Int32](repeating: 0, count: maxInstances)
    private(set) var opacity = [Double](repeating: .nan, count: maxInstances)
    private(set) var tx = [Double](repeating: .nan, count: maxInstances)
    private(set) var ty = [Double](repeating: .nan, count: maxInstances)
    private(set) var scale = [Double](repeating: .nan, count: maxInstances)
    private var prevOpacity = [Double](repeating: -1, count: maxInstances)
    private var prevTx = [Double](repeating: -1, count: maxInstances)
    private var prevTy = [Double](repeating: -1, count: maxInstances)
    private var prevScale = [Double](repeating: -1, count: maxInstances)
    private var segInst = [Int](repeating: -1, count: maxInstances)
    /// No plan segment at all (the static lane / floor are hidden too).
    private(set) var idle = true
    private var prevIdle = true

    /// Groups the held plan's segments into drawn instances.
    func group(_ track: CueTrack) {
        count = 0
        let n = track.count
        var i = 0
        while i < n {
            let el = track.element(i)
            let emph = track.emphasised(i)
            let copies = track.copies(i)
            var k = 0
            while k < copies {
                let keyValue = emph ? track.originRel(i) : Int32(k)
                var found = -1
                var j = 0
                while j < count {
                    if element[j] == el, emphasised[j] == emph, key[j] == keyValue {
                        found = j
                        break
                    }
                    j += 1
                }
                if found < 0, count < Self.maxInstances {
                    found = count
                    count += 1
                    element[found] = el
                    emphasised[found] = emph
                    key[found] = keyValue
                }
                segInst[i * Customization.cueMaxCopies + k] = found
                k += 1
            }
            i += 1
        }
        var j = 0
        while j < Self.maxInstances {
            prevOpacity[j] = -1
            j += 1
        }
    }

    /// Samples every instance: opacity at `t`, motion at `motionT` (the cap
    /// grid instant; a copy not drawn there but drawn at `t` takes `t`).
    func sample(_ track: CueTrack, t: Double, motionT: Double) {
        var j = 0
        while j < count {
            opacity[j] = .nan
            tx[j] = .nan
            ty[j] = .nan
            scale[j] = .nan
            j += 1
        }
        idle = track.count == 0
        let n = track.count
        var i = 0
        while i < n {
            let prop = track.prop(i)
            let copies = track.copies(i)
            var k = 0
            while k < copies {
                let inst = segInst[i * Customization.cueMaxCopies + k]
                if inst >= 0 {
                    var v = track.value(i, k, prop == Customization.CueProp.opacity ? t : motionT)
                    if v.isNaN, prop != Customization.CueProp.opacity { v = track.value(i, k, t) }
                    if !v.isNaN {
                        switch prop {
                        case Customization.CueProp.opacity: opacity[inst] = v
                        case Customization.CueProp.tx: tx[inst] = v
                        case Customization.CueProp.ty: ty[inst] = v
                        default: scale[inst] = v
                        }
                    }
                }
                k += 1
            }
            i += 1
        }
    }

    /// Discrete flashes run on the display clock even when motion is capped.
    func stepChanged() -> Bool {
        var j = 0
        while j < count {
            switch element[j] {
            case Customization.CueElement.accent, Customization.CueElement.ready,
                 Customization.CueElement.bracketFlash, Customization.CueElement.floorFlash:
                if !Self.same(opacity[j], prevOpacity[j]) { return true }
            default: break
            }
            j += 1
        }
        return false
    }

    /// Clears every instance (nothing drawn).
    func clear() {
        count = 0
        idle = true
    }

    /// Region bits dirtied by the last ``changed()`` call (gutter = 1, lane = 2, seconds = 4).
    static let dirtyGutter: UInt8 = 1
    static let dirtyLane: UInt8 = 2
    static let dirtySeconds: UInt8 = 4
    static let dirtyAll: UInt8 = 7
    private(set) var dirtyRegions: UInt8 = 7

    /// True when anything drawn moved by at least 0.05 plan units (or showed /
    /// hid) since the last call; remembers the current values and records which
    /// region layers changed.
    func changed() -> Bool {
        var mask: UInt8 = idle != prevIdle ? Self.dirtyAll : 0
        prevIdle = idle
        var j = 0
        while j < count {
            if !Self.same(opacity[j], prevOpacity[j]) || !Self.same(tx[j], prevTx[j])
                || !Self.same(ty[j], prevTy[j]) || !Self.same(scale[j], prevScale[j]) {
                switch element[j] {
                case Customization.CueElement.pip, Customization.CueElement.ring,
                     Customization.CueElement.dot, Customization.CueElement.floorFlash:
                    mask |= Self.dirtyGutter
                case Customization.CueElement.note:
                    mask |= Self.dirtyLane
                case Customization.CueElement.bracket, Customization.CueElement.bracketFlash:
                    mask |= Self.dirtySeconds
                case Customization.CueElement.accent, Customization.CueElement.ready:
                    // Window accent / ready tint the gutter, note-lane bar, and seconds.
                    mask |= Self.dirtyAll
                default:
                    mask |= Self.dirtyAll
                }
            }
            prevOpacity[j] = opacity[j]
            prevTx[j] = tx[j]
            prevTy[j] = ty[j]
            prevScale[j] = scale[j]
            j += 1
        }
        dirtyRegions = mask
        return mask != 0
    }

    @inline(__always) private static func same(_ a: Double, _ b: Double) -> Bool {
        (a.isNaN && b.isNaN) || abs(a - b) < 0.05
    }

    /// A plan opacity level as 0...1 (NaN = not drawn = 0).
    @inline(__always) static func level(_ v: Double) -> Double { v.isNaN ? 0 : min(max(v / 1000, 0), 1) }
    /// A plan scale as a factor (NaN = rest size).
    @inline(__always) static func factor(_ v: Double) -> Double { v.isNaN ? 1 : v / 1000 }

    /// Highest level of element `el` this frame, and whether it is emphasised.
    func peak(_ el: Int32) -> (level: Double, emphasised: Bool) {
        var best = 0.0
        var emph = false
        var j = 0
        while j < count {
            if element[j] == el {
                let a = Self.level(opacity[j])
                // A target's emphasised accent ties the every-second one at full opacity: it wins.
                if a > best || (a == best && a > 0 && emphasised[j]) {
                    best = a
                    emph = emphasised[j]
                }
            }
            j += 1
        }
        return (best, emph)
    }
}

/// Frame wakes for a ``CueDriver``: a display link (vsync frames, foreground
/// surfaces), a one-shot dispatch timer (step edges or macOS 13), or a
/// manual pump.
@MainActor
protocol CuePump: AnyObject {
    /// True when ``frame(_:)`` calls back on every display vsync (the driver
    /// then skips vsyncs off the cap grid); false when the driver arms each
    /// cue frame itself through ``delayed(_:ms:)``.
    var vsync: Bool { get }
    /// The next display frame (vsync pumps only).
    func frame(_ driver: CueDriver)
    /// One wake `ms` from now.
    func delayed(_ driver: CueDriver, ms: Double)
    func cancel()
}

/// Rhythm aids frame host for one live surface (docs/core-contracts.md 13.3,
/// the Android `CueView` frame logic): holds the sanitized config, plans once
/// through ``CueTrack`` and samples per frame into ``state``. Runs only while
/// the surface is live, a battle is known and an aid is drawn; inside a ramp
/// (translate / scale or an opacity fade) it takes cue frames on the cap grid
/// (every m-th display frame counted from the contact, `m` from the cue fps),
/// otherwise one wake at the next step, so Window Accent alone wakes about
/// twice a second and nothing runs when no aid is on. The digits keep their
/// own frame grid; this never touches them. Main actor; nothing allocates per
/// frame.
@MainActor
final class CueDriver {
    /// Display-clock read: the calibrated, unsnapped synced clock (ms).
    typealias Clock = () -> Double
    /// Atomic clock snapshot read (used so `t` and a Practice round's
    /// `displayStartMs` never straddle a sync step).
    typealias SnapshotClock = () -> ClockSnapshot

    static let battleMs = Double(SessionTimeline.battleDurationMs)

    let state = CueState()
    private let track = CueTrack()
    private let clock: Clock
    private let snapshotClock: SnapshotClock?
    private let pump: CuePump?
    /// A floating card samples this driver itself and merges this deadline with the digits.
    private(set) var pipNextMs = Int64.max
    private(set) var pipRamping = false

    /// Called after a frame whose drawn state changed (the host redraws).
    var onFrame: (() -> Void)?
    /// Called when the drawn aids change (reduced motion, config): the host
    /// re-lays its room out.
    var onDrawnChanged: (() -> Void)?

    private(set) var config: [Int32] = Customization.rhythmDefault
    private var lastRawConfig: [Int32] = []
    /// Aid bits drawn now (core `drawn_aids`, ``Customization/drawnRing`` included).
    private(set) var drawn: Int32 = 0
    private(set) var centreMs: Int32 = 850
    private var timeline: SessionTimeline?
    /// A fixed battle start (display ms) in place of the timeline's (the setup preview's demo battle).
    private var fixedStartMs: Int64?
    private var practice: PracticeClock?
    private var wrapMs = Double.infinity
    private var battleStartMs: Int64 = .min
    private var lastDrawnMotionT = Double.nan
    private var reduced = false
    private var live = false
    /// Not live, but seen: the display ms its one still picture shows (nil: nothing is drawn).
    private var stillMs: Double?

    private var capM = 1
    private var periodMs = 1000.0 / 60
    private var displayHz = 60.0

    /// Bumped on every frame whose drawn state changed (render caches key on it).
    private(set) var generation: UInt64 = 0
    /// Frames drawn, wakes taken and plans made.
    private(set) var framesDrawn = 0
    private(set) var wakes = 0
    private(set) var plans = 0

    private var cancellables: Set<AnyCancellable> = []

    /// `clock` nil and `snapshotClock` nil = the shared synced display clock
    /// (``SharedRemoteClock/shared`` atomic snapshot).
    /// A nil pump gives the PiP producer sole control of sampling and re-anchors.
    init(clock: Clock? = nil, snapshotClock: SnapshotClock? = nil, pump: CuePump?) {
        if let snapshotClock {
            self.snapshotClock = snapshotClock
            self.clock = { snapshotClock().displayMs }
        } else if let clock {
            self.snapshotClock = nil
            self.clock = clock
        } else {
            let source = SharedRemoteClock.shared.snapshotSource
            self.snapshotClock = source
            self.clock = { source().displayMs }
        }
        self.pump = pump
        drawn = Customization.drawnAids(config, env: 0)
    }

    /// The shared synced display clock (ms, fractional): the disciplined
    /// reading plus the manual calibration, unsnapped.
    static let sharedClock: Clock = {
        SharedRemoteClock.shared.snapshot().displayMs
    }

    /// Follows the shared clock's re-anchors and the system's reduced-motion
    /// setting. Rhythm aids remain visible in every sync state (including
    /// SEARCHING and HOLDOVER), so `sync` is kept for API compatibility only.
    func followSharedInputs(sync: Bool = true) {
        _ = sync
        if pump != nil {
            NotificationCenter.default.publisher(for: SharedRemoteClock.didRealign)
                .sink { [weak self] _ in self?.reanchor() }
                .store(in: &cancellables)
        }
        #if canImport(UIKit)
        setReducedMotion(UIAccessibility.isReduceMotionEnabled)
        NotificationCenter.default.publisher(for: UIAccessibility.reduceMotionStatusDidChangeNotification)
            .sink { [weak self] _ in self?.setReducedMotion(UIAccessibility.isReduceMotionEnabled) }
            .store(in: &cancellables)
        #else
        setReducedMotion(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .sink { [weak self] _ in
                self?.setReducedMotion(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            }
            .store(in: &cancellables)
        #endif
    }

    // MARK: Inputs

    func setConfig(_ packed: [Int32]) {
        if packed == lastRawConfig || packed == config { return }
        lastRawConfig = packed
        let next = NanahoCore.rhythmSanitize(packed)
        guard next != config else { return }
        config = next
        centreMs = Customization.windowGeometry(
            startCs: config[Customization.RhythmSlot.windowStartCs],
            endCs: config[Customization.RhythmSlot.windowEndCs],
        ).centreMs
        readDrawn()
        applyRate()
        restart()
    }

    /// A surface passes its timeline on every update (each changed readout):
    /// only a new battle time or zone replans.
    func setTimeline(_ timeline: SessionTimeline?) {
        guard timeline?.battleTime != self.timeline?.battleTime
            || timeline?.timeZoneId != self.timeline?.timeZoneId else { return }
        self.timeline = timeline
        restart()
    }

    /// Preview has one fixed battle. Practice rolls at the core's battle end.
    func setBattleStart(_ ms: Int64?, practice: PracticeClock? = nil) {
        guard ms != fixedStartMs || practice != self.practice else { return }
        fixedStartMs = ms
        self.practice = practice
        applyRate()
        restart()
    }

    func setReducedMotion(_ value: Bool) {
        guard value != reduced else { return }
        reduced = value
        readDrawn()
        restart()
    }

    /// Cues run only while the surface is live (shown, its own frames running). One that is seen but
    /// slow shows them as they are at `still` (display ms): one picture, and no wake after it. A
    /// practice round that stands still has its own instant, whatever `still` says.
    func setLive(_ value: Bool, still: Double? = nil) {
        let still = value ? nil : still
        guard value != live || still != stillMs else { return }
        live = value
        stillMs = still
        restart()
    }

    /// The display's refresh rate (Hz) for the cue fps cap.
    func setDisplayRate(_ hz: Double) {
        displayHz = max(1, hz)
        applyRate()
    }

    /// The clock was re-anchored (a sync round, a calibration edit): re-plan and re-time the wake.
    func reanchor() {
        guard running else { return }
        track.clear()
        if pump != nil { tickNow() }
    }

    var env: Int32 {
        reduced ? Customization.CueEnv.reducedMotion : 0
    }

    /// Sync state never changes either the drawing or its reserved room.
    var layoutAids: Int32 { drawn }

    private var lastLayoutAids: Int32 = -1

    private func readDrawn() {
        drawn = Customization.drawnAids(config, env: env)
        let layout = layoutAids
        guard layout != lastLayoutAids else { return }
        lastLayoutAids = layout
        onDrawnChanged?()
    }

    var motionCap: Int {
        let cap = Int(config[Customization.RhythmSlot.cueFps])
        return practice == nil || pump == nil ? cap : (cap == 0 ? 60 : min(60, cap))
    }

    private func applyRate() {
        periodMs = 1000 / displayHz
        capM = Self.capDivisor(hz: displayHz, cueFps: motionCap)
    }

    var running: Bool { live && drawable }
    /// Running, or one still picture.
    var shown: Bool { (live || stillMs != nil) && drawable }

    private var drawable: Bool { (timeline != nil || fixedStartMs != nil || practice != nil) && drawn & 31 != 0 }

    private func restart() {
        track.clear()
        guard running else {
            pump?.cancel()
            if let stillMs, drawable { return practice == nil ? frame(at: stillMs) : wake() }
            if !state.idle || state.count != 0 {
                state.clear()
                _ = state.changed()
                generation &+= 1
                onFrame?()
            }
            return
        }
        if pump != nil { tickNow() }
    }

    private func tickNow() { wake() }

    /// A timer or display-link wake: reads one atomic clock snapshot (plus
    /// optional vsync `leadMs`) so `t` and a Practice round's `displayStartMs`
    /// never straddle a sync step.
    func wake(leadMs: Double = 0) {
        if let snapshotClock {
            let snap = snapshotClock()
            frame(at: snap.displayMs + leadMs, snapshot: snap)
        } else {
            frame(at: clock() + leadMs, snapshot: nil)
        }
    }

    /// The display clock now (ms).
    func now() -> Double { clock() }

    // MARK: Frames

    /// One wake at display ms `t` (a vsync's display time, or now), paired
    /// with the atomic ``ClockSnapshot`` that produced `t` when available.
    func frame(at t: Double, snapshot: ClockSnapshot? = nil) {
        guard shown else { return }
        wakes += 1
        if track.stale(t) || t >= wrapMs || practiceMoved(t, snapshot: snapshot) {
            let ms = Int64(t.rounded(.down))
            battleStartMs = practice?.battleStart(at: ms, snapshot: snapshot) ?? fixedStartMs ?? timeline?.battleStartUtcMs(nowUtcMs: ms) ?? .min
            // Even a target-only plan with no more targets needs the next battle. A
            // timeline answers the ended battle up to its end inclusive: one wake 1 ms
            // past it rolls to the next day's (a fixed preview start never rolls).
            if practice != nil {
                wrapMs = Double(battleStartMs) + Self.battleMs
            } else if fixedStartMs == nil, battleStartMs != .min, battleStartMs != .max {
                wrapMs = Double(battleStartMs) + Self.battleMs + 1
            } else {
                wrapMs = .infinity
            }
            track.replan(tMs: ms, battleStartMs: battleStartMs, cfg: config, env: env)
            plans += 1
            state.group(track)
            lastDrawnMotionT = .nan
        }
        let next = track.scan(t)
        let moving = track.motionNow
        let ramp = moving || track.fadeNow
        var motionT = t
        var nextGrid = Double.infinity
        if moving && (capM > 1 || pump?.vsync != true) {
            // Every-second contacts sit at battle end - centre - 1000 j: the
            // cap grid is counted from them, so one cue frame shows the contact.
            let phase = Self.floorMod(Double(battleStartMs) + Self.battleMs - Double(centreMs), 1000)
            let a = t - Self.floorMod(t - phase, 1000)
            let n = ((t - a) / periodMs).rounded()
            let m = Double(capM)
            let g = n - Self.floorMod(n, m)
            motionT = a + g * periodMs
            nextGrid = a + (g + m) * periodMs
        }
        state.sample(track, t: t, motionT: motionT)
        // Compare the held sample, so missing a grid vsync costs no extra period.
        if motionT != lastDrawnMotionT || state.stepChanged(), state.changed() {
            lastDrawnMotionT = motionT
            framesDrawn += 1
            generation &+= 1
            onFrame?()
        }
        guard live else { return }
        guard let pump else {
            // The 60 Hz video grid is a virtual display. Sample motion on the
            // contact grid above, but present it on the same ticks as 60 fps
            // digits. Step edges and plan expiry retain their exact instants.
            let ms = Int64(t.rounded(.down))
            var deadline = track.validUntilMs()
            let edge = min(next, wrapMs)
            if edge < Double(Int64.max) { deadline = min(deadline, Int64(edge.rounded(.up))) }
            if ramp {
                let grid = NanahoCore.frameTick(utcNs: ms * 1_000_000, leadMs: 0, fps: 60)
                deadline = min(deadline, grid.next_frame_ms)
            }
            pipRamping = ramp
            pipNextMs = deadline
            return
        }
        if ramp {
            if pump.vsync {
                pump.frame(self)
            } else {
                // Timer pump: the next cap-grid instant while moving, else
                // (an opacity fade only) the next display frame.
                let frame = moving ? nextGrid : t + periodMs * Double(capM)
                let wake = next > t ? min(frame, next) : frame
                pump.delayed(self, ms: max(0, min(wake, wrapMs) - t))
            }
        } else {
            var wake = min(next, wrapMs)
            let until = track.validUntilMs()
            if until != .max, Double(until) < wake { wake = Double(until) }
            if wake.isInfinite {
                pump.cancel()
            } else {
                pump.delayed(self, ms: max(0, (wake - t).rounded(.up)))
            }
        }
    }

    /// A practice round's start follows the synced clock through a slew, between two
    /// realign notices: plan again once it is off by more than a rounding step.
    private func practiceMoved(_ t: Double, snapshot: ClockSnapshot? = nil) -> Bool {
        guard let practice, battleStartMs != .min else { return false }
        return abs(practice.battleStart(at: Int64(t.rounded(.down)), snapshot: snapshot) - battleStartMs) > 1
    }

    // MARK: Rules

    @inline(__always) nonisolated static func floorMod(_ a: Double, _ n: Double) -> Double {
        a - (a / n).rounded(.down) * n
    }

    /// The cue fps cap as a display-frame divisor (contracts 13.3): every m-th
    /// frame, `m = ceil(hz / cap - 0.1)`, only when the display is faster than
    /// 1.1 x cap and that grid repeats every second within 0.25 ms; else 1.
    nonisolated static func capDivisor(hz: Double, cueFps: Int) -> Int {
        guard cueFps > 0, hz > 1.1 * Double(cueFps) else { return 1 }
        let m = max(1, Int((hz / Double(cueFps) - 0.1).rounded(.up)))
        let step = Double(m) * 1000 / hz
        if abs((1000 / step).rounded() * step - 1000) > 0.25 { return 1 }
        return m
    }
}

// MARK: - Pumps

extension CuePump {
    /// The display rate a link runs at (its frame interval), handed to the
    /// driver for the cue fps cap when it moves by more than a few hertz.
    @MainActor @available(macOS 14, *)
    static func followRate(_ link: CADisplayLink, _ hz: inout Double, _ driver: CueDriver) {
        let interval = link.targetTimestamp - link.timestamp
        guard interval > 0.001 else { return }
        let now = (1 / interval).rounded()
        if abs(now - hz) > 3 {
            hz = now
            driver.setDisplayRate(now)
        }
    }

    /// Match the display link's wake cadence to the user's moving-aids fps cap
    /// so a 120 Hz ProMotion panel does not wake 120 times/sec just to drop frames
    /// when 30 or 60 fps is selected.
    @MainActor @available(macOS 14, *)
    static func applyRateCap(_ link: CADisplayLink, _ lastCap: inout Int, _ driver: CueDriver) {
        let cap = driver.motionCap
        guard cap != lastCap else { return }
        lastCap = cap
        if cap == 30 {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
        } else if cap == 60 {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        } else {
            link.preferredFrameRateRange = .default
        }
    }
}

/// One-shot main-queue `DispatchSourceTimer` wakes for timer-driven surfaces. A cue frame is armed
/// for its own cap-grid instant.
@MainActor
final class CueTimerPump: CuePump {
    let vsync = false
    private var timer: DispatchSourceTimer?
    private weak var driver: CueDriver?

    func frame(_ driver: CueDriver) { delayed(driver, ms: 0) }

    func delayed(_ driver: CueDriver, ms: Double) {
        self.driver = driver
        let source: DispatchSourceTimer
        if let timer {
            source = timer
        } else {
            // One handler for the pump's life: re-arming allocates nothing.
            source = DispatchSource.makeTimerSource(queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.driver?.wake() }
            }
            source.resume()
            timer = source
        }
        source.schedule(
            deadline: .now() + .nanoseconds(Int(ms * 1e6)),
            repeating: .never,
            leeway: .nanoseconds(500_000),
        )
    }

    func cancel() {
        timer?.schedule(deadline: .distantFuture, repeating: .never)
    }

    deinit { timer?.cancel() }
}

/// Record wakes for manual delivery with ``fire(at:)``.
@MainActor
final class CueManualPump: CuePump {
    let vsync: Bool
    /// Pending wake: nil = none, else the delay asked for (ms; 0 for a vsync frame).
    private(set) var pending: Double?
    private(set) var frameRequests = 0
    private(set) var delayedRequests = 0

    init(vsync: Bool) { self.vsync = vsync }

    func frame(_ driver: CueDriver) {
        frameRequests += 1
        pending = 0
    }

    func delayed(_ driver: CueDriver, ms: Double) {
        delayedRequests += 1
        pending = ms
    }

    func cancel() { pending = nil }

    func take() -> Double? {
        defer { pending = nil }
        return pending
    }
}

#if canImport(UIKit)
/// `CADisplayLink` frames for a foreground surface (iOS fullscreen): running
/// only inside ramps, paused otherwise; a step wake uses a one-shot timer.
@MainActor
final class CueDisplayLinkPump: NSObject, CuePump {
    let vsync = true
    private weak var driver: CueDriver?
    private var link: CADisplayLink?
    private let timer = CueTimerPump()
    private var hz = 60.0
    private var lastCap = -1
    private var requestedFrame = false

    func frame(_ driver: CueDriver) {
        self.driver = driver
        requestedFrame = true
        timer.cancel()
        if link == nil {
            let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
            l.add(to: .main, forMode: .common)
            link = l
            lastCap = -1
        }
        if let link {
            Self.applyRateCap(link, &lastCap, driver)
            if link.isPaused { link.isPaused = false }
        }
    }

    func delayed(_ driver: CueDriver, ms: Double) {
        requestedFrame = false
        if link?.isPaused == false { link?.isPaused = true }
        timer.delayed(driver, ms: ms)
    }

    func cancel() {
        requestedFrame = false
        if link?.isPaused == false { link?.isPaused = true }
        timer.cancel()
    }

    func invalidate() {
        requestedFrame = false
        link?.invalidate()
        link = nil
        lastCap = -1
        timer.cancel()
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let driver else {
            link.isPaused = true
            return
        }
        requestedFrame = false
        Self.applyRateCap(link, &lastCap, driver)
        Self.followRate(link, &hz, driver)
        let lead = (link.targetTimestamp - CACurrentMediaTime()) * 1000
        driver.wake(leadMs: lead)
        if !requestedFrame && !link.isPaused { link.isPaused = true }
    }
}
#else
/// macOS 14+: the view's display link (vsync frames on the screen the overlay
/// is on); macOS 13: the one-shot timer at 60 Hz.
@MainActor
final class CueDisplayLinkPump: NSObject, CuePump {
    private weak var driver: CueDriver?
    /// The view whose screen paces the link (set by the host view).
    weak var view: NSView?
    private var link: AnyObject?
    private let timer = CueTimerPump()
    private var hz = 60.0
    private var lastCap = -1
    private var requestedFrame = false

    var vsync: Bool {
        if #available(macOS 14, *) { return true }
        return false
    }

    func frame(_ driver: CueDriver) {
        self.driver = driver
        requestedFrame = true
        timer.cancel()
        if #available(macOS 14, *) {
            let l: CADisplayLink
            if let existing = link as? CADisplayLink {
                l = existing
            } else {
                guard let view else { return }
                l = view.displayLink(target: self, selector: #selector(tick(_:)))
                l.add(to: .main, forMode: .common)
                link = l
                lastCap = -1
            }
            Self.applyRateCap(l, &lastCap, driver)
            if l.isPaused { l.isPaused = false }
        } else {
            timer.delayed(driver, ms: 1000 / 60)
        }
    }

    func delayed(_ driver: CueDriver, ms: Double) {
        requestedFrame = false
        if #available(macOS 14, *) {
            if let l = link as? CADisplayLink, !l.isPaused { l.isPaused = true }
        }
        timer.delayed(driver, ms: ms)
    }

    func cancel() {
        requestedFrame = false
        if #available(macOS 14, *) {
            if let l = link as? CADisplayLink, !l.isPaused { l.isPaused = true }
        }
        timer.cancel()
    }

    func invalidate() {
        requestedFrame = false
        if #available(macOS 14, *) { (link as? CADisplayLink)?.invalidate() }
        link = nil
        lastCap = -1
        timer.cancel()
    }

    @available(macOS 14, *)
    @objc private func tick(_ link: CADisplayLink) {
        guard let driver else {
            link.isPaused = true
            return
        }
        requestedFrame = false
        Self.applyRateCap(link, &lastCap, driver)
        Self.followRate(link, &hz, driver)
        let lead = (link.targetTimestamp - CACurrentMediaTime()) * 1000
        driver.wake(leadMs: lead)
        if !requestedFrame && !link.isPaused { link.isPaused = true }
    }
}
#endif
