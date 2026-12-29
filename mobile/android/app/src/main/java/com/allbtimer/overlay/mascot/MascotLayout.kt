package com.allbtimer.overlay.mascot

import com.allbtimer.overlay.SetupColumns
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

/**
 * Her size and place on the Android setup screen (dp): the desktop's rule
 * (setup.css "Nanaho's column") and Apple's MascotLayout, with Android's
 * column (at most [COLUMN_MAX] wide, [columnPad] each side inside the safe
 * insets).
 */
object MascotLayout {
    /** Her height as a share of the window, capped at share x [MAX_BASE]. */
    const val SHARE = 0.40
    const val MAX_BASE = 945.0
    /** Below this window width she is absent. */
    const val MIN_WIDTH = 340.0
    const val COLUMN_MAX = 680.0
    /** Her hands reach this share of her height left of her box's right edge. */
    const val HANDS = 0.368
    /** Clear space kept above her silhouette at the end of the scroll. */
    const val ROOM_MARGIN = 8.0
    /** Her box's gap to the window's trailing edge (or its safe inset). */
    const val EDGE = 2.0

    /** The setup column's side padding (SetupBody). */
    fun columnPad(windowW: Double): Double = if (windowW >= 600.0) 24.0 else 16.0

    /** The setup column's right edge in the window (dp), inside the safe insets and the padding. */
    fun columnRight(windowW: Double, safeLeft: Double, safeRight: Double): Double {
        val avail = windowW - safeLeft - safeRight
        SetupColumns.of(avail)?.let { return safeLeft + it.controlsLeft(avail) + it.controls }
        val pad = columnPad(windowW)
        val left = safeLeft + pad
        val right = windowW - safeRight - pad
        val w = max(0.0, right - left)
        return (left + right) / 2 + min(w, COLUMN_MAX) / 2
    }

    /**
     * The side column (from [SetupColumns.MIN_DP]): she stands in it below the preview. Its top
     * is the page's [PAGE_TOP] below the safe top; she and her slip keep clear of the tallest
     * stage ([SIDE_STAGE], SetupLook's STAGE_MAX_DP) by [SIDE_GAP]. Her slip's bottom stands at
     * [SLIP_ANCHOR] of her height from her top and keeps [SLIP_ROOM] above it for text.
     * Long lines and large type extend down in front of her so the preview stays clear
     * without shrinking her. The slip's left edge stops [SIDE_GAP] short of the controls.
     * Below [SIDE_MIN] hide her to preserve the preview.
     */
    const val PAGE_TOP = 16.0
    const val SIDE_STAGE = 232.0
    const val SIDE_GAP = 16.0
    const val SLIP_ROOM = 140.0
    const val SIDE_MIN = 180.0

    private fun wide(windowW: Double, safeLeft: Double, safeRight: Double) = SetupColumns.of(windowW - safeLeft - safeRight) != null

    /** The highest her slip (and her figure) may reach on a wide screen (dp; 0 below it). */
    fun slipTop(windowW: Double, safeLeft: Double, safeRight: Double, safeTop: Double): Double =
        if (wide(windowW, safeLeft, safeRight)) safeTop + PAGE_TOP + SIDE_STAGE + SIDE_GAP else 0.0

    /** Her slip's leftmost edge on a wide screen (dp; 0 below it). */
    fun slipLeft(windowW: Double, safeLeft: Double, safeRight: Double): Double =
        if (wide(windowW, safeLeft, safeRight)) columnRight(windowW, safeLeft, safeRight) + SIDE_GAP else 0.0

    /** Her height for a window (dp; null: too narrow for her, or too short beside a wide screen's preview). */
    fun height(
        windowW: Double,
        windowH: Double,
        safeLeft: Double = 0.0,
        safeRight: Double = 0.0,
        safeTop: Double = 0.0,
        navBottom: Double = 0.0,
    ): Double? {
        val h = columnHeight(windowW, windowH, safeLeft, safeRight) ?: return null
        if (!wide(windowW, safeLeft, safeRight)) return h
        // Her box's bottom stands on the navigation bar.
        val room = windowH - navBottom - slipTop(windowW, safeLeft, safeRight, safeTop)
        val side = min(min(h, room), (room - SLIP_ROOM) / (1 - SLIP_ANCHOR.toDouble()))
        return if (side < SIDE_MIN) null else side
    }

