package com.allbtimer.overlay

import kotlin.math.max
import kotlin.math.min

/**
 * What the practice battle scene shows, as a pure function of the round's
 * events and one elapsed instant (true synced clock, ms since the round
 * started). The views draw it without reading a clock, so the same instant
 * and events always produce the same picture.
 *
 * The used card flashes and fades in its socket while a draw rises into the
 * last slot and its neighbours close the gap. The row rests 4 s with a
 * clockwise wedge (no number, no ready flash); a ring glows on a card whose
 * element differs from the last used card. No expanding centre ripple (that
 * is the in-game order buff) and no cut-in. Each judgement shows one word
 * at the centre of the stage and a ring burst from the tapped card
 * (the browser's `pr-word` / `pr-burst`).
 *
 * Every array is preallocated: an update per event (a few per call) and a
 * draw per frame allocate nothing.
 */
class PracticeScene {

    internal val handMotion = PracticeHandMotion()

    // Calls: the open (or last) call and the last three closed ones.
    var callLabel = -1
        private set
    var callOpen = false
        private set
    var callAt = Long.MIN_VALUE
        private set
    val chipLabels = IntArray(CHIPS)
    /** Judgement per chip: 0 perfect, 1 great, 2 good, 3 miss, 4 row resting. */
    val chipMarks = IntArray(CHIPS)
    var chipCount = 0
        private set

    /**
     * The one judgement on stage: the centre word and the ring burst from
     * the tapped card. A new event replaces the current one at once.
     */
    class Feedback {
        var slot = 2
        /** Element of the used card (the burst colour), -1 for none: an expired call has no burst. */
        var element = -1
        var title: String = ""
        var detail: String? = null
        /** 0 perfect, 1 great, 2 close, 3 missed, 4 no call (stray), 5 cards resting. */
        var tone = 0
        var at = Long.MIN_VALUE
        /** The CALL popup holds the middle: the word stands beside it. */
        var beside = false
        /** Bumped per event, so the word view re-lays its text once per event. */
        var serial = 0

        fun stepAside() {
            if (beside) return
            beside = true
            serial++
        }
    }
    val feedback = Feedback()

    /** In-window hits in a row (the core's, spec 14.9). */
    var streak = 0

    // Totals for the HUD (the round's running count). The figures change in one frame, the
    // bar follows half a second later ([share]).
    var score = 0
        private set
    var par = 0
        private set
    private var shareFrom = 0.5f
    private var shareTo = 0.5f
    private var shareAt = NEVER
    var hits = 0
    var closed = 0
    var sessionMs = 180_000L

    /** The ring's arc: the share of closed calls hit in the window. */
    fun gaugeFill(): Float = if (closed <= 0) 0f else (hits.toFloat() / closed).coerceIn(0f, 1f)

    /** Elapsed instant the round finished (the "Time" banner), or MIN. */
    var finishedAt = Long.MIN_VALUE

    /** Reduced motion settles the hand at once. The sweep stays as timing information. */
    var reducedMotion = false
        set(value) {
            field = value
            if (value) handMotion.hold()
        }

    /** A fresh hand of five at round start. */
    fun reset(kinds: IntArray, rings: BooleanArray, sessionMs: Long) {
        handMotion.reset(kinds, rings)
        callLabel = -1
        callOpen = false
        callAt = Long.MIN_VALUE
        goUntil = BANNER_MS
        chipCount = 0
        feedback.at = Long.MIN_VALUE
        streak = 0
        score = 0
        par = 0
        shareFrom = 0.5f
        shareTo = 0.5f
        shareAt = NEVER
        hits = 0
        closed = 0
        finishedAt = Long.MIN_VALUE
        this.sessionMs = sessionMs
    }

    /**
     * A card use at [at]: the card in [slot] leaves, the ones to its right
     * close the gap, [drawnKind] enters at slot 4; [rings] are the hand's
     * ring flags after the use; [unlock] the row's rest end (-1: cooldown off).
     */
    fun use(slot: Int, at: Long, drawnKind: Int, rings: BooleanArray, unlock: Long) {
        handMotion.use(slot, at, drawnKind, rings, unlock, reducedMotion)
    }

    fun call(label: Int, at: Long) {
        callLabel = label
        callOpen = true
        callAt = at
        // A stray tap or a late expiry can share a frame with the call: its word steps aside.
        if (wordAlpha(at) > 0f) feedback.stepAside()
    }

