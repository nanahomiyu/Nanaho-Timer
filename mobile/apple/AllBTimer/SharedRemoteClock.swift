import Foundation
import Combine

/// Single source of truth for "what time is it, disciplined to true UTC"
/// for the entire Apple app.
///
/// Every timer surface (setup screen read-out, PiP card, fullscreen mode)
/// subscribes to `nowUtcMs` here. Do not create a second clock loop in
/// another view — that would re-introduce the per-surface drift the
/// Android `SharedRemoteClock` explicitly fixed.
@MainActor
final class SharedRemoteClock: ObservableObject {
    static let shared = SharedRemoteClock()

    @Published private(set) var nowUtcMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    @Published private(set) var status: SyncStatus = .unsynced
    @Published private(set) var bundledFontAvailable: Bool = false
    /// True while a user-initiated re-sync round is in flight. The
    /// setup screen disables the Re-sync button off this flag —
    /// without serialization, button taps would spawn unbounded
    /// concurrent sync Tasks, and interleaved rounds could hand the
    /// disciplined clock out-of-order observations (see
    /// ``DisciplinedClock``'s stale-sample guard for the crash this
    /// would produce).
    @Published private(set) var isResyncing: Bool = false

    private let clock: DisciplinedClock
    private let ntp: NTPClient
    private var tickTask: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var started = false
    private var coldStartPool: String = SharedRemoteClock.fallbackProvider
    /// Non-nil when the user forced a sync region from the setup screen.
    /// Mirrors the Windows ``AppSettings.sync_region`` escape hatch: the
    /// override governs the NTP pool ONLY — timer / battle-time math
    /// always uses the real OS timezone. When set it replaces the
    /// cold-start pool, the steady-state primary, AND the widen target
    /// (a forced regional pool keeps mainland users off GFW-blackholed
    /// hosts even in steady state).
    private var forcedPool: String?
    private var persistCache: (@Sendable (OffsetCache) -> Void)?
    private var lastPersistMono: UInt64 = 0
    /// Manual-calibration lead in ms (signed), folded into the published
    /// `nowUtcMs` before the centisecond snap so every timer surface
    /// (PiP card, fullscreen, setup tile) shifts together. Default 0 =
    /// render the disciplined clock unchanged, matching Windows. Sanitised
    /// on write by `setCalibrationMs`; seeded from `TimerAppModel` on
    /// bootstrap.
    private var calibrationMs: Int64 = 0

    private static let primaryProvider = "cloudflare-ntp"
    private static let fallbackProvider = "auto"
    // Cross-platform contract — see Python `core/sync.py::MIN_CONSENSUS_SERVERS`.
    // Cold-start path widens to `auto` when fewer servers agreed within the
    // falseticker threshold; below this floor the median has nothing to
    // disagree with and a single low-RTT operator could lock GREEN alone.
    private static let minConsensusServers = 3
    /// Persist the offset cache at most this often (in ns).
    private static let persistIntervalNs: UInt64 = 30_000_000_000

    private init() {
        // Cross-platform contract: keep these numbers identical to the
        // Windows launcher (`frame_rate_hz=120, scheduler_bound_ms=0.6`)
        // and Android SharedRemoteClock so the uncertainty model labels
        // the same network the same way on every platform.
        self.clock = DisciplinedClock(frameRateHz: 120.0, schedulerBoundMs: 0.6)
        self.ntp = NTPClient()
        self.bundledFontAvailable = FontLoader.bundledFontAvailable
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
        coldStartPool = NTPClient.selectPoolByTz(tzId)
        forcedPool = syncRegion.forcedPoolFamily
        persistCache = persist
        if let seedCache, await clock.seedFromCache(seedCache) {
            self.status = await clock.status()
        }
    }

    /// Apply a user-selected sync-region override mid-session and fire
    /// an immediate re-sync against the newly-forced pool. ``detect``
    /// clears the override and returns to timezone-based selection.
    func setSyncRegion(_ region: SyncRegion) {
        forcedPool = region.forcedPoolFamily
        requestImmediateResync()
    }

