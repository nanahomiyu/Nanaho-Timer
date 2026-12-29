package com.allbtimer.overlay

import android.graphics.Color
import android.text.TextPaint
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import androidx.core.content.ContextCompat
import com.allbtimer.overlay.databinding.ActivityFullscreenTimerBinding
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * What the fullscreen timer draws, without the Activity's clock and
 * lifecycle: the fitted readout, the offset readouts ([OffsetReadouts]: a
 * rail along the bottom edge, one or two readouts in the bottom corners as
 * in 1.2.x, or columns at the side edges) and the selected look.
 *
 * Opacity on a fullscreen surface: the window stays opaque (it is a normal
 * Activity), so a see-through background is composited over black and the
 * core outline applies below its threshold, as on every other surface.
 */
class FullscreenFace(private val binding: ActivityFullscreenTimerBinding) {
    private val context = binding.root.context
    private val readouts = OffsetReadouts(context)

    /** The offset readouts. */
    internal val readoutsForTest: OffsetReadouts get() = readouts
    private var look: LiveLook? = null
    private var count = 0
    private var sides = false

    /** Rhythm aids layer, as large as the screen (created on the first aid). */
    private var cue: CueView? = null
    private var cueOn = false
    private val refRoom = CueView.Room()
    private val secondsBox = FloatArray(3)

    /** The cue layer while aids are on, else null. */
    val cueView: CueView? get() = if (cueOn) cue else null

    private var lastRhythm: IntArray? = null

    internal fun setCutout(left: Int, top: Int, right: Int, bottom: Int) {
        val root = binding.root
        if (root.paddingLeft == left && root.paddingTop == top && root.paddingRight == right && root.paddingBottom == bottom) return
        root.setPadding(left, top, right, bottom)
        refit()
    }

