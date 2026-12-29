@file:JvmName("PracticeDemos")

package com.allbtimer.overlay

import android.os.Handler
import android.os.Looper
import kotlin.random.Random

/** Debug builds: `--ez demo true` plays the round with [DemoBot] (the release source set returns null). */
internal fun practiceDemoFor(activity: PracticeActivity): PracticeDemo = DemoBot(activity)

/**
 * Debug builds only (this file is in `src/debug`, so no release APK carries
 * it): a bot that plays a practice round (taps near each call's centre with
 * a late-biased spread, sometimes a stray). Start it with
 * `adb shell am start -n com.allbtimer.overlay/.PracticeActivity --ez demo true`.
 */
internal class DemoBot(private val activity: PracticeActivity) : PracticeDemo {
    private val handler = Handler(Looper.getMainLooper())
    private val rng = Random(7)

    /** A call whose window centre is at elapsed [centre]: schedule a tap (and maybe a stray). */
    override fun onCall(centre: Long) {
        val offset = (rng.nextDouble() + rng.nextDouble() + rng.nextDouble() - 1.5) * 50.0 + 14.0
        val at = centre + offset.toLong()
        val slot = rng.nextInt(Practice.HAND_SIZE)
        schedule(at, slot)
        if (rng.nextInt(4) == 0) schedule(centre + 1_400L, rng.nextInt(Practice.HAND_SIZE))
    }

    /** Taps to come: (elapsed, slot). */
    private val taps = mutableListOf<Pair<Long, Int>>()

    private fun schedule(at: Long, slot: Int) {
        val tap = at to slot
        taps += tap
        post(tap)
    }

    private fun post(tap: Pair<Long, Int>) {
        handler.postDelayed({ taps -= tap; activity.tapAt(tap.second, tap.first) }, activity.msUntil(tap.first))
    }

    override fun hold(still: Boolean) {
        handler.removeCallbacksAndMessages(null)
        if (!still) taps.forEach(::post)
    }

    override fun cancel() {
        handler.removeCallbacksAndMessages(null)
        taps.clear()
    }
}
