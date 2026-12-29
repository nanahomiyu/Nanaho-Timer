package com.allbtimer.overlay

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.util.AttributeSet
import android.widget.TextView
import kotlin.math.ceil

/**
 * A readout of a live timer surface (the overlay and fullscreen digits and
 * their offset readouts), fed from a reused char buffer with nothing
 * allocated per frame, and boxed by its INK.
 *
 * [show] copies the frame's characters into the view's own array and hands
 * it to `TextView.setText(char[], int, int)`, the one `setText` that keeps
 * no copy (TextView wraps the array in a reused CharWrapper).
 *
 * Compact box (as little empty space around the digits as
 * possible): the view measures to the digits' ink, not to the font's line
 * box. Height = the face's digit ink ([TimerInk]: top to the tallest digit,
 * bottom to the lowest), width = the line's advance minus the digits'
 * smallest side bearings, plus the view's padding; the line is drawn here
 * with its baseline at the ink top, so every face sits centred in the same
 * even margin (the desktop `surface.css` `.ts-main` rule). [getBaseline]
 * reports that baseline, so a tag next to an offset readout still aligns.
 *
 * The line is drawn in [onDraw]: digit runs in the text colour, colons in
 * [colonColor], each run through `Canvas.drawTextRun` with the whole line as
 * shaping context and advanced by `Paint.getRunAdvance` (the calls `TextLine`
 * makes for a span-coloured line), so a tinted look builds no
 * `SpannableString` per frame; a face whose colons are tucked like the
 * desktop's ([ColonStyle]) draws them scaled, lifted and pulled in. An
 * untinted, untucked line is one run.
 */
