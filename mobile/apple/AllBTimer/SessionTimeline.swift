import Foundation
import NanahoCoreC

/// Timer phase model for the Apple build. The rules live in the shared Rust
/// core (`core/crates/nanaho_core`, spec `docs/core-contracts.md`); codes
/// 0-3 map to these cases.
enum SessionPhase: String, CaseIterable, Sendable {
    case waiting = "WAITING"
    case prep = "PREP"
    case battle = "BATTLE"
    case finished = "DONE"
}

struct TimelineSnapshot: Equatable, Sendable {
    let phase: SessionPhase
    let remainingMs: Int64
}

/// Sync state (the core's `SyncState`, docs/core-contracts.md 10.4); raw
/// values are the core's codes.
enum SyncState: UInt8, CaseIterable, Sendable {
    case unsynced = 0
    case holdover
    case green
    case yellow
    case red

    /// An unknown code reads as never synced.
    init(code: UInt8) { self = SyncState(rawValue: code) ?? .unsynced }

    /// No lock to show: never synced, or holding over (stale or after a suspend).
    var isVoid: Bool { self == .unsynced || self == .holdover }
}

/// Sync status as the UI shows it: the shared core's `Status`
/// (docs/core-contracts.md section 10.4).
struct SyncStatus: Equatable, Sendable {
    var state: SyncState
    var uncertaintyMs: Double
    var networkBoundMs: Double
    var driftBoundMs: Double
    var driftPpm: Double
    var lastGoodSyncAgeMs: Double
    var lastOffsetMs: Double

    init(
        state: SyncState, uncertaintyMs: Double, networkBoundMs: Double, driftBoundMs: Double,
        driftPpm: Double, lastGoodSyncAgeMs: Double, lastOffsetMs: Double,
    ) {
        self.state = state
        self.uncertaintyMs = uncertaintyMs
        self.networkBoundMs = networkBoundMs
        self.driftBoundMs = driftBoundMs
        self.driftPpm = driftPpm
        self.lastGoodSyncAgeMs = lastGoodSyncAgeMs
        self.lastOffsetMs = lastOffsetMs
    }

    init(_ s: NanahoSyncStatus) {
        self.init(
            state: SyncState(code: s.state), uncertaintyMs: s.uncertainty_ms,
            networkBoundMs: s.network_bound_ms, driftBoundMs: s.drift_bound_ms, driftPpm: s.drift_ppm,
            lastGoodSyncAgeMs: s.age_ms, lastOffsetMs: s.last_offset_ms,
        )
    }
}

/// Timer model for one battle time in one zone: a thin wrapper over the shared
/// Rust core (`NanahoCore`, the C ABI in `NanahoCore.xcframework`). The core
/// owns every rule (phase table, rollover choice, grammar, formatting, offsets,
/// settings); this type keeps the host-only part, `Calendar` turning the battle
/// time into the three candidate instants (yesterday / today / tomorrow), and
/// the cached battle start.
///
/// Live surfaces render through `makeRenderer` (`TimerFrameRenderer`: one C
/// call per frame, a new String only on change). `formatRemaining` /
/// `formatOffsetSeconds` are one C call each, for SwiftUI bodies. The battle
/// start is recomputed only when the core cache rule says so, so `Calendar`
/// work runs about once a day, not per frame.
struct SessionTimeline: Sendable {
    private static let constants: [Int64] = NanahoCore.constants

    static let prepDurationMs: Int64 = constants[0]
    static let battleDurationMs: Int64 = constants[1]
    /// Cap on a single advanced-mode offset value (core `OFFSET_MS_LIMIT`).
    static let offsetMsLimit: Int64 = constants[2]
    /// Maximum offsets persisted and rendered by the core (6).
    static let maxOffsets: Int = Int(constants[3])
    /// Manual-calibration bounds (core `CALIBRATION_MS_LIMIT` / `_STEP_MS`).
    static let calibrationMsLimit: Int64 = constants[4]
    static let calibrationStepMs: Int64 = constants[5]
    /// Default live-surface rate (core `OVERLAY_FPS_DEFAULT`), the slot after
    /// the five fps presets.
    static let overlayFpsDefault: Int64 = constants[12]