    /// Apply the manual-calibration lead in real time. Sanitised here so a
    /// raw value can never push the lead out of the ±1 s contract. The next
    /// tick (≤10 ms away) re-publishes `nowUtcMs` with the new lead, so the
    /// PiP / fullscreen / setup surfaces shift immediately. Persistence is
    /// the caller's job (`TimerAppModel` writes UserDefaults).
    func setCalibrationMs(_ ms: Int64) {
        calibrationMs = SessionTimeline.sanitizeCalibrationMs(ms)
    }

    /// Call once early in app startup. Subsequent calls are no-ops.
    func ensureStarted() {
        guard !started else { return }
        started = true
        tickTask = Task(priority: .userInitiated) { [weak self] in
            await self?.runTickLoop()
        }
        syncTask = Task(priority: .background) { [weak self] in
            await self?.runSyncLoop()
        }
    }

    /// Triggered by the "Re-sync now" button on the setup screen (and
    /// by a sync-region change).
    ///
    /// Serialized: while one user-initiated round is in flight further
    /// requests are ignored. Without serialization, button spamming
    /// would spawn an unbounded Task per tap with ``rounds: 2,
    /// burstSize: 5`` against all 8 ``auto`` hosts — dozens of
    /// concurrent rounds whose interleaved observations could reach
    /// ``DisciplinedClock.applyObservation`` out of monotonic order and
    /// trap (crash) in the elapsed-time conversion.
    /// Cross-platform contract: rounds=2, burst=5 matches Python
    /// sync_service.py and Android SharedRemoteClock.kt. Manual re-sync
    /// does NOT skip NICT because it is user-initiated (rare) and needs
    /// the full pool for best accuracy.
    func requestImmediateResync() {
        guard !isResyncing else { return }
        isResyncing = true
        Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let newStatus = await self.ntp.sync(
                clock: self.clock,
                providerFamily: self.forcedPool ?? Self.fallbackProvider,
                rounds: 2,
                burstSize: 5,
            )
            // ``self`` is ``@MainActor``-isolated and the resume of
            // this Task lands on the main actor's executor, so the
            // assignment runs on the main thread without an actor hop.
            self.status = newStatus
            self.isResyncing = false
        }
    }

    // MARK: Private

    private func runTickLoop() async {
        var lastPublished: Int64 = .min
        while !Task.isCancelled {
            let nowNs = await clock.authoritativeUtcNs()
            let snapped = snapToCentisecond(Int64(nowNs / 1_000_000) + calibrationMs)
            if snapped != lastPublished {
                // Direct assignment — this method is ``@MainActor``-
                // isolated so the write lands on the main thread
                // without an actor hop. Using ``await MainActor.run``
                // would submit a job to the main actor's executor on
                // every centisecond tick (10 ms cadence), adding
                // measurable scheduling overhead.
                self.nowUtcMs = snapped
                lastPublished = snapped
            }
            let sleepMs = delayToNextCentisecondMs(rawNowUtcMs: Int64(nowNs / 1_000_000))
            // Catch ``CancellationError`` explicitly so the loop exits
            // immediately on Task cancellation. ``try?`` swallowed the
            // error, allowing one extra ``clock.authoritativeUtcNs()``
            // call after cancellation before ``Task.isCancelled``
            // re-evaluated at the top of the loop.
            do {
                try await Task.sleep(for: .milliseconds(sleepMs))
            } catch {
                return
            }
        }
    }

    private func runSyncLoop() async {
        var first = true
        while !Task.isCancelled {
            let newStatus: SyncStatus
            if first {
                // iburst on cold start: 4 packets per host spaced 2 s
                // apart against the regional subset. Falls back to the
                // universal `auto` pool whenever the regional subset
                // fails to produce a Byzantine consensus — that is,
                // fewer than minConsensusServers agreed within the
                // falseticker threshold, OR the round landed in
                // UNSYNCED / RED. With < 3 agreeing servers the median
                // has no peers to disagree with, so the state machine
                // could lock GREEN onto a single low-RTT operator.
                // Self-corrects VPN users whose timezone hint lies.
                // A user-forced region replaces the tz-detected pool AND
                // suppresses the widen-to-auto fallback: the override
                // exists precisely for users whose auto-detection is
                // wrong (e.g. mainland users who must stay off
                // GFW-blackholed Google/NIST hosts in the auto union).
                let startPool = forcedPool ?? coldStartPool
                var regional = await ntp.sync(
                    clock: clock,
                    providerFamily: startPool,
                    rounds: 1,
                    burstSize: NTPClient.iburstPacketsPerHost,
                    intraProbeSpacingMs: NTPClient.iburstIntraProbeSpacingMs,
                )
                let weakConsensus = regional.acceptedServerCount < Self.minConsensusServers
                let needsWiden = regional.state == "UNSYNCED" || regional.state == "RED" || weakConsensus
                if needsWiden && forcedPool == nil && startPool != Self.fallbackProvider {
                    regional = await ntp.sync(
                        clock: clock,
                        providerFamily: Self.fallbackProvider,
                        rounds: 1,
                        burstSize: NTPClient.iburstPacketsPerHost,
                        intraProbeSpacingMs: NTPClient.iburstIntraProbeSpacingMs,
                    )
                }
                newStatus = regional
            } else {
                let uncertainty = status.uncertaintyMs
                // Steady state honours the forced region too — Windows
                // semantics: "a forced regional pool keeps mainland
                // users off GFW hosts even in steady state".
                let isWidened = uncertainty > 18
                let provider = forcedPool ?? (isWidened ? Self.fallbackProvider : Self.primaryProvider)
                let burst = isWidened ? 5 : (uncertainty > 8 ? 4 : 3)
                // Exclude NICT from the widened path to respect its
                // ≤ 20 req/hr/client public-pool policy. Cross-platform
                // contract — matches Python sync_service.py and Android
                // SharedRemoteClock.kt.
                let skipHosts = isWidened ? NTPClient.steadyStateSkipHosts : []
                var primary = await ntp.sync(
                    clock: clock,
                    providerFamily: provider,
                    rounds: 1,
                    burstSize: burst,
                    skipHosts: skipHosts,
                )
                if primary.state == "UNSYNCED" {
                    primary = await ntp.sync(
                        clock: clock,
                        providerFamily: forcedPool ?? Self.fallbackProvider,
                        rounds: 1,
                        burstSize: 5,
                        skipHosts: NTPClient.steadyStateSkipHosts,
                    )
                }
                newStatus = primary
            }
            // Direct assignment — this method is ``@MainActor``-isolated
            // so the write lands on the main thread without an actor
            // hop. See ``runTickLoop`` for the same fix.
            self.status = newStatus
            await maybePersistOffsetCache(status: newStatus)
            first = false
            // Cross-platform sleep ladder — identical values and logic on
            // Python sync_service.py and Android SharedRemoteClock.kt.
            // Switches on uncertainty *value* (not state label) so a GREEN
            // state at 11 ms uncertainty sleeps the same as YELLOW at 11 ms.
            // At 50 ppm drift floor, 60 s adds only 3 ms of drift — well
            // under the 12 ms GREEN ceiling. The 15/30/60 s ladder lets
            // the cellular radio enter idle between polls.
            let sleepMs: Int = {
                if newStatus.state == "UNSYNCED" || newStatus.uncertaintyMs > 20 {
                    return 15_000
                } else if newStatus.uncertaintyMs > 10 {
                    return 30_000
                } else {
                    return 60_000
                }
            }()
            // Same ``CancellationError`` handling as ``runTickLoop``.
            do {
                try await Task.sleep(for: .milliseconds(sleepMs))
            } catch {
                return
            }
        }
    }

    private func maybePersistOffsetCache(status: SyncStatus) async {
        if status.state == "UNSYNCED" || status.state == "HOLDOVER" { return }
        guard let persist = persistCache else { return }
        let nowMono = ContinuousMonotonicClock.nowNs()
        if nowMono &- lastPersistMono < Self.persistIntervalNs { return }
        guard let snapshot = await clock.snapshotCache() else { return }
        persist(snapshot)
        lastPersistMono = nowMono
    }

    private func snapToCentisecond(_ nowUtcMs: Int64) -> Int64 {
        ((nowUtcMs + 5) / 10) * 10
    }

    private func delayToNextCentisecondMs(rawNowUtcMs: Int64) -> Int {
        let remainder = ((rawNowUtcMs % 10) + 10) % 10
        return remainder == 0 ? 10 : Int(10 - remainder)
    }
}
