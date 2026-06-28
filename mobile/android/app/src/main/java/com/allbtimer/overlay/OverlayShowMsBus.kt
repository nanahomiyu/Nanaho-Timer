package com.allbtimer.overlay

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * In-process bridge between the setup screen's "show ms" toggle and a
 * running [OverlayService], so flipping the toggle re-renders the floating
 * timer live - mirroring [OverlayScaleBus].
 *
 * `null` means "no toggle interaction this process yet"; the service then
 * falls back to the persisted [ConfigStore.showMs], which also covers
 * process restarts (the bus resets, the pref does not). The toggle is a
 * global preference rather than per-battle state, so - like the scale - it
 * does not belong in the redelivered service Intent extras.
 */
object OverlayShowMsBus {
    private val _showMs = MutableStateFlow<Boolean?>(null)
    val showMs: StateFlow<Boolean?> = _showMs

    fun publish(value: Boolean) {
        _showMs.value = value
    }
}
