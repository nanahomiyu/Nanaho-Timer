import Darwin
import Foundation

struct ContinuousMonotonicClock {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    static func nowNs() -> UInt64 {
        let ticks = mach_continuous_time()
        return ticks * UInt64(timebase.numer) / UInt64(timebase.denom)
    }
}

actor DisciplinedClock {
    // Cross-platform contract: frame rate and scheduler-bound defaults
    // match the values passed on Windows (`core/sync.py` at
    // `DisciplinedClock(frame_rate_hz=120, scheduler_bound_ms=0.6)`)
    // and Android (`SharedRemoteClock.kt` at
    // `DisciplinedClock(frameRateHz = 120.0, schedulerBoundMs = 0.6)`).
    // Keeping them identical here means the same network uncertainty
    // produces the same GREEN/YELLOW/RED label on every platform.
    private let frameRateHz: Double
    private let schedulerBoundMsValue: Double
    private let presentationBoundMsValue: Double
    private var utcRefNs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000_000_000)
    private var monoRefNs: UInt64 = ContinuousMonotonicClock.nowNs()
    private var driftPpm: Double = 0
    private var networkBoundMs: Double = 35
    private var lastOffsetMs: Double = 0
    private var lastGoodSyncMonoNs: UInt64?
    private var slewStartMonoNs: UInt64?
    private var slewEndMonoNs: UInt64?
    private var slewTotalNs: Int64 = 0
    private var points: [(monoNs: UInt64, utcNs: Int64)] = []

    init(frameRateHz: Double = 120.0, schedulerBoundMs: Double = 0.6) {
        self.frameRateHz = frameRateHz
        self.schedulerBoundMsValue = schedulerBoundMs
        self.presentationBoundMsValue = max(1000.0 / frameRateHz / 2.0, 4.0)
    }

    func authoritativeUtcNs(monoNowNs: UInt64 = ContinuousMonotonicClock.nowNs()) -> Int64 {
        // ``Int64(bitPattern:)`` instead of ``Int64(_: UInt64)``: when a
        // caller passes a ``monoNowNs`` slightly *behind* ``monoRefNs``
        // (an NTP sample timestamp captured before a concurrent sync
        // round advanced the reference), the wrapping subtraction yields
        // a value near ``UInt64.max`` and the trapping ``Int64(...)``
        // initializer crashes the app. The bit-pattern reinterpretation
        // of the two's-complement wrap is exactly the signed difference,
        // so a small negative elapsed is handled gracefully. This was
        // the root cause of the re-sync button crash (see
        // ``applyObservation`` for the companion stale-sample guard).
        let elapsedNs = Int64(bitPattern: monoNowNs &- monoRefNs)
        let disciplined = utcRefNs + Int64(Double(elapsedNs) * (1 + driftPpm / 1_000_000))
        return disciplined + currentSlewNs(monoNowNs: monoNowNs)
    }

    /// Warm-start the disciplined clock from a persisted offset. Returns
    /// `true` when the seed was applied, `false` when the cache was stale.
    /// The state machine reports HOLDOVER (not UNSYNCED) after a
    /// successful seed; the first live NTP observation supersedes it.
    @discardableResult
    func seedFromCache(_ cache: OffsetCache, nowWallMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> Bool {
        guard cache.isFresh(nowWallMs: nowWallMs) else { return false }
        let nowMonoNs = ContinuousMonotonicClock.nowNs()
        materialize(at: nowMonoNs)
        let residualNs = Int64(cache.offsetMs * 1_000_000)
        if abs(cache.offsetMs) <= 50 {
            slewStartMonoNs = nowMonoNs
            slewEndMonoNs = nowMonoNs &+ 750_000_000
            slewTotalNs = residualNs
        } else {
            utcRefNs += residualNs
        }
        lastOffsetMs = cache.offsetMs
        driftPpm = clamp(cache.driftPpm, min: -200, max: 200)
        networkBoundMs = cache.seedUncertaintyMs(nowWallMs: nowWallMs)
        // Backdate 61 s so the state machine reports HOLDOVER — the
        // cached offset is strictly less trustworthy than a fresh NTP
        // observation, and the UI should reflect that until the first
        // real burst lands.
        lastGoodSyncMonoNs = nowMonoNs &- 61_000_000_000
        return true
    }

    /// Snapshot the current offset for persistence. Returns nil before the first sync.
    func snapshotCache() -> OffsetCache? {
        guard lastGoodSyncMonoNs != nil else { return nil }
        return OffsetCache(
            offsetMs: lastOffsetMs,
            uncertaintyMs: networkBoundMs,
            driftPpm: driftPpm,
            wallclockAtSaveUtcMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
    }

    func applyObservation(targetUtcNs: Int64, targetMonoNs: UInt64, networkBoundMs: Double) {
        // Out-of-order guard: concurrent sync rounds (the background
        // sync loop racing a user-initiated re-sync, or two re-sync
        // taps in quick succession) can deliver an observation whose
        // sample timestamp predates the reference a *newer* round
        // already installed. Applying it would (a) regress the clock
        // toward stale data and (b) append a backwards point into the
        // drift-regression window. Newer information has already won —
        // drop the stale sample. ``materialize`` keeps ``monoRefNs``
        // monotonically non-decreasing, so this single guard is enough
        // to keep every downstream ``&-`` subtraction non-wrapping.
        guard targetMonoNs >= monoRefNs else { return }
        materialize(at: targetMonoNs)
        let residualNs = targetUtcNs - utcRefNs
        let residualMs = Double(residualNs) / 1_000_000
        lastOffsetMs = residualMs
        self.networkBoundMs = networkBoundMs

        if abs(residualMs) <= 4 {
            slewStartMonoNs = targetMonoNs
            slewEndMonoNs = targetMonoNs &+ 750_000_000
            slewTotalNs = residualNs
        } else if abs(residualMs) <= 50 {
            let durationMs = min(max(abs(residualMs) / 4 * 1000, 1000), 10_000)
            slewStartMonoNs = targetMonoNs
            slewEndMonoNs = targetMonoNs &+ UInt64(durationMs * 1_000_000)
            slewTotalNs = residualNs
        } else {
            utcRefNs += residualNs
        }

        lastGoodSyncMonoNs = targetMonoNs
        points.append((targetMonoNs, targetUtcNs))
        if points.count > 32 {
            points.removeFirst(points.count - 32)
        }
        driftPpm = clamp(linearRegressionDriftPpm(points), min: -200, max: 200)
    }

    func status() -> SyncStatus {
        let nowMonoNs = ContinuousMonotonicClock.nowNs()
        let ageMs = lastGoodSyncMonoNs.map { Double(nowMonoNs &- $0) / 1_000_000 } ?? 999_999
        let driftBoundMs = abs(driftPpm) * ageMs / 1_000_000
        let presentationBoundMs = presentationBoundMsValue
        let schedulerBoundMs = schedulerBoundMsValue
        let uncertainty = networkBoundMs + driftBoundMs + presentationBoundMs + schedulerBoundMs
        // Thresholds match Python sync.py and Kotlin DisciplinedClock.kt.
        // GREEN = visible delta between any two devices is expected to land
        // inside one centisecond tick. YELLOW = one tick off is possible.
        // RED = visibly out of sync at the centisecond level.
        let state: String
        if lastGoodSyncMonoNs == nil {
            state = "UNSYNCED"
        } else if ageMs > 60_000 {
            state = "HOLDOVER"
        } else if uncertainty <= 12 {
            state = "GREEN"
        } else if uncertainty <= 25 {
            state = "YELLOW"
        } else {
            state = "RED"
        }
        return SyncStatus(
            state: state,
            networkBoundMs: networkBoundMs,
            driftBoundMs: driftBoundMs,
            presentationBoundMs: presentationBoundMs,
            schedulerBoundMs: schedulerBoundMs,
            uncertaintyMs: uncertainty,
            lastGoodSyncAgeMs: ageMs,
            lastOffsetMs: lastOffsetMs
        )
    }

    private func materialize(at monoNowNs: UInt64) {
        utcRefNs = authoritativeUtcNs(monoNowNs: monoNowNs)
        monoRefNs = monoNowNs
        slewStartMonoNs = nil
        slewEndMonoNs = nil
        slewTotalNs = 0
    }

    private func currentSlewNs(monoNowNs: UInt64) -> Int64 {
        guard let start = slewStartMonoNs, let end = slewEndMonoNs else { return 0 }
        if monoNowNs <= start { return 0 }
        if monoNowNs >= end { return slewTotalNs }
        let span = Double(end - start)
        let progress = Double(monoNowNs - start) / span
        return Int64(Double(slewTotalNs) * progress)
    }

    private func linearRegressionDriftPpm(_ values: [(monoNs: UInt64, utcNs: Int64)]) -> Double {
        guard values.count >= 2 else { return 0 }
        let baseX = Double(values.first!.monoNs)
        let baseY = Double(values.first!.utcNs)
        let xs = values.map { Double($0.monoNs) - baseX }
        let ys = values.map { Double($0.utcNs) - baseY }
        let xMean = xs.reduce(0, +) / Double(xs.count)
        let yMean = ys.reduce(0, +) / Double(ys.count)
        var numerator = 0.0
        var denominator = 0.0
        for index in xs.indices {
            let dx = xs[index] - xMean
            let dy = ys[index] - yMean
            numerator += dx * dy
            denominator += dx * dx
        }
        guard denominator != 0 else { return 0 }
        let slope = numerator / denominator
        return (slope - 1) * 1_000_000
    }

    private func clamp(_ value: Double, min minValue: Double, max maxValue: Double) -> Double {
        Swift.max(minValue, Swift.min(maxValue, value))
    }
}
