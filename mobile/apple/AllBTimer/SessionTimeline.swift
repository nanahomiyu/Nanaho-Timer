import Foundation

/// Timer phase model for the Apple build.
///
/// Identical semantics to the Python (`simple_timer.py`) and Kotlin
/// (`SessionTimeline.kt`) mirrors. Keeping the three files in sync is the
/// whole point of the codebase — change one, change all three.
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

/// Stable public sync-quality state. Mirrors the string state machine in
/// DisciplinedClock.swift / Kotlin / Python so the UI only has to
/// switch over the states by name.
struct SyncStatus: Equatable, Sendable {
    var state: String
    var networkBoundMs: Double
    var driftBoundMs: Double
    var presentationBoundMs: Double
    var schedulerBoundMs: Double
    var uncertaintyMs: Double
    var lastGoodSyncAgeMs: Double
    var lastOffsetMs: Double
    // Number of NTP servers whose offsets agreed within the falseticker
    // threshold during the last sync round. Defaults to 0 so a fresh
    // status snapshot (returned by `clock.status()` outside a sync round)
    // doesn't accidentally claim consensus. `NTPClient.sync` sets this
    // to the post-falseticker `selected.count`; cold-start callers in
    // `SharedRemoteClock` widen to the universal `auto` pool when this
    // drops below the matching MIN_CONSENSUS_SERVERS gate in Python
    // `core/sync.py` and Kotlin `SharedRemoteClock.kt`.
    var acceptedServerCount: Int = 0

    // Placeholder used before the first successful sync. Keep the
    // presentation / scheduler bounds aligned with the canonical values
    // wired up by SharedRemoteClock (120 Hz → 4.17 ms presentation,
    // 0.6 ms scheduler). UNSYNCED branches in the UI don't read these
    // numbers, but leaving the old 8.3 / 1.5 values here drifts from
    // the cross-platform contract documented in docs/sync-architecture.md §5a.
    static let unsynced = SyncStatus(
        state: "UNSYNCED",
        networkBoundMs: 999,
        driftBoundMs: 0,
        presentationBoundMs: 4.17,
        schedulerBoundMs: 0.6,
        uncertaintyMs: 1003.77,
        lastGoodSyncAgeMs: 999_999,
        lastOffsetMs: 0
    )
}

/// Timing core for the simplified Apple app.
///
/// Absolute phase boundaries are computed from the selected local battle
/// start. A late-joining user (after 08:00 PM but before 08:15 PM) sees
/// the correct remaining battle time because phase math is done against
/// the wall clock, not against a locally decremented counter.
struct SessionTimeline: Sendable {
    static let prepDurationMs: Int64 = 180_000
    static let battleDurationMs: Int64 = 900_000

    /// Cap on a single advanced-mode offset value (±1 hour). Mirrors
    /// Python `OFFSET_MS_LIMIT` and Kotlin
    /// `SessionTimeline.OFFSET_MS_LIMIT_MS`.
    static let offsetMsLimit: Int64 = 3_600_000
    /// Maximum number of offsets the UI accepts and the timer surface
    /// can render. The `[bottom-left, bottom-right]` placement only
    /// supports two corners.
    static let maxOffsets: Int = 2

    let battleTime: String
    let timeZoneId: String

    private let selectedHour: Int
    private let selectedMinute: Int
    private let zone: TimeZone

    init(battleTime: String, timeZoneId: String) {
        self.battleTime = Self.normalizeBattleTime(battleTime)
        self.timeZoneId = timeZoneId
        let (hour, minute) = Self.parseTwelveHour(self.battleTime)
        self.selectedHour = hour
        self.selectedMinute = minute
        self.zone = TimeZone(identifier: timeZoneId) ?? .current
    }

    func snapshot(nowUtcMs: Int64) -> TimelineSnapshot {
        let battleStartMs = resolveBattleStartUtcMs(nowUtcMs: nowUtcMs)
        let prepStartMs = battleStartMs - Self.prepDurationMs
        let battleEndMs = battleStartMs + Self.battleDurationMs
        if nowUtcMs < prepStartMs {
            return TimelineSnapshot(phase: .waiting, remainingMs: prepStartMs - nowUtcMs)
        }
        if nowUtcMs < battleStartMs {
            return TimelineSnapshot(phase: .prep, remainingMs: battleStartMs - nowUtcMs)
        }
        if nowUtcMs < battleEndMs {
            return TimelineSnapshot(phase: .battle, remainingMs: battleEndMs - nowUtcMs)
        }
        return TimelineSnapshot(phase: .finished, remainingMs: 0)
    }

