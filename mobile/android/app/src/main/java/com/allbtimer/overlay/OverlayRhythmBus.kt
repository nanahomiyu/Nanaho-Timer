package com.allbtimer.overlay

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * In-process "the rhythm aids changed" signal: setup and practice save the
 * packed config to [ConfigStore] and publish a fresh copy here, and a
 * running [OverlayService] redraws its cues and refits around its top-centre
 * anchor (the gutter and the note lane change the box padding). Rhythm aids are
 * a global pref, so the service seeds from [ConfigStore.rhythm] in `onCreate`
 * (null here = no edit since the process started). Every value is a new
 * array, never mutated after publishing.
 */
object OverlayRhythmBus {
    private val _rhythm = MutableStateFlow<IntArray?>(null)
    val rhythm: StateFlow<IntArray?> = _rhythm

    private val _draft = MutableStateFlow<IntArray?>(null)

    /** The config a drag or an open colour picker shows, not stored (null: the stored one). */
    val draft: StateFlow<IntArray?> = _draft

    fun draft(packed: IntArray?) {
        _draft.value = packed?.copyOf()
    }

    fun save(store: ConfigStore, sanitized: IntArray) {
        store.rhythm = sanitized
        publish(sanitized)
    }

    fun publish(packed: IntArray) {
        _rhythm.value = packed.copyOf()
    }
}
