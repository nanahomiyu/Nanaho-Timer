package com.allbtimer.overlay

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

class SessionTimeline(
    battleTime: String,
    private val zoneId: ZoneId,
    private val preBattleMs: Long = 180_000L,
    private val battleMs: Long = 900_000L,
) {
    private val normalizedBattleTime = normalizeBattleTime(battleTime)
    private val selectedLocalTime = parseBattleTime(normalizedBattleTime)
    /// Reusable buffer for ``formatRemaining`` — without this the
    /// per-frame ``String.format`` would allocate a fresh ``Formatter``
    /// plus a short-lived ``String`` on every call (up to 100 Hz from
    /// the overlay ``collectLatest`` and from Compose recomposition on
    /// the setup screen). Since ``formatRemaining`` is only called from
    /// the main thread (overlay ``Dispatchers.Main.immediate`` collector
    /// + Compose recomposition both run on the main looper), the buffer
    /// is safe to reuse without synchronisation.
    private val formatBuffer = StringBuilder(8)

    fun snapshot(nowUtcMs: Long): TimelineSnapshot {
        val battleStartUtcMs = resolveBattleStartUtcMs(nowUtcMs)
        val prepStartUtcMs = battleStartUtcMs - preBattleMs
        val battleEndUtcMs = battleStartUtcMs + battleMs
        return when {
            nowUtcMs < prepStartUtcMs -> TimelineSnapshot(Phase.WAITING, prepStartUtcMs - nowUtcMs)
            nowUtcMs < battleStartUtcMs -> TimelineSnapshot(Phase.PREP, battleStartUtcMs - nowUtcMs)
            nowUtcMs < battleEndUtcMs -> TimelineSnapshot(Phase.BATTLE, battleEndUtcMs - nowUtcMs)
            else -> TimelineSnapshot(Phase.FINISHED, 0L)
        }
    }

    /**
     * Two-digit "SS" readout for the advanced-mode offset timer.
     *
     * Mirrors Python `format_offset_seconds` and Swift
     * `SessionTimeline.formatOffsetSeconds`. Returns the seconds digit pair
     * of the timer state `offsetMs` from now (i.e. with `offsetMs` already
     * subtracted from the current remaining time). Centisecond snap matches
     * `formatRemaining` so the offset and main readouts never race by one
     * tick.
     */
    fun formatOffsetSeconds(nowUtcMs: Long, offsetMs: Long): String {
        val remainingMs = snapshot(nowUtcMs).remainingMs
        val offsetted = remainingMs - offsetMs
        if (offsetted <= 0L) return "00"
        val totalCentiseconds = (offsetted + 5L) / 10L
        val seconds = ((totalCentiseconds % 6_000L) / 100L).toInt()
        return if (seconds < 10) "0$seconds" else seconds.toString()
    }

    fun formatRemaining(nowUtcMs: Long, showCentiseconds: Boolean = true): String {
        val totalCentiseconds = ((snapshot(nowUtcMs).remainingMs.coerceAtLeast(0L) + 5L) / 10L)
        val minutes = (totalCentiseconds / 6_000L).toInt()
        val seconds = ((totalCentiseconds % 6_000L) / 100L).toInt()
        val centiseconds = (totalCentiseconds % 100L).toInt()
        val sb = formatBuffer
        sb.setLength(0)
        // Minutes can exceed two digits during WAITING — users pick any
        // daily battle time, so a battle 4 hours out renders as 240
        // minutes remaining. ``appendTwoDigit`` would emit the literal
        // char ``'0' + 24 = ':'`` for the tens place, corrupting the
        // overlay text. ``appendZeroPaddedMinutes`` keeps the two-digit
        // minimum width and grows naturally for larger values; seconds
        // and centiseconds stay bounded to ``[0, 60)`` / ``[0, 100)`` by
        // construction so the fixed two-digit path is correct for them.
        appendZeroPaddedMinutes(sb, minutes)
        sb.append(':')
        appendTwoDigit(sb, seconds)
        // ``showCentiseconds=false`` (the "show ms" toggle off) drops the
        // ``:CC`` field for a compact MM:SS readout; the WRAP_CONTENT
        // overlay box re-measures to hug the shorter line. Same MM:SS the
        // full readout shows. Cross-platform contract — Python
        // ``format_timer_centiseconds(show_centiseconds=)`` and Swift.
        if (showCentiseconds) {
            sb.append(':')
            appendTwoDigit(sb, centiseconds)
        }
        return sb.toString()
    }

    private fun appendTwoDigit(sb: StringBuilder, value: Int) {
        sb.append(('0' + (value / 10)))
        sb.append(('0' + (value % 10)))
    }

    private fun appendZeroPaddedMinutes(sb: StringBuilder, value: Int) {
        val safe = value.coerceAtLeast(0)
        if (safe < 100) {
            appendTwoDigit(sb, safe)
        } else {
            sb.append(safe.toString())
        }
    }

    private fun resolveBattleStartUtcMs(nowUtcMs: Long): Long {
        val nowLocal = Instant.ofEpochMilli(nowUtcMs).atZone(zoneId)
        var battleStartLocal = nowLocal.toLocalDate().atTime(selectedLocalTime).atZone(zoneId)
        val battleEndLocal = battleStartLocal.plusNanos(battleMs * 1_000_000L)
        if (nowLocal.isAfter(battleEndLocal)) {
            battleStartLocal = battleStartLocal.plusDays(1)
        }
        return battleStartLocal.toInstant().toEpochMilli()
    }

    companion object {
        /**
         * Cap on a single advanced-mode offset value. Mirrors Python
         * `OFFSET_MS_LIMIT` and Swift `SessionTimeline.offsetMsLimit`.
         */
        const val OFFSET_MS_LIMIT_MS: Long = 3_600_000L
        /** Maximum offsets the UI accepts (and can render). */
        const val MAX_OFFSETS: Int = 2

        /**
         * Sanitise a heterogeneous list of offset entries into a clean
         * `List<Long>` of in-range millisecond values. Drops empty
         * strings, non-numeric entries, and out-of-range values silently
         * — the caller renders an inline error from `R.string.offset_invalid`
         * if the parsed list is shorter than the input length.
         */
        fun sanitizeOffsets(values: List<Long?>): List<Long> {
            return values
                .filterNotNull()
                .filter { it >= -OFFSET_MS_LIMIT_MS && it <= OFFSET_MS_LIMIT_MS }
                .take(MAX_OFFSETS)
        }

        /**
         * Manual-calibration bounds. A signed millisecond nudge applied to
         * the *displayed* time (default 0 = render the disciplined clock
         * unchanged). Mirrors Python `CALIBRATION_MS_LIMIT` /
         * `CALIBRATION_STEP_MS` and Swift `calibrationMsLimit` /
         * `calibrationStepMs`.
         */
        const val CALIBRATION_MS_LIMIT_MS: Long = 1_000L
        const val CALIBRATION_STEP_MS: Long = 5L

        /**
         * Snap a raw calibration value to the 5 ms step and clamp to ±1 s.
         * Null / out-of-range input degrades to 0 so a hand-edited or
         * restored pref can never strand the timer on a nonsensical offset.
         * Round half away from zero, symmetric about zero — identical to
         * the Python and Swift mirrors (`sanitize_calibration_ms`).
         */
        fun sanitizeCalibrationMs(value: Long?): Long {
            val ms = value ?: return 0L
            val step = CALIBRATION_STEP_MS
            val magnitude = ((kotlin.math.abs(ms) + step / 2L) / step) * step
            val snapped = if (ms >= 0L) magnitude else -magnitude
            return snapped.coerceIn(-CALIBRATION_MS_LIMIT_MS, CALIBRATION_MS_LIMIT_MS)
        }

        /**
         * Overlay render-rate presets (frames/sec). ``0`` is the smooth
         * sentinel - render the 100 Hz centisecond tick unthrottled; a
         * preset caps redraws to save power. Cross-platform contract:
         * mirrors Python `OVERLAY_FPS_SMOOTH` / `OVERLAY_FPS_PRESETS` and
         * the Windows picker. (iOS keeps its own `PiPFrameRate` enum.)
         */
        const val OVERLAY_FPS_SMOOTH: Int = 0
        val OVERLAY_FPS_PRESETS: List<Int> = listOf(10, 15, 30, 60, 120)

        /**
         * Coerce a raw frame-rate value to a supported preset or the smooth
         * sentinel. Anything outside the preset set degrades to smooth so a
         * hand-edited or forward-version pref can never strand the overlay
         * on a nonsensical rate. Identical preset set in Python / TypeScript.
         */
        fun sanitizeOverlayFps(value: Int): Int {
            return if (value in OVERLAY_FPS_PRESETS) value else OVERLAY_FPS_SMOOTH
        }

        private val twelveHourFormatter = DateTimeFormatter.ofPattern("hh:mm a", Locale.US)
        private val twentyFourHourFormatter = DateTimeFormatter.ofPattern("HH:mm", Locale.US)

        fun defaultBattleTime(): String {
            val now = LocalTime.now().plusHours(1).withMinute(0)
            return formatBattleTime(now)
        }

        fun splitBattleTime(value: String): Triple<String, String, String> {
            val normalized = normalizeBattleTime(value)
            val parts = normalized.split(" ")
            val timeParts = parts[0].split(":")
            return Triple(timeParts[0], timeParts[1], parts[1])
        }

        fun composeBattleTime(hour: String, minute: String, meridiem: String): String {
            val hourValue = hour.toInt()
            val minuteValue = minute.toInt()
            val suffix = meridiem.trim().uppercase(Locale.US)
            require(hourValue in 1..12) { "Battle hour must be between 01 and 12." }
            require(minuteValue in 0..59) { "Battle minute must be between 00 and 59." }
            require(suffix == "AM" || suffix == "PM") { "Battle meridiem must be AM or PM." }
            return String.format(Locale.US, "%02d:%02d %s", hourValue, minuteValue, suffix)
        }

        fun hourOptions(): List<String> = (1..12).map { String.format(Locale.US, "%02d", it) }

        fun minuteOptions(): List<String> = (0..59).map { String.format(Locale.US, "%02d", it) }

        fun meridiemOptions(): List<String> = listOf("AM", "PM")

        fun normalizeBattleTime(value: String): String {
            return formatBattleTime(parseBattleTime(value))
        }

        private fun parseBattleTime(value: String): LocalTime {
            val trimmed = value.trim().uppercase(Locale.US)
            val formatters = listOf(twelveHourFormatter, twentyFourHourFormatter)
            for (formatter in formatters) {
                try {
                    return LocalTime.parse(trimmed, formatter)
                } catch (_: Exception) {
                }
            }
            throw IllegalArgumentException("Battle start time must look like 08:00 PM or 20:00")
        }

        private fun formatBattleTime(value: LocalTime): String = value.format(twelveHourFormatter)
    }
}