    /// Centisecond-snapped `MM:SS:CC` readout matching Python's
    /// `format_timer_centiseconds` and Kotlin's `formatRemaining`.
    func formatRemaining(nowUtcMs: Int64, showCentiseconds: Bool = true) -> String {
        let remainingMs = max(snapshot(nowUtcMs: nowUtcMs).remainingMs, 0)
        let totalCentiseconds = (remainingMs + 5) / 10
        let minutes = totalCentiseconds / 6_000
        let seconds = (totalCentiseconds % 6_000) / 100
        let centiseconds = totalCentiseconds % 100
        // ``showCentiseconds=false`` (the "show ms" toggle off) drops the
        // ``:CC`` field for a compact MM:SS readout; the PiP card and the
        // fullscreen view both centre the line, so the shorter string
        // recentres automatically. Same MM:SS the full readout shows.
        // Cross-platform contract - Python / Kotlin mirror.
        if !showCentiseconds {
            return String(format: "%02d:%02d", minutes, seconds)
        }
        return String(format: "%02d:%02d:%02d", minutes, seconds, centiseconds)
    }

    /// Two-digit "SS" readout for the advanced-mode offset timer.
    ///
    /// Mirrors Python `format_offset_seconds` and Kotlin
    /// `SessionTimeline.formatOffsetSeconds`. Returns the seconds digit
    /// pair of the timer state ``offsetMs`` from now (i.e. with
    /// ``offsetMs`` already subtracted from the current remaining time).
    /// Centisecond snap matches ``formatRemaining`` so the offset and
    /// main readouts never race by one tick.
    func formatOffsetSeconds(nowUtcMs: Int64, offsetMs: Int64) -> String {
        let remainingMs = snapshot(nowUtcMs: nowUtcMs).remainingMs
        let offsetted = remainingMs - offsetMs
        if offsetted <= 0 { return "00" }
        let totalCentiseconds = (offsetted + 5) / 10
        let seconds = (totalCentiseconds % 6_000) / 100
        return String(format: "%02d", seconds)
    }

    /// Sanitise a heterogeneous list of `Int64?` candidates into a clean
    /// list of in-range offsets. Mirrors the Python and Kotlin helpers.
    static func sanitizeOffsets(_ values: [Int64?]) -> [Int64] {
        var out: [Int64] = []
        for raw in values {
            guard let ms = raw else { continue }
            if ms < -offsetMsLimit || ms > offsetMsLimit { continue }
            out.append(ms)
            if out.count >= maxOffsets { break }
        }
        return out
    }

    /// Manual-calibration bounds. A signed millisecond nudge applied to
    /// the *displayed* time (default 0 = render the disciplined clock
    /// unchanged). Mirrors Python `CALIBRATION_MS_LIMIT` /
    /// `CALIBRATION_STEP_MS` and Kotlin `CALIBRATION_MS_LIMIT_MS` /
    /// `CALIBRATION_STEP_MS`.
    static let calibrationMsLimit: Int64 = 1_000
    static let calibrationStepMs: Int64 = 5

    /// Snap a raw calibration value to the 5 ms step and clamp to ±1 s.
    /// `nil` / out-of-range input degrades to 0 so a corrupt UserDefaults
    /// value can never strand the timer on a nonsensical offset. Round
    /// half away from zero, symmetric about zero — identical to the
    /// Python and Kotlin mirrors (`sanitize_calibration_ms`).
    static func sanitizeCalibrationMs(_ value: Int64?) -> Int64 {
        guard let ms = value else { return 0 }
        let step = calibrationStepMs
        let magnitude = ((abs(ms) + step / 2) / step) * step
        let snapped = ms >= 0 ? magnitude : -magnitude
        return min(max(snapped, -calibrationMsLimit), calibrationMsLimit)
    }

