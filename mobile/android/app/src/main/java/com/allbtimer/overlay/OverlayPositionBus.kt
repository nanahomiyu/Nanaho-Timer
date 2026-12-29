package com.allbtimer.overlay

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * In-process overlay position state shared by the setup screen, practice and
 * a running [OverlayService]: the lock (no drag; on by default), a counter of
 * saved-position edits and where the running box is. The prefs stay the
 * source of truth ([ConfigStore], one position per orientation); the bus
 * carries live edits both ways, so the setup card follows the notification's
 * actions, a drag and the in-game pad, and the overlay follows the card,
 * without an Intent (an Intent to a stopped service would start it).
 */
object OverlayPositionBus {
    private val _locked = MutableStateFlow<Boolean?>(null)

    /** The lock as last set by either side (null until the first edit this process). */
    val locked: StateFlow<Boolean?> = _locked

    private val _positionGeneration = MutableStateFlow(0)

    /** Bumped after a saved position changes (either orientation): re-read the store. */
    val positionGeneration: StateFlow<Int> = _positionGeneration

    /**
     * A place being edited on the setup card and not stored yet (an arrow held, a drag on
     * the map): a running overlay in that orientation follows it. The card stores the
     * place once, on release (or when the screen stops), clears the draft and then bumps
     * [positionGeneration].
     */
    data class PositionDraft(val landscape: Boolean, val fractions: Pair<Int, Int>)

    private val _draft = MutableStateFlow<PositionDraft?>(null)

    /** The setup card's unstored place (null when none). */
    val draft: StateFlow<PositionDraft?> = _draft

    private val _live = MutableStateFlow<OverlayPlace?>(null)

    /** Where the running overlay's box is (null while no overlay runs). */
    val live: StateFlow<OverlayPlace?> = _live

    private val _padHidden = MutableStateFlow<Boolean?>(null)

    /** Whether the unlocked toolbar was hidden by tapping the timer (shared by overlay and practice). */
    val padHidden: StateFlow<Boolean?> = _padHidden

    fun setLocked(value: Boolean) {
        _locked.value = value
    }

    fun setPadHidden(value: Boolean) {
        _padHidden.value = value
    }

    /** Call after storing a position (or a reset). */
    fun positionChanged() {
        _positionGeneration.value = _positionGeneration.value + 1
    }

    fun draft(value: PositionDraft?) {
        _draft.value = value
    }

    fun publishLive(value: OverlayPlace?) {
        _live.value = value
    }
}

/** The running box: its orientation, top-left corner in screen pixels and size. */
data class OverlayPlace(val landscape: Boolean, val x: Int, val y: Int, val boxW: Int, val boxH: Int)

/**
 * Tracks when our full-screen setup Activity ([MainActivity]) is resumed and not in
 * multi-window or PiP mode. On API 34+, while true, [OverlayService] renders inside a single
 * constant-bounds stage window (`NanahoStage`) so live size/font/ms/offset/aid edits render in
 * one single buffer without moving a WindowManager surface; over anything else (games,
 * practice, split screen, Recents, or API < 34) the overlay hugs the timer box tightly.
 */
object OverlayEditHostBus {
    private val _hosts = MutableStateFlow(0)
    private val _imeOpen = MutableStateFlow(0)

    /** Number of active full-screen editing hosts (`> 0` and IME closed means stage mode). */
    val hosts: StateFlow<Int> = _hosts

    /** Number of open IME windows inside our editing hosts (`> 0` leaves stage mode for Gboard). */
    val imeOpen: StateFlow<Int> = _imeOpen

    val active: Boolean get() = _hosts.value > 0 && _imeOpen.value == 0

    fun enter() {
        _hosts.value = _hosts.value + 1
    }

    fun leave() {
        _hosts.value = (_hosts.value - 1).coerceAtLeast(0)
    }

    fun imeEnter() {
        _imeOpen.value = _imeOpen.value + 1
    }

    fun imeLeave() {
        _imeOpen.value = (_imeOpen.value - 1).coerceAtLeast(0)
    }

    internal fun resetForTest() {
        _hosts.value = 0
        _imeOpen.value = 0
    }
}
