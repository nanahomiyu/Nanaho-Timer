package com.allbtimer.overlay.wizard

import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Where her figure stands on a guide page (the desktop guideLayout.ts, pure;
 * dp for css px). Her size follows the setup corner's rule: 0.40 of the window
 * height up to 945, bounded by the width on narrow windows (phones under 600
 * wide: 2.2 W, else 1.4 W), at least 0.55 of a short landscape screen, at most
 * 378 and H - 120, so her WHOLE figure always fits between the bars.
 *
 * [side]: the page column (bubble, then the body) stands to her right; else
 * ("stack") only the bubble does and the body follows below her feet.
 */
data class GuideLayout(val side: Boolean, val figH: Int) {
    /** Her box's width (her frames' aspect). */
    val figW: Float get() = figH * FIGURE_AR

    companion object {
        /** Her box's width over its height (143 x 380). */
        const val FIGURE_AR = 143f / 380f
        private const val FIG_MAX_H = 378.0
        private const val SIDE_MIN_PAGE_W = 460.0
        const val SIDE_GAP = 18f

        fun of(w: Double, h: Double): GuideLayout {
            val phone = w < 600
            var figH = 0.4 * min(min(h, 945.0), (if (phone) 2.2 else 1.4) * w)
            if (h <= 500 && w > h) figH = max(figH, 0.55 * h)
            val fig = max(0.0, min(min(figH, FIG_MAX_H), h - 120)).roundToInt()
            val side = w - 2 * pad(w) - fig * FIGURE_AR - SIDE_GAP >= SIDE_MIN_PAGE_W
            return GuideLayout(side, fig)
        }

        /** The page's side padding (dp). */
        fun pad(w: Double): Double = if (w < 640) 16.0 else 24.0

        /**
         * The page is laid out with her (her box beside the bubble) while she is wanted and
         * loaded or still loading, so nothing moves when she appears; only a failed load lays
         * it out without her.
         */
        fun keepsHerRoom(wanted: Boolean, loaded: Boolean, loadEnded: Boolean): Boolean =
            wanted && (loaded || !loadEnded)
    }
}
