package com.allbtimer.overlay

import android.os.SystemClock
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/**
 * Warm-start offset snapshot persisted across launches. A fresh cache
 * lets [DisciplinedClock] come up in HOLDOVER on cold start rather than
 * SEARCHING, so the first NTP packet collapses uncertainty to GREEN in
 * one RTT instead of a full burst pipeline.
 *
 * Cross-platform contract: the JSON / prefs shape is identical to the
 * Python [OffsetCache] and Apple UserDefaults keys; mirror any schema
 * change on all three platforms.
 */
data class OffsetCache(
    val offsetMs: Double,
    val uncertaintyMs: Double,
    val driftPpm: Double,
    val wallclockAtSaveUtcMs: Long,
) {
    fun ageSeconds(nowWallMs: Long = System.currentTimeMillis()): Double =
        max((nowWallMs - wallclockAtSaveUtcMs) / 1000.0, 0.0)

    fun isFresh(nowWallMs: Long = System.currentTimeMillis()): Boolean =
        ageSeconds(nowWallMs) < MAX_AGE_SECONDS

    /**
     * RSS of the saved uncertainty and drift-over-age, plus a 50 ppm
     * safety floor so a device with artificially-low measured drift
     * still reports an honest bound after sitting unpowered.
     */
    fun seedUncertaintyMs(nowWallMs: Long = System.currentTimeMillis()): Double {
        val ageSeconds = ageSeconds(nowWallMs)
        val driftBoundMs = abs(driftPpm) * ageSeconds * 1000.0 / 1_000_000.0
        val rss = sqrt(uncertaintyMs * uncertaintyMs + driftBoundMs * driftBoundMs)
        val floorMs = DRIFT_FLOOR_PPM * ageSeconds * 1000.0 / 1_000_000.0
        return rss + floorMs
    }

    companion object {
        const val MAX_AGE_SECONDS: Long = 7L * 24L * 3600L
        private const val DRIFT_FLOOR_PPM: Double = 50.0
    }
}

data class ClockStatus(
    val state: String,
    val networkBoundMs: Double,
    val driftBoundMs: Double,
    val presentationBoundMs: Double,
    val schedulerBoundMs: Double,
    val uncertaintyMs: Double,
    val lastGoodSyncAgeMs: Double,
    val lastOffsetMs: Double,
    // Number of NTP servers whose offsets agreed within the falseticker
    // threshold during the last sync round. Defaults to 0 so a fresh
    // status snapshot (returned by `clock.status()` outside a sync
    // round) doesn't accidentally claim consensus. Set by
    // `NtpSyncClient.sync` from the post-falseticker `kept` size; cold-
    // start callers widen to the universal `auto` pool when this drops
    // below MIN_CONSENSUS_SERVERS — see the matching gate in Python
    // `core/sync.py` and Apple `SharedRemoteClock.swift`.
    val acceptedServerCount: Int = 0,
)

