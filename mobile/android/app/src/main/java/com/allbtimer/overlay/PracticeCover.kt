package com.allbtimer.overlay

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * A round of Battle Practice on the screen takes the floating timer's place: one timer, one pad.
 * The round holds this by running [hold], and a running [OverlayService] hides its windows while
 * anyone does. There is no flag to clear: the hold is the coroutine itself, so whatever ends the
 * round's screen (its report, Home, Recents, a destroyed activity, a dead process) ends it.
 */
object PracticeCover {
    private val seat = MutableStateFlow(Unit)

    /** How many rounds hold the place: above zero the floating timer is hidden. */
    val holders: StateFlow<Int> get() = seat.subscriptionCount

    suspend fun hold(): Nothing = seat.collect {}
}
