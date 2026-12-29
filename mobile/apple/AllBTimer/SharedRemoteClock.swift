import Combine
import Foundation
import NanahoCoreC
import os
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Process-unique monotonic identifier for clock sources (``SharedRemoteClock``
/// instances and injected snapshot clocks) so ``PracticeRoundTime`` only applies
/// a ``ClockSnapshot`` that shares its monotonic origin.
enum ClockSourceID {
    private static let counter = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    static func next() -> UInt64 {
        counter.withLock {
            $0 &+= 1
            return $0
        }
    }
}

/// One atomic reading of the disciplined clock: the monotonic instant, the
/// raw UTC reading from one immutable clock model at that instant, the manual
/// calibration lead, the clock revision that produced it, and the source id
/// identifying its monotonic origin.
struct ClockSnapshot: Equatable, Sendable {
    let monoNs: Int64
    let rawUtcNs: Int64
    let calibrationMs: Int64
    let revision: UInt64
    let sourceID: UInt64

    /// Calibrated display clock reading in milliseconds (unsnapped, for cues).
    @inline(__always) var displayMs: Double {
        Double(rawUtcNs) / 1e6 + Double(calibrationMs)
    }

    /// Frame-grid decision at `fps` derived from this exact snapshot.
    @inline(__always) func frameTick(fps: Int64) -> NanahoFrameTick {
        NanahoCore.frameTick(utcNs: rawUtcNs, leadMs: calibrationMs, fps: fps)
    }
}

/// Single source of truth for "what time is it, disciplined to true UTC"
/// for the entire Apple app.
///
/// Every timer surface reads this one disciplined clock: the self-driven
/// render loops (PiP card, macOS overlay) through ``frameTick(fps:)`` on the
/// frame grid, SwiftUI text (setup tile and preview, fullscreen)
/// through ``live``. Do not create a second clock in another view - that
/// would re-introduce the per-surface drift the Android `SharedRemoteClock`
/// explicitly fixed.
///
/// Time sync is the shared core's engine (docs/core-contracts.md section 10,
/// ``SyncEngine``) driven by ``SyncDriver`` on its own threads; this object
/// keeps the host half: the render model copy, the published status, warm-cache
/// persistence and the lifecycle hooks (resume, zone change, region change).
///
/// This object publishes only slow state (sync status, re-sync flag), so a
/// view that shows the sync chip does not redraw per frame. The per-frame
/// value lives on ``live``, whose loop runs only while a visible surface
/// asks for it.
@MainActor
final class SharedRemoteClock: ObservableObject {
    static let shared = SharedRemoteClock()

    /// Posted on the main queue when the display clock may have moved under a
    /// sleeping render loop (a sync round landed, calibration changed): the
    /// PiP and macOS overlay loops cancel their pending wake and re-tick, so
    /// they stay on the grid (contracts section 9, re-alignment).
    static let didRealign = Notification.Name("NanahoTimer.clockRealign")

    private nonisolated static let log = Logger(subsystem: "com.nanahotimer", category: "NanahoSync")

    /// Per-frame display instant for SwiftUI text surfaces, demand-driven.
    let live: LiveClock

    /// Unique identifier for this clock instance's monotonic/UTC domain.
    nonisolated let sourceID: UInt64

    /// Atomic snapshot closure for worker queues and cue drivers: captures one
    /// `(model, calibrationMs, revision)` copy and evaluates it at one monotonic
    /// instant without touching the main actor or the engine lock.
    nonisolated let snapshotSource: @Sendable () -> ClockSnapshot

    /// Current revision closure for ``FrameGridScheduler`` workers/deliveries.
    nonisolated let revisionSource: @Sendable () -> UInt64

    /// ``frameTick(fps:)`` as a closure for a ``FrameGridScheduler`` worker
    /// queue: it reads the model copy and the lock-boxed calibration, so it
    /// never needs the main actor.
    nonisolated let frameTickSource: @Sendable (Int64) -> NanahoFrameTick

    @Published private(set) var status: SyncStatus
    @Published private(set) var bundledFontAvailable: Bool = false
    /// True while a manual round (Re-sync button, region change) is in
    /// flight: the engine's `manual_busy`. The setup screen disables the
    /// Re-sync button off it; the engine itself ignores a second request.
    @Published private(set) var isResyncing: Bool = false

    private struct ClockState: Sendable {
        var model: NanahoClockModel
        var calibrationMs: Int64 = 0
        var revision: UInt64 = 0
    }

    /// Serialises every engine call (the driver thread and the short calls
    /// below); never held across I/O.
    private nonisolated let engineLock: NSLock
    private nonisolated let engine: SyncEngine
    /// Immutable copy of the engine's clock model paired with the manual
    /// calibration lead and a monotonic revision counter, replaced atomically
    /// after each sync round or calibration edit. Render reads take this box
    /// (a few ns) and the pure core read, never the engine or its lock.
    private nonisolated let state: OSAllocatedUnfairLock<ClockState>
    let driver: SyncDriver
    private nonisolated let monoNow: @Sendable () -> Int64
    private let wallNow: @Sendable () -> Int64
    #if os(iOS)
    private(set) lazy var use = ClockUse(park: { [driver] in driver.park() }, awake: { [weak self] in self?.onDeviceAwake() })
    #endif
    /// Bumped on every status publish, so the deferred slew-end refresh never
    /// overwrites a newer status.
    private var statusGeneration = 0
    private var started = false
    private var tzId: String?
    private var persistCache: (@Sendable (OffsetCache) -> Void)?
    private var observers: [NSObjectProtocol] = []

    init(
        monoNow: @escaping @Sendable () -> Int64 = { ContinuousMonotonicClock.nowNs() },
        wallNow: @escaping @Sendable () -> Int64 = { WallClock.nowNs() },
        awakeNow: @escaping @Sendable () -> Int64 = { AwakeMonotonicClock.nowNs() },
        probe: UdpProbe = UdpProbe()
    ) {
        self.monoNow = monoNow
        self.wallNow = wallNow
        let sourceID = ClockSourceID.next()
        self.sourceID = sourceID
        let mono = monoNow()
        let tz = TimeZone.current.identifier
        let engine = SyncEngine(
            mono: mono, wall: wallNow(), detected: NanahoCore.selectPoolByTz(tz), forced: -1,
        )
        let state = OSAllocatedUnfairLock<ClockState>(initialState: ClockState(model: engine.clock()))
        let lock = NSLock()
        self.engineLock = lock
        self.engine = engine
        self.state = state
        self.tzId = tz
        self.status = SyncStatus(engine.status(mono: mono))
        self.driver = SyncDriver(engine: engine, lock: lock, mono: monoNow, probe: probe)
        let sleepWatch = SleepWatch(continuousNs: monoNow, awakeNs: awakeNow)
        let snapSource: @Sendable () -> ClockSnapshot = {
            let s = state.withLock { $0 }
            let mono = monoNow()
            return ClockSnapshot(
                monoNs: mono,
                rawUtcNs: NanahoCore.clockUtcNs(s.model, mono: mono),
                calibrationMs: s.calibrationMs,
                revision: s.revision,
                sourceID: sourceID,
            )
        }
        let revSource: @Sendable () -> UInt64 = { state.withLock { $0.revision } }
        let source: @Sendable (Int64) -> NanahoFrameTick = { fps in
            snapSource().frameTick(fps: fps)
        }
        self.snapshotSource = snapSource
        self.revisionSource = revSource
        self.frameTickSource = source
        self.live = LiveClock(
            tick: source,
            scheduler: FrameGridScheduler(
                label: "live",
                snapshot: snapSource,
                currentRevision: revSource,
            ),
        )
        self.bundledFontAvailable = FontLoader.bundledFontAvailable
        driver.onRound = { [weak self] report in
            // Driver thread: copy the model first and bump the revision so
            // every render read sees the round atomically and any in-flight
            // pre-step frame is recognized as stale, then hop to main for the
            // published state.
            let (clock, snapshot, busy) = lock.withLock {
                (
                    engine.clock(),
                    report.persist
                        ? engine.snapshot(mono: monoNow(), wall: wallNow()) : nil,
                    engine.manualBusy(),
                )
            }
            state.withLock {
                $0.model = clock
                $0.revision &+= 1
            }
            Task { @MainActor [weak self] in self?.roundFinished(report, snapshot: snapshot, manualBusy: busy) }
        }
        // Driver thread, before every poll and before replies reach the
        // engine: a device sleep since the last check goes to the engine at
        // once with the wake instant (contracts 10.1), which reads HOLDOVER
        // with the sleep in its bound, refuses replies to requests sent before
        // it and queues a round, before the driver plans its next Send.
        driver.beforeStep = { [weak self, weak driver] in
            guard let driver, let resume = sleepWatch.check() else { return }
            let result = lock.withLock { () -> (NanahoSyncStatus, Bool)? in
                guard driver.onResume(sleptNs: resume.sleptNs, atMono: resume.atMono) else { return nil }
                return (engine.status(mono: monoNow()), engine.manualBusy())
            }
            guard let (status, busy) = result else { return }
            Self.log.info("resume after \(Double(resume.sleptNs) / 1e9, format: .fixed(precision: 1)) s of sleep; re-syncing")
            Task { @MainActor [weak self] in self?.resumed(status, manualBusy: busy) }
        }
    }

    /// One atomic reading of the clock model, monotonic instant, calibration
    /// lead and revision, from any thread.
    nonisolated func snapshot() -> ClockSnapshot {
        snapshotSource()
    }

    /// Monotonic revision bumped on every clock model swap or calibration edit.
    nonisolated var revision: UInt64 {
        state.withLock { $0.revision }
    }

    /// The frame-grid decision for a render loop at `fps`, from any thread:
    /// reads the clock model copy at call time, never a value published on
    /// the main actor.
    nonisolated func frameTick(fps: Int64) -> NanahoFrameTick {
        frameTickSource(fps)
    }

    /// The raw disciplined reading (UTC ns) at monotonic `mono`, from any
    /// thread.
    nonisolated func utcNs(mono: Int64? = nil) -> Int64 {
        let s = state.withLock { $0 }
        return NanahoCore.clockUtcNs(s.model, mono: mono ?? monoNow())
    }

    /// The manual-calibration lead (ms) as currently applied, from any thread.
    nonisolated var calibrationLeadMs: Int64 { state.withLock { $0.calibrationMs } }

    /// The current display instant (calibrated, centisecond-snapped) for a
    /// one-off read, from any thread.
    nonisolated func displayNowUtcMs() -> Int64 {
        let snap = snapshot()
        return Self.displayUtcMs(rawUtcNs: snap.rawUtcNs, calibrationMs: snap.calibrationMs)
    }

    /// The clock moved under any sleeping render loop: re-tick them now.
    private func realign() {
        live.realign()
        NotificationCenter.default.post(name: Self.didRealign, object: self)
    }

    /// One-shot configuration for warm start + regional pool. Must be
    /// awaited before `ensureStarted()` so the seeded offset is in place
    /// before the first sync round fires. Subsequent calls (including
    /// from secondary activities) are no-ops.
    func configureWarmStart(
        seedCache: OffsetCache?,
        tzId: String?,
        syncRegion: SyncRegion = .detect,
        persist: (@Sendable (OffsetCache) -> Void)?,
    ) async {
        guard !started else { return }
        self.tzId = tzId
        persistCache = persist
        let mono = monoNow()
        let (seeded, clock, newStatus) = engineLock.withLock {
            driver.setRegion(
                detected: NanahoCore.selectPoolByTz(tzId), forced: NanahoCore.forcedFamily(syncRegion.rawValue),
            )
            let seeded = seedCache.map { engine.seed($0, mono: mono, wall: wallNow()) } ?? false
            return (seeded, engine.clock(), engine.status(mono: mono))
        }
        if seeded {
            state.withLock {
                $0.model = clock
                $0.revision &+= 1
            }
            publish(newStatus)
            realign()
        }
    }

    /// Apply a user-selected sync-region override mid-session: the engine
    /// starts a round against the new pool at once. ``detect`` clears the
    /// override and returns to timezone-based selection.
    func setSyncRegion(_ region: SyncRegion) {
        isResyncing = engineLock.withLock {
            driver.setRegion(detected: NanahoCore.selectPoolByTz(tzId), forced: NanahoCore.forcedFamily(region.rawValue))
            return engine.manualBusy()
        }
        driver.wake()
    }

    /// OS zone change (travel): refreshes the detected pool. The battle-time
    /// math follows the zone through `TimerAppModel`, not this.
    func setTimeZone(_ id: String?) {
        guard id != tzId else { return }
        tzId = id
        driver.clearAddressCache()
        engineLock.withLock { engine.setDetected(NanahoCore.selectPoolByTz(id)) }
        driver.wake()
    }

    /// Apply the manual-calibration lead in real time. Sanitised here so a
    /// raw value can never push the lead out of the ±1 s contract. Every
    /// render loop re-ticks at once on the moved grid, so the PiP / overlay /
    /// fullscreen / setup surfaces shift immediately. Persistence is the
    /// caller's job (`TimerAppModel` writes UserDefaults).
    func setCalibrationMs(_ ms: Int64) {
        let sanitized = SessionTimeline.sanitizeCalibrationMs(ms)
        let changed = state.withLock { s -> Bool in
            guard s.calibrationMs != sanitized else { return false }
            s.calibrationMs = sanitized
            s.revision &+= 1
            return true
        }
        if changed { realign() }
    }

    /// Call once early in app startup. Subsequent calls are no-ops.
    func ensureStarted() {
        guard !started else { return }
        started = true
        driver.start()
        #if os(iOS)
        use.observe()
        #elseif os(macOS)
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onDeviceAwake() }
        })
        #endif
    }

    nonisolated deinit { driver.stop() }

    /// Back from background / sleep. A device sleep is caught by the driver's
    /// suspend check (HOLDOVER + a round at once, contracts 10.1); an app that
    /// was only backgrounded (the device stayed awake) re-syncs now when its
    /// clock went stale (HOLDOVER), otherwise the engine's schedule stands.
    func onDeviceAwake() {
        let recovery: (NanahoSyncStatus, Bool)? = driver.resume {
            engineLock.withLock {
                let reading = engine.status(mono: monoNow())
                guard SyncState(code: reading.state) == .holdover else { return nil }
                if !engine.manualBusy() { engine.requestResync() }
                return (reading, engine.manualBusy())
            }
        }
        if let (status, busy) = recovery {
            publish(status)
            isResyncing = busy
        }
        // A healthy foreground transition must preserve PiP's queued video.
        // Sleep and completed recovery rounds post their own realignments.
        live.realign()
    }

    /// Triggered by the "Re-sync now" button on the setup screen. The engine
    /// runs one manual round at a time (`manual_busy`); a tap while one is in
    /// flight is ignored.
    func requestImmediateResync() {
        let accepted = engineLock.withLock {
            guard !engine.manualBusy() else { return false }
            engine.requestResync()
            return true
        }
        guard accepted else { return }
        isResyncing = true
        manualResyncs.send()
        driver.wake()
    }

    /// One per accepted Re-sync press. The rounds the clock starts itself (a resume from
    /// HOLDOVER, a Sync Region change) raise ``isResyncing`` too but never send here:
    /// Nanaho's Re-sync intro follows the user's press only.
    let manualResyncs = PassthroughSubject<Void, Never>()

    /// The setup chip's re-read (every 2 s while the setup screen is looked
    /// at): a round publishes the status once, but its bound grows until the
    /// next one (holdover, the drift bound). Only the reading changes: no
    /// re-align, and a pending slew-end publish still lands.
    func refreshStatus() {
        let s = SyncStatus(engineLock.withLock { engine.status(mono: monoNow()) })
        if s != status { status = s }
    }

    // MARK: Private

    private func publish(_ s: NanahoSyncStatus) {
        status = SyncStatus(s)
        statusGeneration &+= 1
    }

    private func resumed(_ s: NanahoSyncStatus, manualBusy: Bool) {
        publish(s)
        isResyncing = manualBusy
        realign()
    }

    private func roundFinished(_ report: NanahoSyncReport, snapshot: OffsetCache?, manualBusy: Bool) {
        publish(report.status)
        isResyncing = manualBusy
        realign()
        // The status carries the slew still to land (contracts 10.4); publish
        // the settled one when the slew ends instead of at the next round.
        let slewLeftNs = state.withLock { $0.model.slew_end } &- monoNow()
        if slewLeftNs > 0 {
            let generation = statusGeneration
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(slewLeftNs) &+ 1_000_000)
                guard let self, self.statusGeneration == generation else { return }
                self.publish(self.engineLock.withLock { self.engine.status(mono: self.monoNow()) })
            }
        }
        let kind = NanahoCore.roundKindName(report.kind)
        let family = NanahoCore.familyName(report.family)
        let s = report.status
        Self.log.info(
            "round \(kind, privacy: .public) \(family, privacy: .public) \(NanahoCore.stateName(self.status.state.rawValue), privacy: .public) +/-\(s.uncertainty_ms, format: .fixed(precision: 1)) ms accepted=\(report.accepted) samples=\(report.samples) offset=\(s.last_offset_ms, format: .fixed(precision: 1)) ms",
        )
        if let snapshot, let persist = persistCache { persist(snapshot) }
    }

    /// The published display instant: the shared core floors the reading to
    /// ms (a negative instant must not truncate toward zero), adds the
    /// calibration lead and snaps to the centisecond, like every other host.
    nonisolated static func displayUtcMs(rawUtcNs: Int64, calibrationMs: Int64) -> Int64 {
        NanahoCore.displayUtcMs(utcNs: rawUtcNs, leadMs: calibrationMs)
    }
}

