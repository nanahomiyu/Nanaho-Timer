import Foundation

/// Battle-practice settings and the local history (on this device only:
/// nothing is sent anywhere), in `UserDefaults` under their own keys. Every
/// read is defensive: a wrongly typed or hand-edited value reads as the
/// default. Mirrors Android's `PracticeStore.kt`.
///
/// The target window is the team window of the rhythm config (shared with
/// every surface, ``TimerAppModel/rhythm``), not a practice copy; see
/// ``window(rhythm:)``.
final class PracticeStore {
    static let lengths = [2, 3, 5]
    static let defaultMinutes = 3
    static let historyMax = 200
    static let distractionDefault = 2
    /// Window presets: opens at `:CC`, width ms.
    static let windowPresets: [(start: Int, width: Int)] = [(90, 100), (95, 100), (0, 100), (95, 150)]
    /// The widest preset the practice picker offers.
    static let maxWindowMs = 200

    private let defaults: UserDefaults
    private static let prefix = "allbtimer.apple.practice."
    private static let minutesKey = prefix + "minutes.v1"
    private static let effectsKey = prefix + "effects.v1"
    private static let cooldownKey = prefix + "cooldown.v1"
    private static let reducedKey = prefix + "reduced-motion.v1"
    private static let introSeenKey = prefix + "intro-seen.v1"
    private static let timerSideKey = prefix + "timer-side.v1"
    private static let timerYKey = prefix + "timer-y.v1"
    private static let timerScaleKey = prefix + "timer-scale.v1"
    /// v2 (2.0.0): v1 could hold a `false` written by AVKit's own stops, not the player's.
    static let pipKey = prefix + "use-pip.v2"
    private static let historyKey = prefix + "history.v1"

    init(defaults: UserDefaults = AppDefaults.store) {
        self.defaults = defaults
    }

    private func int(_ key: String) -> Int? {
        guard let v = defaults.object(forKey: key) as? NSNumber, CFGetTypeID(v) == CFNumberGetTypeID() else { return nil }
        return v.intValue
    }

    private func bool(_ key: String) -> Bool? {
        defaults.object(forKey: key) as? Bool
    }

    /// Round length in minutes: one of ``lengths`` (the core allows 1-15).
    var minutes: Int {
        get { int(Self.minutesKey).flatMap { Self.lengths.contains($0) ? $0 : nil } ?? Self.defaultMinutes }
        set { defaults.set(Self.lengths.contains(newValue) ? newValue : Self.defaultMinutes, forKey: Self.minutesKey) }
    }

    /// Battle effects level (core: 0 off, 1 light, 2 medium, 3 real).
    var effects: Int {
        get { int(Self.effectsKey).flatMap { (0...3).contains($0) ? $0 : nil } ?? Self.distractionDefault }
        set { defaults.set((0...3).contains(newValue) ? newValue : Self.distractionDefault, forKey: Self.effectsKey) }
    }

    /// Whole-row rest after each card use (always 4 s; off = never).
    var cooldown: Bool {
        get { bool(Self.cooldownKey) ?? true }
        set { defaults.set(newValue, forKey: Self.cooldownKey) }
    }

    /// In-app reduced motion; nil follows the system setting.
    var reducedMotion: Bool? {
        get { bool(Self.reducedKey) }
        set {
            if let newValue { defaults.set(newValue, forKey: Self.reducedKey) } else { defaults.removeObject(forKey: Self.reducedKey) }
        }
    }

    /// The "How it works" introduction has been seen (or skipped) once.
    var introSeen: Bool {
        get { bool(Self.introSeenKey) ?? false }
        set { defaults.set(newValue, forKey: Self.introSeenKey) }
    }

    /// Float the practice timer in the real Picture in Picture window when a
    /// round starts, as in battle: on until the player turns it off with the button on
    /// the timer or the window's own "back into the app". Only those two write it: a card
    /// the system or the round stops (its X, a round's end, a refused start) is
    /// not the player's choice.
    var usePictureInPicture: Bool {
        get { bool(Self.pipKey) ?? true }
        set { defaults.set(newValue, forKey: Self.pipKey) }
    }

    /// Where the in-scene timer rests, like the system PiP window: a side
    /// (0 left, 1 right) and the top edge as a fraction (per mille) of the
    /// free vertical travel; nil = the default place (left, under HOME).
    var timerPlace: (side: Int, yPermille: Int)? {
        get {
            guard let side = int(Self.timerSideKey), (0...1).contains(side),
                  let y = int(Self.timerYKey) else { return nil }
            return (side, min(max(y, 0), 1000))
        }
        set {
            if let newValue {
                defaults.set(min(max(newValue.side, 0), 1), forKey: Self.timerSideKey)
                defaults.set(min(max(newValue.yPermille, 0), 1000), forKey: Self.timerYKey)
            } else {
                defaults.removeObject(forKey: Self.timerSideKey)
                defaults.removeObject(forKey: Self.timerYKey)
            }
        }
    }

    #if os(macOS)
    /// The practice card's place: the floating panel's own (``MacOverlayPlace``), read and
    /// written through this store's defaults.
    var overlayPlace: MacTimerPlace? {
        get { MacOverlayPlace.load(defaults) }
        set { if let newValue { MacOverlayPlace.save(newValue, defaults) } }
    }
    #endif

