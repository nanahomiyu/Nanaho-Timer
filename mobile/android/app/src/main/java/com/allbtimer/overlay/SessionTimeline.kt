package com.allbtimer.overlay

import java.time.DateTimeException
import java.time.Instant
import java.time.LocalTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

enum class Phase {
    WAITING,
    PREP,
    BATTLE,
    FINISHED,
}

data class TimelineSnapshot(
    val phase: Phase,
    val remainingMs: Long,
)

/**
 * Timer model for one battle time in one zone: a thin wrapper over the shared
 * Rust core ([NanahoCore], spec `docs/core-contracts.md`). The core owns every
 * rule (phase table, rollover choice, grammar, formatting, offsets, settings);
 * this class keeps the host-only part, `java.time` turning the battle time into
 * the three candidate instants (yesterday / today / tomorrow, gap times
 * forward, overlap times earlier), and the cached battle start.
 *
 * Per frame, the live surfaces call [render] once and read [frameChars] /
 * [frameTextLength] / [frameOffsetText]: one JNI call into caller-owned
 * arrays, the readout copied into a reused `CharArray` when its bytes change,
 * offsets from a static table. Nothing is allocated per frame, changed or
 * not; [frameText] builds a `String` only when read.
 * [render] and its buffers are main-thread only (overlay collector and
 * Compose both run on the main looper); the battle-start cache is a single
 * immutable holder, so [snapshot] / [formatOffsetSeconds] are safe elsewhere.
 *
 * Any battle-time text is accepted: [normalizeBattleTime] maps what an
 * earlier release stored to its wall time and anything else to the default,
 * so a stale Intent extra or pref never throws here.
 */