    /** A call closed: [mark] 0 perfect, 1 great, 2 good, 3 miss, 4 row resting. */
    fun closeCall(label: Int, mark: Int) {
        callOpen = false
        System.arraycopy(chipLabels, 0, chipLabels, 1, CHIPS - 1)
        System.arraycopy(chipMarks, 0, chipMarks, 1, CHIPS - 1)
        chipLabels[0] = label
        chipMarks[0] = mark
        chipCount = min(CHIPS, chipCount + 1)
    }

    /**
     * A judgement, stray tap or expired call at [at]: the centre word and
     * the burst from [slot] in [element] (-1: none).
     */
    fun judge(slot: Int, element: Int, title: String, detail: String?, tone: Int, at: Long) {
        goUntil = min(goUntil, max(at, 0L))
        val f = feedback
        f.slot = slot
        f.element = element
        f.title = title
        f.detail = detail
        f.tone = tone
        f.at = at
        f.beside = callShowing(at)
        f.serial++
    }

    /** New totals at [at]: the bar sets out from where it is. */
    fun setTotals(score: Int, par: Int, at: Long) {
        this.score = score
        this.par = par
        val next = if (score + par == 0) 0.5f else score.toFloat() / (score + par)
        if (next == shareTo) return
        shareFrom = share(at)
        shareTo = next
        shareAt = at
    }

    /** Our part of the score bar at [e]: half a second after the figures, in 470 ms. */
    fun share(e: Long): Float {
        if (reducedMotion || shareAt == NEVER) return shareTo
        return shareFrom + (shareTo - shareFrom) * bezier((e - shareAt - BAR_DELAY_MS) / 470f, 0.65f, 0f, 0.35f, 1f)
    }

    /** 0..1 through the seam's glow and the sparks' drift, which start with the bar; -1 when still. */
    fun seam(e: Long): Float {
        if (reducedMotion || shareAt == NEVER) return -1f
        val t = (e - shareAt - BAR_DELAY_MS).toFloat() / SEAM_MS
        return if (t in 0f..1f) t else -1f
    }

    /** The next instant the score bar needs a frame: [e] itself while it moves. */
    fun nextBarChange(e: Long): Long = when {
        reducedMotion || shareAt == NEVER || e > shareAt + BAR_DELAY_MS + SEAM_MS -> Long.MAX_VALUE
        else -> max(e, shareAt + BAR_DELAY_MS)
    }

    /** The scene comes up in place under the countdown, a part [delay] ms after the first: 0..1. */
    fun enter(e: Long, delay: Long): Float =
        if (reducedMotion) 1f else outQuad((e + PracticeActivity.COUNTDOWN_MS - delay) / ENTER_MS)

    fun entering(e: Long): Boolean = !reducedMotion && e < 60L * Practice.HAND_SIZE + ENTER_MS.toLong() - PracticeActivity.COUNTDOWN_MS

    /** The chat line rises into its place with each call: 0..1. */
    fun said(e: Long): Float = if (reducedMotion || callAt == NEVER) 1f else outQuad((e - callAt) / SAID_MS)

    /** The red over the battle clock's last three minutes: one slow beat of 780 ms. */
    fun red(remainingMs: Long): Float {
        if (reducedMotion || remainingMs !in 0L until RED_MS) return 0f
        val t = redPhase(remainingMs)
        return when {
            t < 150f -> t / 150f
            t < 220f -> 1f
            t < 370f -> (370f - t) / 150f
            else -> 0f
        }
    }

    /** How long the red stays as it is: 0 while it fades. */
    fun redRest(remainingMs: Long): Long = when {
        reducedMotion -> Long.MAX_VALUE
        remainingMs >= RED_MS -> remainingMs - RED_MS + 1L
        else -> redPhase(remainingMs).let { t -> if (t < 150f || t in 220f..370f) 0L else ((if (t < 220f) 220f else RED_BEAT_MS.toFloat()) - t).toLong() + 1L }
    }

    private fun redPhase(remainingMs: Long) = Math.floorMod(RED_MS - remainingMs, RED_BEAT_MS).toFloat()

    // ------------------------------------------------------------ queries per frame

    fun resting(e: Long): Boolean = handMotion.resting(e)

    // ------------------------------------------------------------ feedback

    /** Go's end: the first word about a tap takes its place for good. */
    private var goUntil = BANNER_MS

