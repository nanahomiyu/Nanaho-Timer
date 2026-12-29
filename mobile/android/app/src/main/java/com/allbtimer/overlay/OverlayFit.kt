package com.allbtimer.overlay

import android.graphics.Rect
import android.os.Build
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import kotlin.math.roundToInt

internal data class OverlayFit(val scale: Float, val width: Int, val height: Int)

/** Use the same pixel rounding for window bounds, position fractions and the map. */
internal fun fitOverlayBox(naturalW: Int, naturalH: Int, maxW: Int, maxH: Int): OverlayFit {
    val w = maxOf(1, naturalW)
    val h = maxOf(1, naturalH)
    val capW = maxOf(1, maxW)
    val capH = maxOf(1, maxH)
    val scale = minOf(1f, capW.toFloat() / w, capH.toFloat() / h)
    return OverlayFit(scale, (w * scale).roundToInt().coerceIn(1, capW), (h * scale).roundToInt().coerceIn(1, capH))
}

/** A text refresh can request another measure even when the ink dimensions stayed the same. */
internal class OverlayMeasure {
    private var naturalW = -1
    private var naturalH = -1
    private var maxW = -1
    private var maxH = -1
    private var fit = OverlayFit(1f, 1, 1)

    fun fit(hud: OverlayHudView, width: Int, height: Int): OverlayFit {
        if (naturalW != hud.measuredWidth || naturalH != hud.measuredHeight || maxW != width || maxH != height) {
            naturalW = hud.measuredWidth
            naturalH = hud.measuredHeight
            maxW = width
            maxH = height
            fit = fitOverlayBox(naturalW, naturalH, maxW, maxH)
        }
        return fit
    }
}

/** A view a finger drags or holds keeps its touches at the side of the screen, where the system would take them for Back. */
internal fun View.ownEdgeDrags(on: Boolean = true) {
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) systemGestureExclusionRects = if (on) listOf(Rect(0, 0, width, height)) else emptyList()
}

/** Only the fitted rectangle belongs to WindowManager. The child never wraps to fit a phone. */
internal class OverlayBox(private val hud: OverlayHudView) : ViewGroup(hud.context) {
    private val measure = OverlayMeasure()
    private var maxW = Int.MAX_VALUE
    private var maxH = Int.MAX_VALUE

    init {
        layoutDirection = LAYOUT_DIRECTION_LTR
        hud.pivotX = 0f
        hud.pivotY = 0f
        addView(hud)
    }

    fun constrain(screen: PlacementScreen) {
        if (maxW == screen.areaW && maxH == screen.areaH) return
        maxW = screen.areaW
        maxH = screen.areaH
        requestLayout()
    }

    /**
     * Measure against the screen's safe travel area directly (never a stale parent spec
     * from a previous smaller window frame), so [OverlayService] can pass the exact fitted
     * pixel dimensions and position to WindowManager in one atomic step.
     */
    fun measureForPlacement() {
        measure(MeasureSpec.UNSPECIFIED, MeasureSpec.UNSPECIFIED)
    }

    private fun limit(spec: Int, cap: Int) =
        if (MeasureSpec.getMode(spec) == MeasureSpec.UNSPECIFIED) cap else minOf(cap, MeasureSpec.getSize(spec))

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        hud.measureNatural()
        val exactW = MeasureSpec.getMode(widthMeasureSpec) == MeasureSpec.EXACTLY
        val exactH = MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.EXACTLY
        val fit = if (exactW && exactH) {
            val natural = measure.fit(hud, maxW, maxH)
            if (natural.width == MeasureSpec.getSize(widthMeasureSpec) &&
                natural.height == MeasureSpec.getSize(heightMeasureSpec)
            ) {
                natural
            } else {
                measure.fit(hud, limit(widthMeasureSpec, maxW), limit(heightMeasureSpec, maxH))
            }
        } else {
            measure.fit(hud, limit(widthMeasureSpec, maxW), limit(heightMeasureSpec, maxH))
        }
        hud.scaleX = fit.scale
        hud.scaleY = fit.scale
        hud.cueView?.projectLane(fit.scale)
        val w = limit(widthMeasureSpec, maxW)
        val h = limit(heightMeasureSpec, maxH)
        // ViewRoot can probe an AT_MOST pass at a narrower frame first.
        // Signal that a larger pass would help, while fitting even that first pass safely.
        val retryW = MeasureSpec.getMode(widthMeasureSpec) == MeasureSpec.AT_MOST && w < maxW && hud.measuredWidth > w
        val retryH = MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.AT_MOST && h < maxH && hud.measuredHeight > h
        setMeasuredDimension(
            fit.width or (if (retryW) MEASURED_STATE_TOO_SMALL else 0),
            fit.height or (if (retryH) MEASURED_STATE_TOO_SMALL else 0),
        )
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        hud.layout(0, 0, hud.measuredWidth, hud.measuredHeight)
        // Locked, the window takes no touch and the system asks it for nothing.
        if (changed) ownEdgeDrags()
    }
}

/** Both windows move under the finger, so always measure deltas in screen coordinates. */
internal class OverlayDrag {
    private var id = MotionEvent.INVALID_POINTER_ID
    private var downX = 0f
    private var downY = 0f
    var startX = 0f
        private set
    var startY = 0f
        private set
    var dx = 0f
        private set
    var dy = 0f
        private set

    fun reset() {
        id = MotionEvent.INVALID_POINTER_ID
    }

    fun begin(event: MotionEvent, x: Float, y: Float) = bind(event, 0, x, y)

    fun lift(event: MotionEvent, x: Float, y: Float) {
        val up = event.actionIndex
        if (event.getPointerId(up) != id) return
        if (event.pointerCount < 2) reset() else bind(event, if (up == 0) 1 else 0, x, y)
    }

    private fun bind(event: MotionEvent, index: Int, x: Float, y: Float) {
        id = event.getPointerId(index)
        downX = event.screenX(index)
        downY = event.screenY(index)
        startX = x
        startY = y
    }

    fun move(event: MotionEvent): Boolean {
        if (id == MotionEvent.INVALID_POINTER_ID) return false
        val index = event.findPointerIndex(id)
        if (index < 0) return false
        dx = event.screenX(index) - downX
        dy = event.screenY(index) - downY
        return true
    }

    private fun MotionEvent.screenX(i: Int) = if (Build.VERSION.SDK_INT >= 29) getRawX(i) else rawX + (getX(i) - x)
    private fun MotionEvent.screenY(i: Int) = if (Build.VERSION.SDK_INT >= 29) getRawY(i) else rawY + (getY(i) - y)
}