    /// "00"..."99", so offset readouts never format a string per frame.
    private static let twoDigits: [String] = (0..<100).map { $0 < 10 ? "0\($0)" : "\($0)" }

    static func twoDigitLabel(_ value: UInt8) -> String { twoDigits[Int(min(value, 99))] }

    let battleTime: String
    let timeZoneId: String

    private let selectedHour: Int
    private let selectedMinute: Int
    private let zone: TimeZone
    private let cache = ScheduleCache()

    init(battleTime: String, timeZoneId: String) {
        self.battleTime = Self.normalizeBattleTime(battleTime)
        self.timeZoneId = timeZoneId
        let packed = Int(NanahoCore.parseBattleTime(text: self.battleTime))
        self.selectedHour = packed / 60
        self.selectedMinute = packed % 60
        self.zone = TimeZone(identifier: timeZoneId) ?? .current
    }

    /// The live-surface renderer for this timeline (see `TimerFrameRenderer`).
    func makeRenderer(offsetsMs: [Int64], showCentiseconds: Bool) -> TimerFrameRenderer {
        TimerFrameRenderer(timeline: self, offsetsMs: offsetsMs, showCentiseconds: showCentiseconds)
    }

    /// One frame with up to one offset, on the stack: a direct C call with
    /// inout-to-pointer arguments (no closure, no allocation even at -Onone).
    private func frame(nowUtcMs: Int64, showCentiseconds: Bool, offsetMs: Int64?) -> NanahoFrame {
        var frame = NanahoFrame()
        var offset = offsetMs ?? 0
        nanaho_render_frame(
            nowUtcMs,
            battleStartUtcMs(nowUtcMs: nowUtcMs),
            showCentiseconds,
            &offset,
            offsetMs == nil ? 0 : 1,
            &frame
        )
        return frame
    }

    func snapshot(nowUtcMs: Int64) -> TimelineSnapshot {
        let f = frame(nowUtcMs: nowUtcMs, showCentiseconds: true, offsetMs: nil)
        return TimelineSnapshot(phase: Self.phase(code: f.phase), remainingMs: f.remaining_ms)
    }

    /// Centisecond-snapped `MM:SS:CC` (or `MM:SS`) readout, one C call.
    func formatRemaining(nowUtcMs: Int64, showCentiseconds: Bool = true) -> String {
        var f = frame(nowUtcMs: nowUtcMs, showCentiseconds: showCentiseconds, offsetMs: nil)
        return NanahoCore.text(of: &f)
    }

    /// Two-digit "SS" readout of the timer state `offsetMs` in the future: one
    /// C call, the label from a static table (no allocation).
    func formatOffsetSeconds(nowUtcMs: Int64, offsetMs: Int64) -> String {
        let f = frame(nowUtcMs: nowUtcMs, showCentiseconds: false, offsetMs: offsetMs)
        return Self.twoDigitLabel(f.offset_seconds.0)
    }

    /// Battle start for `nowUtcMs`, recomputed only when the core cache rule
    /// (`schedule_needs_refresh`, folded into a validity window) says so.
    func battleStartUtcMs(nowUtcMs: Int64) -> Int64 {
        if let start = cache.lookup(nowUtcMs: nowUtcMs) {
            return start
        }
        let start = NanahoCore.chooseBattleStartMs(
            yesterdayMs: candidateMs(daysFromToday: -1, nowUtcMs: nowUtcMs),
            todayMs: candidateMs(daysFromToday: 0, nowUtcMs: nowUtcMs),
            tomorrowMs: candidateMs(daysFromToday: 1, nowUtcMs: nowUtcMs),
            nowMs: nowUtcMs
        )
        // A sentinel start ("no battle") is never cached (core rule: its window
        // would saturate to forever).
        if start != .min, start != .max {
            cache.store(computedAtMs: nowUtcMs, battleStartMs: start)
        } else {
            cache.clear()
        }
        return start
    }

