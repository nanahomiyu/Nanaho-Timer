package com.allbtimer.overlay.mascot

import kotlin.math.floor
import kotlin.math.min

/*
 * Her lines type out and her mouth moves with them: Kotlin port of
 * ui/src/mascot/talk.ts, so every platform draws the same mouth on the same
 * frame. Pure functions of whole milliseconds
 * since the line (or its page) began and the line's length: code points,
 * newlines excluded. No allocation.
 */
object Talk {
    /** Milliseconds per character at normal text speed. */
    const val REVEAL_MS = 25L
    /** Her mouth's steps while the text appears, repeating; 1 is the talking shape's least opening (0, outside the reveal, her face's rest mouth). */
    private val STEPS = intArrayOf(1, 2, 3, 1, 2)
    const val STEP_MIN_MS = 80L
    const val STEP_SPREAD = 61L

    /** Characters that show (code points, newlines excluded). */
    fun length(text: String): Int {
        var n = 0
        var i = 0
        while (i < text.length) {
            val cp = text.codePointAt(i)
            if (cp != '\n'.code) n++
            i += Character.charCount(cp)
        }
        return n
    }

    /** When the reveal is over and her mouth closes (ms after the start). */
    fun endMs(len: Int): Long = len * REVEAL_MS

    /** Characters shown `ms` after the start: the first at once, then one every [REVEAL_MS]. */
    fun revealCount(ms: Long, len: Int): Int {
        if (ms < 0 || len <= 0) return 0
        return min(len.toLong(), ms / REVEAL_MS + 1).toInt()
    }

    /** How long her mouth's step `i` lasts (ms). */
    fun stepMs(i: Int): Long {
        val h = ((i + 1) * 0x9E3779B1.toInt()) ushr 16
        return STEP_MIN_MS + h % STEP_SPREAD
    }

    /** Her mouth `ms` after the start of a line of `len` characters typing out (at rest, 0, outside the reveal). */
    fun mouth(ms: Long, len: Int): Int {
        if (ms < 0 || ms >= endMs(len)) return 0
        var start = 0L
        var i = 0
        while (true) {
            start += stepMs(i)
            if (ms < start) return STEPS[i % STEPS.size]
            i++
        }
    }

    /** UTF-16 index in `text` after its first `count` shown characters (newlines and the phrases' word joiners are not counted). */
    fun cut(text: String, count: Int): Int {
        if (count <= 0) return 0
        var n = 0
        var i = 0
        while (i < text.length) {
            val cp = text.codePointAt(i)
            i += Character.charCount(cp)
            if (cp != '\n'.code && cp != com.allbtimer.overlay.wizard.WORD_JOINER.code && ++n == count) break
        }
        return i
    }

    /** Whole ms from a double ms span (the platforms floor the same way). */
    fun wholeMs(ms: Double): Long = if (ms.isNaN()) 0 else floor(ms).toLong()
}

/** The setup-screen topics she introduces once each (mascotModel.ts MASCOT_TOPICS, the same keys). */
enum class MascotTopic(val key: String) {
    BATTLE_TIME("battle_time"),
    SIZE("size"),
    FPS("fps"),
    SHOW_MS("show_ms"),
    LOOK("look"),
    ADVANCED("advanced"),
    RHYTHM("rhythm"),
    REGION("region"),
    CALIBRATION("calibration"),
    RESYNC("resync"),
}