class TimerLabelView @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
    defStyleAttr: Int = android.R.attr.textViewStyle,
) : TextView(context, attrs, defStyleAttr) {
    private val chars = CharArray(CAPACITY)
    private var length = 0
    private var colonColor = 0
    private var tinted = false
    private var colonStyle = ColonStyle.NONE
    private var ink = TimerInk.INTER
    private var secondsAccent = 0

    /** The seconds pair's accent colour (0 = none). */
    internal val secondsAccentForTest: Int get() = secondsAccent

    init {
        // A readout is always left to right (desktop and 1.2.x): the digits
        // have no strong character, so under an RTL system language the
        // paragraph took the view's direction and the self-drawn line
        // started at its right edge, outside the label.
        layoutDirection = LAYOUT_DIRECTION_LTR
        textDirection = TEXT_DIRECTION_LTR
        val initial = text
        if (!initial.isNullOrEmpty()) show(initial.toString())
    }

    /** Number of characters shown. */
    val textLength: Int get() = length

    /** Reading the displayed text for diagnostics allocates a string. */
    val shownText: String get() = String(chars, 0, length)

    /**
     * Show the first [len] characters of [src]. Call on a real change only
     * (the timeline's `render` returns true): no allocation here, and the
     * TextView keeps referencing this view's own array, never [src].
     */
    fun show(src: CharArray, len: Int) {
        val n = len.coerceIn(0, CAPACITY)
        System.arraycopy(src, 0, chars, 0, n)
        length = n
        setText(chars, 0, n)
    }

    /** [show] for a one-off String on configuration changes. */
    fun show(value: String) {
        val n = value.length.coerceAtMost(CAPACITY)
        value.toCharArray(chars, 0, 0, n)
        length = n
        setText(chars, 0, n)
    }

    /** Colons in [color], or in the text colour when null. Configuration only. */
    fun setColonTint(color: Int?) {
        val nowTinted = color != null
        if (nowTinted == tinted && (color == null || color == colonColor)) return
        tinted = nowTinted
        if (color != null) colonColor = color
        invalidate()
    }

    /** The colon geometry of the current face. Configuration only. */
    fun setColonStyle(style: ColonStyle) {
        if (style == colonStyle) return
        colonStyle = style
        requestLayout()
        invalidate()
    }

    /** The digit ink of the current face ([TimerInk.forFace]). Configuration only. */
    fun setInk(face: TimerInk.Face) {
        if (face == ink) return
        ink = face
        requestLayout()
        invalidate()
    }

    /** Digit ink above the baseline at the current size (px): rhythm aids anchor on it. */
    val inkTopPx: Float get() = ink.top * paint.textSize

    /** Digit ink above the baseline for a line drawn with [p] (px). */
    fun inkTop(p: Paint): Float = ink.top * p.textSize

    /**
     * Window Accent in its "digits" style: the seconds pair drawn again over
     * itself in [argb] (alpha 0 = off). The label draws it so a new second
     * is never shown under a stale accent copy. Called on accent steps only.
     */
    fun setSecondsAccent(argb: Int) {
        val next = if (argb ushr 24 == 0) 0 else argb
        if (next == secondsAccent) return
        secondsAccent = next
        invalidate()
    }

    /** Ink width of the shown line drawn with [p]: [contentWidth] minus the digits' side bearings. */
    fun inkWidth(p: Paint): Float = contentWidth(p) - (ink.left + ink.right) * p.textSize

    /** Ink height of a line drawn with [p] (the face's digit ink, any readout). */
    fun inkHeight(p: Paint): Float = ink.height * p.textSize

    /**
     * Width of the shown line drawn with [p] (the fullscreen fit measures a
     * copy of [getPaint] at a reference size). With untouched colons this is
     * `measureText`, as 1.2.x measured the String.
     */
    fun contentWidth(p: Paint): Float {
        if (!colonStyle.reshapes) return p.measureText(chars, 0, length)
        var w = 0f
        var start = 0
        var i = 0
        while (i <= length) {
            if (i == length || chars[i] == ':') {
                if (i > start) w += p.getRunAdvance(chars, start, i, 0, length, false, i)
                if (i < length) w += colonAdvance(p, i)
                start = i + 1
            }
            i++
        }
        return w
    }

    /** A tucked colon's advance: its scaled glyph plus the (negative) margins. */
    private fun colonAdvance(p: Paint, at: Int): Float {
        val size = p.textSize
        if (!colonStyle.reshapes) return p.getRunAdvance(chars, at, at + 1, 0, length, false, at + 1)
        p.textSize = size * colonStyle.scale
        val glyph = p.getRunAdvance(chars, at, at + 1, at, at + 1, false, at + 1)
        p.textSize = size
        return glyph + (colonStyle.marginLeftEm + colonStyle.marginRightEm) * size
    }

    /**
     * Where the seconds pair (the digits after the first colon) is drawn, in
     * this view's coordinates: `[left, right, baseline]` into [out]; false
     * when the readout has no seconds field. Rhythm aids anchor on it (the
     * desktop `.cue-*` rules measure the seconds span). Layout passes only.
     */
    fun secondsBox(out: FloatArray): Boolean {
        val first = indexOf(':', 0)
        if (first < 0 || first + 1 >= length) return false
        val second = indexOf(':', first + 1).let { if (it < 0) length else it }
        val p = paint
        val boxWidth = width - paddingLeft - paddingRight
        val x0 = paddingLeft + (boxWidth - inkWidth(p)) / 2f - ink.left * p.textSize
        out[0] = x0 + advanceTo(p, first + 1)
        out[1] = x0 + advanceTo(p, second)
        out[2] = baselineY(p)
        return true
    }

    /** The line has a pair after the seconds. */
    val hasCentis: Boolean get() = indexOf(':', indexOf(':', 0).let { if (it < 0) return false else it + 1 }) >= 0

    /** The seconds pair from the ink's left edge for a line drawn with [p] (px); the whole line without one. */
    fun secondsInInk(p: Paint, out: FloatArray) {
        val first = indexOf(':', 0)
        if (first < 0 || first + 1 >= length) {
            out[0] = 0f
            out[1] = inkWidth(p)
            return
        }
        val second = indexOf(':', first + 1).let { if (it < 0) length else it }
        out[0] = advanceTo(p, first + 1) - ink.left * p.textSize
        out[1] = advanceTo(p, second) - ink.left * p.textSize
    }

    private fun indexOf(c: Char, from: Int): Int {
        var i = from
        while (i < length) {
            if (chars[i] == c) return i
            i++
        }
        return -1
    }

    /** The drawn advance of the line up to character [end] (as [onDraw] lays it out). */
    private fun advanceTo(p: Paint, end: Int): Float {
        if (!colonStyle.reshapes) return p.getRunAdvance(chars, 0, length, 0, length, false, end)
        var w = 0f
        var start = 0
        var i = 0
        while (i < end) {
            if (chars[i] == ':') {
                if (i > start) w += p.getRunAdvance(chars, start, i, 0, length, false, i)
                w += colonAdvance(p, i)
                start = i + 1
            }
            i++
        }
        if (end > start) w += p.getRunAdvance(chars, start, end, 0, length, false, end)
        return w
    }

    /** The demo's MM:SS has tabular digits. Adding the same :SS advance accounts
     * for tucked colons too, without changing the displayed text or rounding twice. */
    internal fun previewWidthWithMs(): Int {
        if (length != 5) return measuredWidth
        val suffix = advanceTo(paint, length) - advanceTo(paint, 2)
        return ceil(inkWidth(paint) + suffix).toInt() + paddingLeft + paddingRight
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        // TextView keeps its own layout current (one line, natural width);
        // the measured box is the ink box.
        super.onMeasure(MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED), MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED))
        val p = paint
        val w = maxOf(ceil(inkWidth(p)).toInt() + paddingLeft + paddingRight, suggestedMinimumWidth)
        val h = maxOf(ceil(inkHeight(p)).toInt() + paddingTop + paddingBottom, suggestedMinimumHeight)
        setMeasuredDimension(resolveSize(w, widthMeasureSpec), resolveSize(h, heightMeasureSpec))
    }

    /** The drawn baseline: the ink top sits on the top padding (centred in a taller box). */
    override fun getBaseline(): Int = baselineY(paint, measuredHeight).toInt()

    private fun baselineY(p: Paint, totalHeight: Int = if (height > 0) height else measuredHeight): Float {
        // LinearLayout calls getBaseline during measure and before child.layout, while `height`
        // still holds the previous pass's height; getBaseline passes measuredHeight instead.
        val boxHeight = totalHeight - paddingTop - paddingBottom
        val inkH = inkHeight(p)
        val slack = if (boxHeight > inkH) (boxHeight - inkH) / 2f else 0f
        return paddingTop + slack + ink.top * p.textSize
    }

    override fun onDraw(canvas: Canvas) {
        if (length == 0) return
        drawLine(canvas)
        if (secondsAccent != 0) drawSecondsAccent(canvas)
    }

    private fun drawSecondsAccent(canvas: Canvas) {
        val first = indexOf(':', 0)
        if (first < 0 || first + 1 >= length) return
        val second = indexOf(':', first + 1).let { if (it < 0) length else it }
        val p = paint
        val saved = p.color
        p.color = secondsAccent
        val boxWidth = width - paddingLeft - paddingRight
        val x = paddingLeft + (boxWidth - inkWidth(p)) / 2f - ink.left * p.textSize + advanceTo(p, first + 1)
        canvas.drawTextRun(chars, first + 1, second - first - 1, 0, length, x, baselineY(p), false, p)
        p.color = saved
    }

    private fun drawLine(canvas: Canvas) {
        val p = paint
        p.color = currentTextColor
        p.drawableState = drawableState
        val size = p.textSize
        // The ink box centred in the view (it is the view at its measured
        // size), the line shifted left by the digits' left bearing.
        val boxWidth = width - paddingLeft - paddingRight
        var x = paddingLeft + (boxWidth - inkWidth(p)) / 2f - ink.left * size
        val baseline = baselineY(p)
        if (!tinted && !colonStyle.reshapes) {
            canvas.drawTextRun(chars, 0, length, 0, length, x, baseline, false, p)
            return
        }
        val digit = p.color
        var start = 0
        var i = 0
        while (i <= length) {
            if (i == length || chars[i] == ':') {
                if (i > start) {
                    canvas.drawTextRun(chars, start, i - start, 0, length, x, baseline, false, p)
                    x += p.getRunAdvance(chars, start, i, 0, length, false, i)
                }
                if (i < length) {
                    if (tinted) p.color = colonColor
                    if (colonStyle.reshapes) {
                        x += colonStyle.marginLeftEm * size
                        p.textSize = size * colonStyle.scale
                        val lift = colonStyle.liftEm * size
                        canvas.drawTextRun(chars, i, 1, i, 1, x, baseline - lift, false, p)
                        x += p.getRunAdvance(chars, i, i + 1, i, i + 1, false, i + 1)
                        p.textSize = size
                        x += colonStyle.marginRightEm * size
                    } else {
                        // Per-character colon (tinted path): lift by [aloneLiftEm] so the face's own
                        // colon reaches the digits' centre, same correction the shaped run gets.
                        val lift = colonStyle.aloneLiftEm * size
                        canvas.drawTextRun(chars, i, 1, 0, length, x, baseline - lift, false, p)
                        x += p.getRunAdvance(chars, i, i + 1, 0, length, false, i + 1)
                    }
                    p.color = digit
                }
                start = i + 1
            }
            i++
        }
    }

    /**
     * How a face draws its colons, in em of the digit size: the colon glyph
     * at [scale], raised by [liftEm], with [marginLeftEm] / [marginRightEm]
     * around it (negative pulls the neighbours in). [NONE] keeps the face's
     * own colon in line, as 1.2.x drew it.
     */
    data class ColonStyle(
        val scale: Float,
        val liftEm: Float,
        val marginLeftEm: Float,
        val marginRightEm: Float,
        /**
         * How far a face's own colon sits below the digits' centre, in em of the digit size: the
         * correction a tinted per-character colon needs (Inter's bundled colon is 0.108 em low,
         * `(745 - 524) / 2048` from the glyph table). The untinted single-run path leaves it
         * alone, so `reshapes` ignores this field and the built-in Inter overlay stays
         * byte-identical to 1.2.x.
         */
        val aloneLiftEm: Float = 0f,
    ) {
        val reshapes: Boolean
            get() = scale != 1f || liftEm != 0f || marginLeftEm != 0f || marginRightEm != 0f

        companion object {
            val NONE = ColonStyle(1f, 0f, 0f, 0f)

            /**
             * The desktop's colon (`ui/src/styles/surface.css` `.ts-c`: 0.9em) tucked by the monospaced faces' negative margins
             * (-0.12em each side, B612 -0.3em on the right), converted from the
             * colon's em to the digits' em. The monos draw the colon in a full
             * digit cell, so untucked `MM:SS:CC` reads as three numbers.
             */
            private val MONO = ColonStyle(0.9f, 0f, -0.108f, -0.108f)
            private val B612 = ColonStyle(0.9f, 0f, 0f, -0.27f)

            /** Inter's own colon sits `(745 - 524) / 2048` em below the digits' centre. */
            private val INTER = ColonStyle(1f, 0f, 0f, 0f, aloneLiftEm = (745f - 524f) / 2048f)

            /**
             * The colon geometry for timer face [font]: the colon centred on the digits' ink.
             * Inter keeps its own: the font raises a colon beside digits toward their centre;
             * the tinted path corrects the small residual via [aloneLiftEm].
             */
            fun forFace(font: String): ColonStyle {
                if (TimerInk.forFace(font) == TimerInk.INTER) return INTER
                val base = when (font) {
                    "b612" -> B612
                    "overpass", "jetbrains", "atkinson" -> MONO
                    else -> NONE
                }
                return base.copy(liftEm = TimerInk.forFace(font).colonLift(base.scale))
            }
        }
    }

    private companion object {
        /** Longest readout the core writes (`NanahoCore` text field). */
        const val CAPACITY = 24
    }
}
