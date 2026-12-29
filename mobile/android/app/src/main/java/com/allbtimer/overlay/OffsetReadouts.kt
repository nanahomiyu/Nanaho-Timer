package com.allbtimer.overlay

import android.content.Context
import android.graphics.Typeface
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.TextView

/**
 * The advanced-mode offset readouts of a live surface (up to
 * `MAX_OFFSETS` = 6), laid out like the desktop reference
 * (`packages/shared/src/surface/TimerSurfaceView.tsx`):
 *
 * - **below** (layout auto / below): a rail under the digits, one row of up
 *   to three readouts spread edge to edge (`space-between`), four to six in
 *   two rows of `ceil(n / 2)` columns. One or two readouts are exactly the
 *   1.2.x row: readout 1 at the leading edge, readout 2 at the trailing edge.
 * - **sides** (layout sides): two columns beside the digits, the first
 *   `ceil(n / 2)` readouts on the left (right-aligned), the rest on the right.
 *
 * With tags on (core `offset_tags_visible`) each readout carries its `+Ns`
 * tag in the body face (the seven-segment subset has no `+`).
 *
 * Every container is pinned left to right: under an RTL system language the
 * readouts keep the desktop / 1.2.x order (readout 1 on the left) instead of
 * mirroring.
 *
 * Each value is a [TimerLabelView] boxed by its ink like the main digits
 * (the desktop `.ts-o` rule), so rows and columns sit [TimerInk.OFFSET_GAP_EM]
 * apart ink to ink; a tag (body face, not trimmed) aligns on its baseline.
 * No container clips its children: an outline halo reaches past the ink.
 *
 * The views are rebuilt only by [configure] (an offsets / layout / tags
 * change); per frame the surface calls [setText] on a changed value only.
 */