    /** Feedback age at [e], or -1 when none is showing. */
    fun feedbackAge(e: Long): Long {
        val at = feedback.at
        if (at == Long.MIN_VALUE || e < at || e - at >= FEEDBACK_MS) return -1L
        return e - at
    }

    /** The centre word's age fraction at [e] (0..1), or -1 when it is not drawn (never once the round is finished). */
    private fun wordT(e: Long): Float {
        val age = feedbackAge(e)
        if (age < 0L || age >= WORD_MS || (finishedAt != Long.MIN_VALUE && e >= finishedAt)) return -1f
        return age.toFloat() / WORD_MS
    }

    /** The centre word's opacity at [e]: `pr-word`, 0 -> 1 by 13 %, held to 74 %, out by 100 %. */
    fun wordAlpha(e: Long): Float {
        val t = wordT(e)
        if (t < 0f) return 0f
        if (reducedMotion) return if (t < 0.12f) t / 0.12f else if (t < 0.74f) 1f else (1f - t) / 0.26f
        return when {
            t < 0.13f -> easeOutCss(t / 0.13f)
            t < 0.74f -> 1f
            else -> 1f - easeOutCss((t - 0.74f) / 0.26f)
        }
    }

    /** The centre word's rise in dp at [e]: +10 -> 0 by 13 %, held, -> -8 at the end; 0 under reduced motion. */
    fun wordDy(e: Long): Float {
        val t = wordT(e)
        if (t < 0f || reducedMotion) return 0f
        return when {
            t < 0.13f -> 10f * (1f - easeOutCss(t / 0.13f))
            t < 0.74f -> 0f
            else -> -8f * easeOutCss((t - 0.74f) / 0.26f)
        }
    }

    /** The centre word's scale at [e]: 0.92 -> 1.06 by 13 % -> 1 by 23 %; 1 under reduced motion. */
    fun wordScale(e: Long): Float {
        val t = wordT(e)
        if (t < 0f || reducedMotion) return 1f
        return when {
            t < 0.13f -> 0.92f + 0.14f * easeOutCss(t / 0.13f)
            t < 0.23f -> 1.06f - 0.06f * easeOutCss((t - 0.13f) / 0.10f)
            else -> 1f
        }
    }

    /** Burst ring [ring] (0 every tap, 1 the second ring of a hit) opacity at [e]; 0 without a tapped card. */
    fun burstAlpha(ring: Int, e: Long): Float {
        val k = burstK(ring, e)
        if (k < 0f) return 0f
        if (reducedMotion) {
            val t = k
            return if (t < 0.12f) t / 0.12f else if (t < 0.74f) 1f else (1f - t) / 0.26f
        }
        if (feedback.tone >= 3) return 0.7f * (1f - easeOutCss(k))
        val c = burstCurve(k)
        return if (ring == 0) 0.95f * (1f - c) else 0.8f * (1f - c)
    }

    /** Burst ring [ring] scale at [e] (of the card's diameter). */
    fun burstScale(ring: Int, e: Long): Float {
        val k = burstK(ring, e)
        if (k < 0f || reducedMotion) return 1f
        if (feedback.tone >= 3) return 1f + 0.5f * easeOutCss(k)
        val c = burstCurve(k)
        return if (ring == 0) 0.9f + c else 1f + 1.4f * c
    }

    /** Linear progress of burst ring [ring] at [e] (0..1), or -1 when it is not showing. */
    private fun burstK(ring: Int, e: Long): Float {
        val age = feedbackAge(e)
        if (age < 0L || feedback.element < 0) return -1f
        val hit = feedback.tone < 3
        if ((reducedMotion || !hit) && ring != 0) return -1f
        val start = if (ring == 1) 70L else 0L
        val dur = when {
            reducedMotion -> 420f
            !hit -> 320f
            ring == 0 -> 420f
            else -> 480f
        }
        if (age < start) return -1f
        val t = (age - start) / dur
        return if (t >= 1f) -1f else t
    }

    /** The Perfect-only glint's opacity at [e]: 0 -> 0.95 at 35 % -> 0 over 260 ms. */
    fun glintAlpha(e: Long): Float {
        val age = feedbackAge(e)
        if (age < 0L || age >= GLINT_MS || reducedMotion || feedback.tone != 0 || feedback.element < 0) return 0f
        val t = age.toFloat() / GLINT_MS
        return if (t < 0.35f) 0.95f * easeOutCss(t / 0.35f) else 0.95f * (1f - easeOutCss((t - 0.35f) / 0.65f))
    }