class SessionTimeline(
    battleTime: String,
    internal val zoneId: ZoneId,
) {
    private val selectedLocalTime: LocalTime = parseBattleTime(normalizeBattleTime(battleTime)).let {
        LocalTime.of(it / 60, it % 60)
    }

    /**
     * Cached battle start. The core cache rule (`schedule_needs_refresh`:
     * refresh when now < computedAt or now > start + BATTLE_DURATION_MS) is
     * folded into a validity window when the start is computed, so a frame
     * checks two longs instead of making a second native call.
     */
    private class Schedule(val computedAtMs: Long, val battleStartMs: Long) {
        val validUntilMs: Long = saturatingAdd(battleStartMs, BATTLE_DURATION_MS)
    }

    @Volatile private var schedule: Schedule? = null

    private val frameOut = ByteArray(NanahoCore.OUT_LEN)
    private val lastTextBytes = ByteArray(NanahoCore.OUT_LEN)
    private var lastTextLen = -1
    private var offsetsSource: List<Long>? = null
    private var offsetsArray = LongArray(0)

    private val textChars = CharArray(NanahoCore.OUT_LEN)
    private var textCache: String? = ""

    /**
     * Readout of the last [render] call, ASCII digits and colons in the first
     * [frameTextLength] slots. Reused and overwritten by every changed frame:
     * read it right after [render], never keep it.
     */
    val frameChars: CharArray get() = textChars

    /** Number of readout characters in [frameChars]. */
    var frameTextLength: Int = 0
        private set

    /** Readout of the last [render] call as a String, built on first read after a change. */
    val frameText: String
        get() = textCache ?: String(textChars, 0, frameTextLength).also { textCache = it }

    /** Phase of the last [render] call. */
    val framePhase: Phase
        get() = phaseOf(frameOut[NanahoCore.OUT_PHASE].toInt())

    /** Number of offset readouts the last [render] call produced. */
    val frameOffsetCount: Int
        get() = frameOut[NanahoCore.OUT_OFFSET_COUNT].toInt()

    /** "SS" readout of offset [index] from the last [render] call. */
    fun frameOffsetText(index: Int): String =
        TWO_DIGITS[frameOut[NanahoCore.OUT_OFFSETS + index].toInt().coerceIn(0, 99)]

    /**
     * The per-frame call: phase, remaining time, readout and offset readouts
     * in one native call. Returns true when the readout changed.
     */
    fun render(nowUtcMs: Long, showCentiseconds: Boolean, offsetsMs: List<Long>): Boolean =
        renderAt(nowUtcMs, battleStartUtcMs(nowUtcMs), showCentiseconds, offsetsMs)

    /**
     * [render] against an explicit battle start instead of the daily battle
     * time: battle practice draws its own battle (core `practice_battle_start_elapsed`)
     * through the same buffers and change check. Main-thread only, like [render].
     */
    fun renderAt(nowUtcMs: Long, battleStartUtcMs: Long, showCentiseconds: Boolean, offsetsMs: List<Long>): Boolean {
        if (offsetsMs !== offsetsSource) {
            offsetsSource = offsetsMs
            offsetsArray = offsetsMs.toLongArray()
        }
        NanahoCore.renderFrame(
            nowUtcMs,
            battleStartUtcMs,
            showCentiseconds,
            offsetsArray,
            offsetsArray.size,
            frameOut,
        )
        val len = frameOut[NanahoCore.OUT_TEXT_LEN].toInt()
        var same = len == lastTextLen
        if (same) {
            for (i in 0 until len) {
                if (frameOut[NanahoCore.OUT_TEXT + i] != lastTextBytes[i]) {
                    same = false
                    break
                }
            }
        }
        if (same) return false
        System.arraycopy(frameOut, NanahoCore.OUT_TEXT, lastTextBytes, 0, len)
        lastTextLen = len
        for (i in 0 until len) textChars[i] = (lastTextBytes[i].toInt() and 0x7F).toChar()
        frameTextLength = len
        textCache = null
        return true
    }

    fun snapshot(nowUtcMs: Long): TimelineSnapshot {
        val out = ByteArray(NanahoCore.OUT_LEN)
        val remaining = NanahoCore.renderFrame(nowUtcMs, battleStartUtcMs(nowUtcMs), true, null, 0, out)
        return TimelineSnapshot(phaseOf(out[NanahoCore.OUT_PHASE].toInt()), remaining)
    }

    /**
     * Two-digit "SS" readout of the timer state [offsetMs] in the future: one
     * primitive JNI call, the label from a static table (no allocation; the
     * setup preview runs it per field on every clock tick).
     */
    fun formatOffsetSeconds(nowUtcMs: Long, offsetMs: Long): String =
        TWO_DIGITS[NanahoCore.frameOffsetSeconds(nowUtcMs, battleStartUtcMs(nowUtcMs), offsetMs).coerceIn(0, 99)]

    fun formatRemaining(nowUtcMs: Long, showCentiseconds: Boolean = true): String =
        NanahoCore.formatTimer(snapshot(nowUtcMs).remainingMs, showCentiseconds)

    /** Battle start for [nowUtcMs], recomputed only when the core cache rule says so. */
    fun battleStartUtcMs(nowUtcMs: Long): Long {
        val cached = schedule
        if (cached != null && nowUtcMs >= cached.computedAtMs && nowUtcMs <= cached.validUntilMs) {
            return cached.battleStartMs
        }
        val today = Instant.ofEpochMilli(nowUtcMs).atZone(zoneId).toLocalDate()
        // atZone: a gap time moves forward by the gap, an overlap time takes
        // the earlier offset (docs/core-contracts.md section 3).
        // Near the ends of the Long range a candidate instant has no epoch-ms
        // value (`toEpochMilli` throws); it becomes the core's sentinel
        // (Long.MIN_VALUE / Long.MAX_VALUE), which the chooser never picks as a
        // battle (docs/core-contracts.md section 3).
        fun candidate(daysFromToday: Long): Long {
            val instant = try {
                today.plusDays(daysFromToday).atTime(selectedLocalTime).atZone(zoneId).toInstant()
            } catch (_: DateTimeException) {
                return if (daysFromToday < 0) Long.MIN_VALUE else Long.MAX_VALUE
            }
            return try {
                instant.toEpochMilli()
            } catch (_: ArithmeticException) {
                if (instant.epochSecond < 0) Long.MIN_VALUE else Long.MAX_VALUE
            }
        }
        val start = NanahoCore.chooseBattleStartMs(candidate(-1), candidate(0), candidate(1), nowUtcMs)
        // A sentinel start ("no battle") is never cached (core rule: its window
        // would saturate to forever).
        schedule = if (start != Long.MIN_VALUE && start != Long.MAX_VALUE) Schedule(nowUtcMs, start) else null
        return start
    }

    companion object {
        private val C = NanahoCore.constantTable

        /** Two-digit strings 00-99, so offset readouts never allocate. */
        private val TWO_DIGITS: Array<String> = Array(100) { if (it < 10) "0$it" else it.toString() }

        val PREP_DURATION_MS: Long = C[0]
        val BATTLE_DURATION_MS: Long = C[1]

        /** Cap on a single advanced-mode offset value (core `OFFSET_MS_LIMIT`). */
        val OFFSET_MS_LIMIT_MS: Long = C[2]

        /** Maximum offsets persisted and rendered by the core (6). */
        val MAX_OFFSETS: Int = C[3].toInt()

        /** Manual-calibration bounds (core `CALIBRATION_MS_LIMIT` / `_STEP_MS`). */
        val CALIBRATION_MS_LIMIT_MS: Long = C[4]
        val CALIBRATION_STEP_MS: Long = C[5]

        /** Overlay render-rate presets in frames per second. */
        val OVERLAY_FPS_PRESETS: List<Int> = (8 until 13).map { C[it].toInt() }
        /** Default overlay fps on every surface, also used for invalid stored values. */
        val OVERLAY_FPS_DEFAULT: Int = C[13].toInt()

        private fun saturatingAdd(a: Long, b: Long): Long {
            val r = a + b
            return if (((a xor r) and (b xor r)) < 0) (if (a < 0) Long.MIN_VALUE else Long.MAX_VALUE) else r
        }

        private fun phaseOf(code: Int): Phase = when (code) {
            0 -> Phase.WAITING
            1 -> Phase.PREP
            2 -> Phase.BATTLE
            else -> Phase.FINISHED
        }

        /**
         * Sanitise offset entries into in-range millisecond values: drops nulls
         * and out-of-range values silently (the caller renders an inline error
         * from `R.string.offset_invalid` when the list shrinks), keeps at most
         * [MAX_OFFSETS].
         */
        fun sanitizeOffsets(values: List<Long?>): List<Long> {
            return values
                .filterNotNull()
                .filter { NanahoCore.offsetInRange(it) }
                .take(MAX_OFFSETS)
        }

        /** Snap to the 5 ms step and clamp to +-1 s; null degrades to 0. */
        fun sanitizeCalibrationMs(value: Long?): Long {
            val ms = value ?: return 0L
            return NanahoCore.sanitizeCalibrationMs(ms.toDouble())
        }

        /** A supported preset as is, else (0, the retired smooth value, included) [OVERLAY_FPS_DEFAULT]. */
        fun sanitizeOverlayFps(value: Int): Int = NanahoCore.sanitizeOverlayFps(value.toLong()).toInt()

        fun defaultBattleTime(): String =
            canonicalText(NanahoCore.defaultBattleTime(LocalTime.now().hour))

        fun splitBattleTime(value: String): Triple<String, String, String> =
            splitCanonical(normalizeBattleTime(value))

        /** Pasting a time is live input. Never migrate invalid text or substitute the default. */
        fun parseBattleInput(value: String): Triple<String, String, String>? {
            val minutes = NanahoCore.parseBattleTime(value)
            return if (minutes < 0) null else splitCanonical(canonicalText(minutes))
        }

        private fun splitCanonical(value: String): Triple<String, String, String> {
            val parts = value.split(" ")
            val timeParts = parts[0].split(":")
            return Triple(timeParts[0], timeParts[1], parts[1])
        }

        fun composeBattleTime(hour: String, minute: String, meridiem: String): String {
            val packed = NanahoCore.composeBattleTime(hour, minute, meridiem)
            require(packed != -1) { "Battle hour must be between 01 and 12." }
            require(packed != -2) { "Battle minute must be between 00 and 59." }
            require(packed >= 0) { "Battle meridiem must be AM or PM." }
            return canonicalText(packed)
        }

        /**
         * Canonical text of a persisted battle time; text no release accepted
         * degrades to the default battle time (core-contracts host policy).
         */
        fun normalizeBattleTime(value: String): String = migrateBattleTime(value) ?: defaultBattleTime()

        /**
         * Canonical text for a *persisted* battle time, or null. The core
         * grammar first; then the 1.2.x parser, verbatim, so every string an
         * earlier release stored or accepted keeps its wall time after an
         * upgrade. Migration only: pasted input uses [parseBattleInput].
         */
        fun migrateBattleTime(value: String): String? {
            val packed = NanahoCore.parseBattleTime(value)
            if (packed >= 0) return canonicalText(packed)
            val legacy = legacyParseBattleTime(value) ?: return null
            return canonicalText(legacy.hour * 60 + legacy.minute)
        }

        private val legacyTwelveHour = DateTimeFormatter.ofPattern("hh:mm a", Locale.US)
        private val legacyTwentyFourHour = DateTimeFormatter.ofPattern("HH:mm", Locale.US)

        /** The 1.2.1 `parseBattleTime`, verbatim (null instead of throwing). */
        internal fun legacyParseBattleTime(value: String): LocalTime? {
            val trimmed = value.trim().uppercase(Locale.US)
            for (formatter in listOf(legacyTwelveHour, legacyTwentyFourHour)) {
                try {
                    return LocalTime.parse(trimmed, formatter)
                } catch (_: Exception) {
                }
            }
            return null
        }

        /** Minutes of day of canonical text (callers normalise first). */
        private fun parseBattleTime(value: String): Int =
            NanahoCore.parseBattleTime(value).let { if (it >= 0) it else 20 * 60 }

        private fun canonicalText(minutesOfDay: Int): String =
            requireNotNull(NanahoCore.battleTimeText(minutesOfDay)) { "battle time out of range" }
    }
}
