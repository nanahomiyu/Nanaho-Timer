package com.allbtimer.overlay

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * In-process bridge between the setup screen's battle-time picker (hour /
 * minute / AM-PM) and a running [OverlayService], so editing the battle
 * start time re-interprets the floating timer's phase math **live** -
 * mirroring [OverlayOffsetsBus] (battle time is per-battle state too, not a
 * global pref).
 *
 * The published value is the composed `"hh:mm AM/PM"` battle-time string.
 * The setup screen skips publishing while the picker composes to an invalid
 * time, so the overlay keeps its last good timeline instead of resetting.
 *
 * `null` means "no battle-time edit this process yet". The saved config
 * ([ConfigStore.load], written on every edit) is the source of truth at
 * every start, process restarts included; the bus only carries live edits to
 * a running overlay.
 */
object OverlayBattleTimeBus {
    private val _battleTime = MutableStateFlow<String?>(null)
    val battleTime: StateFlow<String?> = _battleTime

    fun publish(value: String) {
        _battleTime.value = value
    }
}