    fun glintScale(e: Long): Float {
        val age = feedbackAge(e)
        if (age < 0L || age >= GLINT_MS) return 1f
        return 0.5f + easeOutCss(age.toFloat() / GLINT_MS)
    }

    /** The call's panel is up: two seconds, until a judgement or Time takes the centre. */
    fun callShowing(e: Long): Boolean =
        callOpen && finishedAt == NEVER && banner(e) == 0 && e - max(callAt, goUntil) in 0L until CALL_MS

    /** The panel's opacity at [e]: in by 8 %, out from 87 %. */
    fun callAlpha(e: Long): Float = when {
        !callShowing(e) -> 0f
        reducedMotion -> 1f
        else -> callT(e).let { t -> if (t < 0.08f) easeOutCss(t / 0.08f) else if (t < 0.87f) 1f else 1f - easeOutCss((t - 0.87f) / 0.13f) }
    }

    /** The panel's way from its place at [e], in its own heights: from 6 % under to 6 % over it. */
    fun callDy(e: Long): Float {
        if (reducedMotion || !callShowing(e)) return 0f
        val t = callT(e)
        return if (t < 0.08f) 0.06f * (1f - easeOutCss(t / 0.08f)) else if (t < 0.87f) 0f else -0.06f * easeOutCss((t - 0.87f) / 0.13f)
    }

    private fun callT(e: Long) = (e - max(callAt, goUntil)).toFloat() / CALL_MS

    /** The still part of the announcement needs no vsync callbacks. */
    fun nextCallChange(e: Long): Long {
        if (!callOpen || finishedAt != NEVER) return Long.MAX_VALUE
        val start = max(callAt, goUntil)
        val end = start + CALL_MS
        return when {
            e < start -> start
            e >= end -> Long.MAX_VALUE
            reducedMotion -> end
            e < start + CALL_MS * 8 / 100 -> e
            else -> max(e, start + CALL_MS * 87 / 100)
        }
    }

    /** The sweep is informational even with reduced motion. Only the refill needs fast frames. */
    fun rowMoving(e: Long): Boolean = rowAnimating(e) || resting(e)

    internal fun rowAnimating(e: Long): Boolean = handMotion.moving(e) || feedbackAge(e) >= 0L || entering(e)

    /** Retire the transition once the draw is seated, even if a clock correction follows. */
    fun settle(e: Long) = handMotion.settle(e)

    /** Accessibility and input always see the logical hand. */
    internal fun cardAt(slot: Int): PracticeHandMotion.Card? = handMotion.nextHand.getOrNull(slot)

    /** Banner at [e]: 3, 2, 1 during the countdown, [BANNER_GO] at the start, [BANNER_TIME] at the end, else 0. */
    fun banner(e: Long): Int = when {
        finishedAt != Long.MIN_VALUE && e >= finishedAt -> if (e - finishedAt < BANNER_MS) BANNER_TIME else 0
        e < -2_000L && e >= -3_000L -> 3
        e < -1_000L && e >= -2_000L -> 2
        e < 0L && e >= -1_000L -> 1
        e in 0L until goUntil -> BANNER_GO
        else -> 0
    }

    /** Banner opacity at [e] (`pr-count`, 900 ms each): 0.6 -> 1 by 28 %, held to 82 %, out by 100 %. */
    fun bannerAlpha(e: Long): Float {
        val t = bannerT(e)
        if (t < 0f) return 0f
        return when {
            t < 0.28f -> 0.6f + 0.4f * easeOutCss(t / 0.28f)
            t < 0.82f -> 1f
            else -> max(0f, 1f - easeOutCss((t - 0.82f) / 0.18f))
        }
    }

    /** Banner scale at [e]: 1.17 -> 1 by 28 % (every banner, Time too); 1 under reduced motion. */
    fun bannerScale(e: Long): Float {
        if (reducedMotion) return 1f
        val t = bannerT(e)
        if (t < 0f || t >= 0.28f) return 1f
        return BANNER_ENTRY_SCALE - (BANNER_ENTRY_SCALE - 1f) * easeOutCss(t / 0.28f)
    }

    private fun bannerT(e: Long): Float {
        val start = when {
            finishedAt != Long.MIN_VALUE && e >= finishedAt -> finishedAt
            e < 0L -> Math.floorDiv(e, 1_000L) * 1_000L
            else -> 0L
        }
        val t = (e - start).toFloat() / BANNER_MS
        return if (t in 0f..1f) t else -1f
    }

