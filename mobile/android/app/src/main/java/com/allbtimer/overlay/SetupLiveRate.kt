package com.allbtimer.overlay

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** Rate of a visible but unfocused setup screen's live text. */
const val SETUP_UNFOCUSED_HZ = 1

/** Which shared clock flow the setup screen's live text collects. */
enum class SetupClockSource {
    /** [SharedRemoteClock.nowUtcMs], the overlay rate. */
    OVERLAY_RATE,

    /** [SharedRemoteClock.setupNowUtcMs], the 1 Hz grid. */
    ONE_HZ,

    /** Nothing: the text keeps its last frame. */
    STOPPED,
}

/**
 * The Windows / Apple setup live-rate rule (`ui/src/lib/liveRate.ts`,
 * `LiveClock.setupRate`): the setup screen is a settings screen, so it never
 * outpaces the timer surface and backs off when nobody is looking at it.
 * Focused: the overlay rate. Visible but not focused (split screen with the
 * game focused): 1 Hz, or stopped while the overlay is up (the overlay is the
 * timer then). Hidden: stopped (the lifecycle-aware collectors stop on their
 * own when the activity is not STARTED).
 */
fun setupClockSource(focused: Boolean, visible: Boolean, overlayActive: Boolean): SetupClockSource = when {
    !visible -> SetupClockSource.STOPPED
    focused -> SetupClockSource.OVERLAY_RATE
    overlayActive -> SetupClockSource.STOPPED
    else -> SetupClockSource.ONE_HZ
}

/** Whether the floating overlay is showing (set by [OverlayService]). */
object OverlayActiveBus {
    private val _active = MutableStateFlow(false)
    val active: StateFlow<Boolean> = _active.asStateFlow()

    fun set(active: Boolean) {
        _active.value = active
    }
}
