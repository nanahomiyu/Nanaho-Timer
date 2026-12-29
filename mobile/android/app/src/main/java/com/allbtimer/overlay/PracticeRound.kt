package com.allbtimer.overlay

/**
 * One battle-practice round on the host side (docs/core-contracts.md 14.4):
 * the protocol between a clock and the core session, with no Android types,
 * so any wake pattern can drive it.
 *
 * - **Poll at the core's wake instant.** [pump] polls with the last `EV_WAKE`
 *   itself once the clock has reached it (never with "now"), looping until
 *   Idle or Finished, so input delivery latency never moves a tap and a late
 *   host wake never changes a call.
 * - **Taps** carry their input event's own instant on the round's clock ([PracticeBattle]).
 *   A `Behind` answer means a poll event was due at that instant: drain
 *   `poll(tap instant)` and tap again.
 * - **Ended** after the round: a tap past the end changes nothing.
 *
 * Every rule is the core's; this class only routes events to [listener] and
 * keeps the running totals the HUD shows (the report comes from the core).
 * Main-thread only (one caller), like the session it owns. [close] frees the
 * core handle (128 slots per process): every exit path must call it.
 */
class PracticeRound(
    val seed: Int,
    minutes: Long,
    val cooldown: Boolean,
    windowStartCs: Long,
    windowEndCs: Long,
    private val listener: Listener,
) : AutoCloseable {

    /** Event sink; primitives only, so routing an event allocates nothing. */
    interface Listener {
        fun onCall(index: Int, label: Int, centreElapsed: Long, issuedElapsed: Long) {}

        /** A call closed without a tap in range; [rowResting] when a card used after it rested the row. */
        fun onExpired(index: Int, label: Int, rowResting: Boolean) {}

        /** A judged tap: [judgement] 0 perfect, 1 great, 2 good, 3 miss; [unlock] -1 with cooldown off. */
        fun onJudged(slot: Int, index: Int, label: Int, offsetMs: Long, judgement: Int, points: Int, hit: Boolean, unlock: Long, drawn: Int) {}

        /** A tap with no call in range: the card is still used. */
        fun onStray(slot: Int, unlock: Long, drawn: Int) {}

        /** A tap while the row rests: nothing happens. */
        fun onLocked(slot: Int) {}

        fun onFinished() {}
    }

    private val session = Practice.Session(seed, minutes, cooldown, windowStartCs, windowEndCs)
    private val sanitized = Practice.sanitize(minutes, windowStartCs, windowEndCs)

    val minutes: Long = sanitized[0]
    val windowStartCs: Long = sanitized[1]
    val windowEndCs: Long = sanitized[2]
    val windowMs: Long = sanitized[3]
    val sessionMs: Long = sanitized[0] * 60_000L
    val r0: Long = session.state()[Practice.ST_R0]

    /** Elapsed instant of the next poll (the core's `EV_WAKE`); [Long.MAX_VALUE] once finished. */
    var nextWake: Long = 0L
        private set
    var finished: Boolean = false
        private set
    var closed: Boolean = false
        private set

    /** Calls closed so far (judged or expired), in-window hits and points. */
    var callsClosed: Int = 0
        private set
    var hits: Int = 0
        private set
    var score: Int = 0
        private set
    /** The core's in-window streak after the last closed call (spec 14.9). */
    var streak: Int = 0
        private set
    /** The accepted input's own timestamp, available synchronously to both card-use callbacks. */
    var lastUseAtMs: Long = Long.MIN_VALUE
        private set

    /** Points if every closed call had been GREAT (the HUD's par). */
    val par: Int get() = callsClosed * PAR_POINTS

    /** Polls past the guard indicate a core contract violation. */
    var guardTrips: Int = 0
        private set

    /**
     * Runs every poll that is due by [nowElapsed] (the round's clock,
     * elapsed since the round started), each at the core's own wake instant.
     * Returns the next wake to sleep to ([Long.MAX_VALUE] once finished).
     */
    fun pump(nowElapsed: Long): Long {
        var guard = 0
        while (!finished && !closed && nowElapsed >= nextWake) {
            drain(nextWake)
            if (++guard > GUARD) {
                guardTrips++
                break
            }
        }
        return if (finished) Long.MAX_VALUE else nextWake
    }

    /**
     * A tap on [slot] at the input event's [elapsed] instant.
     * Returns the core's event kind (`Practice.EVENT_*`) after the `Behind`
     * retry; the listener has already seen the result.
     */
    fun tap(slot: Int, elapsed: Long): Long {
        if (closed) return Practice.EVENT_ENDED
        var ev = session.tap(slot, elapsed)
        var guard = 0
        while (ev[Practice.EV_KIND] == Practice.EVENT_BEHIND) {
            drain(elapsed)
            if (++guard > GUARD) {
                guardTrips++
                return Practice.EVENT_BEHIND
            }
            ev = session.tap(slot, elapsed)
        }
        val kind = ev[Practice.EV_KIND]
        if (kind == Practice.EVENT_JUDGED || kind == Practice.EVENT_STRAY) lastUseAtMs = elapsed
        when (kind) {
            Practice.EVENT_JUDGED -> {
                val hit = ev[Practice.EV_HIT] == 1L
                val points = ev[Practice.EV_POINTS].toInt()
                callsClosed++
                if (hit) hits++
                score += points
                streak = ev[Practice.EV_STREAK].toInt()
                listener.onJudged(
                    ev[Practice.EV_SLOT].toInt(),
                    ev[Practice.EV_CALL_INDEX].toInt(),
                    ev[Practice.EV_LABEL].toInt(),
                    ev[Practice.EV_OFFSET],
                    ev[Practice.EV_JUDGEMENT].toInt(),
                    points,
                    hit,
                    ev[Practice.EV_WAKE],
                    ev[Practice.EV_DRAWN].toInt(),
                )
            }
            Practice.EVENT_STRAY -> listener.onStray(ev[Practice.EV_SLOT].toInt(), ev[Practice.EV_WAKE], ev[Practice.EV_DRAWN].toInt())
            Practice.EVENT_LOCKED -> listener.onLocked(slot)
            Practice.EVENT_ENDED -> markFinished()
        }
        // Any started tap (judged or stray) can replace the wake or finish the
        // round right here. Only the tap instant is safe to poll.
        if (kind != Practice.EVENT_NOT_STARTED && !finished) drain(elapsed)
        return kind
    }

    /** Polls at exactly [instant] until Idle or Finished. */
    private fun drain(instant: Long) {
        var guard = 0
        while (!finished) {
            val ev = session.poll(instant)
            when (ev[Practice.EV_KIND]) {
                Practice.EVENT_IDLE -> {
                    nextWake = ev[Practice.EV_WAKE]
                    return
                }
                Practice.EVENT_CALL -> listener.onCall(
                    ev[Practice.EV_CALL_INDEX].toInt(),
                    ev[Practice.EV_LABEL].toInt(),
                    ev[Practice.EV_CENTRE_ELAPSED],
                    ev[Practice.EV_ISSUED],
                )
                Practice.EVENT_EXPIRED -> {
                    callsClosed++
                    streak = ev[Practice.EV_STREAK].toInt()
                    listener.onExpired(
                        ev[Practice.EV_CALL_INDEX].toInt(),
                        ev[Practice.EV_LABEL].toInt(),
                        ev[Practice.EV_REASON] == REASON_ROW_RESTING,
                    )
                }
                Practice.EVENT_FINISHED -> markFinished()
                else -> return
            }
            if (++guard > GUARD) {
                guardTrips++
                return
            }
        }
    }

    private fun markFinished() {
        if (finished) return
        finished = true
        nextWake = Long.MAX_VALUE
        listener.onFinished()
    }

    /** The core's state record (reused array: read at once, never keep). */
    fun state(): LongArray = session.state()

    /** Report slots and histogram of what was judged so far (ending early is allowed). */
    fun report(): Pair<LongArray, IntArray> = session.report()

    /** Practice battle readout at true [elapsed] (always 1..900000). */
    fun remainingMs(elapsed: Long): Long = Practice.remainingMs(r0, elapsed)

    override fun close() {
        if (closed) return
        closed = true
        session.close()
    }

    companion object {
        const val PAR_POINTS = 200
        const val REASON_ROW_RESTING = 2L
        private const val GUARD = 10_000
    }
}

