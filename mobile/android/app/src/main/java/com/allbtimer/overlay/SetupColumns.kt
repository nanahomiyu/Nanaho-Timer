package com.allbtimer.overlay

import androidx.compose.runtime.Immutable
import kotlin.math.min

/**
 * The wide setup screen (web previewDock.ts SIDE_MIN_PX, Apple SetupColumns): from [MIN_DP]
 * of width inside the safe insets, the controls keep their column on the left and the one
 * live preview stands at the top of a side column to its right, sticky, never pinned. Below
 * it, [of] is null: one column with the pinned strip. The pair is centred inside the page's
 * [PAD]. The setup body and Nanaho share these dimensions in dp.
 *
 * [Immutable], as every such type a composable takes, is not decoration: left to be inferred, two
 * files of one compile can disagree on it by the order they are compiled in, and a composable then
 * keeps what it remembered of the first value for good.
 */
@Immutable
internal data class SetupColumns(val controls: Double, val side: Double) {
    val width: Double get() = controls + GAP + side

    /** The controls column's left edge, from the safe area's left edge ([avail] wide). */
    fun controlsLeft(avail: Double): Double = PAD + (avail - 2 * PAD - width) / 2

    companion object {
        const val MIN_DP = 960.0
        const val CONTROLS_MAX = 680.0
        const val GAP = 12.0
        /** At 960 the side takes 256 (the web's stage there) and the controls give the rest. */
        const val SIDE_MIN = 256.0
        const val SIDE_MAX = 440.0
        /** The page's side padding on a wide screen (SetupBody). */
        const val PAD = 24.0

        fun of(avail: Double): SetupColumns? {
            if (avail < MIN_DP) return null
            val room = avail - 2 * PAD - GAP
            val side = (room - CONTROLS_MAX).coerceIn(SIDE_MIN, SIDE_MAX)
            return SetupColumns(min(CONTROLS_MAX, room - side), side)
        }
    }
}
