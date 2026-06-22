import Foundation

/// Warm-start offset snapshot persisted across launches. A fresh cache
/// lets `DisciplinedClock` come up in HOLDOVER on cold start rather than
/// SEARCHING, so the first NTP packet collapses uncertainty to GREEN in
/// one RTT instead of a full burst pipeline.
///
/// Cross-platform contract: the field layout is identical to Python
/// `sync.OffsetCache` and Android `ConfigStore` prefs. Mirror any schema
/// change on all three platforms.
struct OffsetCache: Equatable, Sendable {
    static let maxAgeSeconds: TimeInterval = 7 * 24 * 3600
    static let driftFloorPpm: Double = 50

    let offsetMs: Double
    let uncertaintyMs: Double
    let driftPpm: Double
    let wallclockAtSaveUtcMs: Int64

    func ageSeconds(nowWallMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> TimeInterval {
        max(Double(nowWallMs - wallclockAtSaveUtcMs) / 1000.0, 0)
    }

    func isFresh(nowWallMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> Bool {
        ageSeconds(nowWallMs: nowWallMs) < Self.maxAgeSeconds
    }

    /// RSS of the saved uncertainty and drift-over-age, plus a 50 ppm
    /// safety floor so a device with artificially-low measured drift
    /// still reports an honest bound after sitting unpowered.
    func seedUncertaintyMs(nowWallMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> Double {
        let ageSec = ageSeconds(nowWallMs: nowWallMs)
        let driftBoundMs = abs(driftPpm) * ageSec * 1000.0 / 1_000_000.0
        let rss = (uncertaintyMs * uncertaintyMs + driftBoundMs * driftBoundMs).squareRoot()
        let floorMs = Self.driftFloorPpm * ageSec * 1000.0 / 1_000_000.0
        return rss + floorMs
    }
}

/// `UserDefaults`-backed persistence for the warm-start cache. Keys live
/// under the `NanahoTimer.offsetCache.*` namespace, alongside the theme
/// preference in `ThemeManager`.
enum OffsetCacheStore {
    private static let offsetKey = "NanahoTimer.offsetCache.offsetMs"
    private static let uncertaintyKey = "NanahoTimer.offsetCache.uncertaintyMs"
    private static let driftKey = "NanahoTimer.offsetCache.driftPpm"
    private static let wallclockKey = "NanahoTimer.offsetCache.wallclockAtSaveUtcMs"

    /// Sanity bounds for numeric fields. A NaN/Inf in any of them would
    /// poison ``DisciplinedClock.seedFromCache`` (offset is converted to
    /// Int64, drift/uncertainty enter clock math), and out-of-range
    /// magnitudes that survive the cast would still be useless: a
    /// >1-day offset or 1000-ppm drift means the cache is corrupted, not
    /// a real warm-start hint. Drop the cache entirely and fall back to
    /// a cold sync rather than feed garbage into the clock.
    private static let maxAbsOffsetMs: Double = 24 * 3600 * 1000
    private static let maxUncertaintyMs: Double = 24 * 3600 * 1000
    private static let maxAbsDriftPpm: Double = 1000

    static func load(from defaults: UserDefaults = .standard) -> OffsetCache? {
        // UserDefaults returns 0 for missing keys, so first check the
        // key actually exists — a real timestamp of 0 is functionally
        // impossible (1970-01-01) and would be discarded as stale anyway.
        guard defaults.object(forKey: wallclockKey) != nil else { return nil }
        // Read the wallclock as Double and cast to Int64. Old installs
        // (pre-Batch-6) wrote this via the ``set(_: Any?, forKey:)``
        // overload boxing an Int64 into NSNumber; ``double(forKey:)``
        // reads that NSNumber's ``doubleValue``, which round-trips
        // exactly because Unix-epoch milliseconds (~1.7e12 today) fit
        // in Double's 2^53 mantissa with ~3 orders of magnitude of
        // headroom. New installs (post-Batch-6) write Double directly,
        // matching the Python schema. Guard against a manually-edited
        // or otherwise-corrupted UserDefaults value before truncating
        // — a non-finite or negative value would silently produce a
        // bogus timestamp that ``isFresh`` could not distinguish from
        // a stale cache.
        let rawWallclock = defaults.double(forKey: wallclockKey)
        guard rawWallclock.isFinite, rawWallclock >= 0 else { return nil }
        // Validate every numeric field, not just the wallclock. A
        // backup restore, manually-edited defaults, or a previous
        // bad-state persist could leave NaN/Inf in any of these; the
        // wallclock-only guard above is necessary but not sufficient.
        let offsetMs = defaults.double(forKey: offsetKey)
        let uncertaintyMs = defaults.double(forKey: uncertaintyKey)
        let driftPpm = defaults.double(forKey: driftKey)
        guard offsetMs.isFinite, abs(offsetMs) <= maxAbsOffsetMs else { return nil }
        guard uncertaintyMs.isFinite,
              uncertaintyMs >= 0,
              uncertaintyMs <= maxUncertaintyMs else { return nil }
        guard driftPpm.isFinite, abs(driftPpm) <= maxAbsDriftPpm else { return nil }
        return OffsetCache(
            offsetMs: offsetMs,
            uncertaintyMs: uncertaintyMs,
            driftPpm: driftPpm,
            wallclockAtSaveUtcMs: Int64(rawWallclock)
        )
    }

    static func save(_ cache: OffsetCache, to defaults: UserDefaults = .standard) {
        defaults.set(cache.offsetMs, forKey: offsetKey)
        defaults.set(cache.uncertaintyMs, forKey: uncertaintyKey)
        defaults.set(cache.driftPpm, forKey: driftKey)
        // Persist as Double to match the Python schema and avoid the
        // ``set(_: Any?, …)`` overload's NSNumber-Int64 boxing path,
        // which round-trips correctly on 64-bit iOS but is fragile
        // across platform/SDK migrations and 32-bit-bridging edge
        // cases. Double's 53-bit mantissa exactly represents every
        // integer up to 2^53 ms — that is past year 287000, so the
        // precision ceiling is far beyond any realistic timestamp.
        defaults.set(Double(cache.wallclockAtSaveUtcMs), forKey: wallclockKey)
    }
}
