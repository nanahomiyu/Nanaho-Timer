package com.allbtimer.overlay

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * In-process "the live-surface look changed" signal. After the
 * setup screen saves an overlay look, the offset layout or the offset tags
 * to [ConfigStore], it calls [changed] and a running [OverlayService]
 * re-reads them, re-renders and refits around its top-centre anchor - the same
 * live-update shape as [OverlayShowMsBus] and [OverlayOffsetsBus]. The prefs
 * stay the source of truth (the service seeds from them in `onCreate`), so
 * the bus carries no value, only a generation number. The one value it does
 * carry is [draft], a look under the finger that no pref holds yet.
 */
object OverlayLookBus {
    private val _generation = MutableStateFlow(0)
    val generation: StateFlow<Int> = _generation

    private val _draft = MutableStateFlow<Customization.SurfaceLook?>(null)

    /** The overlay look a drag or an open colour picker shows, not stored (null: the stored one). */
    val draft: StateFlow<Customization.SurfaceLook?> = _draft

    fun draft(value: Customization.SurfaceLook?) {
        _draft.value = value
    }

    fun changed() {
        _generation.value = _generation.value + 1
    }
}
