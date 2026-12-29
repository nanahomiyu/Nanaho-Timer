package com.allbtimer.overlay

import android.content.Context
import android.graphics.drawable.GradientDrawable
import android.util.TypedValue
import android.view.Gravity
import android.widget.LinearLayout
import androidx.core.content.ContextCompat
import kotlin.math.ceil
import kotlin.math.roundToInt

/**
 * Compact top-center HUD for Nanaho Timer. Shows the timer text only.
 *
 * Cross-platform surface contract: this view must never add phase labels,
 * progress bars, or sync badges. Anything informational belongs in the
 * setup Activity, not here.
 *
 * Geometry: the box hugs the digits' INK, not the font's line box
 * ([TimerLabelView], [TimerInk]), with an even margin
 * ([TimerInk.PAD_X_EM] / [TimerInk.PAD_Y_EM] of the digit size), so every
 * face sits centred with as little empty space as reads well. The offset
 * readouts are ink-boxed too, [TimerInk.OFFSET_GAP_EM] apart.
 *
 * Fill: the box is fully opaque (`overlay_box` carries the `FF` alpha
 * byte) and a near-black neutral `#0B0E15` — near-black maximises
 * contrast with the white digits (a navy tint would read as a
 * translucent wash over bright in-game art rather than a solid plate),
 * with no border line around the ground.
 *
 * Advanced-mode offset readouts ([OffsetReadouts], up to six): a rail
 * under the digits (one or two readouts sit in the bottom corners exactly
 * as in 1.2.x) or two columns beside them (layout "sides"). The root is a
 * vertical [LinearLayout] so the timer row and the rail never share
 * Y-pixels; in sides mode a horizontal row holds left column, digits,
 * right column.
 *
 * Live appearance ([applyLook]), including face and digit / colon / offset / tag colours,
 * the background colour and opacity (the drawable's alpha only, never the
 * view or window alpha) and a halo below the core outline threshold. The
 * built-in look keeps the 1.2.x drawable, colours and Inter face.
 */
class OverlayHudView(context: Context) : LinearLayout(context) {
    private val timerLabel = TimerLabelView(context)

    /** The main readout (allocation probe). */
    internal val labelForTest: TimerLabelView get() = timerLabel
    private val readouts = OffsetReadouts(context)

    /** The offset readouts. */
    internal val readoutsForTest: OffsetReadouts get() = readouts
    private val sidesRow = LinearLayout(context).apply {
        orientation = HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
    }
    private val box = GradientDrawable()
    private var offsetCount: Int = 0
    private var sides = false
    internal var look: LiveLook? = null
        private set
    private var windowAlpha: Float = 1f
    private var groundAlpha: Int = 255

    /** Called when cue room changes outside [setRhythm] (for example reduced motion). */
    internal var onRoomChanged: (() -> Unit)? = null

    /** Rhythm aids layer, created on the first [setRhythm] with an aid on (kept, so its state survives edits). */
    private var cue: CueView? = null
    private var cueOn = false
    private var lastRhythm: IntArray? = null
    private val secondsBox = FloatArray(3)

    /**
     * User-selected overlay scale, mirroring the Windows 50–300 % slider
     * (`AppSettings.overlay_scale`). Text sizes AND padding (em of the
     * digit size) scale together so the box
     * hugs the digits at every scale, matching the Windows behaviour
     * where the window box tracks the font.
     */
    internal var scalePercent: Int = SCALE_DEFAULT_PERCENT
        private set

    private val scaleFactor: Float
        get() = scalePercent / 100f

    init {
        orientation = VERTICAL
        // The halo of a see-through look reaches past the ink-tight label
        // into the margin: never clip it at a child's bounds.
        clipChildren = false
        clipToPadding = false
        sidesRow.clipChildren = false
        sidesRow.clipToPadding = false
        // Never mirrored: under an RTL system language the digits, the rail
        // and the sides columns keep the desktop / 1.2.x left-to-right order.
        layoutDirection = LAYOUT_DIRECTION_LTR
        background = box.apply {
            // Hard rectangle — matches the Windows floating timer.
            cornerRadius = 0f
            // Solid fill (alpha = 0xFF). The palette colour already
            // includes the FF alpha byte; calling setAlpha here would be
            // a no-op but documents intent for future readers.
            setColor(ContextCompat.getColor(context, R.color.overlay_box))
            alpha = 255
        }
        timerLabel.apply {
            gravity = Gravity.CENTER
            setTextColor(ContextCompat.getColor(context, R.color.overlay_text))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, TIMER_SP_NORMAL)
            typeface = TimerTypefaces.timerTypeface(context)
            fontFeatureSettings = "tnum"
            includeFontPadding = false
            // No tracking: the desktop surface draws the digits at their own
            // advance, and every extra pixel is empty space.
            letterSpacing = 0f
            show("15:00:00")
        }
        applyPadding()
        addView(timerLabel, timerParams())

