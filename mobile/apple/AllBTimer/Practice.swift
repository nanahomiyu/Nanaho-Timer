import Foundation
import NanahoCoreC

/// Battle practice (docs/core-contracts.md section 14) over the C ABI: every
/// rule (card stream, ring rule, row cooldown, call schedule, judgement,
/// report, recommendations, distraction plan) lives in the Rust core and is
/// pinned by the golden vectors in `core/vectors/practice.json`.
///
/// Records are the core's flat slot layouts; `EV`, `ST` and `RP` name the
/// indices. Elapsed instants are whole ms on the true synced clock since the
/// round started; a tap passes its `UITouch.timestamp` mapped to that clock,
/// never the handler time.
enum Practice {
    static let eventLen = Int(NANAHO_PRACTICE_EVENT_LEN)
    static let stateLen = Int(NANAHO_PRACTICE_STATE_LEN)
    static let reportLen = Int(NANAHO_PRACTICE_REPORT_LEN)
    static let histLen = Int(NANAHO_PRACTICE_HIST_LEN)
    static let sanitizedLen = Int(NANAHO_PRACTICE_SANITIZED_LEN)
    static let recoCapacity = Int(NANAHO_PRACTICE_RECO_CAPACITY)
    static let recoLen = 3
    static let distractionEventLen = 8

    /// The core's `CONSTANTS`, in order (EVENT_LEN, STATE_LEN, REPORT_LEN,
    /// HIST_LEN, RECO_LEN, MAX_RECOMMENDATIONS, DISTRACTION_EVENT_LEN,
    /// HAND_SIZE, SANITIZED_LEN, COOLDOWN_MS, EARLY_MS, LATE_MS, MINUTES_MIN,
    /// MINUTES_MAX, MINUTES_DEFAULT, DISTRACTION_DEFAULT).
    static let constants: [Int64] = {
        var out = [Int64](repeating: 0, count: Int(NANAHO_PRACTICE_CONSTANT_COUNT))
        let n = out.withUnsafeMutableBufferPointer { nanaho_practice_constants($0.baseAddress, $0.count) }
        precondition(n == out.count, "nanaho_core practice constants layout mismatch")
        precondition(
            Array(out[0..<9]) == [Int64(eventLen), Int64(stateLen), Int64(reportLen), Int64(histLen),
                                  Int64(recoLen), Int64(recoCapacity / recoLen), Int64(distractionEventLen),
                                  5, Int64(sanitizedLen)],
            "nanaho_core practice record layout mismatch")
        precondition(MemoryLayout<NanahoDistractionEvent>.stride == distractionEventLen * 4)
        return out
    }()
    /// Forces the one-time layout check; every entry point that calls into C
    /// runs it first, standalone helpers included.
    @inline(__always) static func checkLayout() { _ = constants }

    static var cooldownMs: Int64 { constants[9] }
    static var minutesDefault: Int64 { constants[14] }

    /// Event record slots.
    enum EV {
        static let kind = 0, wake = 1, callIndex = 2, label = 3, centreRemaining = 4
        static let centreElapsed = 5, issued = 6, reason = 7, offset = 8, judgement = 9
        static let points = 10, hit = 11, slot = 12, card = 13, drawn = 14, ringed = 15
        /// In-window hits in a row after a closed call (core spec 14.9); -1 on other kinds.
        static let streak = 16
    }

    /// `EV.kind` values.
    enum Event {
        static let idle: Int64 = 0, call: Int64 = 1, expired: Int64 = 2, finished: Int64 = 3
        static let judged: Int64 = 4, stray: Int64 = 5, locked: Int64 = 6, behind: Int64 = 7
        static let ended: Int64 = 8, badSlot: Int64 = 9, notStarted: Int64 = 10
    }

    /// State record slots (hand kinds from `hand`, ring flags from `rings`).
    enum ST {
        static let r0 = 0, lastElement = 1, unlock = 2, finished = 3, issued = 4, callOpen = 5
        static let hand = 6, rings = 11
    }

    /// Report record slots.
    enum RP {
        static let calls = 0, taps = 1, hits = 2, score = 3, maxScore = 4, accuracyPermille = 5
        static let hitRatePermille = 6, meanX100 = 7, sdX100 = 8, seX100 = 9, grade = 10
        static let perfect = 11, great = 12, good = 13, miss = 14, noTap = 15, rowResting = 16
        static let strays = 17, sumMs = 18, sumSqMs = 19, windowMs = 20
    }

    /// Recommendation codes.
    enum Reco {
        static let moreTaps: Int64 = 1, calibration: Int64 = 2, highwayOn: Int64 = 3
        static let highwayApproach: Int64 = 4, windowWider: Int64 = 5, windowTighter: Int64 = 6
        static let nextDistraction: Int64 = 7, rowResting: Int64 = 8, noChange: Int64 = 9
        static let missedCalls: Int64 = 10, calibrationLimit: Int64 = 11
    }

    /// One round. `poll` / `tap` write into reused buffers (no allocation per
    /// call); the core serialises calls on one handle. `deinit` frees the slot.
    final class Session {
        private let handle: OpaquePointer
        private var event = [Int64](repeating: 0, count: Practice.eventLen)

