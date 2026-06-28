package com.allbtimer.overlay

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * In-process bridge between the setup screen's advanced-mode controls (the
 * enable toggle and the two offset fields) and a running [OverlayService],
 * so toggling advanced mode or editing an offset re-renders the floating
 * timer's corner readouts live - mirroring [OverlayShowMsBus] and
 * [OverlayScaleBus].
 *
 * The published value is the *effective* offset list: empty when advanced
 * mode is off, otherwise the sanitised millisecond offsets. The setup
 * screen skips publishing while a field is mid-edit and unparseable, so the
 * overlay keeps its last good readout instead of flickering.
 *
 * `null` means "no advanced-mode interaction this process yet"; the service
 * then keeps the offsets carried in the redelivered start Intent
 * ([OverlayService.EXTRA_OFFSETS_MS]), which also covers process restarts
 * (the bus resets, the Intent is re-delivered). Unlike show-ms, the offsets
 * are per-battle state, so the Intent - not a global pref - remains the
 * source of truth at launch; the bus only carries live edits afterwards.
 */
object OverlayOffsetsBus {
    private val _offsets = MutableStateFlow<List<Long>?>(null)
    val offsets: StateFlow<List<Long>?> = _offsets

    fun publish(value: List<Long>) {
        _offsets.value = value
    }
}
