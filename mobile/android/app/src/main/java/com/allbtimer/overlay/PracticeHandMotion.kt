package com.allbtimer.overlay

/**
 * Presentation only. The core has already replaced the hand at contact.
 * Keep two snapshots and one reusable frame, regardless of tap frequency.
 * Positions are offsets in slot pitches from the new, fixed hit targets.
 */
internal class PracticeHandMotion {
    class Card {
        var kind = 0
        var ringed = false
    }

    var prevHand = Array(Practice.HAND_SIZE) { Card() }
        private set
    var nextHand = Array(Practice.HAND_SIZE) { Card() }
        private set
    var tappedSlot = -1
        private set
    var tapAtMs = Long.MIN_VALUE
        private set
    val execAtMs: Long get() = tapAtMs + EXEC_MS
    var cooldownEnd = -1L
        private set
    private var transitioning = false
    /** Reduced motion, or a deal that was settled by it: only the light on the pressed card. */
    private var still = false
    private val frame = Frame()

    fun reset(kinds: IntArray, rings: BooleanArray) {
        tappedSlot = -1
        tapAtMs = Long.MIN_VALUE
        cooldownEnd = -1L
        transitioning = false
        for (i in nextHand.indices) {
            nextHand[i].kind = kinds[i]
            nextHand[i].ringed = rings[i]
        }
    }

    fun use(slot: Int, at: Long, drawnKind: Int, rings: BooleanArray, unlock: Long, reduced: Boolean) {
        // Swap the logical hands, even mid-flight. Never carry over the last
        // frame's gap, offsets or fading card, even for two identical draws.
        val old = nextHand
        nextHand = prevHand
        prevHand = old
        for (i in nextHand.indices) {
            nextHand[i].kind = when {
                i == LAST -> drawnKind
                i < slot -> old[i].kind
                else -> old[i + 1].kind
            }
            nextHand[i].ringed = rings[i]
        }
        tappedSlot = slot
        tapAtMs = at
        cooldownEnd = unlock
        transitioning = true
        still = reduced
    }

    /** A live switch to reduced motion settles once, even if switched back before the next frame. */
    fun hold() {
        still = true
    }

    /** Retires the transition at [e], once it is over. */
    fun settle(e: Long) {
        if (!moving(e)) transitioning = false
    }

    fun moving(e: Long): Boolean = transitioning && e < execAtMs + if (still) 0 else RISE_MS

    /** Input and TalkBack use the core's lock, including the first bright moment. */
    fun resting(e: Long): Boolean = tappedSlot >= 0 && e >= tapAtMs && e < cooldownEnd

    /** Reused until the next sample. The sweep outlives the refill and survives reduced motion. */
    fun frameAt(ms: Double): Frame {
        val sinceExec = ms - execAtMs
        frame.openFraction = if (tappedSlot >= 0 && sinceExec >= 0 && ms < cooldownEnd) {
            (sinceExec / (cooldownEnd - execAtMs)).toFloat()
        } else {
            1f
        }
        frame.sample(if (transitioning && !(still && sinceExec >= 0)) sinceExec.toFloat() else RISE_MS.toFloat())
        return frame
    }

    inner class Frame {
        var openFraction = 1f
        var usedAlpha = 0f
        var scale = 1f
        var flash = 0f
        var halo = 0f
        var haloScale = 1f
        private var beforeExec = false
        private var shift = 0f
        private var rise = 0f

        val used: Card? get() = if (usedAlpha > 0f) prevHand[tappedSlot] else null

        /** The survivors keep their old rings through contact. The draw starts at execution. */
        fun card(slot: Int): Card? = when {
            !beforeExec -> nextHand[slot]
            slot == LAST -> null
            slot < tappedSlot -> prevHand[slot]
            else -> prevHand[slot + 1]
        }

        fun dx(slot: Int): Float = if (slot >= tappedSlot && slot < LAST) shift else 0f
        fun dy(slot: Int): Float = if (slot == LAST) rise else 0f

        fun sample(sinceExec: Float) {
            beforeExec = sinceExec < 0f
            shift = remainingQuad((sinceExec - CLOSE_MS) / SHIFT_MS)
            rise = ENTRY_PITCHES * remainingQuad(sinceExec / RISE_MS)
            usedAlpha = 1f - (sinceExec / FADE_MS).coerceIn(0f, 1f)
            val showing = usedAlpha > 0f
            val age = sinceExec + EXEC_MS
            // Light, ring and size reach their end and stay: the whole card fades.
            scale = if (showing && !still) 1f + 0.02f * (age / SWELL_MS).coerceIn(0f, 1f) else 1f
            flash = if (showing) 0.8f * (age / WASH_MS).coerceIn(0f, 1f) else 0f
            halo = if (showing && !still) 1f else 0f
            haloScale = if (showing) 0.5f + 0.73f * (1f - remainingQuad(age / HALO_MS)) else 1f
        }
    }

    companion object {
        private const val LAST = Practice.HAND_SIZE - 1
        // Delays from the press, shared with `handMotion.ts`.
        private const val WASH_MS = 67f
        private const val HALO_MS = 133f
        private const val SWELL_MS = 167f
        /** The others go dark, the used card goes and the new one starts to rise. */
        const val EXEC_MS = 233L
        private const val FADE_MS = 200f
        /** The row closes this long after that. */
        private const val CLOSE_MS = 300f
        private const val SHIFT_MS = 500f
        private const val RISE_MS = 1_000L
        /** 300 canvas units below its place, in slot pitches of 119. */
        const val ENTRY_PITCHES = 2.52f

        private fun remainingQuad(t: Float): Float {
            val v = 1f - t.coerceIn(0f, 1f)
            return v * v
        }
    }
}