    private func resolveBattleStartUtcMs(nowUtcMs: Int64) -> Int64 {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let nowDate = Date(timeIntervalSince1970: TimeInterval(nowUtcMs) / 1000)
        var components = calendar.dateComponents([.year, .month, .day], from: nowDate)
        components.hour = selectedHour
        components.minute = selectedMinute
        components.second = 0
        components.nanosecond = 0
        guard let todayBattle = calendar.date(from: components) else {
            return nowUtcMs
        }
        let todayEnd = todayBattle.addingTimeInterval(TimeInterval(Self.battleDurationMs) / 1000)
        if nowDate > todayEnd, let tomorrow = calendar.date(byAdding: .day, value: 1, to: todayBattle) {
            return Int64(tomorrow.timeIntervalSince1970 * 1000)
        }
        return Int64(todayBattle.timeIntervalSince1970 * 1000)
    }

    // MARK: Battle-time string helpers (twelve-hour input, identical to Kotlin)

    static func defaultBattleTime() -> String {
        let now = Date().addingTimeInterval(3600)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "hh:mm a"
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let rounded = calendar.date(
            bySettingHour: calendar.component(.hour, from: now),
            minute: 0,
            second: 0,
            of: now,
        ) ?? now
        return formatter.string(from: rounded).uppercased()
    }

    static func hourOptions() -> [String] { (1...12).map { String(format: "%02d", $0) } }
    static func minuteOptions() -> [String] { (0...59).map { String(format: "%02d", $0) } }
    static let meridiemOptions: [String] = ["AM", "PM"]

    static func composeBattleTime(hour: String, minute: String, meridiem: String) -> String? {
        guard let hourValue = Int(hour), (1...12).contains(hourValue),
              let minuteValue = Int(minute), (0...59).contains(minuteValue) else {
            return nil
        }
        let suffix = meridiem.trimmingCharacters(in: .whitespaces).uppercased()
        guard suffix == "AM" || suffix == "PM" else { return nil }
        return String(format: "%02d:%02d %@", hourValue, minuteValue, suffix)
    }

    static func splitBattleTime(_ value: String) -> (hour: String, minute: String, meridiem: String)? {
        let normalized = normalizeBattleTime(value)
        let parts = normalized.split(separator: " ")
        guard parts.count == 2 else { return nil }
        let timeParts = parts[0].split(separator: ":")
        guard timeParts.count == 2 else { return nil }
        return (String(timeParts[0]), String(timeParts[1]), String(parts[1]))
    }

    static func normalizeBattleTime(_ value: String) -> String {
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
        return defaultBattleTime()
    }

    /// Convert a twelve-hour string like `"04:45 PM"` into 24-hour
    /// `(hour, minute)` components.
    ///
    /// We parse the string by hand rather than going through
    /// `DateFormatter` + `Calendar`. The previous implementation parsed
    /// the time in the device's local timezone but extracted components
    /// through a UTC `Calendar`, so on any device east or west of UTC
    /// the returned hour was offset by the UTC delta. On UTC+8 (HKT)
    /// `"04:45 PM"` came back as hour=8, pushing battle start into the
    /// wrong half of the day and producing nonsense remaining times
    /// (e.g. 237 minutes when the user expected 1).
    ///
    /// Matches the semantics of Python's `datetime.strptime("...", "%I:%M %p")`.
    private static func parseTwelveHour(_ value: String) -> (hour: Int, minute: Int) {
        let trimmed = value.trimmingCharacters(in: .whitespaces).uppercased()
        let parts = trimmed.components(separatedBy: " ").filter { !$0.isEmpty }
        guard parts.count == 2 else { return (20, 0) }
        let timeParts = parts[0].components(separatedBy: ":")
        guard timeParts.count == 2,
              var hour = Int(timeParts[0]),
              let minute = Int(timeParts[1]),
              (1...12).contains(hour),
              (0...59).contains(minute) else {
            return (20, 0)
        }
        switch parts[1] {
        case "AM":
            if hour == 12 { hour = 0 }
        case "PM":
            if hour != 12 { hour += 12 }
        default:
            return (20, 0)
        }
        return (hour, minute)
    }
}