class OffsetReadouts(private val context: Context) {
    /** Rail under the digits (vertical: one horizontal row per line). */
    val rail: LinearLayout = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        layoutDirection = View.LAYOUT_DIRECTION_LTR
        unclipped()
    }
    val leftColumn: LinearLayout = column(Gravity.END)
    val rightColumn: LinearLayout = column(Gravity.START)

    private val values = ArrayList<TimerLabelView>(MAX)
    private val tags = ArrayList<TextView>(MAX)
    private val cells = ArrayList<View>(MAX)
    private val spacers = ArrayList<View>(MAX)

    var count: Int = 0
        private set
    var sides: Boolean = false
        private set
    private var tagTexts: List<String>? = null

    /** Shared readout style, re-applied to every value / tag view on [style]. */
    private var typeface: Typeface? = null
    private var tnum = true
    private var letterSpacing = 0f
    private var valueColor = 0
    private var tagColor = 0
    private var valuePx = 0f
    private var tagPx = 0f
    private var halo: Int? = null
    private var haloRadiusPx = 0f
    private var rowGapPx = 0
    private var ink = TimerInk.INTER

    fun style(
        typeface: Typeface,
        tnum: Boolean,
        letterSpacing: Float,
        valueColor: Int,
        tagColor: Int,
        valuePx: Float,
        tagPx: Float,
        halo: Int?,
        haloRadiusPx: Float,
        rowGapPx: Int,
        ink: TimerInk.Face,
    ) {
        this.typeface = typeface
        this.tnum = tnum
        this.letterSpacing = letterSpacing
        this.valueColor = valueColor
        this.tagColor = tagColor
        this.valuePx = valuePx
        this.tagPx = tagPx
        this.halo = halo
        this.haloRadiusPx = haloRadiusPx
        this.rowGapPx = rowGapPx
        this.ink = ink
        values.forEach(::styleValue)
        tags.forEach(::styleTag)
        applyRowGaps()
    }

    /**
     * Rebuild for [n] readouts ([sides] columns or the rail), tags shown when
     * [tagTexts] is non-null (one per readout). Values keep their text.
     */
    fun configure(n: Int, sides: Boolean, tagTexts: List<String>?) {
        val tagsOn = tagTexts != null
        if (n == count && sides == this.sides && tagTexts == this.tagTexts) return
        count = n
        this.sides = sides
        this.tagTexts = tagTexts
        rail.removeAllViews()
        leftColumn.removeAllViews()
        rightColumn.removeAllViews()
        // Every reused view leaves its old parent: a tag still inside the
        // previous wrapper made the next tagged addView throw ("child already
        // has a parent") and took the overlay down on a live edit.
        cells.forEach { (it.parent as? ViewGroup)?.removeView(it) }
        values.forEach { (it.parent as? ViewGroup)?.removeView(it) }
        tags.forEach { (it.parent as? ViewGroup)?.removeView(it) }
        cells.clear()
        spacers.clear()
        // One value view per readout slot; the rail's 1-offset row keeps a
        // hidden second slot like 1.2.x (same row height, same box), and five
        // readouts a hidden sixth (a real, restyled cell with the tag of the one
        // above it), so the short second row keeps its columns under the first.
        val slots = if (!sides && (n == 1 || n == 5)) n + 1 else n
        while (values.size < slots) values.add(TimerLabelView(context).also { it.show("00"); styleValue(it) })
        while (tags.size < slots) tags.add(TextView(context).also(::styleTag))
        for (i in 0 until slots) {
            val value = values[i]
            val cell: View = if (tagsOn) {
                tags[i].text = tagTexts!!.getOrElse(i) { if (n == 5) tagTexts[2] else "" }
                LinearLayout(context).apply {
                    orientation = LinearLayout.HORIZONTAL
                    layoutDirection = View.LAYOUT_DIRECTION_LTR
                    isBaselineAligned = true
                    unclipped()
                    addView(tags[i], LinearLayout.LayoutParams(WRAP, WRAP).apply { marginEnd = (valuePx * 0.24f).toInt() })
                    addView(value, LinearLayout.LayoutParams(WRAP, WRAP))
                }
            } else {
                value
            }
            // Set every reused view's visibility: the 1-offset row's hidden
            // second slot is the value itself, and a later tagged wrapper
            // would otherwise keep it INVISIBLE (a tag with no value).
            val visibility = if (i < n) View.VISIBLE else View.INVISIBLE
            value.visibility = visibility
            tags[i].visibility = visibility
            cell.visibility = visibility
            cells.add(cell)
        }
        if (sides) {
            val half = (n + 1) / 2
            for (i in 0 until n) {
                (if (i < half) leftColumn else rightColumn).addView(cell(i), LinearLayout.LayoutParams(WRAP, WRAP))
            }
        } else if (n > 0) {
            val cols = if (slots <= 3) slots else (slots + 1) / 2
            val rows = (slots + cols - 1) / cols
            for (r in 0 until rows) {
                val row = LinearLayout(context).apply {
                    orientation = LinearLayout.HORIZONTAL
                    layoutDirection = View.LAYOUT_DIRECTION_LTR
                    unclipped()
                }
                for (c in 0 until cols) {
                    // A fixed minimum gap (desktop `column-gap: 0.9em`) that
                    // grows with the free width: a zero-width weighted View
                    // measures to the whole AT_MOST width in the box's first
                    // WRAP_CONTENT pass and the tagged rows got clipped.
                    if (c > 0) row.addView(View(context).also(spacers::add), LinearLayout.LayoutParams(columnGapPx(), 1, 1f))
                    row.addView(cell(r * cols + c), LinearLayout.LayoutParams(WRAP, WRAP, 0f))
                }
                rail.addView(row, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, WRAP))
            }
        }
        applyRowGaps()
    }

    /** Readout [index] shows [text] (callers pass only real changes). */
    fun setText(index: Int, text: String) {
        values[index].show(text)
    }

    private fun cell(i: Int): View = cells[i]

    /** Readout [index]'s value view. */
    internal fun valueForTest(index: Int): TimerLabelView = values[index]

    /** Readout [index]'s tag view. */
    internal fun tagForTest(index: Int): TextView = tags[index]

    private fun columnGapPx(): Int = (valuePx * COLUMN_GAP_EM).toInt()

    private fun applyRowGaps() {
        for (spacer in spacers) {
            (spacer.layoutParams as? LinearLayout.LayoutParams)?.let {
                if (it.width != columnGapPx()) {
                    it.width = columnGapPx()
                    spacer.layoutParams = it
                }
            }
        }
        for (r in 1 until rail.childCount) {
            (rail.getChildAt(r).layoutParams as? LinearLayout.LayoutParams)?.let {
                it.topMargin = rowGapPx
                rail.getChildAt(r).layoutParams = it
            }
        }
        for (col in listOf(leftColumn, rightColumn)) {
            for (r in 1 until col.childCount) {
                (col.getChildAt(r).layoutParams as? LinearLayout.LayoutParams)?.let {
                    it.topMargin = rowGapPx
                    col.getChildAt(r).layoutParams = it
                }
            }
        }
    }

    private fun styleValue(view: TimerLabelView) {
        view.setInk(ink)
        view.apply {
            this@OffsetReadouts.typeface?.let { this.typeface = it }
            fontFeatureSettings = if (tnum) "tnum" else null
            includeFontPadding = false
            letterSpacing = this@OffsetReadouts.letterSpacing
            setTextColor(valueColor)
            if (valuePx > 0f) setTextSize(TypedValue.COMPLEX_UNIT_PX, valuePx)
            val h = halo
            if (h != null) setShadowLayer(haloRadiusPx, 0f, 0f, h) else setShadowLayer(0f, 0f, 0f, 0)
        }
    }

    private fun styleTag(view: TextView) {
        view.apply {
            typeface = Typeface.DEFAULT_BOLD
            includeFontPadding = false
            letterSpacing = 0.02f
            setTextColor(tagColor)
            if (tagPx > 0f) setTextSize(TypedValue.COMPLEX_UNIT_PX, tagPx)
            val h = halo
            if (h != null) setShadowLayer(haloRadiusPx, 0f, 0f, h) else setShadowLayer(0f, 0f, 0f, 0)
        }
    }

    private fun column(gravity: Int) = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        layoutDirection = View.LAYOUT_DIRECTION_LTR
        this.gravity = gravity
        unclipped()
    }

    private fun ViewGroup.unclipped() {
        clipChildren = false
        clipToPadding = false
    }

    companion object {
        private const val MAX = 6
        private const val COLUMN_GAP_EM = 0.9f
        private const val WRAP = ViewGroup.LayoutParams.WRAP_CONTENT
    }
}