    /// The battle time's instant on the local day `daysFromToday` away. A gap
    /// time moves forward by the gap, an overlap time takes the earlier
    /// instant (docs/core-contracts.md section 3). A day Calendar cannot
    /// resolve, or an instant with no `Int64` ms value, becomes the core's
    /// sentinel (`Int64.min` before, `Int64.max` after), which the chooser
    /// never picks: returning `nowUtcMs` there read as a battle starting now.
    private func candidateMs(daysFromToday: Int, nowUtcMs: Int64) -> Int64 {
        let sentinel: Int64 = daysFromToday < 0 ? .min : .max
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let nowDate = Date(timeIntervalSince1970: TimeInterval(nowUtcMs) / 1000)
        guard let day = calendar.date(byAdding: .day, value: daysFromToday, to: calendar.startOfDay(for: nowDate))
        else { return sentinel }
        // .era too: without it a BC day (the far past) re-composes as an AD one.
        var components = calendar.dateComponents([.era, .year, .month, .day], from: day)
        components.hour = selectedHour
        components.minute = selectedMinute
        components.second = 0
        components.nanosecond = 0
        guard let date = calendar.date(from: components) else { return sentinel }
        let ms = (date.timeIntervalSince1970 * 1000).rounded()
        // 2^63 as a Double: anything at or past it (or NaN) has no Int64 value.
        // A real candidate lies within two days (plus zone offsets) of now;
        // further away, Foundation clamped the date (its Gregorian calendar
        // stops thousands of years short of the Int64 range).
        guard ms.isFinite, ms > -9.223372036854775808e18, ms < 9.223372036854775808e18,
              abs(ms - Double(nowUtcMs)) <= 3 * 86_400_000
        else { return sentinel }
        return Int64(ms)
    }

    static func phase(code: UInt8) -> SessionPhase {
        switch code {
        case 0: return .waiting
        case 1: return .prep
        case 2: return .battle
        default: return .finished
        }
    }

    /// The timeline for (battle time, zone), reused while both stay the same,
    /// so a SwiftUI leaf that re-evaluates per clock tick (the setup screen's
    /// offset preview) keeps the battle-start cache instead of resolving three
    /// `Calendar` candidates per frame.
    static func cached(battleTime: String, timeZoneId: String) -> SessionTimeline {
        TimelineMemo.shared.timeline(battleTime: battleTime, timeZoneId: timeZoneId)
    }

    /// In-range offsets only, at most `maxOffsets` of them.
    static func sanitizeOffsets(_ values: [Int64?]) -> [Int64] {
        var out: [Int64] = []
        for raw in values {
            guard let ms = raw, NanahoCore.offsetInRange(offsetMs: ms) else { continue }
            out.append(ms)
            if out.count >= maxOffsets { break }
        }
        return out
    }

    /// Snap to the 5 ms step and clamp to +-1 s; `nil` degrades to 0.
    static func sanitizeCalibrationMs(_ value: Int64?) -> Int64 {
        guard let ms = value else { return 0 }
        return NanahoCore.sanitizeCalibrationMs(value: Double(ms))
    }

    // MARK: Battle-time text

