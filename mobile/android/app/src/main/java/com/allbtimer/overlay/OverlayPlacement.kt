package com.allbtimer.overlay

import android.content.Context
import android.os.Build
import android.view.Display
import androidx.compose.runtime.Immutable

/**
 * One orientation's screen for the floating timer, in that orientation's
 * pixels: the display size, its [rotation] (quarter turns from the natural
 * orientation), the display cutout's safe insets and the status-bar height.
 *
 * The box travels over the whole display minus the cutout (2.0.0): the game
 * runs immersive, so the status-bar strip is where its clock is, and a locked
 * box never takes a touch there ([OverlayService] keeps `FLAG_NOT_TOUCHABLE`).
 */
@Immutable
data class PlacementScreen(
    val width: Int,
    val height: Int,
    val rotation: Int,
    val cutLeft: Int,
    val cutTop: Int,
    val cutRight: Int,
    val cutBottom: Int,
    val statusBar: Int,
) {
    val landscape: Boolean get() = width > height

    // The travel area, never empty.
    val left: Int get() = cutLeft
    val top: Int get() = cutTop
    val areaW: Int get() = maxOf(1, width - cutRight - cutLeft)
    val areaH: Int get() = maxOf(1, height - cutBottom - cutTop)

    /**
     * The same display in the other orientation, as the setup screen predicts
     * it before the device turns: sizes swapped, the cutout turned to where a
     * quarter turn from the natural orientation puts it (a phone's landscape is
     * taken as rotation 90, notch on the left; reverse landscape mirrors it,
     * and the saved fractions still place the box the same way there).
     */
    fun turned(): PlacementScreen {
        val natural = rotateInsets(intArrayOf(cutLeft, cutTop, cutRight, cutBottom), 4 - rotation % 4)
        val naturalLandscape = if (rotation % 2 == 0) landscape else !landscape
        // The other orientation is the natural one (rotation 0) or a quarter turn from it.
        val target = if (naturalLandscape == !landscape) 0 else 1
        val c = rotateInsets(natural, target)
        return PlacementScreen(height, width, target, c[0], c[1], c[2], c[3], statusBar)
    }

    /** This screen when [landscape] matches, else [turned]. */
    fun forOrientation(landscape: Boolean): PlacementScreen = if (this.landscape == landscape) this else turned()

    companion object {
        /** The current screen of [display] (real size, rotation, cutout) for [context]. */
        @Suppress("DEPRECATION")
        fun of(context: Context, display: Display): PlacementScreen {
            val real = android.graphics.Point()
            display.getRealSize(real)
            val c = IntArray(4)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                display.cutout?.let {
                    c[0] = it.safeInsetLeft
                    c[1] = it.safeInsetTop
                    c[2] = it.safeInsetRight
                    c[3] = it.safeInsetBottom
                }
            }
            val res = context.resources
            val statusId = statusBarId.takeIf { it >= 0 }
                ?: res.getIdentifier("status_bar_height", "dimen", "android").also { statusBarId = it }
            val status = if (statusId != 0) res.getDimensionPixelSize(statusId) else 0
            return PlacementScreen(real.x, real.y, display.rotation, c[0], c[1], c[2], c[3], status)
        }

        // The framework's resource id never changes in a process; the by-name lookup is the slow part.
        private var statusBarId = -1
    }
}

/** A box's top-left corner in screen pixels (independent of android.graphics). */
data class Origin(val x: Int, val y: Int)

/** One number per side of the screen: what a bar takes of each, or where a space ends. */
data class Edges(val left: Int, val top: Int, val right: Int, val bottom: Int)

/** Insets `(left, top, right, bottom)` after [quarterTurns] counter-clockwise turns of the device. */
internal fun rotateInsets(insets: IntArray, quarterTurns: Int): IntArray {
    var r = insets
    repeat(Math.floorMod(quarterTurns, 4)) { r = intArrayOf(r[1], r[2], r[3], r[0]) }
    return r
}

/**
 * Where the floating timer sits, in screen pixels of one orientation: the
 * rules the overlay, its in-game pad and the setup card share. Each orientation
 * stores the box's top centre as shares `0..=POSITION_SCALE` of the usable area
 * (`areaW x areaH`, display minus cutout), using the core functions with `box = 0`.
 * Clamping into the usable area happens only when drawing and never mutates the
 * saved place, so size, font, ms, offset and aid changes grow the box evenly to
 * both sides and downward only.
 */
object OverlayPlacement {
    /** Landscape default: box top this many per mille of usable height from the top edge. */
    const val LANDSCAPE_TOP_PERMILLE = 8

    /** Portrait default: at least this far from the top (dp), and below the status bar. */
    const val PORTRAIT_TOP_DP = 12

    /** [PORTRAIT_TOP_DP] in pixels, rounded as the overlay always has. */
    fun portraitTopPx(density: Float): Int = (PORTRAIT_TOP_DP * density).toInt()

    /** Press and hold: the first repeat after this long (the press itself moves 1 px). */
    const val HOLD_DELAY_MS = 400L
    private const val HOLD_FAST_MS = 1_400L
    private const val HOLD_FASTEST_MS = 2_400L

    /** Pixels per frame [heldMs] into a press: 0 before the repeat starts, then 1, 5, 10. */
    fun holdStep(heldMs: Long): Int = when {
        heldMs < HOLD_DELAY_MS -> 0
        heldMs < HOLD_FAST_MS -> 1
        heldMs < HOLD_FASTEST_MS -> 5
        else -> 10
    }

    /** Smallest and largest x of the box's left edge. */
    fun xRange(s: PlacementScreen, boxW: Int): IntRange = s.left..(s.left + maxOf(0, s.areaW - boxW))