    init {
        binding.fullscreenTimerText.typeface = TimerTypefaces.timerTypeface(context)
        // The readout is boxed by its ink (TimerLabelView); its outline halo
        // reaches past that box.
        binding.root.clipChildren = false
        binding.root.clipToPadding = false
        val density = context.resources.displayMetrics.density
        binding.root.addView(
            readouts.rail,
            FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM).apply {
                marginStart = (32 * density).toInt()
                marginEnd = (32 * density).toInt()
                bottomMargin = (24 * density).toInt()
            },
        )
        binding.root.addView(
            readouts.leftColumn,
            FrameLayout.LayoutParams(FrameLayout.LayoutParams.WRAP_CONTENT, FrameLayout.LayoutParams.WRAP_CONTENT, Gravity.START or Gravity.CENTER_VERTICAL).apply {
                marginStart = (32 * density).toInt()
            },
        )
        binding.root.addView(
            readouts.rightColumn,
            FrameLayout.LayoutParams(FrameLayout.LayoutParams.WRAP_CONTENT, FrameLayout.LayoutParams.WRAP_CONTENT, Gravity.END or Gravity.CENTER_VERTICAL).apply {
                marginEnd = (32 * density).toInt()
            },
        )
        readouts.rail.visibility = View.GONE
        style()
    }

    /**
     * Rhythm aids (packed core config; null or no aid = none): a layer behind
     * the digits, as large as the screen, the gutter / lane room as the readout's padding, reserved
     * by the fit. Configuration only.
     */
    fun setRhythm(packed: IntArray?) {
        if (lastRhythm?.contentEquals(packed) ?: (packed == null)) return
        lastRhythm = packed?.copyOf()
        val on = packed != null && packed[Customization.Rhythm.CFG_AIDS] != 0
        val label = binding.fullscreenTimerText
        if (on) {
            val c = cue ?: CueView(context).also {
                cue = it
                it.onRoomChanged = { refit(); padForCues() }
                // The label lays out first. A cutout shift can move the cue origin too.
                label.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> anchorCues() }
                it.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> anchorCues() }
            }
            c.setConfig(packed!!, label)
            if (c.parent == null) {
                binding.root.addView(c, 0, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT))
            }
        } else {
            cue?.let { binding.root.removeView(it) }
        }
        cueOn = on
        refit()
        padForCues()
    }

    /** The cue room at the current digit size as the readout's padding. */
    private fun padForCues() {
        val label = binding.fullscreenTimerText
        val c = cue
        if (c == null || !cueOn) {
            if (label.paddingLeft != 0 || label.paddingTop != 0 || label.paddingBottom != 0) label.setPadding(0, 0, 0, 0)
            return
        }
        c.measureRoom(label)
        val r = c.room
        if (label.paddingLeft != r.left || label.paddingTop != r.top || label.paddingBottom != r.bottom) {
            label.setPadding(r.left, r.top, 0, r.bottom)
        }
    }

    private fun anchorCues() {
        val c = cue ?: return
        if (!cueOn) return
        val label = binding.fullscreenTimerText
        val x = (label.left - c.left).toFloat()
        val y = (label.top - c.top).toFloat()
        val hasSeconds = label.secondsBox(secondsBox)
        val l0 = look
        val ground = if (l0 == null || l0.isBuiltIn) ContextCompat.getColor(context, R.color.fullscreen_background) else overBlack(l0.ground)
        c.setAnchors(
            fontPx = label.textSize,
            ascentPx = label.inkTopPx,
            rowLeft = x + label.paddingLeft,
            rowTop = y + label.paddingTop,
            rowRight = x + label.width - label.paddingRight,
            rowBottom = y + label.height - label.paddingBottom,
            secondsLeft = x + if (hasSeconds) secondsBox[0] else 0f,
            secondsRight = x + if (hasSeconds) secondsBox[1] else label.width.toFloat(),
            laneEdgePx = if (c.room.top > 0) y else y + label.height,
            seeThroughGround = false,
            groundOpaqueArgb = ground,
            gutterLeftPx = x,
            hasCentis = label.hasCentis,
        )
    }

    fun applyLook(newLook: LiveLook) {
        if (newLook == look) return
        look = newLook
        val builtIn = newLook.isBuiltIn
        binding.root.setBackgroundColor(
            if (builtIn) ContextCompat.getColor(context, R.color.fullscreen_background) else overBlack(newLook.ground),
        )
        binding.fullscreenTimerText.apply {
            setTextColor(if (builtIn) ContextCompat.getColor(context, R.color.fullscreen_text) else newLook.digit)
            typeface = TimerTypefaces.timerTypeface(context, newLook.font)
            fontFeatureSettings = if (newLook.usesTnum) "tnum" else null
            letterSpacing = 0f
            val halo = newLook.halo
            if (halo != null) setShadowLayer(haloRadius(), 0f, 0f, halo) else setShadowLayer(0f, 0f, 0f, 0)
        }
        binding.fullscreenTimerText.setColonTint(if (!builtIn && newLook.tintsColons) newLook.colon else null)
        binding.fullscreenTimerText.setColonStyle(if (builtIn) TimerLabelView.ColonStyle.NONE else TimerLabelView.ColonStyle.forFace(newLook.font))
        binding.fullscreenTimerText.setInk(TimerInk.forFace(if (builtIn) TimerInk.DEFAULT_FACE else newLook.font))
        style()
        refit()
    }

    /** [n] readouts at the side edges ([sides]) or along the bottom; tags when [tagTexts] is set. */
    fun configureOffsets(n: Int, sides: Boolean, tagTexts: List<String>?) {
        count = n.coerceIn(0, OverlayHudView.MAX_READOUTS)
        this.sides = sides && count > 0
        readouts.configure(count, this.sides, tagTexts)
        readouts.rail.visibility = if (count > 0 && !this.sides) View.VISIBLE else View.GONE
        readouts.leftColumn.visibility = if (this.sides) View.VISIBLE else View.GONE
        readouts.rightColumn.visibility = if (this.sides) View.VISIBLE else View.GONE
        refit()
    }

    /**
     * Show the first [length] characters of [chars] (the timeline's reused
     * readout buffer; a real change only, no allocation); refits when the
     * digit count changed.
     */
    fun render(chars: CharArray, length: Int) {
        val lengthChanged = binding.fullscreenTimerText.textLength != length
        binding.fullscreenTimerText.show(chars, length)
        if (lengthChanged) refit()
    }

    /** [render] for a one-off String. */
    fun render(text: String) {
        val lengthChanged = binding.fullscreenTimerText.textLength != text.length
        binding.fullscreenTimerText.show(text)
        if (lengthChanged) refit()
    }

    fun renderOffset(index: Int, text: String) {
        readouts.setText(index, text)
    }

    /**
     * Fit the main readout to the current window. Measures the CURRENT text's
     * INK width (the advance minus the digits' side bearings, [TimerInk]) at a
     * reference size with a copy of the view's own paint (typeface, tnum,
     * tucked colons all carry over) and scales linearly - see
     * [fitTimerTextSizePx]. The 24dp side padding mirrors the iOS surface's
     * horizontal breathing room; display-cutout insets are subtracted on
     * top so a landscape notch never covers a digit, and side columns keep
     * their own lane.
     */
    fun refit() {
        val label = binding.fullscreenTimerText
        if (label.textLength == 0 || binding.root.width == 0) return
        val density = context.resources.displayMetrics.density
        var available = binding.root.width - binding.root.paddingLeft - binding.root.paddingRight - 2f * (24f * density)
        if (sides) {
            val unspecified = View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED)
            readouts.leftColumn.measure(unspecified, unspecified)
            readouts.rightColumn.measure(unspecified, unspecified)
            val lane = maxOf(readouts.leftColumn.measuredWidth, readouts.rightColumn.measuredWidth) + 32f * density
            available -= 2f * lane
        }
        var availableHeight = (binding.root.height - binding.root.paddingTop - binding.root.paddingBottom).toFloat()
        // The centred box (ink + lane) stays clear of a bottom rail on both sides.
        var railClear = Float.POSITIVE_INFINITY
        if (!sides && count > 0) {
            val unspecified = View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED)
            readouts.rail.measure(unspecified, unspecified)
            railClear = availableHeight - 2f * (readouts.rail.measuredHeight + 24f * density)
            // A two-row rail also shrinks the height cap (one row, as in 1.2.x,
            // fits under it without a lane).
            if (count > 3) availableHeight = railClear
        }
        // Large enough that hinted advances scale linearly to the fitted size.
        val refSizePx = 1000f
        val paint = TextPaint(label.paint)
        paint.textSize = refSizePx
        // The cue gutter scales with the digits: fit ink + gutter together.
        val gutter = cue?.takeIf { cueOn }?.let {
            it.measureRoom(paint, label.inkTop(paint), refRoom)
            refRoom.left.toFloat()
        } ?: 0f
        val lane = if (cue != null && cueOn) refRoom.top + refRoom.bottom else 0
        var target = min(
            fitTimerTextSizePx(
                measuredWidthAtRefSize = label.inkWidth(paint) + gutter,
                refSizePx = refSizePx,
                availableWidthPx = available,
                availableHeightPx = availableHeight,
            ),
            refSizePx * railClear / (label.inkHeight(paint) + lane),
        )
        if (cue != null && cueOn) {
            // A large approach circle and the brackets' way in stay whole around the centred
            // digits: clear of the edges, the rail and the side columns.
            val r = refRoom
            val w = label.inkWidth(paint)
            val h = label.inkHeight(paint)
            label.secondsInInk(paint, secondsBox)
            r.reachOut(w, h, 0f, secondsBox[0], secondsBox[1], label.hasCentis)
            val wide = w + max(2f * r.outL - r.left, 2f * r.outR + r.left)
            val high = h + max(2f * r.outT - r.top + r.bottom, 2f * r.outB + r.top - r.bottom)
            target = min(target, refSizePx * min((available + 2f * (24f * density)) / wide, min(availableHeight, railClear) / high))
        }
        // Sub-pixel jitter guard: setTextSize re-measures the whole view.
        if (target > 0f && abs(target - binding.fullscreenTimerText.textSize) >= 0.5f) {
            binding.fullscreenTimerText.setTextSize(TypedValue.COMPLEX_UNIT_PX, target)
            padForCues()
        }
    }

    private fun style() {
        val l = look
        val builtIn = l == null || l.isBuiltIn
        val res = context.resources
        // Whole pixels, as the 1.2.x XML `textSize="36sp"` resolved them
        // (getDimensionPixelSize rounds), so the built-in readouts match.
        val valuePx = (TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, OFFSET_SP, res.displayMetrics) + 0.5f).toInt().toFloat()
        val offsetColor = ContextCompat.getColor(context, R.color.fullscreen_offset_text)
        readouts.style(
            typeface = if (builtIn) TimerTypefaces.timerTypeface(context) else TimerTypefaces.timerTypeface(context, l!!.font),
            tnum = builtIn || l!!.usesTnum,
            letterSpacing = 0f,
            ink = TimerInk.forFace(if (builtIn) TimerInk.DEFAULT_FACE else l!!.font),
            valueColor = if (builtIn) offsetColor else l!!.offset,
            tagColor = l?.tag ?: LiveLook.mix(offsetColor, ContextCompat.getColor(context, R.color.fullscreen_background), 62),
            valuePx = valuePx,
            tagPx = valuePx * 0.62f,
            halo = l?.halo,
            haloRadiusPx = haloRadius(),
            rowGapPx = (valuePx * TimerInk.OFFSET_GAP_EM).toInt(),
        )
    }

    private fun haloRadius(): Float = 4f * context.resources.displayMetrics.density

    companion object {
        /** 1.2.x corner readout size. */
        private const val OFFSET_SP = 36f

        /** A see-through ground composited over the black window. */
        fun overBlack(argb: Int): Int {
            val a = (argb ushr 24) and 0xFF
            fun ch(shift: Int) = ((argb ushr shift) and 0xFF) * a / 255
            return Color.rgb(ch(16), ch(8), ch(0))
        }
    }
}