/// The per-frame display instant for SwiftUI text, published only while some
/// visible surface asks for it (setup tile and preview, iOS
/// fullscreen), at the fastest rate asked for, on the frame grid. With no demand
/// the loop does not run at all: a backgrounded app, an app whose only live
/// surface is the PiP card or the macOS overlay (they drive themselves), or a
/// setup window behind them costs nothing here.
@MainActor
final class LiveClock: ObservableObject {
    enum Consumer: Hashable, Sendable {
        case setup
        case sheet
        case fullscreen
        /// Practice introduction step 2 (the player's timer on the display clock).
        case practiceIntro
    }

    /// The last rendered frame instant (calibrated, centisecond-snapped).
    @Published private(set) var nowUtcMs: Int64

    private let tick: @Sendable (Int64) -> NanahoFrameTick
    private var demand: [Consumer: Int64] = [:]
    /// Wakes and picks frames off the main thread; only the publish runs
    /// here.
    let scheduler: FrameGridScheduler
    private var running = false

    init(tick: @escaping @Sendable (Int64) -> NanahoFrameTick, scheduler: FrameGridScheduler? = nil) {
        self.tick = tick
        self.nowUtcMs = tick(SessionTimeline.overlayFpsDefault).render_ms
        self.scheduler = scheduler ?? FrameGridScheduler(label: "live", tick: tick)
        self.scheduler.onFrame = { [weak self] renderMs in self?.publish(renderMs) }
    }