    companion object {
        const val CHIPS = 3
        /** Feedback lasts this long after the event (word and burst end by 720 ms). */
        const val FEEDBACK_MS = 760L
        const val WORD_MS = 700L
        const val GLINT_MS = 260L
        private const val NEVER = Long.MIN_VALUE
        private const val BAR_DELAY_MS = 500L
        private const val SEAM_MS = 1_000L
        private const val ENTER_MS = 500f
        private const val SAID_MS = 250f
        private const val RED_MS = 180_000L
        private const val RED_BEAT_MS = 780L
        /** The banner and the centre word sit at 49 % of the field's height. */
        const val CENTRE_Y = 0.49f
        /** The banners' entry scale (`pr-count`): the fit leaves room for it. */
        const val BANNER_ENTRY_SCALE = 1.17f
        const val CALL_MS = 2_000L
        const val BANNER_MS = 900L
        const val BANNER_GO = 10
        const val BANNER_TIME = 11

        private fun bez(u: Float, p1: Float, p2: Float): Float {
            val v = 1f - u
            return 3f * v * v * u * p1 + 3f * v * u * u * p2 + u * u * u
        }

        /** The game's fades: `1 - (1 - t)^2`. */
        fun outQuad(t: Float): Float = (1f - t.coerceIn(0f, 1f)).let { 1f - it * it }

        /** CSS `ease-out`, `cubic-bezier(0, 0, .58, 1)`. */
        fun easeOutCss(t: Float): Float = bezier(t, 0f, 0f, 0.58f, 1f)

        /** The burst curve, `cubic-bezier(.2, .7, .3, 1)`. */
        fun burstCurve(t: Float): Float = bezier(t, 0.2f, 0.7f, 0.3f, 1f)

        /** `cubic-bezier(x1, y1, x2, y2)` at [t], solved for x by bisection (no allocation). */
        fun bezier(t: Float, x1: Float, y1: Float, x2: Float, y2: Float): Float {
            if (t <= 0f) return 0f
            if (t >= 1f) return 1f
            var lo = 0f
            var hi = 1f
            var u = t
            repeat(18) {
                u = (lo + hi) / 2f
                if (bez(u, x1, x2) < t) lo = u else hi = u
            }
            return bez(u, y1, y2)
        }

        /** Lit segments of the five-segment streak ring for [n] (a full ring starts over at the sixth hit). */
        fun streakLit(n: Int): Int = if (n <= 0) 0 else (n - 1) % 5 + 1

        /**
         * The pill's time in whole seconds: counts down the chosen
         * length and reads 0 once the round is finished (the core finishes when
         * no further call fits, up to about 5 s early).
         */
        fun roundClockSeconds(sessionMs: Long, e: Long, finished: Boolean): Long =
            if (finished) 0L else ((sessionMs - max(0L, e)).coerceAtLeast(0L) + 999L) / 1000L

        /** The banner text's width in ems (Han, kana, Hangul and full-width forms 1, anything else 0.62). */
        fun bannerEms(text: CharSequence): Float {
            var ems = 0f
            var i = 0
            while (i < text.length) {
                val cp = Character.codePointAt(text, i)
                val wide = cp in 0x2E80..0x9FFF || cp in 0xAC00..0xD7AF || cp in 0xF900..0xFFEF
                ems += if (wide) 1f else 0.62f
                i += Character.charCount(cp)
            }
            return ems
        }

        /** Base size of the banner and the word: clamp(44, min(16 % of the height, 20 % of the width), 128), in px of [unit] (1 dp). */
        fun bannerBase(w: Float, h: Float, unit: Float): Float = min(h * 0.16f, w * 0.2f).coerceIn(44f * unit, 128f * unit)

        /** Banner text size that keeps [text] (at its entry scale) 16 dp clear of each side of a [w] wide field. */
        fun bannerFontSize(text: CharSequence, w: Float, h: Float, unit: Float): Float {
            val fit = (w - 32f * unit) / (max(bannerEms(text), 0.62f) * BANNER_ENTRY_SCALE)
            return max(1f, min(bannerBase(w, h, unit), fit))
        }

        /** The centre word's size: max(22, 0.4 x the banner base). */
        fun wordFontSize(w: Float, h: Float, unit: Float): Float = max(22f * unit, 0.4f * bannerBase(w, h, unit))
    }
}
