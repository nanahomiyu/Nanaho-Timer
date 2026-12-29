import Foundation

/// Warm-start offset snapshot persisted across launches (contracts 10.8). A
/// fresh cache lets the core sync engine come up in HOLDOVER on cold start
/// rather than SEARCHING; the engine decides whether it is usable (age,
/// ranges) and what uncertainty it seeds, like on every platform.
///
/// Cross-platform contract: the field layout is identical to the
/// desktop's cache record and Android `ConfigStore` prefs. Mirror any schema
/// change on all three platforms.
struct OffsetCache: Equatable, Sendable {
    let offsetMs: Double
    let uncertaintyMs: Double
    let driftPpm: Double
    let wallclockAtSaveUtcMs: Int64
}

/// `UserDefaults`-backed persistence for the warm-start cache. Keys live
/// under the `NanahoTimer.offsetCache.*` namespace, alongside the theme
/// preference in `ThemeManager`.
enum OffsetCacheStore {
    private static let offsetKey = "NanahoTimer.offsetCache.offsetMs"
    private static let uncertaintyKey = "NanahoTimer.offsetCache.uncertaintyMs"
    private static let driftKey = "NanahoTimer.offsetCache.driftPpm"
    private static let wallclockKey = "NanahoTimer.offsetCache.wallclockAtSaveUtcMs"

    /// Sanity bounds for numeric fields. The core rejects a bad cache on
    /// seed as well; dropping a NaN/Inf here keeps it out of the round trip
    /// through the C ABI too, and out-of-range
    /// magnitudes that survive the cast would still be useless: a
    /// >1-day offset or 1000-ppm drift means the cache is corrupted, not
    /// a real warm-start hint. Drop the cache entirely and fall back to
    /// a cold sync rather than feed garbage into the clock.
    private static let maxAbsOffsetMs: Double = 24 * 3600 * 1000
    private static let maxUncertaintyMs: Double = 24 * 3600 * 1000
    private static let maxAbsDriftPpm: Double = 1000

    static func load(from defaults: UserDefaults = AppDefaults.store) -> OffsetCache? {
        // UserDefaults returns 0 for missing keys, so first check the
        // key actually exists — a real timestamp of 0 is functionally
        // impossible (1970-01-01) and would be discarded as stale anyway.
        guard defaults.object(forKey: wallclockKey) != nil else { return nil }
        // Read the wallclock as Double and cast to Int64. Old installs
        // wrote this via the ``set(_: Any?, forKey:)`` overload boxing
        // an Int64 into NSNumber; ``double(forKey:)`` reads that
        // NSNumber's ``doubleValue``, which round-trips exactly because
        // Unix-epoch milliseconds (~1.7e12 today) fit in Double's 2^53
        // mantissa with ~3 orders of magnitude of headroom. New installs
        // write Double directly, matching the desktop schema. Guard against a manually-edited
        // or otherwise-corrupted UserDefaults value before truncating
        // — a non-finite or negative value would silently produce a
        // bogus timestamp that ``isFresh`` could not distinguish from
        // a stale cache.
        let rawWallclock = defaults.double(forKey: wallclockKey)
        // ``Int64(_:)`` traps on a finite Double past Int64's range (a
        // corrupted 1e300 would crash every launch), so convert only a value
        // that is representable.
        guard rawWallclock.isFinite, rawWallclock >= 0,
              let wallclock = Int64(exactly: rawWallclock.rounded(.towardZero)) else { return nil }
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
            wallclockAtSaveUtcMs: wallclock
        )
    }

    static func save(_ cache: OffsetCache, to defaults: UserDefaults = AppDefaults.store) {
        defaults.set(cache.offsetMs, forKey: offsetKey)
        defaults.set(cache.uncertaintyMs, forKey: uncertaintyKey)
        defaults.set(cache.driftPpm, forKey: driftKey)
        // Persist as Double to match the desktop schema and avoid the
        // ``set(_: Any?, …)`` overload's NSNumber-Int64 boxing path,
        // which round-trips correctly on 64-bit iOS but is fragile
        // across platform/SDK migrations and 32-bit-bridging edge
        // cases. Double's 53-bit mantissa exactly represents every
        // integer up to 2^53 ms — that is past year 287000, so the
        // precision ceiling is far beyond any realistic timestamp.
        defaults.set(Double(cache.wallclockAtSaveUtcMs), forKey: wallclockKey)
    }
}
