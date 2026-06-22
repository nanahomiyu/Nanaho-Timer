package com.allbtimer.overlay

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * In-process bridge between the setup screen's overlay-size slider and a
 * running [OverlayService], so dragging the slider resizes the floating
 * timer live — mirroring the Windows overlay menu's live-resize slider.
 *
 * Why a bus instead of re-sending the service Intent: calling
 * `startService` from the slider would *launch* the overlay when it is
 * not already running (the activity has no reliable "is my service
 * running" signal), and the scale is a global preference rather than
 * per-battle state, so it does not belong in the redelivered Intent
 * extras either. `null` means "no slider interaction this process yet" —
 * the service then falls back to the persisted [ConfigStore.overlayScale],
 * which also covers process restarts (the bus resets, the pref does not).
 */
object OverlayScaleBus {
    private val _scalePercent = MutableStateFlow<Int?>(null)
    val scalePercent: StateFlow<Int?> = _scalePercent

    fun publish(percent: Int) {
        _scalePercent.value = percent
    }
}