    static func defaultBattleTime() -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let hour = calendar.component(.hour, from: Date())
        return canonicalText(NanahoCore.defaultBattleTime(localHour: UInt8(hour)))
    }

    static func hourOptions() -> [String] { (1...12).map { twoDigits[$0] } }
    static func minuteOptions() -> [String] { (0...59).map { twoDigits[$0] } }
    static let meridiemOptions: [String] = ["AM", "PM"]

    /// Canonical `hh:mm AM` from the three pickers, `nil` when a field is invalid.
    static func composeBattleTime(hour: String, minute: String, meridiem: String) -> String? {
        let packed = NanahoCore.composeBattleTime(hour12: hour, minute: minute, meridiem: meridiem)
        return packed >= 0 ? NanahoCore.battleTimeText(minutesOfDay: packed) : nil
    }

    static func splitBattleTime(_ value: String) -> (hour: String, minute: String, meridiem: String)? {
        let normalized = normalizeBattleTime(value)
        let parts = normalized.split(separator: " ")
        guard parts.count == 2 else { return nil }
        let timeParts = parts[0].split(separator: ":")
        guard timeParts.count == 2 else { return nil }
        return (String(timeParts[0]), String(timeParts[1]), String(parts[1]))
    }

    /// Canonical text of a persisted battle time; text no release accepted
    /// degrades to the default battle time (core-contracts host policy).
    static func normalizeBattleTime(_ value: String) -> String {
        migrateBattleTime(value) ?? defaultBattleTime()
    }

    /// Canonical text for a *persisted* battle time, or `nil`. The core
    /// grammar first; then the 1.2.x normaliser, verbatim, so every string an
    /// earlier release stored or accepted keeps its wall time after an
    /// upgrade. Migration only: live input comes from the pickers.
    static func migrateBattleTime(_ value: String) -> String? {
        let packed = NanahoCore.parseBattleTime(text: value)
        if packed >= 0 { return canonicalText(packed) }
        guard let legacy = legacyNormalizedBattleTime(value) else { return nil }
        let migrated = NanahoCore.parseBattleTime(text: legacy)
        return migrated >= 0 ? canonicalText(migrated) : nil
    }

    /// The 1.2.1 `normalizeBattleTime` parse, verbatim (en_US_POSIX, formatted
    /// back with the same formatter, so no zone enters the round trip).
    static func legacyNormalizedBattleTime(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespaces).uppercased()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for pattern in ["hh:mm a", "h:mm a", "HH:mm"] {
            formatter.dateFormat = pattern
            if let parsed = formatter.date(from: trimmed) {
                formatter.dateFormat = "hh:mm a"
                return formatter.string(from: parsed).uppercased()
            }
        }
        return nil
    }

    private static func canonicalText(_ minutesOfDay: Int32) -> String {
        NanahoCore.battleTimeText(minutesOfDay: minutesOfDay) ?? "08:00 PM"
    }
}

/// Last timeline per (battle time, zone) for `SessionTimeline.cached`.
private final class TimelineMemo: @unchecked Sendable {
    static let shared = TimelineMemo()
    private let lock = NSLock()
    private var last: SessionTimeline?

    func timeline(battleTime: String, timeZoneId: String) -> SessionTimeline {
        lock.lock()
        defer { lock.unlock() }
        if let t = last, t.timeZoneId == timeZoneId, t.battleTime == SessionTimeline.normalizeBattleTime(battleTime) {
            return t
        }
        let t = SessionTimeline(battleTime: battleTime, timeZoneId: timeZoneId)
        last = t
        return t
    }
}

/// The cached battle start, shared by copies of one `SessionTimeline` (the
/// struct is captured by value into render closures). The lock makes it
/// `Sendable`; it is uncontended in practice (one render loop per timeline).
private final class ScheduleCache: @unchecked Sendable {
    private struct Entry {
        let computedAtMs: Int64
        let battleStartMs: Int64
        let validUntilMs: Int64
    }

    private let lock = NSLock()
    private var entry: Entry?

    func lookup(nowUtcMs: Int64) -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        guard let e = entry, nowUtcMs >= e.computedAtMs, nowUtcMs <= e.validUntilMs else { return nil }
        return e.battleStartMs
    }

    func clear() {
        lock.lock()
        entry = nil
        lock.unlock()
    }

    func store(computedAtMs: Int64, battleStartMs: Int64) {
        let (sum, overflow) = battleStartMs.addingReportingOverflow(SessionTimeline.battleDurationMs)
        lock.lock()
        entry = Entry(
            computedAtMs: computedAtMs,
            battleStartMs: battleStartMs,
            validUntilMs: overflow ? Int64.max : sum
        )
        lock.unlock()
    }
}