    /// Rate of the setup screen's live text (synced clock tile, offset
    /// previews), the Windows `setupLiveRate` rule (`ui/src/lib/liveRate.ts`):
    /// it is a settings screen, so it never outpaces the timer surface and
    /// backs off when nobody is looking at it. Focused: the surface rate.
    /// Visible but not focused (the user is in the game): 1 Hz, or stopped
    /// while the overlay is up (the overlay is the timer then). Hidden or
    /// backgrounded: stopped. nil means stopped.
    nonisolated static func setupRate(fps: Int64, focused: Bool, visible: Bool, overlayActive: Bool) -> Int64? {
        guard visible else { return nil }
        if focused { return fps }
        return overlayActive ? nil : unfocusedSetupHz
    }

    nonisolated static let unfocusedSetupHz: Int64 = 1

    /// The loop's rate: the fastest grid any consumer asks for, nil when none.
    var activeFps: Int64? {
        demand.values.max { nanahoGridRate($0) < nanahoGridRate($1) }
    }

    /// `fps` nil withdraws the consumer. A change restarts the loop at once.
    func setDemand(_ consumer: Consumer, fps: Int64?) {
        guard demand[consumer] != fps else { return }
        let before = activeFps
        demand[consumer] = fps
        if activeFps != before { restart() }
    }