        // The rail sits BELOW the timer. With no offsets it is GONE, so
        // the no-advanced-mode layout is the single-TextView box.
        addView(
            readouts.rail,
            LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
                topMargin = railGapPx()
            },
        )
        readouts.rail.visibility = GONE
        styleReadouts()
    }

    internal fun measureNatural() {
        val free = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
        measure(free, free)
    }

    /**
     * A vertical WRAP_CONTENT LinearLayout leaves MATCH_PARENT children out
     * of its width, so a rail wider than the digits (tags, three columns)
     * would be clipped. Widen the box to the rail's natural width then; the
     * 1.2.x one / two readout rows are narrower than the digits and never
     * take this path. Runs on layout passes only, never per frame.
     */
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        if (cueOn) applyPadding()
        val mode = MeasureSpec.getMode(widthMeasureSpec)
        if (mode == MeasureSpec.EXACTLY || readouts.rail.visibility != VISIBLE) {
            super.onMeasure(widthMeasureSpec, heightMeasureSpec)
            return
        }
        // Probe the rail's natural width BEFORE the real pass, which then
        // re-measures it to the box width (space-between needs that).
        val unspecified = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
        readouts.rail.measure(unspecified, unspecified)
        var wanted = readouts.rail.measuredWidth + paddingLeft + paddingRight
        if (mode == MeasureSpec.AT_MOST) wanted = minOf(wanted, MeasureSpec.getSize(widthMeasureSpec))
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        if (wanted > measuredWidth) {
            super.onMeasure(MeasureSpec.makeMeasureSpec(wanted, MeasureSpec.EXACTLY), heightMeasureSpec)
        }
    }

    /**
     * Rhythm aids (packed core config; null or no aid = none). The cue layer
     * is a child under the digits, as large as the box ([onLayout]), and the gutter / lane
     * room joins the padding; Window Accent alone takes no room. A surface
     * that never calls this draws exactly as before. Configuration only.
     */
    fun setRhythm(packed: IntArray?) {
        val prev = lastRhythm
        if ((prev == null && packed == null) || (prev != null && packed != null && prev.contentEquals(packed))) return
        lastRhythm = packed?.copyOf()
        val on = packed != null && packed[Customization.Rhythm.CFG_AIDS] != 0
        if (on) {
            val c = cue ?: CueView(context).also {
                cue = it
                it.onRoomChanged = {
                    applyPadding()
                    requestLayout()
                    onRoomChanged?.invoke()
                }
            }
            c.setConfig(packed!!, timerLabel)
            if (c.parent == null) addView(c, 0)
        } else {
            cue?.let { removeView(it) }
        }
        cueOn = on
        applyPadding()
        requestLayout()
    }

    /** The cue layer while aids are on (the host feeds it clock state), else null. */
    val cueView: CueView? get() = if (cueOn) cue else null

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        super.onLayout(changed, l, t, r, b)
        val c = cue ?: return
        if (!cueOn || c.parent !== this) return
        c.layout(0, 0, width, height)
        // The digits' ink row in this box's coordinates.
        var x = timerLabel.left.toFloat()
        var y = timerLabel.top.toFloat()
        var p = timerLabel.parent
        while (p is android.view.View && p !== this) {
            val v: android.view.View = p
            x += v.left.toFloat()
            y += v.top.toFloat()
            p = v.parent
        }
        val label = timerLabel
        val hasSeconds = label.secondsBox(secondsBox)
        val fs = label.textSize
        // Gutter and lane stay against the digits and offsets, however wide the padding.
        val room = c.room
        val l0 = look
        val ground = if (l0 == null || l0.isBuiltIn) ContextCompat.getColor(context, R.color.overlay_box) else l0.ground
        val rowBottom = y + label.height - label.paddingBottom
        val laneEdge = when {
            room.top > 0 -> (paddingTop - room.top).toFloat()
            !sides && readouts.rail.visibility == VISIBLE -> rowBottom + room.bottom
            else -> (height - paddingBottom + room.bottom).toFloat()
        }
        c.setAnchors(
            fontPx = fs,
            ascentPx = label.inkTopPx,
            rowLeft = x + label.paddingLeft,
            rowTop = y + label.paddingTop,
            rowRight = x + label.width - label.paddingRight,
            rowBottom = rowBottom,
            secondsLeft = x + if (hasSeconds) secondsBox[0] else 0f,
            secondsRight = x + if (hasSeconds) secondsBox[1] else label.width.toFloat(),
            laneEdgePx = laneEdge,
            seeThroughGround = groundAlpha < 255,
            groundOpaqueArgb = ground or (0xFF shl 24),
            gutterLeftPx = (paddingLeft - room.left).toFloat(),
            hasCentis = label.hasCentis,
        )
    }

    /** One scale reference for both demo formats. Side columns add to the
     * digit width, whereas a wide rail may already span the longer timer. */
    internal fun previewWidthWithMs(): Int {
        val full = timerLabel.previewWidthWithMs()
        val pad = (timerLabel.textSize * TimerInk.PAD_X_EM).roundToInt()
        val content = measuredWidth - paddingLeft - paddingRight
        val longer = if (sides) content - timerLabel.measuredWidth + full else maxOf(content, full)
        val room = cueView?.room ?: return longer + 2 * pad
        // The brackets start further out over the longer timer, whose digits stand elsewhere over a wide rail.
        val shift = if (sides) 0f else (content - timerLabel.measuredWidth - longer + full) / 2f
        val left = maxOf(pad + room.left, ceil(room.farL + shift).toInt())
        return left + longer + maxOf(pad, ceil(room.farR + content - longer - shift).toInt())
    }

    private fun timerParams() = LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
        gravity = Gravity.CENTER_HORIZONTAL
    }

    /**
     * Apply a surface look. The built-in look restores the 1.2.x drawable,
     * colours and face; anything else uses the resolved values. When [windowAlpha]
     * is below 1 (a locked Android 12+ overlay window), the ground buffer alpha is
     * compensated so the eye sees the exact effective opacity up to the system limit.
     * Call on a settings change only (never per frame).
     */
    fun applyLook(newLook: LiveLook, windowAlpha: Float = 1f) {
        if (newLook == look && windowAlpha == this.windowAlpha) return
        look = newLook
        this.windowAlpha = windowAlpha
        val builtIn = newLook.isBuiltIn
        val limitPct = OverlayOpacity.limitPctFor(windowAlpha)
        val effectivePct = if (builtIn) minOf(100, limitPct) else minOf(newLook.opacityPct, limitPct)
        val bufAlpha = OverlayOpacity.bufferAlpha(effectivePct, windowAlpha)
        groundAlpha = bufAlpha
        val baseGround = if (builtIn) ContextCompat.getColor(context, R.color.overlay_box) else newLook.ground
        box.setColor((baseGround and 0x00FFFFFF) or (bufAlpha shl 24))
        timerLabel.apply {
            setTextColor(if (builtIn) ContextCompat.getColor(context, R.color.overlay_text) else newLook.digit)
            typeface = TimerTypefaces.timerTypeface(context, newLook.font)
            fontFeatureSettings = if (newLook.usesTnum) "tnum" else null
            letterSpacing = 0f
            val halo = newLook.halo
            if (halo != null) setShadowLayer(haloRadius(), 0f, 0f, halo) else setShadowLayer(0f, 0f, 0f, 0)
        }
        timerLabel.setColonTint(if (!builtIn && newLook.tintsColons) newLook.colon else null)
        timerLabel.setColonStyle(if (builtIn) TimerLabelView.ColonStyle.NONE else TimerLabelView.ColonStyle.forFace(newLook.font))
        timerLabel.setInk(TimerInk.forFace(if (builtIn) TimerInk.DEFAULT_FACE else newLook.font))
        applyPadding()
        styleReadouts()
        requestLayout()
    }

    /**
     * Lay out [count] offset readouts: beside the digits when [sides], else
     * the rail; [tagTexts] (one per readout) when the tags show, else null.
     * Configuration only; per frame call [renderOffsets].
     */
    fun configureOffsets(count: Int, sides: Boolean, tagTexts: List<String>?) {
        val n = count.coerceIn(0, MAX_READOUTS)
        val sidesNow = sides && n > 0
        if (sidesNow != this.sides) {
            this.sides = sidesNow
            removeAllViews()
            (timerLabel.parent as? LinearLayout)?.removeView(timerLabel)
            sidesRow.removeAllViews()
            if (sidesNow) {
                sidesRow.addView(readouts.leftColumn, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
                sidesRow.addView(timerLabel, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
                sidesRow.addView(readouts.rightColumn, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
                addView(sidesRow, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
            } else {
                addView(timerLabel, timerParams())
                addView(
                    readouts.rail,
                    LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
                        topMargin = railGapPx()
                    },
                )
            }
        }
        // Re-attached first after a rebuild: the cue layer draws behind the digits.
        cue?.let { if (cueOn && it.parent == null) addView(it, 0) }
        readouts.configure(n, sidesNow, tagTexts)
        readouts.rail.visibility = if (n > 0 && !sidesNow) VISIBLE else GONE
        applyTimerLayout(n)
        refreshScaledMetrics()
    }

    /**
     * Re-size the main timer based on whether offsets are visible.
     * With zero offsets the timer fills the box at [TIMER_SP_NORMAL].
     * With offsets the timer drops to [TIMER_SP_ADVANCED] - the rail sits
     * in its own LinearLayout child below the timer, so vertical separation
     * is a layout invariant rather than a margin guess. The shrink keeps
     * the overall box from growing taller than the no-advanced version
     * for one row of readouts.
     */
    private fun applyTimerLayout(count: Int) {
        if (count == offsetCount) return
        offsetCount = count
        refreshScaledMetrics()
    }

    /**
     * Apply a user-selected overlay scale (percent, clamped to
     * [SCALE_MIN_PERCENT]..[SCALE_MAX_PERCENT]). Safe to call while the
     * overlay is attached; [OverlayService] re-measures and refits the box
     * around its top-centre anchor after each scale change.
     */
    fun applyScale(percent: Int) {
        val clamped = percent.coerceIn(SCALE_MIN_PERCENT, SCALE_MAX_PERCENT)
        if (clamped == scalePercent) return
        scalePercent = clamped
        refreshScaledMetrics()
    }

    /** Re-read SP and density metrics after a live system fontScale or densityDpi change. */
    internal fun refreshMetrics() {
        refreshScaledMetrics()
        val halo = look?.halo
        if (halo != null) timerLabel.setShadowLayer(haloRadius(), 0f, 0f, halo)
    }

    /** Re-apply every scale-dependent metric for the current state. */
    private fun refreshScaledMetrics() {
        val timerSp = if (offsetCount == 0) TIMER_SP_NORMAL else TIMER_SP_ADVANCED
        timerLabel.setTextSize(TypedValue.COMPLEX_UNIT_SP, timerSp * scaleFactor)
        applyPadding()
        val timerPx = timerLabel.textSize
        (readouts.leftColumn.layoutParams as? LayoutParams)?.let {
            it.marginEnd = (timerPx * SIDES_GAP_EM).toInt()
            readouts.leftColumn.layoutParams = it
        }
        (readouts.rightColumn.layoutParams as? LayoutParams)?.let {
            it.marginStart = (timerPx * SIDES_GAP_EM).toInt()
            readouts.rightColumn.layoutParams = it
        }
        styleReadouts()
        requestLayout()
    }

    private fun styleReadouts() {
        val l = look
        val builtIn = l == null || l.isBuiltIn
        val valuePx = offsetPx()
        val offsetColor = ContextCompat.getColor(context, R.color.overlay_offset_text)
        readouts.style(
            typeface = if (builtIn) TimerTypefaces.timerTypeface(context) else TimerTypefaces.timerTypeface(context, l!!.font),
            tnum = builtIn || l!!.usesTnum,
            letterSpacing = 0f,
            ink = TimerInk.forFace(if (builtIn) TimerInk.DEFAULT_FACE else l!!.font),
            valueColor = if (builtIn) offsetColor else l!!.offset,
            tagColor = l?.tag ?: LiveLook.mix(offsetColor, ContextCompat.getColor(context, R.color.overlay_box), 62),
            valuePx = valuePx,
            tagPx = maxOf(valuePx * TAG_EM, TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, TAG_MIN_SP, resources.displayMetrics)),
            halo = l?.halo,
            haloRadiusPx = haloRadius(),
            rowGapPx = (valuePx * TimerInk.OFFSET_GAP_EM).toInt(),
        )
    }

    /**
     * Show the first [length] characters of [chars] (the timeline's reused
     * readout buffer; a real change only). Nothing is allocated, for the
     * built-in look and for colon-tinted custom looks alike: see
     * [TimerLabelView].
     */
    fun render(chars: CharArray, length: Int) {
        timerLabel.show(chars, length)
    }

    /** [render] for a one-off String. */
    fun render(timerText: String) {
        timerLabel.show(timerText)
    }

    /**
     * 1.2.x entry point: show [offsets] as the "SS" readouts with the rail
     * layout and no tags, reconfiguring when the count changes. Kept for
     * the default path. [OverlayService] configures through
     * [configureOffsets] and updates values with [renderOffsetValue].
     */
    fun renderOffsets(offsets: List<String>) {
        if (offsets.size != offsetCount || sides) configureOffsets(offsets.size, false, null)
        for (i in 0 until minOf(offsets.size, MAX_READOUTS)) readouts.setText(i, offsets[i])
    }

    /** Readout [index] shows [text] (a real change; per frame). */
    fun renderOffsetValue(index: Int, text: String) {
        readouts.setText(index, text)
    }

    /**
     * The even margin around the digits' ink (the compact rule), in px of the current digit size, plus the
     * aids' room. Every layout pass measures that again: it follows the readout's length and the offsets.
     */
    private fun applyPadding() {
        val px = timerLabel.textSize
        val x = (px * TimerInk.PAD_X_EM).roundToInt()
        val y = (px * TimerInk.PAD_Y_EM).roundToInt()
        val c = cue
        if (c != null && cueOn) {
            c.overlayScale = scaleFactor
            c.measureRoom(timerLabel)
            val room = c.room
            // Highway below digits sits between digits and the offset rail (digits -> highway -> offsets).
            val between = if (!sides && readouts.rail.visibility == VISIBLE) room.bottom else 0
            updateRailTopMargin(railGapPx() + between)
            reachOut(room, between)
            val bottomRoom = if (between > 0) 0 else room.bottom
            setPadding(
                maxOf(x + room.left, room.outL),
                maxOf(y + room.top, room.outT),
                maxOf(x, room.outR),
                maxOf(y + bottomRoom, room.outB),
            )
        } else {
            updateRailTopMargin(railGapPx())
            setPadding(x, y, x, y)
        }
    }

    private fun updateRailTopMargin(margin: Int) {
        val params = readouts.rail.layoutParams as? LayoutParams ?: return
        if (params.topMargin != margin) {
            params.topMargin = margin
            readouts.rail.layoutParams = params
        }
    }

    /** [CueView.Room.reachOut] for the digits and offsets as they are now. */
    private fun reachOut(room: CueView.Room, laneBetween: Int) {
        val free = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
        timerLabel.secondsInInk(timerLabel.paint, secondsBox)
        val content: LinearLayout = if (sides) sidesRow else readouts.rail
        content.measure(free, free)
        timerLabel.measure(free, free)
        val w: Int
        val h: Int
        val left: Float
        val top: Float
        if (sides) {
            w = content.measuredWidth
            h = content.measuredHeight
            val column = readouts.leftColumn
            left = if (column.visibility == GONE) 0f else (column.measuredWidth + (column.layoutParams as LayoutParams).marginEnd).toFloat()
            top = (h - timerLabel.measuredHeight) / 2f
        } else {
            val rail = content.visibility == VISIBLE
            w = maxOf(timerLabel.measuredWidth, if (rail) content.measuredWidth else 0)
            h = timerLabel.measuredHeight + if (rail) content.measuredHeight + railGapPx() + laneBetween else 0
            left = (w - timerLabel.measuredWidth) / 2f
            top = 0f
        }
        room.reachOut(w.toFloat(), h.toFloat(), top, left + secondsBox[0], left + secondsBox[1], timerLabel.hasCentis)
    }

    /** Gap between the digits' ink and the rail's ink. */
    private fun railGapPx(): Int = (offsetPx() * TimerInk.OFFSET_GAP_EM).roundToInt()

    private fun offsetPx(): Float =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, OFFSET_SP * scaleFactor, resources.displayMetrics)

    private fun haloRadius(): Float = 2f * scaleFactor * resources.displayMetrics.density

    companion object {
        /** Scale bounds — keep identical to the Windows slider range
         *  (`AppSettings.overlay_scale`, 50–300 %, default 100 %). */
        const val SCALE_MIN_PERCENT = 50
        const val SCALE_MAX_PERCENT = 300
        const val SCALE_DEFAULT_PERCENT = 100

        /** Readout slots (core `MAX_OFFSETS`). */
        const val MAX_READOUTS = 6

        /** Main timer text size when advanced mode is OFF. */
        private const val TIMER_SP_NORMAL = 22f

        /**
         * Main timer text size when offsets share the overlay. Sized
         * smaller than [TIMER_SP_NORMAL] so that the combined height
         * (timer + one rail row + 2 dp gap) doesn't grow taller than the
         * no-advanced box.
         */
        private const val TIMER_SP_ADVANCED = 16f

        /** Offset readout text size — small enough not to compete with
         *  the main digits but readable at arm's length. */
        private const val OFFSET_SP = 10f

        /** Desktop surface.css proportions: tag 0.62 em of the readout (at
         *  least 7 sp), column gap 0.4 em of the digits. */
        private const val TAG_EM = 0.62f
        private const val TAG_MIN_SP = 7f
        private const val SIDES_GAP_EM = 0.4f
    }
}
