package com.allbtimer.overlay

/**
 * User-selected timer configuration persisted in [ConfigStore].
 *
 * `advancedModeEnabled` + `offsetsMs` drive the cross-platform
 * "advanced mode": when enabled, the live surfaces render up to six
 * offset-second readouts.
 */
data class TimerConfig(
    val battleTime: String,
    val advancedModeEnabled: Boolean = false,
    val offsetsMs: List<Long> = emptyList(),
) {
    /** The offsets a live surface shows: none while advanced mode is off. */
    fun effectiveOffsets(): List<Long> =
        if (advancedModeEnabled) SessionTimeline.sanitizeOffsets(offsetsMs) else emptyList()
}
