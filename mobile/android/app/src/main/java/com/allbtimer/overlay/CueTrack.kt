package com.allbtimer.overlay

import com.allbtimer.overlay.Customization.Rhythm as R
import kotlin.math.floor

/**
 * One held cue plan read on the host (docs/core-contracts.md 13.2 / 13.3, the
 * frame-host side): the core plans once ([replan]), and every frame reads the
 * flat plan here instead of asking the core again (its JNI `cueSample` /
 * `cueNextMotion` re-plan on every call). The reading is the core's own
 * `Segment::value_at` / `eval` over the flat record, at fractional display
 * ms so motion is smooth between whole milliseconds; it stays within half a
 * unit of `NanahoCore.cueSample` and agrees with `cueNextMotion` over the
 * `custom.json` configs.
 *
 * [scan] tells the frame loop what it needs: whether a moving property
 * (translate / scale) or an opacity ramp is changing now, and the next instant
 * anything else changes (a step key, a copy starting or ending), so a plan that
 * only steps (Window Accent alone) wakes a few times a second and never runs a
 * display-rate loop. Main thread only; nothing allocates after construction.
 */
class CueTrack {
    private val plan = R.CuePlan()
    private val flat: IntArray get() = plan.flat

    /** A plan is held. */
    var planned = false
        private set

    /** Display ms the held plan was made at. */
    val planT: Long get() = plan.tMs

    /** Segments in the held plan (0 when none is held). */
    val count: Int get() = if (planned) plan.segmentCount.coerceIn(0, R.PLAN_CAPACITY) else 0

    /** Plan flags (`PLAN_REDUCED`, `PLAN_SYNC_VOID`). */
    val flags: Int get() = if (planned) flat[R.PLAN_FLAGS] else 0

    /** Set by [scan]: a translate / scale segment is changing at the scanned instant. */
    var motionNow = false
        private set

    /** Set by [scan]: an opacity ramp is changing at the scanned instant. */
    var fadeNow = false
        private set

    fun replan(tMs: Long, battleStartMs: Long, config: IntArray, env: Int) {
        plan.plan(tMs, battleStartMs, config, env)
        planned = true
    }

    fun clear() {
        planned = false
    }

    /**
     * Display ms the held plan must be replaced at, `Long.MAX_VALUE` = no
     * deadline (read from the header without boxing: this runs every frame).
     */
    fun validUntilMs(): Long {
        if (!planned || flat[R.PLAN_NEVER] != 0) return Long.MAX_VALUE
        val wait = flat[R.PLAN_VALID_FOR].toLong()
        return if (plan.tMs > Long.MAX_VALUE - wait) Long.MAX_VALUE else plan.tMs + wait
    }

    /** True when no held plan covers display instant [tMs] (none held, before its `t`, or past its validity). */
    fun stale(tMs: Double): Boolean {
        if (!planned) return true
        if (tMs < plan.tMs) return true
        return tMs >= validUntilMs()
    }

    private fun base(i: Int): Int = R.PLAN_HEADER_LEN + i * R.SEG_LEN

    fun element(i: Int): Int = flat[base(i) + R.SEG_ELEMENT]
    fun prop(i: Int): Int = flat[base(i) + R.SEG_PROP]
    fun copies(i: Int): Int = flat[base(i) + R.SEG_COPIES].coerceIn(0, R.MAX_COPIES)

    private fun keyCount(b: Int): Int = flat[b + R.SEG_KEY_COUNT].coerceIn(0, R.MAX_KEYS)
    private fun keyAt(b: Int, j: Int): Int = flat[b + R.SEG_KEYS + 3 * j]
    private fun keyValue(b: Int, j: Int): Int = flat[b + R.SEG_KEYS + 3 * j + 1]
    private fun keyEase(b: Int, j: Int): Int = flat[b + R.SEG_KEYS + 3 * j + 2]

    /** Iterations played by copy [k] (core `Segment::iterations`). */
    private fun iterations(b: Int, k: Int): Int {
        val copies = flat[b + R.SEG_COPIES].coerceAtLeast(1)
        val left = flat[b + R.SEG_COUNT] - k
        return if (left <= 0) 0 else (left + copies - 1) / copies
    }

