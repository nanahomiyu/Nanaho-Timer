package com.allbtimer.overlay

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.drawable.GradientDrawable
import android.os.SystemClock
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.TextView
import androidx.core.content.ContextCompat

/**
 * The in-game adjustment pad: a compact touchable toolbar the overlay shows next
 * to its box while unlocked (unless hidden by tapping the timer), so the box can
 * be fine-tuned over the game's own clock. Four 1 px arrows (a hold repeats faster,
 * as [OverlayPlacement.holdStep]), the box's "X, Y", 1% size steps, center horizontally (X only),
 * reset position (orientation default) and lock.
 *
 * Every button has a 48 dp touch target. Lays out in one horizontal row when the
 * available width allows (landscape / tablets) and wraps cleanly into two balanced
 * rows on narrow phones (360 dp) so it never overflows or shrinks targets.
 */
@SuppressLint("ViewConstructor")
class OverlayNudgePad(
    context: Context,
    private val onNudge: (dx: Int, dy: Int) -> Unit,
    private val onLock: () -> Unit,
    // A press ended (lift, cancel, the arrow disabled at its edge): the overlay stores the place then.
    private val onRelease: () -> Unit,
    private val onCentre: () -> Unit = {},
    private val onReset: () -> Unit = {},
    // Practice owns its own HUD. The service already follows OverlayScaleBus.
    private val onResize: (Int) -> Unit = {},
) : ViewGroup(context) {
    private val ink = ContextCompat.getColor(context, R.color.overlay_text)
    private val left = Arrow(0, -1, 0, R.string.nudge_left)
    private val up = Arrow(1, 0, -1, R.string.nudge_up)
    private val down = Arrow(3, 0, 1, R.string.nudge_down)
    private val right = Arrow(2, 1, 0, R.string.nudge_right)
    private val readout = TextView(context)
    private val store = ConfigStore(context)
    private var percent = store.overlayScale
    private val smaller = SizeButton(-1, R.string.nudge_smaller)
    private val larger = SizeButton(1, R.string.nudge_larger)
    private val centre = CentreButton()
    private val reset = ResetButton()
    private val lock = LockButton()
    private var rows = 1

    internal data class Placement(val x: Int, val y: Int, val width: Int, val height: Int)

    /** The readout text. */
    internal val readoutText: CharSequence get() = readout.text
    internal val centreButtonForTest: View get() = centre
    internal val resetButtonForTest: View get() = reset
    internal val lockButtonForTest: View get() = lock

    init {
        layoutDirection = LAYOUT_DIRECTION_LTR
        val pad = dp(4)
        setPadding(pad, pad, pad, pad)
        background = GradientDrawable().apply {
            cornerRadius = dp(10).toFloat()
            setColor(ContextCompat.getColor(context, R.color.overlay_box))
            setStroke(dp(1), ContextCompat.getColor(context, R.color.overlay_border))
        }
        val size = dp(BUTTON_DP)
        for (arrow in listOf(left, up, down, right)) addView(arrow, LayoutParams(size, size))
        readout.apply {
            setTextColor(ink)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            fontFeatureSettings = "tnum"
            includeFontPadding = false
            gravity = Gravity.CENTER
            minWidth = dp(72)
            setPadding(dp(6), 0, dp(6), 0)
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_YES
        }
        addView(readout, LayoutParams(LayoutParams.WRAP_CONTENT, size))
        addView(smaller, LayoutParams(size, size))
        addView(larger, LayoutParams(size, size))
        addView(centre, LayoutParams(size, size))
        addView(reset, LayoutParams(size, size))
        addView(lock, LayoutParams(size, size))
    }

    /**
     * Measure and place this toolbar in one final pass against [frame] so the real window
     * rectangle never wraps to a different row count than it was positioned for. Prefers below,
     * then above; when neither fits vertically, re-measures against the wider side strip so it
     * can wrap narrower beside the timer and still avoid any overlap.
     */
    internal fun measureAndPlace(box: Origin, boxW: Int, boxH: Int, gap: Int, frame: Edges): Placement {
        val frameW = maxOf(1, frame.right - frame.left)
        val unspec = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
        measure(MeasureSpec.makeMeasureSpec(frameW, MeasureSpec.AT_MOST), unspec)
        var w = measuredWidth
        var h = measuredHeight
        val fitsVertical = (box.y + boxH + gap + h <= frame.bottom) || (box.y - gap - h >= frame.top)
        if (!fitsVertical) {
            val sideW = maxOf(frame.right - (box.x + boxW + gap), (box.x - gap) - frame.left)
            if (sideW > 0 && w > sideW) {
                measure(MeasureSpec.makeMeasureSpec(sideW, MeasureSpec.AT_MOST), unspec)
                if (measuredWidth <= sideW) {
                    w = measuredWidth
                    h = measuredHeight
                } else {
                    measure(MeasureSpec.makeMeasureSpec(frameW, MeasureSpec.AT_MOST), unspec)
                    w = measuredWidth
                    h = measuredHeight
                }
            }
        }
        val o = OverlayPlacement.padOrigin(box, boxW, boxH, w, h, gap, frame)
        return Placement(o.x, o.y, w, h)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val size = dp(BUTTON_DP)
        val exact = MeasureSpec.makeMeasureSpec(size, MeasureSpec.EXACTLY)
        for (btn in listOf(left, up, down, right, smaller, larger, centre, reset, lock)) btn.measure(exact, exact)
        val padH = paddingLeft + paddingRight
        val padV = paddingTop + paddingBottom
        val hasMaxW = MeasureSpec.getMode(widthMeasureSpec) != MeasureSpec.UNSPECIFIED
        val maxW = if (hasMaxW) MeasureSpec.getSize(widthMeasureSpec) else Int.MAX_VALUE
        val innerMaxW = maxOf(1, maxW - padH)

        readout.measure(MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED), MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED))
        val readoutW = readout.measuredWidth
        val readoutH = maxOf(size, readout.measuredHeight + dp(4))
        val singleRowW = padH + 9 * size + readoutW
        val row1W = 4 * size + readoutW
        val row2W = 5 * size

        rows = when {
            !hasMaxW || singleRowW <= maxW -> 1
            padH + maxOf(row1W, row2W) <= maxW -> 2
            else -> 3
        }
        when (rows) {
            1 -> {
                readout.measure(MeasureSpec.makeMeasureSpec(readoutW, MeasureSpec.EXACTLY), exact)
                setMeasuredDimension(resolveSize(singleRowW, widthMeasureSpec), resolveSize(padV + size, heightMeasureSpec))
            }
            2 -> {
                readout.measure(MeasureSpec.makeMeasureSpec(readoutW, MeasureSpec.EXACTLY), exact)
                val w = minOf(maxW, padH + maxOf(row1W, row2W))
                setMeasuredDimension(resolveSize(w, widthMeasureSpec), resolveSize(padV + size * 2, heightMeasureSpec))
            }
            else -> {
                val rW = minOf(readoutW, maxOf(1, innerMaxW - 2 * size))
                readout.measure(MeasureSpec.makeMeasureSpec(rW, MeasureSpec.AT_MOST), MeasureSpec.makeMeasureSpec(readoutH, MeasureSpec.EXACTLY))
                val w = minOf(maxW, padH + maxOf(4 * size, 2 * size + readout.measuredWidth))
                setMeasuredDimension(resolveSize(w, widthMeasureSpec), resolveSize(padV + size * 2 + readout.measuredHeight, heightMeasureSpec))
            }
        }
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        val size = dp(BUTTON_DP)
        val innerW = (r - l) - paddingLeft - paddingRight
        fun row(y: Int, vararg views: View) {
            var x = paddingLeft + maxOf(0, (innerW - views.sumOf { it.measuredWidth }) / 2)
            for (v in views) {
                v.layout(x, y, x + v.measuredWidth, y + v.measuredHeight)
                x += v.measuredWidth
            }
        }
        when (rows) {
            1 -> row(paddingTop, left, up, down, right, readout, smaller, larger, centre, reset, lock)
            2 -> {
                row(paddingTop, left, up, down, right, readout)
                row(paddingTop + size, smaller, larger, centre, reset, lock)
            }
            else -> {
                row(paddingTop, left, up, down, right)
                row(paddingTop + size, smaller, readout, larger)
                row(paddingTop + size + readout.measuredHeight, centre, reset, lock)
            }
        }
        if (changed) ownEdgeDrags()
    }

    internal fun endPress() {
        left.stop()
        up.stop()
        down.stop()
        right.stop()
        smaller.stop()
        larger.stop()
    }

    internal fun relocalize(words: Context) {
        left.contentDescription = words.getString(R.string.nudge_left)
        up.contentDescription = words.getString(R.string.nudge_up)
        down.contentDescription = words.getString(R.string.nudge_down)
        right.contentDescription = words.getString(R.string.nudge_right)
        smaller.contentDescription = words.getString(R.string.nudge_smaller)
        larger.contentDescription = words.getString(R.string.nudge_larger)
        centre.contentDescription = words.getString(R.string.nudge_centre)
        reset.contentDescription = words.getString(R.string.position_reset)
        lock.contentDescription = words.getString(R.string.position_lock_label)
    }

    /** The box's corner, which way it can still move, and whether center/reset apply. */
    fun show(
        x: Int, y: Int, xRange: IntRange, yRange: IntRange, centred: Boolean = false,
        atDefault: Boolean = false, scale: Int = store.overlayScale,
    ) {
        readout.text = "$x, $y"
        left.enable(x > xRange.first)
        right.enable(x < xRange.last)
        up.enable(y > yRange.first)
        down.enable(y < yRange.last)
        percent = scale
        smaller.enable(percent > OverlayHudView.SCALE_MIN_PERCENT)
        larger.enable(percent < OverlayHudView.SCALE_MAX_PERCENT)
        centre.enable(!centred)
        reset.enable(!atDefault)
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    /** Base for discrete toolbar action buttons with press highlight and TalkBack button role. */
    private abstract inner class ActionIconButton(label: Int, onClick: () -> Unit) : View(context) {
        protected val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = ink
            style = Paint.Style.STROKE
            strokeWidth = 2f * resources.displayMetrics.density
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
        }
        protected val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = ink }
        private val press = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0x33FFFFFF }
        private var live = true

        init {
            contentDescription = context.getString(label)
            isClickable = true
            setOnClickListener { if (live) onClick() }
        }

        open fun enable(value: Boolean) {
            if (value == live) return
            live = value
            isEnabled = value
            alpha = if (value) 1f else 0.3f
        }

        override fun getAccessibilityClassName(): CharSequence = Button::class.java.name

        override fun setPressed(pressed: Boolean) {
            super.setPressed(pressed)
            invalidate()
        }

        override fun onDraw(canvas: Canvas) {
            val w = width.toFloat()
            val h = height.toFloat()
            if (isPressed && live) canvas.drawCircle(w / 2f, h / 2f, minOf(w, h) * 0.44f, press)
            drawIcon(canvas, w / 2f, h / 2f, minOf(w, h) / 40f)
        }

        protected abstract fun drawIcon(canvas: Canvas, cx: Float, cy: Float, u: Float)
    }

    /** Touch starts on down. TalkBack's click is exactly one step. */
    @SuppressLint("ClickableViewAccessibility")
    private abstract inner class RepeatButton(
        label: Int,
        private val release: () -> Unit,
        private val step: (Int) -> Unit,
    ) : ActionIconButton(label, { step(1); release() }), Runnable {
        private var downAt = 0L

        init {
            setOnTouchListener { _, event ->
                when (event.actionMasked) {
                    MotionEvent.ACTION_DOWN -> if (isEnabled) {
                        isPressed = true
                        downAt = SystemClock.uptimeMillis()
                        step(1)
                        if (isPressed) postOnAnimation(this)
                    }
                    MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> stop()
                }
                true
            }
        }

        override fun enable(value: Boolean) {
            if (!value) stop()
            super.enable(value)
        }

        fun stop() {
            if (!isPressed) return
            isPressed = false
            removeCallbacks(this)
            release()
        }

        override fun run() {
            if (!isPressed || !isEnabled) return
            val amount = OverlayPlacement.holdStep(SystemClock.uptimeMillis() - downAt)
            if (amount > 0) step(amount)
            if (isPressed) postOnAnimation(this)
        }
    }

    private inner class Arrow(private val dir: Int, dx: Int, dy: Int, label: Int) :
        RepeatButton(label, onRelease, { onNudge(dx * it, dy * it) }) {
        private val path = Path()
        init { paint.strokeWidth = 2.2f * resources.displayMetrics.density }

        override fun drawIcon(canvas: Canvas, cx: Float, cy: Float, u: Float) {
            val a = minOf(width, height) * 0.14f
            path.rewind()
            path.moveTo(cx + a * 0.5f, cy - a)
            path.lineTo(cx - a * 0.5f, cy)
            path.lineTo(cx + a * 0.5f, cy + a)
            canvas.save()
            canvas.rotate(dir * 90f, cx, cy)
            canvas.drawPath(path, paint)
            canvas.restore()
        }
    }

    // Practice may have loaded a different size from the last slider draft on the bus.
    // Start at the size this HUD shows, even for presses before the next layout.
    private fun stepSize(delta: Int) {
        val next = (percent + delta).coerceIn(OverlayHudView.SCALE_MIN_PERCENT, OverlayHudView.SCALE_MAX_PERCENT)
        if (next == percent) return
        percent = next
        OverlayScaleBus.publish(next)
        onResize(next)
    }

    private inner class SizeButton(private val direction: Int, label: Int) :
        RepeatButton(label, { store.overlayScale = percent }, { stepSize(direction) }) {
        override fun drawIcon(canvas: Canvas, cx: Float, cy: Float, u: Float) {
            canvas.drawLine(cx - 6 * u, cy, cx + 6 * u, cy, paint)
            if (direction > 0) canvas.drawLine(cx, cy - 6 * u, cx, cy + 6 * u, paint)
        }
    }

    /** Vertical centre line with inward arrows on left and right: centres horizontally (X only). */
    private inner class CentreButton : ActionIconButton(R.string.nudge_centre, onCentre) {
        private val path = Path()

        override fun drawIcon(canvas: Canvas, cx: Float, cy: Float, u: Float) {
            // Vertical center axis
            canvas.drawLine(cx, cy - 8.5f * u, cx, cy + 8.5f * u, paint)
            // Left arrow pointing right toward center
            path.rewind()
            path.moveTo(cx - 10.5f * u, cy)
            path.lineTo(cx - 3.5f * u, cy)
            path.moveTo(cx - 6.5f * u, cy - 3.2f * u)
            path.lineTo(cx - 3.5f * u, cy)
            path.lineTo(cx - 6.5f * u, cy + 3.2f * u)
            // Right arrow pointing left toward center
            path.moveTo(cx + 10.5f * u, cy)
            path.lineTo(cx + 3.5f * u, cy)
            path.moveTo(cx + 6.5f * u, cy - 3.2f * u)
            path.lineTo(cx + 3.5f * u, cy)
            path.lineTo(cx + 6.5f * u, cy + 3.2f * u)
            canvas.drawPath(path, paint)
        }
    }

    /** Circular counter-clockwise arrow: resets the current orientation's position to default. */
    private inner class ResetButton : ActionIconButton(R.string.position_reset, onReset) {
        private val rect = RectF()
        private val path = Path()

        override fun drawIcon(canvas: Canvas, cx: Float, cy: Float, u: Float) {
            val r = 7.5f * u
            rect.set(cx - r, cy - r, cx + r, cy + r)
            // Meet the arrowhead tangentially, with a clear gap to the start of the arc.
            path.rewind()
            path.arcTo(rect, 135f, -285f)
            path.moveTo(cx - 7 * u, cy - 8 * u)
            path.lineTo(cx - 7 * u, cy - 3 * u)
            path.lineTo(cx - 2 * u, cy - 3 * u)
            canvas.drawPath(path, paint)
        }
    }

    /** A closed padlock: locks the overlay. */
    private inner class LockButton : ActionIconButton(R.string.position_lock_label, onLock) {
        private val rect = RectF()

        override fun drawIcon(canvas: Canvas, cx: Float, cy: Float, u: Float) {
            rect.set(cx - 5 * u, cy - 9 * u, cx + 5 * u, cy + 1 * u)
            canvas.drawArc(rect, 180f, 180f, false, paint)
            canvas.drawLine(cx - 5 * u, cy - 4 * u, cx - 5 * u, cy, paint)
            canvas.drawLine(cx + 5 * u, cy - 4 * u, cx + 5 * u, cy, paint)
            rect.set(cx - 7.5f * u, cy - 1 * u, cx + 7.5f * u, cy + 9 * u)
            canvas.drawRoundRect(rect, 2 * u, 2 * u, fill)
        }
    }

    companion object {
        const val BUTTON_DP = 48
    }
}