        init?(seed: UInt32, minutes: Int64, cooldown: Bool, windowStartCs: Int64, windowEndCs: Int64) {
            Practice.checkLayout()
            guard let h = nanaho_practice_new(seed, minutes, cooldown, windowStartCs, windowEndCs) else {
                return nil
            }
            handle = h
        }

        deinit { nanaho_practice_free(handle) }

        /// Advances the schedule to `elapsedMs`; loop until `Event.idle` / `Event.finished`.
        @discardableResult
        func poll(_ elapsedMs: Int64) -> [Int64] {
            let h = handle
            _ = event.withUnsafeMutableBufferPointer {
                nanaho_practice_poll(h, elapsedMs, $0.baseAddress, $0.count)
            }
            return event
        }

        /// A tap on `slot` at the input event's `elapsedMs`; drain `poll` first (`Event.behind`).
        @discardableResult
        func tap(slot: Int, at elapsedMs: Int64) -> [Int64] {
            let h = handle
            _ = event.withUnsafeMutableBufferPointer {
                nanaho_practice_tap(h, Int64(slot), elapsedMs, $0.baseAddress, $0.count)
            }
            return event
        }

        func state() -> [Int64] {
            var out = [Int64](repeating: 0, count: Practice.stateLen)
            let h = handle
            _ = out.withUnsafeMutableBufferPointer { nanaho_practice_state(h, $0.baseAddress, $0.count) }
            return out
        }

        /// Report slots and the offset histogram.
        func report() -> (report: [Int64], histogram: [Int32]) {
            var report = [Int64](repeating: 0, count: Practice.reportLen)
            var hist = [Int32](repeating: 0, count: Practice.histLen)
            let h = handle
            _ = report.withUnsafeMutableBufferPointer { r in
                hist.withUnsafeMutableBufferPointer {
                    nanaho_practice_report(h, r.baseAddress, r.count, $0.baseAddress, $0.count)
                }
            }
            return (report, hist)
        }
    }

    static func remainingMs(r0: Int64, elapsedMs: Int64) -> Int64 {
        checkLayout()
        return nanaho_practice_remaining_ms(r0, elapsedMs)
    }

    static func battleStartElapsed(r0: Int64, elapsedMs: Int64) -> Int64 {
        checkLayout()
        return nanaho_practice_battle_start_elapsed(r0, elapsedMs)
    }

    /// `[minutes, startCs, endCs, windowMs, centreMs]` after the core's sanitizer.
    static func sanitize(minutes: Int64, startCs: Int64, endCs: Int64) -> [Int64] {
        checkLayout()
        var out = [Int64](repeating: 0, count: sanitizedLen)
        _ = out.withUnsafeMutableBufferPointer {
            nanaho_practice_sanitize(minutes, startCs, endCs, $0.baseAddress, $0.count)
        }
        return out
    }

    /// Up to four `(code, a, b)` recommendations for `report`.
    static func recommend(report: [Int64], calibrationMs: Int64, highwayOn: Bool,
                          highwayApproachMs: Int64, distraction: Int32) -> [[Int64]] {
        checkLayout()
        var out = [Int64](repeating: 0, count: recoCapacity)
        let n = report.withUnsafeBufferPointer { r in
            out.withUnsafeMutableBufferPointer {
                nanaho_practice_recommend(r.baseAddress, r.count, calibrationMs, highwayOn,
                                          highwayApproachMs, distraction, $0.baseAddress, $0.count)
            }
        }
        return (0..<max(0, Int(n))).map { Array(out[$0 * recoLen..<$0 * recoLen + recoLen]) }
    }

    /// Judged taps more than 250 ms off in `report` (spec 14.5, the core's count);
    /// 0 for a row stored before 2.0.0.
    static func farOff(report: [Int64]) -> Int64 {
        checkLayout()
        return report.withUnsafeBufferPointer { nanaho_practice_far_off($0.baseAddress, $0.count) }
    }

    static func cardElement(_ kind: Int32) -> Int32 {
        checkLayout()
        return nanaho_practice_card_element(kind)
    }

    static func cardHasEffect(_ kind: Int32) -> Bool {
        checkLayout()
        return nanaho_practice_card_has_effect(kind)
    }

    /// The distraction plan for a `sessionMs` round. The core sizes it (bounded by
    /// the 15-minute round); off or an out-of-range `sessionMs` is empty and
    /// allocates nothing.
    static func distractionPlan(seed: UInt32, level: Int32, sessionMs: Int64) -> [NanahoDistractionEvent] {
        checkLayout()
        let capacity = nanaho_distraction_capacity(level, sessionMs)
        if capacity == 0 { return [] }
        var buf = [NanahoDistractionEvent](repeating: NanahoDistractionEvent(), count: capacity)
        let n = buf.withUnsafeMutableBufferPointer {
            nanaho_distraction_plan(seed, level, sessionMs, $0.baseAddress, $0.count)
        }
        return Array(buf.prefix(max(0, Int(n))))
    }
}
