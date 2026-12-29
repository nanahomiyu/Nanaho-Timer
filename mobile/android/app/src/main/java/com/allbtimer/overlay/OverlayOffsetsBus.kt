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
 * `null` means "no advanced-mode interaction this process yet". The saved
 * config ([ConfigStore.load], written on every edit) is the source of truth
 * at every start, process restarts included; the bus only carries live edits
 * to a running overlay.
 */
object OverlayOffsetsBus {
    private val _offsets = MutableStateFlow<List<Long>?>(null)
    val offsets: StateFlow<List<Long>?> = _offsets

    fun publish(value: List<Long>) {
        _offsets.value = value
    }
}