/**
 * The round's one clock, shared by input, the digit grid and the independent cue frames.
 *
 * The round runs on the monotonic clock from [startMonoNs] (the clock's own
 * `elapsedRealtimeNanos` base), pinned to the synced UTC it had there ([startUtcNs]). Practice
 * works offline, so the first sync may land mid-round and step UTC by seconds: read from UTC,
 * calls would expire or stand still. Everything of the round reads this one line instead.
 *
 * Behind the HOME box and the "turn your device" message the line stands still ([stop], [go]):
 * it leaves that time out, so nothing that reads it needs to know of a pause. An instant inside
 * the pause (a frame or an input stamped just before [go]) reads as the pause's own.
 */
internal class PracticeBattle(
    private val startUtcNs: Long,
    private val r0: Long,
    private val startMonoNs: Long = 0L,
) {
    private val startMs = Math.floorDiv(startUtcNs, NS_PER_MS)

    /** The last pause ([stoppedAt], [wentAt]) and what the ones before it left out. */
    private var stoppedAt = 0L
    private var wentAt = 0L
    private var leftOut = 0L

    /** The round stands still now. */
    val still: Boolean get() = wentAt == Long.MAX_VALUE

    fun stop(monoNs: Long) {
        if (still) return
        leftOut += wentAt - stoppedAt
        stoppedAt = monoNs
        wentAt = Long.MAX_VALUE
    }

    fun go(monoNs: Long) {
        if (still) wentAt = monoNs
    }

    /** Whether the round stood (or stands) still at [monoNs]. */
    fun stillAt(monoNs: Long): Boolean = monoNs in stoppedAt until wentAt

    /** Ns since the round's start, without the time it stood still. */
    private fun line(monoNs: Long): Long =
        monoNs - startMonoNs - leftOut - (monoNs - stoppedAt).coerceIn(0L, wentAt - stoppedAt)

    /** Round time at monotonic instant [monoNs] (negative during the countdown). */
    fun elapsedMs(monoNs: Long): Long = Math.floorDiv(line(monoNs), NS_PER_MS)

    /** The round's own UTC line at [monoNs]. */
    fun utcNsAt(monoNs: Long): Long = startUtcNs + line(monoNs)

    /** A synced display instant put on the round's line: less what the clock moved since the start. */
    fun displayMs(syncedDisplayMs: Long, syncedUtcNs: Long, monoNs: Long): Long =
        syncedDisplayMs - Math.floorDiv(syncedUtcNs - utcNsAt(monoNs) + NS_PER_MS / 2, NS_PER_MS)

    fun battleStartMs(displayMs: Long): Long =
        startMs + Practice.battleStartElapsed(r0, displayMs - startMs)

    companion object {
        const val NS_PER_MS = 1_000_000L
    }
}