class DisciplinedClock(
    private val frameRateHz: Double = 60.0,
    private val schedulerBoundMs: Double = 1.5,
) {
    private val lock = Any()

    private var utcRefNs: Long = System.currentTimeMillis() * 1_000_000L
    private var monoRefNs: Long = SystemClock.elapsedRealtimeNanos()
    private var driftPpm: Double = 0.0
    private var networkBoundMs: Double = 35.0
    private var lastOffsetMs: Double = 0.0
    private var lastGoodSyncMonoNs: Long? = null
    private var slewStartMonoNs: Long? = null
    private var slewEndMonoNs: Long? = null
    private var slewTotalNs: Long = 0L
    private val points = ArrayDeque<Pair<Long, Long>>()

    fun authoritativeUtcNs(monoNowNs: Long = SystemClock.elapsedRealtimeNanos()): Long {
        synchronized(lock) {
            val elapsedNs = monoNowNs - monoRefNs
            val disciplinedNs = utcRefNs + (elapsedNs * (1.0 + driftPpm / 1_000_000.0)).toLong()
            return disciplinedNs + currentSlewNs(monoNowNs)
        }
    }

    /**
     * Warm-start the disciplined clock from a persisted offset. Returns
     * `true` when the seed was applied, `false` when the cache was stale
     * and ignored. The state machine reports HOLDOVER (not UNSYNCED)
     * after a successful seed; the first live NTP observation then
     * supersedes it.
     */
    fun seedFromCache(cache: OffsetCache, nowWallMs: Long = System.currentTimeMillis()): Boolean {
        if (!cache.isFresh(nowWallMs)) return false
        synchronized(lock) {
            val nowMonoNs = SystemClock.elapsedRealtimeNanos()
            materialize(nowMonoNs)
            val residualNs = (cache.offsetMs * 1_000_000.0).toLong()
            if (abs(cache.offsetMs) <= 50.0) {
                slewStartMonoNs = nowMonoNs
                slewEndMonoNs = nowMonoNs + 750_000_000L
                slewTotalNs = residualNs
            } else {
                utcRefNs += residualNs
            }
            lastOffsetMs = cache.offsetMs
            driftPpm = clamp(cache.driftPpm, -200.0, 200.0)
            networkBoundMs = cache.seedUncertaintyMs(nowWallMs)
            // Backdate 61 s so the state machine reports HOLDOVER — the
            // cached offset is strictly less trustworthy than a fresh
            // NTP observation, and the UI should reflect that until the
            // first real burst lands.
            lastGoodSyncMonoNs = nowMonoNs - 61_000_000_000L
        }
        return true
    }

    /** Snapshot the current offset for persistence. Returns null before the first sync. */
    fun snapshotCache(): OffsetCache? {
        synchronized(lock) {
            if (lastGoodSyncMonoNs == null) return null
            return OffsetCache(
                offsetMs = lastOffsetMs,
                uncertaintyMs = networkBoundMs,
                driftPpm = driftPpm,
                wallclockAtSaveUtcMs = System.currentTimeMillis(),
            )
        }
    }

    fun applyObservation(targetUtcNs: Long, targetMonoNs: Long, networkBoundMs: Double) {
        synchronized(lock) {
            // Out-of-order guard — mirrors Swift DisciplinedClock: a
            // user-initiated re-sync racing the background sync loop can
            // deliver an observation whose sample timestamp predates the
            // reference a newer round already installed. Applying it
            // would regress the clock toward stale data and append a
            // backwards point into the drift-regression window. Newer
            // information has already won — drop the stale sample.
            if (targetMonoNs < monoRefNs) return
            materialize(targetMonoNs)
            val residualNs = targetUtcNs - utcRefNs
            val residualMs = residualNs / 1_000_000.0
            lastOffsetMs = residualMs
            this.networkBoundMs = networkBoundMs
            when {
                abs(residualMs) <= 4.0 -> {
                    slewStartMonoNs = targetMonoNs
                    slewEndMonoNs = targetMonoNs + 750_000_000L
                    slewTotalNs = residualNs
                }
                abs(residualMs) <= 50.0 -> {
                    val durationMs = min(max(abs(residualMs) / 4.0 * 1000.0, 1000.0), 10_000.0)
                    slewStartMonoNs = targetMonoNs
                    slewEndMonoNs = targetMonoNs + (durationMs * 1_000_000.0).toLong()
                    slewTotalNs = residualNs
                }
                else -> {
                    utcRefNs += residualNs
                }
            }
            lastGoodSyncMonoNs = targetMonoNs
            points.addLast(targetMonoNs to targetUtcNs)
            while (points.size > 32) {
                points.removeFirst()
            }
            driftPpm = clamp(linearRegressionDriftPpm(points.toList()), -200.0, 200.0)
        }
    }

    fun status(): ClockStatus {
        synchronized(lock) {
            val nowMonoNs = SystemClock.elapsedRealtimeNanos()
            val ageMs = lastGoodSyncMonoNs?.let { (nowMonoNs - it) / 1_000_000.0 } ?: 999_999.0
            val driftBoundMs = abs(driftPpm) * ageMs / 1_000_000.0
            val presentationBoundMs = max(1000.0 / frameRateHz / 2.0, 4.0)
            val uncertaintyMs = networkBoundMs + driftBoundMs + presentationBoundMs + schedulerBoundMs
            // Thresholds mirror Python sync.py. GREEN means the visible
            // delta between any two devices is expected to land inside one
            // centisecond tick; YELLOW means one tick off is possible;
            // RED is visibly out of sync at the centisecond level.
            val state = when {
                lastGoodSyncMonoNs == null -> "UNSYNCED"
                ageMs > 60_000.0 -> "HOLDOVER"
                uncertaintyMs <= 12.0 -> "GREEN"
                uncertaintyMs <= 25.0 -> "YELLOW"
                else -> "RED"
            }
            return ClockStatus(
                state = state,
                networkBoundMs = networkBoundMs,
                driftBoundMs = driftBoundMs,
                presentationBoundMs = presentationBoundMs,
                schedulerBoundMs = schedulerBoundMs,
                uncertaintyMs = uncertaintyMs,
                lastGoodSyncAgeMs = ageMs,
                lastOffsetMs = lastOffsetMs,
            )
        }
    }

    private fun materialize(monoNowNs: Long) {
        utcRefNs = authoritativeUtcNs(monoNowNs)
        monoRefNs = monoNowNs
        slewStartMonoNs = null
        slewEndMonoNs = null
        slewTotalNs = 0L
    }

    private fun currentSlewNs(monoNowNs: Long): Long {
        val start = slewStartMonoNs ?: return 0L
        val end = slewEndMonoNs ?: return 0L
        if (monoNowNs <= start) return 0L
        if (monoNowNs >= end) return slewTotalNs
        val span = end - start
        if (span <= 0L) return slewTotalNs
        val progress = (monoNowNs - start).toDouble() / span.toDouble()
        return (slewTotalNs * progress).toLong()
    }

    private fun linearRegressionDriftPpm(samples: List<Pair<Long, Long>>): Double {
        if (samples.size < 2) return 0.0
        val baseX = samples.first().first.toDouble()
        val baseY = samples.first().second.toDouble()
        val xs = samples.map { it.first.toDouble() - baseX }
        val ys = samples.map { it.second.toDouble() - baseY }
        val xMean = xs.average()
        val yMean = ys.average()
        var numerator = 0.0
        var denominator = 0.0
        for (index in xs.indices) {
            val dx = xs[index] - xMean
            val dy = ys[index] - yMean
            numerator += dx * dy
            denominator += dx * dx
        }
        if (denominator == 0.0) return 0.0
        val slope = numerator / denominator
        return (slope - 1.0) * 1_000_000.0
    }

    private fun clamp(value: Double, low: Double, high: Double): Double = max(low, min(value, high))
}