    /**
     * Copy [k] of segment [i] at display ms [tMs]: its value, or NaN when
     * that copy is not drawn then (core `Segment::value_at`, unrounded).
     */
    fun value(i: Int, k: Int, tMs: Double): Float {
        val b = base(i)
        if (k >= copies(i)) return Float.NaN
        val period = flat[b + R.SEG_PERIOD_MS]
        if (period <= 0) return Float.NaN
        val since = tMs - plan.tMs - (flat[b + R.SEG_ORIGIN] + k * 1000.0)
        if (since < 0.0) return Float.NaN
        val iter = floor(since / period)
        if (iter >= iterations(b, k)) return Float.NaN
        return eval(b, since - iter * period)
    }

    /** The key list at [u] ms into an iteration (core `eval` / `interpolate`). */
    private fun eval(b: Int, u: Double): Float {
        val n = keyCount(b)
        if (n == 0) return 0f
        var prev = -1
        var j = 0
        while (j < n) {
            if (keyAt(b, j) > u) {
                if (prev < 0) return keyValue(b, j).toFloat()
                return interpolate(b, prev, j, u)
            }
            prev = j
            j++
        }
        return keyValue(b, prev).toFloat()
    }

    private fun interpolate(b: Int, a: Int, c: Int, u: Double): Float {
        val va = keyValue(b, a)
        val span = (keyAt(b, c) - keyAt(b, a)).toDouble()
        val ease = keyEase(b, a)
        if (span <= 0.0 || ease == R.EASE_STEP) return va.toFloat()
        val x = ((u - keyAt(b, a)) / span).coerceIn(0.0, 1.0)
        val e = when (ease) {
            R.EASE_QUAD_IN -> x * x
            R.EASE_QUAD_OUT -> 1.0 - (1.0 - x) * (1.0 - x)
            else -> x
        }
        return (va + (keyValue(b, c) - va) * e).toFloat()
    }

    /**
     * Scan the plan at display ms [tMs]: sets [motionNow] / [fadeNow] and
     * returns the next display instant after [tMs] at which a step key, a copy
     * start or a copy end changes what is drawn (+Infinity when none does).
     * A ramp that starts later is such an instant too (its first key).
     */
    fun scan(tMs: Double): Double {
        motionNow = false
        fadeNow = false
        var next = Double.POSITIVE_INFINITY
        val rel = tMs - plan.tMs
        val n = count
        var i = 0
        while (i < n) {
            val b = base(i)
            val period = flat[b + R.SEG_PERIOD_MS]
            if (period > 0) {
                val copies = copies(i)
                var k = 0
                while (k < copies) {
                    val origin = flat[b + R.SEG_ORIGIN] + k * 1000.0
                    val since = rel - origin
                    if (since < 0.0) {
                        if (origin < next) next = origin
                    } else {
                        val iter = floor(since / period)
                        if (iter < iterations(b, k)) {
                            val iterStart = origin + iter * period
                            val ev = scanIteration(b, since - iter * period, period)
                            if (ev >= 0.0 && iterStart + ev < next) next = iterStart + ev
                        }
                    }
                    k++
                }
            }
            i++
        }
        return if (next == Double.POSITIVE_INFINITY) next else plan.tMs + next
    }

    /** Within one iteration at [u]: flags a running ramp (returns -1), else the ms of the next change. */
    private fun scanIteration(b: Int, u: Double, period: Int): Double {
        val n = keyCount(b)
        var a = -1
        var c = -1
        var j = 0
        while (j < n) {
            if (keyAt(b, j) > u) {
                c = j
                break
            }
            a = j
            j++
        }
        if (a >= 0 && c >= 0 && keyEase(b, a) != R.EASE_STEP && keyValue(b, a) != keyValue(b, c)) {
            if (flat[b + R.SEG_PROP] == R.PROP_OPACITY) fadeNow = true else motionNow = true
            return -1.0
        }
        return if (c >= 0) keyAt(b, c).toDouble() else period.toDouble()
    }
}
