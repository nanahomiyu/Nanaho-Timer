package com.allbtimer.overlay

import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.merge

/**
 * Frame grid (docs/core-contracts.md section 9) for the clock tick loop: one
 * allocation-free core call per wake picks the grid frame containing the
 * calibrated synced reading at the overlay fps, the instant to publish (that
 * frame's own snapped start, never the late wake instant) and the wait to the
 * next frame start. The grid restarts at 5 ms past every synced UTC second,
 * the instant the display's seconds field flips, so every device on the same
 * rate shows the same text over the same true-time interval.
 *
 * Not thread-safe: one instance per loop.
 */
class FrameGrid {
    private val out = LongArray(4)

    /** Renders `rawUtcNs + leadMs` at [fps]; returns the instant to publish. */
    fun tick(rawUtcNs: Long, leadMs: Long, fps: Int): Long {
        NanahoCore.frameTick(rawUtcNs, leadMs, fps.toLong(), out)
        return out[1]
    }

    val frameMs: Long get() = out[0]
    val renderMs: Long get() = out[1]
    val nextFrameMs: Long get() = out[2]
    val waitNs: Long get() = out[3]

    /** [waitNs] rounded UP to whole ms (the coroutine `delay` unit), so the
     * loop never wakes before the frame start. */
    val delayMs: Long get() = delayMsFor(out[3])

    companion object {
        fun delayMsFor(waitNs: Long): Long = ((waitNs + 999_999L) / 1_000_000L).coerceAtLeast(1L)
    }
}

/**
 * A monotonic nanosecond source. A `fun interface`, not `() -> Long`: the
 * generic function type boxes its result on every tick-thread call.
 * An injected clock also makes the wait arithmetic deterministic.
 */
fun interface MonotonicNanos {
    fun now(): Long
}

/**
 * One wake of the shared clock tick loop ([SharedRemoteClock]), apart from
 * threads and flows so the JVM suite drives it with a scripted clock: render
 * the grid frame of this reading, publish it when it changed, return the
 * delay (whole ms, rounded up) to the next frame start.
 *
 * Two consumers share the one read: [publish] at the overlay rate (overlay,
 * fullscreen, focused setup screen) and [publishSlow] on the 1 Hz grid (a
 * visible but unfocused setup screen, docs/core-contracts.md section 9 and
 * `ui/src/lib/liveRate.ts`). Every rate's first frame is the seconds flip, so
 * the 1 Hz frames land on overlay-rate wakes when both run.
 *
 * The delay counts from the clock read, not from the return: the caller
 * passes the [monotonicNs] stamp its UTC read was taken at as `readAtNs`, so
 * a stall before the call (the clock lock, a preempted thread), publishing
 * and whatever else ran since the read never push the next wake past its
 * frame start.
 */
class GridTicker(
    private val monotonicNs: MonotonicNanos = MonotonicNanos(System::nanoTime),
    private val publishSlow: (Long) -> Unit = {},
    private val publish: (Long) -> Unit,
) {
    private val grid = FrameGrid()
    private val slowGrid = FrameGrid()
    private var lastPublished = Long.MIN_VALUE
    private var lastSlow = Long.MIN_VALUE

    fun step(
        rawUtcNs: Long,
        leadMs: Long,
        fps: Int,
        fast: Boolean = true,
        slow: Boolean = false,
        readAtNs: Long = monotonicNs.now(),
    ): Long {
        var waitNs = Long.MAX_VALUE
        if (fast) {
            val rendered = grid.tick(rawUtcNs, leadMs, fps)
            if (rendered != lastPublished) {
                publish(rendered)
                lastPublished = rendered
            }
            waitNs = grid.waitNs
        }
        if (slow) {
            val rendered = slowGrid.tick(rawUtcNs, leadMs, SETUP_UNFOCUSED_HZ)
            if (rendered != lastSlow) {
                publishSlow(rendered)
                lastSlow = rendered
            }
            waitNs = minOf(waitNs, slowGrid.waitNs)
        }
        // No consumer (it went away since the caller checked): come straight
        // back so the loop parks.
        if (waitNs == Long.MAX_VALUE) return 1L
        return FrameGrid.delayMsFor(waitNs - (monotonicNs.now() - readAtNs))
    }
}

/**
 * Emits once each time one of [flows] goes from no collector to at least one.
 * The tick loop re-ticks on it: while it sleeps towards a 1 Hz frame, a new
 * overlay-rate collector (focus back on the setup screen, the overlay
 * starting) would otherwise see the value replayed from the loop's last wake
 * for up to a second. A flow that already has a collector when the watcher
 * attaches counts as an arrival too: the loop launches the watcher
 * asynchronously, so that collector may have come after the loop's last read
 * (at worst one extra re-tick).
 */
fun collectorArrivals(vararg flows: MutableStateFlow<*>): Flow<Unit> =
    flows.map { flow ->
        flow.subscriptionCount
            .map { it > 0 }
            .distinctUntilChanged()
            .filter { it }
            .map { }
    }.merge()
