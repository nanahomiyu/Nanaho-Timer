package com.allbtimer.overlay

/**
 * Battle practice (docs/core-contracts.md section 14) over the JNI binding:
 * every rule (card stream, ring rule, row cooldown, call schedule, judgement,
 * report, recommendations, distraction plan) lives in the Rust core and is
 * pinned by the golden vectors in `core/vectors/practice.json`.
 *
 * Records are the core's flat slot layouts; the `EV_*`, `ST_*` and `RP_*`
 * indices name them. Elapsed instants are whole ms on the true synced clock
 * since the round started; a tap passes its `MotionEvent.eventTime` mapped to
 * that clock, never the handler time.
 */
object Practice {
    const val EVENT_LEN = 17
    const val STATE_LEN = 16
    const val REPORT_LEN = 21
    const val HIST_LEN = 52
    const val RECO_LEN = 3
    const val MAX_RECOMMENDATIONS = 4
    const val DISTRACTION_EVENT_LEN = 8
    const val HAND_SIZE = 5
    const val SANITIZED_LEN = 5
    const val COOLDOWN_MS = 4_000L
    const val EARLY_MS = 1_000L
    const val LATE_MS = 600L
    const val MINUTES_MIN = 1L
    const val MINUTES_MAX = 15L
    const val MINUTES_DEFAULT = 3L
    const val DISTRACTION_DEFAULT = 2

    /** The core's `CONSTANTS`, in order; checked once at first use. */
    val CONSTANTS = longArrayOf(
        EVENT_LEN.toLong(), STATE_LEN.toLong(), REPORT_LEN.toLong(), HIST_LEN.toLong(),
        RECO_LEN.toLong(), MAX_RECOMMENDATIONS.toLong(), DISTRACTION_EVENT_LEN.toLong(),
        HAND_SIZE.toLong(), SANITIZED_LEN.toLong(), COOLDOWN_MS, EARLY_MS, LATE_MS,
        MINUTES_MIN, MINUTES_MAX, MINUTES_DEFAULT, DISTRACTION_DEFAULT.toLong(),
    )

    init {
        val core = LongArray(CONSTANTS.size)
        check(NanahoCore.practiceConstants(core) && core.contentEquals(CONSTANTS)) {
            "nanaho_core practice layout mismatch"
        }
    }

    // Event record.
    const val EV_KIND = 0
    const val EV_WAKE = 1
    const val EV_CALL_INDEX = 2
    const val EV_LABEL = 3
    const val EV_CENTRE_REMAINING = 4
    const val EV_CENTRE_ELAPSED = 5
    const val EV_ISSUED = 6
    const val EV_REASON = 7
    const val EV_OFFSET = 8
    const val EV_JUDGEMENT = 9
    const val EV_POINTS = 10
    const val EV_HIT = 11
    const val EV_SLOT = 12
    const val EV_CARD = 13
    const val EV_DRAWN = 14
    const val EV_RINGED = 15
    /** In-window hits in a row after a closed call (core spec 14.9); -1 on other kinds. */
    const val EV_STREAK = 16

    const val EVENT_IDLE = 0L
    const val EVENT_CALL = 1L
    const val EVENT_EXPIRED = 2L
    const val EVENT_FINISHED = 3L
    const val EVENT_JUDGED = 4L
    const val EVENT_STRAY = 5L
    const val EVENT_LOCKED = 6L
    const val EVENT_BEHIND = 7L
    const val EVENT_ENDED = 8L
    const val EVENT_BAD_SLOT = 9L
    const val EVENT_NOT_STARTED = 10L

    // State record: hand kinds at ST_HAND, ring flags at ST_RINGS.
    const val ST_R0 = 0
    const val ST_LAST_ELEMENT = 1
    const val ST_UNLOCK = 2
    const val ST_FINISHED = 3
    const val ST_ISSUED = 4
    const val ST_CALL_OPEN = 5
    const val ST_HAND = 6
    const val ST_RINGS = 11

    // Report record.
    const val RP_CALLS = 0
    const val RP_TAPS = 1
    const val RP_HITS = 2
    const val RP_SCORE = 3
    const val RP_MAX_SCORE = 4
    const val RP_ACCURACY_PERMILLE = 5
    const val RP_HIT_RATE_PERMILLE = 6
    const val RP_MEAN_X100 = 7
    const val RP_SD_X100 = 8
    const val RP_SE_X100 = 9
    const val RP_GRADE = 10
    const val RP_NO_TAP = 15
    const val RP_ROW_RESTING = 16
    const val RP_STRAYS = 17
    const val RP_WINDOW_MS = 20

    // Recommendation codes.
    const val RECO_MORE_TAPS = 1L
    const val RECO_CALIBRATION = 2L
    const val RECO_HIGHWAY_ON = 3L
    const val RECO_HIGHWAY_APPROACH = 4L
    const val RECO_WINDOW_WIDER = 5L
    const val RECO_WINDOW_TIGHTER = 6L
    const val RECO_NEXT_DISTRACTION = 7L
    const val RECO_ROW_RESTING = 8L
    const val RECO_NO_CHANGE = 9L
    const val RECO_MISSED_CALLS = 10L
    const val RECO_CAL_LIMIT = 11L

