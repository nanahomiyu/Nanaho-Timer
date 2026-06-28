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
 * `null` means "no battle-time edit this process yet"; the service then
 * keeps the battle time carried in the redelivered start Intent
 * ([OverlayService.EXTRA_BATTLE_TIME]), which also covers process restarts
 * (the bus resets, the Intent is re-delivered). Like the offsets, battle
 * time is per-battle state, so the Intent - not a global pref - remains the
 * source of truth at launch; the bus only carries live edits afterwards.
 */
object OverlayBattleTimeBus {
    private val _battleTime = MutableStateFlow<String?>(null)
    val battleTime: StateFlow<String?> = _battleTime

    fun publish(value: String) {
        _battleTime.value = value
    }
}