    func realign() {
        if running { restart() }
    }

    private func restart() {
        guard let fps = activeFps else {
            if running { scheduler.stop() }
            running = false
            return
        }
        // Publish the current frame now, so a surface that just appeared (or
        // a clock that just moved) never shows the instant from when the loop
        // last ran; the scheduler takes it from there on its own queue.
        publish(tick(fps).render_ms)
        scheduler.start(fps: fps)
        running = true
    }

    private func publish(_ renderMs: Int64) {
        if renderMs != nowUtcMs { nowUtcMs = renderMs }
    }
}

/// Grid rate of an fps value (core `grid_rate_hz`): 1-99 run their own grid,
/// anything else the centisecond grid.
func nanahoGridRate(_ fps: Int64) -> Int64 {
    (1..<100).contains(fps) ? fps : 100
}

extension View {
    /// Ask ``LiveClock`` for frames at `fps` while this view is on screen
    /// (nil = none). One call site per consumer: two views declaring the same
    /// consumer would withdraw each other's demand on disappear.
    func liveClockDemand(_ consumer: LiveClock.Consumer, fps: Int64?) -> some View {
        task(id: fps) {
            SharedRemoteClock.shared.live.setDemand(consumer, fps: fps)
        }
        .onDisappear {
            SharedRemoteClock.shared.live.setDemand(consumer, fps: nil)
        }
    }
}