    const val ELEMENT_NONE = -1
    const val ELEMENT_FIRE = 0
    const val ELEMENT_WIND = 1
    const val ELEMENT_WATER = 2

    const val DISTRACTION_OFF = 0
    const val DISTRACTION_LOW = 1
    const val DISTRACTION_MEDIUM = 2
    const val DISTRACTION_REAL = 3

    /**
     * One round. Not thread-safe by itself (the core serialises calls on one
     * handle); [close] frees the core slot. [poll] / [tap] write into reused
     * arrays and return them, so a round allocates nothing per call.
     */
    class Session(seed: Int, minutes: Long, cooldown: Boolean, windowStartCs: Long, windowEndCs: Long) :
        AutoCloseable {
        private var handle: Long = run {
            check(CONSTANTS.isNotEmpty())
            NanahoCore.practiceNew(seed, minutes, cooldown, windowStartCs, windowEndCs)
        }
        private val event = LongArray(EVENT_LEN)
        private val stateOut = LongArray(STATE_LEN)

        init {
            check(handle != 0L) { "no free practice session slot" }
        }

        /** Advances the schedule to [elapsedMs]; loop until `EVENT_IDLE` / `EVENT_FINISHED`. */
        fun poll(elapsedMs: Long): LongArray {
            check(NanahoCore.practicePoll(handle, elapsedMs, event)) { "practice session closed" }
            return event
        }

        /** A tap on [slot] at the input event's [elapsedMs]; drain [poll] first (`EVENT_BEHIND`). */
        fun tap(slot: Int, elapsedMs: Long): LongArray {
            check(NanahoCore.practiceTap(handle, slot.toLong(), elapsedMs, event)) { "practice session closed" }
            return event
        }

        fun state(): LongArray {
            check(NanahoCore.practiceState(handle, stateOut)) { "practice session closed" }
            return stateOut
        }

        /** Report slots and the histogram (fresh arrays: once per round). */
        fun report(): Pair<LongArray, IntArray> {
            val report = LongArray(REPORT_LEN)
            val hist = IntArray(HIST_LEN)
            check(NanahoCore.practiceReport(handle, report, hist)) { "practice session closed" }
            return report to hist
        }

        override fun close() {
            NanahoCore.practiceFree(handle)
            handle = 0L
        }
    }

    fun remainingMs(r0: Long, elapsedMs: Long): Long = NanahoCore.practiceRemainingMs(r0, elapsedMs)

    fun battleStartElapsed(r0: Long, elapsedMs: Long): Long = NanahoCore.practiceBattleStartElapsed(r0, elapsedMs)

    /** `[minutes, startCs, endCs, windowMs, centreMs]` after the core's sanitizer. */
    fun sanitize(minutes: Long, startCs: Long, endCs: Long): LongArray =
        LongArray(SANITIZED_LEN).also { check(NanahoCore.practiceSanitize(minutes, startCs, endCs, it)) }

    /** Up to four `(code, a, b)` recommendations for [report]. */
    fun recommend(
        report: LongArray,
        calibrationMs: Long,
        highwayOn: Boolean,
        highwayApproachMs: Long,
        distraction: Int,
    ): List<LongArray> {
        val out = LongArray(MAX_RECOMMENDATIONS * RECO_LEN)
        val n = NanahoCore.practiceRecommend(report, calibrationMs, highwayOn, highwayApproachMs, distraction, out)
        check(n >= 0) { "report too short" }
        return (0 until n).map { out.copyOfRange(it * RECO_LEN, it * RECO_LEN + RECO_LEN) }
    }

    /** Judged taps more than 250 ms off in [report] (spec 14.5); 0 for a row stored before 2.0.0. */
    fun farOff(report: LongArray): Long = NanahoCore.practiceFarOff(report)

    fun cardElement(kind: Int): Int = NanahoCore.practiceCardElement(kind)

    fun cardHasEffect(kind: Int): Boolean = NanahoCore.practiceCardHasEffect(kind)

    private val EMPTY_PLAN = IntArray(0)

    /**
     * The distraction plan: 8 ints per event (kind, atMs, durMs, xPct, yPct, size, hue, ampPermille).
     * The core sizes it (bounded by the 15-minute round); off or an out-of-range [sessionMs] is
     * empty and allocates nothing.
     */
    fun distractionPlan(seed: Int, level: Int, sessionMs: Long): IntArray {
        val capacity = NanahoCore.distractionCapacity(level, sessionMs)
        if (capacity == 0) return EMPTY_PLAN
        val buf = IntArray(capacity)
        val n = NanahoCore.distractionPlan(seed, level, sessionMs, buf)
        check(n >= 0) { "distraction plan buffer" }
        return buf.copyOf(n * DISTRACTION_EVENT_LEN)
    }
}
