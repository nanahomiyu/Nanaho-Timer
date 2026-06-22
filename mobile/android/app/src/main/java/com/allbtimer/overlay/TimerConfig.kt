package com.allbtimer.overlay

/**
 * User-selected timer configuration persisted in [ConfigStore].
 *
 * `advancedModeEnabled` + `offsetsMs` drive the cross-platform
 * "advanced mode": when enabled, the overlay renders one or two
 * offset-second readouts (`SS` only) at the bottom corners of the
 * existing timer frame without changing the frame size.
 */
data class TimerConfig(
    val battleTime: String,
    val advancedModeEnabled: Boolean = false,
    val offsetsMs: List<Long> = emptyList(),
)