    /** Smallest and largest y of the box's top edge. */
    fun yRange(s: PlacementScreen, boxH: Int): IntRange = s.top..(s.top + maxOf(0, s.areaH - boxH))

    fun clampX(x: Int, s: PlacementScreen, boxW: Int): Int = s.left + Customization.clampAxisPx(x - s.left, s.areaW, boxW)

    fun clampY(y: Int, s: PlacementScreen, boxH: Int): Int = s.top + Customization.clampAxisPx(y - s.top, s.areaH, boxH)

    /** Top-centre X of the usable area (saved X fraction = 5,000). */
    fun centreAnchorX(s: PlacementScreen): Int =
        s.left + Customization.positionToPx(Customization.POSITION_SCALE / 2, s.areaW, 0)

    /** Horizontally centred on the usable area (left edge of a [boxW]-wide box, clamped). */
    fun centreX(s: PlacementScreen, boxW: Int): Int = clampX(centreAnchorX(s) - boxW / 2, s, boxW)

    /**
     * Default top-centre anchor when the orientation has no saved position.
     * Landscape: horizontally centred in the usable area, top at [LANDSCAPE_TOP_PERMILLE]
     * of the usable height (independent of box height, so growth is strictly downward).
     * Portrait: top centre, [portraitTopPx] down and never above the status bar or top cutout.
     */
    fun defaultAnchor(s: PlacementScreen, portraitTopPx: Int): Origin {
        val y = if (s.landscape) {
            s.top + (s.areaH * LANDSCAPE_TOP_PERMILLE + 500) / 1000
        } else {
            maxOf(s.top, portraitTopPx, s.statusBar)
        }
        return Origin(centreAnchorX(s), y)
    }

    /** Top-centre anchor in screen pixels for saved [fractions], or [defaultAnchor] when unset. */
    fun anchor(fractions: Pair<Int, Int>?, s: PlacementScreen, portraitTopPx: Int): Origin {
        fractions ?: return defaultAnchor(s, portraitTopPx)
        return Origin(
            s.left + Customization.positionToPx(fractions.first, s.areaW, 0),
            s.top + Customization.positionToPx(fractions.second, s.areaH, 0),
        )
    }

    /** Default top-left origin for a box of size [boxW] x [boxH], clamped to [s]. */
    fun defaultOrigin(s: PlacementScreen, boxW: Int, boxH: Int, portraitTopPx: Int): Origin {
        val a = defaultAnchor(s, portraitTopPx)
        return Origin(clampX(a.x - boxW / 2, s, boxW), clampY(a.y, s, boxH))
    }

    /** Top-left origin for saved [fractions] (clamped only for drawing), or the default when unset. */
    fun origin(fractions: Pair<Int, Int>?, s: PlacementScreen, boxW: Int, boxH: Int, portraitTopPx: Int): Origin {
        val a = anchor(fractions, s, portraitTopPx)
        return Origin(clampX(a.x - boxW / 2, s, boxW), clampY(a.y, s, boxH))
    }

    /**
     * Saved fractions (`0..=POSITION_SCALE` of usable area `areaW x areaH`) for a box whose
     * top-left is at ([x], [y]), storing its top centre `(x + boxW / 2, y)`.
     */
    fun fractions(x: Int, y: Int, s: PlacementScreen, boxW: Int, boxH: Int): Pair<Int, Int> {
        val cx = clampX(x, s, boxW)
        val cy = clampY(y, s, boxH)
        val ax = (cx + boxW / 2).coerceIn(s.left, s.left + s.areaW)
        val ay = cy.coerceIn(s.top, s.top + s.areaH)
        return Customization.positionFromPx(ax - s.left, s.areaW, 0) to
            Customization.positionFromPx(ay - s.top, s.areaH, 0)
    }

    /** Fractions for "Center horizontally": sets X to usable-area centre (5,000) and keeps Y. */
    fun centredFractions(current: Pair<Int, Int>?, originY: Int, s: PlacementScreen): Pair<Int, Int> {
        val fy = current?.second
            ?: Customization.positionFromPx(originY.coerceIn(s.top, s.top + s.areaH) - s.top, s.areaH, 0)
        return (Customization.POSITION_SCALE / 2) to fy
    }

    /**
     * The in-game pad's corner: [gap] below the box, over it where the [frame] has no room, beside a box too
     * tall for either, always off the box. Where nothing is clear, the side with more room.
     */
    fun padOrigin(box: Origin, boxW: Int, boxH: Int, padW: Int, padH: Int, gap: Int, frame: Edges): Origin {
        val x = (box.x + boxW / 2 - padW / 2).coerceIn(frame.left, maxOf(frame.left, frame.right - padW))
        val y = (box.y + boxH / 2 - padH / 2).coerceIn(frame.top, maxOf(frame.top, frame.bottom - padH))
        val below = box.y + boxH + gap
        val above = box.y - gap - padH
        val right = box.x + boxW + gap
        val left = box.x - gap - padW
        return when {
            below + padH <= frame.bottom -> Origin(x, below)
            above >= frame.top -> Origin(x, above)
            right + padW <= frame.right -> Origin(right, y)
            left >= frame.left -> Origin(left, y)
            frame.bottom - below >= above - frame.top -> Origin(x, maxOf(frame.top, frame.bottom - padH))
            else -> Origin(x, frame.top)
        }
    }

    /**
     * A typed coordinate: digits only (spaces around them allowed), inside
     * [range]; anything else is null and moves nothing.
     */
    fun parseCoordinate(text: String, range: IntRange): Int? {
        val t = text.trim()
        if (t.isEmpty() || t.length > 6 || !t.all { it in '0'..'9' }) return null
        return t.toInt().takeIf { it in range }
    }
}
