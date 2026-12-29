package com.allbtimer.overlay.mascot

import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull

/**
 * The start call's alarm (the desktop's ui/src/mascot/callTimer.ts): waits for the synced
 * instant [at] (UTC ms on [now]) and re-aims whenever the clock moves ([realigns] bumps after
 * every sync round and calibration edit, SharedRemoteClock.anchors), so a clock step between
 * arming and the start never makes her miss it. A wake before the start (the clock stepped
 * back) waits again. Returns true when the moment came at most [lateMs] late; false when the
 * start had already passed at arming or the clock stepped too far past it.
 */
suspend fun awaitCallMoment(at: Long, lateMs: Long, now: () -> Long, realigns: StateFlow<Int>): Boolean {
    if (at - now() < 0) return false
    while (true) {
        val late = now() - at
        if (late >= -CALL_EARLY_MS) return late <= lateMs
        val seen = realigns.value
        withTimeoutOrNull(-late) { realigns.first { it != seen } }
    }
}

/** A wake this early before the start is the clock moving back: it waits again. */
const val CALL_EARLY_MS = 250L