    private fun columnHeight(windowW: Double, windowH: Double, safeLeft: Double, safeRight: Double): Double? {
        if (windowW < MIN_WIDTH || windowH <= 0) return null
        val base = SHARE * min(min(windowH, MAX_BASE), (if (windowW < 600.0) 2.2 else 1.4) * windowW)
        // Room beside the column holds more of her (landscape, tablets): she takes it.
        val side = windowW - safeRight - columnRight(windowW, safeLeft, safeRight)
        val beside = (side - EDGE) / HANDS
        // A short landscape screen keeps her at 0.55 of its height at least.
        val floor = if (windowW > windowH && windowH <= 500.0) 0.55 * windowH else 0.0
        return max(max(base, floor), min(min(beside, 0.75 * windowH), SHARE * MAX_BASE))
    }

    /** Per hit-mask row, the leftmost cell her silhouette covers (+infinity: an empty row). */
    fun rowLeft(hitW: Int, hitH: Int, rects: IntArray): DoubleArray {
        if (hitW <= 0 || hitH <= 0) return DoubleArray(0)
        val left = DoubleArray(hitH) { Double.POSITIVE_INFINITY }
        var i = 0
        while (i + 3 < rects.size) {
            val x = rects[i].toDouble()
            var r = max(0, rects[i + 1])
            val end = min(hitH, rects[i + 1] + rects[i + 3])
            while (r < end) {
                if (x < left[r]) left[r] = x
                r++
            }
            i += 4
        }
        return left
    }

    /**
     * She stands at the trailing edge. Only the shoes (the lowest tenth of the
     * hit mask) can put her on the dock. On a landscape phone the hands may
     * reach into the controls while both feet are already beside them.
     */
    fun shoesOverDock(rows: DoubleArray, hitW: Int, boxLeft: Float, boxW: Float, dockRight: Float): Boolean {
        if (hitW <= 0 || boxW <= 0 || dockRight <= boxLeft) return false
        return (rows.size * 9 / 10 until rows.size).any { boxLeft + rows[it] * boxW / hitW < dockRight }
    }

    /**
     * Her box's top: [standing] on her ground, but never above the screen's safe top, nor above
     * the page header (its bottom [header] below the safe top) where her head would cover its
     * buttons. Her size stays; a dock too tall for her covers her feet instead (it is drawn over her).
     */
    fun top(rows: DoubleArray, hitW: Int, boxLeft: Float, boxW: Float, colRight: Float, standing: Float, safeTop: Float, header: Float): Float {
        val over = hitW > 0 && (0 until rows.size / 2).any { boxLeft + rows[it] * boxW / hitW < colRight }
        return max(standing, if (over) safeTop + header else safeTop)
    }

    /**
     * Room at the end of the scroll (dp): the rows of her silhouette that reach left of the
     * column's right edge make a band from that row down to the window's bottom; the page ends
     * that far (plus a margin) below its last control. 0 where she stands beside the column.
     * [boxBottomGap]: from her feet to the window's bottom (the navigation bar);
     * [pageBottom]: the space the scroll already keeps below its last control.
     */
    fun room(boxLeft: Double, boxW: Double, boxH: Double, rows: DoubleArray, hitW: Int, colRight: Double, boxBottomGap: Double, pageBottom: Double): Double {
        if (hitW <= 0 || rows.isEmpty() || boxH <= 0) return 0.0
        var band = 0.0
        for (r in rows.indices) {
            val left = rows[r]
            if (left.isFinite() && boxLeft + left / hitW * boxW < colRight) {
                band = boxH * (1 - r.toDouble() / rows.size)
                break
            }
        }
        if (band <= 0) return 0.0
        return max(0.0, ceil(band + boxBottomGap + ROOM_MARGIN - pageBottom))
    }
}
