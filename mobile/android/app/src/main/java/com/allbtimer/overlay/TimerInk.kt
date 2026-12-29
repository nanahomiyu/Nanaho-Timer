package com.allbtimer.overlay

/**
 * Digit ink of the eight timer faces, so every live surface boxes its digits
 * by their ink instead of the font's line box (the faces' line boxes differ
 * widely: Overpass Mono's tall ascent leaves its digits high in a 1 em line,
 * DSEG has no descent). Same numbers and the same compact rule as the
 * desktop surface (`ui/src/lib/timerMetrics.ts`, `surface.css` `.ts`).
 *
 * The table is `assets/fonts/timer-metrics.json` (generated from the shipped
 * TTFs; Inter's entry matches the full Inter-Bold with `tnum`, which is what
 * the surfaces draw), in font units.
 */
object TimerInk {
    /** One face: units per em, the digit advance, the ten digits' ink union and the colon's ink rows (y up). */
    data class Face(
        val unitsPerEm: Int,
        val digitAdvance: Int,
        val xMin: Int,
        val yMin: Int,
        val xMax: Int,
        val yMax: Int,
        val colonYMin: Int,
        val colonYMax: Int,
    ) {
        /** Digit ink above the baseline (em). */
        val top: Float get() = yMax.toFloat() / unitsPerEm

        /** Digit ink below the baseline (em, positive = below). */
        val bottom: Float get() = -yMin.toFloat() / unitsPerEm

        /** Smallest left side bearing of the digits (em). */
        val left: Float get() = maxOf(xMin, 0).toFloat() / unitsPerEm

        /** Smallest right side bearing of the digits (em). */
        val right: Float get() = maxOf(digitAdvance - xMax, 0).toFloat() / unitsPerEm

        /** Ink height (em). */
        val height: Float get() = top + bottom

        /**
         * How far a colon drawn at [scale] of the digit size is raised to put its ink centre on
         * the digits' (em of the digit size; the web's `colonDy`, timerMetrics.ts, is this
         * negated and in the colon's own em).
         */
        fun colonLift(scale: Float): Float =
            ((yMax + yMin) - (colonYMax + colonYMin) * scale) / 2f / unitsPerEm
    }

    val FACES: Map<String, Face> = linkedMapOf(
        "inter" to Face(2048, 1324, 66, -22, 1258, 1512, 167, 1253),
        "flex" to Face(2000, 1318, 77, -33, 1236, 1465, 184, 1252),
        "chiron" to Face(1000, 600, 31, -10, 588, 715, -5, 496),
        "atkinson" to Face(1000, 632, 34, -12, 598, 681, -12, 524),
        "b612" to Face(2000, 1300, 68, -17, 1200, 1520, -17, 898),
        "overpass" to Face(2000, 1232, 80, -24, 1160, 1424, -26, 970),
        "jetbrains" to Face(1000, 600, 55, -10, 552, 740, -10, 560),
        "seg7" to Face(1000, 816, 99, 0, 717, 1000, 219, 754),
    )

    /** The built-in look's face. */
    const val DEFAULT_FACE = "inter"

    val INTER: Face = FACES.getValue(DEFAULT_FACE)

    /** The face of timer font [id] (unknown ids: Inter, the default face). */
    fun forFace(id: String): Face = FACES[id] ?: INTER

    /**
     * The even margin around the ink of a live surface's digits, in em of
     * the digit size (`surface.css` `--pad-y` / `--pad-x`): as little empty
     * space as reads well, the same on every face.
     */
    const val PAD_Y_EM = 0.2f
    const val PAD_X_EM = 0.26f

    /**
     * Gap between the digits' ink and the offset rail's ink, and between
     * rail rows / side-column readouts, in em of the offset size
     * (`surface.css` `.ts-offs` margin-top and row-gap 0.36em).
     */
    const val OFFSET_GAP_EM = 0.36f
}