    /// The in-scene timer's pinch scale (percent of its default size), 60-180.
    var timerScalePercent: Int {
        get { int(Self.timerScaleKey).map { min(max($0, 60), 180) } ?? 100 }
        set { defaults.set(min(max(newValue, 60), 180), forKey: Self.timerScaleKey) }
    }

    /// Team window `(startCs, endCs, widthMs)` from the shared rhythm config
    /// (v2 `window_start_cs` / `window_end_cs` through the core's window rule,
    /// as Android's `PracticeStore.window`).
    static func window(rhythm: [Int32]) -> (startCs: Int, endCs: Int, widthMs: Int) {
        let slots = Customization.RhythmSlot.self
        guard rhythm.count > slots.windowEndCs else { return (90, 80, 100) }
        let w = Customization.windowGeometry(startCs: rhythm[slots.windowStartCs], endCs: rhythm[slots.windowEndCs])
        return (Int(w.startCs), Int(w.endCs), Int(w.widthMs))
    }

    /// The rhythm config with the team window opening at `:startCs`, `widthMs`
    /// wide (the end is `widthMs / 10` centiseconds before the start; the core
    /// sanitizer keeps 30-990 ms when the caller stores it).
    static func rhythm(_ rhythm: [Int32], withWindowStart startCs: Int, widthMs: Int) -> [Int32] {
        let slots = Customization.RhythmSlot.self
        var out = rhythm
        guard out.count > slots.windowEndCs else { return out }
        out[slots.windowStartCs] = Int32(startCs)
        out[slots.windowEndCs] = Int32(practiceFloorMod(Int64(startCs - widthMs / 10), 100))
        return out
    }

    // MARK: History

    /// One finished round: when, the round's settings and the core's 21 report slots.
    struct Round: Codable, Equatable {
        var atMs: Int64
        var minutes: Int
        var effects: Int
        var cooldown: Bool
        var windowStartCs: Int
        var windowEndCs: Int
        var calibrationMs: Int64
        var report: [Int64]

        enum CodingKeys: String, CodingKey {
            case atMs = "at", minutes = "min", effects = "fx", cooldown = "cd"
            case windowStartCs = "ws", windowEndCs = "we", calibrationMs = "cal", report = "r"
        }

        var score: Int64 { report[Practice.RP.score] }
        var calls: Int64 { report[Practice.RP.calls] }
        var hits: Int64 { report[Practice.RP.hits] }
        /// Timed taps: judged taps within +-250 ms (core-contracts 14.5), in the
        /// window or not.
        var taps: Int64 { report[Practice.RP.taps] }
        /// Judged taps more than 250 ms off (judged, not timed; the core's count). A round
        /// stored before 2.0.0 reads 0 and keeps its stored mean and spread.
        var farOff: Int64 { Practice.farOff(report: report) }
    }

    /// Every stored round, oldest first; malformed entries are skipped.
    func history() -> [Round] {
        guard let data = defaults.data(forKey: Self.historyKey),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        var out: [Round] = []
        out.reserveCapacity(raw.count)
        for item in raw {
            guard let o = item as? [String: Any],
                  let r = o["r"] as? [NSNumber], r.count == Practice.reportLen else { continue }
            func n(_ k: String) -> NSNumber? { o[k] as? NSNumber }
            out.append(Round(
                atMs: n("at")?.int64Value ?? 0,
                minutes: n("min")?.intValue ?? Self.defaultMinutes,
                effects: n("fx")?.intValue ?? Self.distractionDefault,
                cooldown: (o["cd"] as? Bool) ?? true,
                windowStartCs: n("ws")?.intValue ?? 90,
                windowEndCs: n("we")?.intValue ?? 80,
                calibrationMs: n("cal")?.int64Value ?? 0,
                report: r.map { $0.int64Value },
            ))
        }
        return out
    }

    /// Appends one scored round and reports whether it beat an existing
    /// best of the same length. Read the history only once at the banner.
    @discardableResult
    func add(_ round: Round) -> Bool {
        guard round.report.count == Practice.reportLen, round.calls > 0 else { return false }
        let before = history()
        let all = Array(before.suffix(Self.historyMax - 1)) + [round]
        if let data = try? JSONEncoder().encode(all) {
            defaults.set(data, forKey: Self.historyKey)
        }
        let best = before.lazy.filter { $0.minutes == round.minutes }.map(\.score).max()
        return best.map { round.score > $0 } ?? false
    }

    func clearHistory() {
        defaults.removeObject(forKey: Self.historyKey)
    }

    /// Personal best: the top three scores of each round length.
    static func best(_ history: [Round], minutes: Int) -> [Round] {
        Array(history.filter { $0.minutes == minutes }.sorted { $0.score > $1.score }.prefix(3))
    }
}

/// The Mac floating card's top centre as shares (per mille) of its travel, y down from the
/// top: the panel's visible frame, the practice card's field (``MacOverlayPlace``).
struct MacTimerPlace: Equatable {
    var xPermille: Int
    var yPermille: Int
}
