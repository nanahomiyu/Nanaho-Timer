package com.allbtimer.overlay

import android.content.Context
import android.graphics.drawable.GradientDrawable
import android.util.TypedValue
import android.view.Gravity
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.content.ContextCompat

/**
 * Compact top-center HUD for Nanaho Timer. Shows the timer text only.
 *
 * Cross-platform surface contract: this view must never add phase labels,
 * progress bars, or sync badges. Anything informational belongs in the
 * setup Activity, not here.
 *
 * Geometry (April-2026 polish): the box is a solid (non-translucent)
 * rectangle. Padding around the digits was tightened to make the HUD
 * visually compact — the previous 16x8 dp left a noticeable air gap
 * around the text. New values are 8x3 dp.
 *
     * Fill (June-2026): the box is fully opaque (`overlay_box` carries the
     * `FF` alpha byte). It is a near-black neutral `#0B0E15` (a navy tint
     * `#121927` read as a translucent wash over bright in-game art rather
     * than a solid plate); near-black maximises contrast with the white
     * digits and the border was brightened so the panel edge stays crisp
     * over any background.
 *
 * Advanced-mode offset readouts: when one or two offsets are configured,
 * small "SS" readouts sit at the bottom corners. The view's root is a
 * vertical [LinearLayout] so the timer row and the offset row never
 * share Y-pixels — absolute children of a [FrameLayout] anchored at
 * BOTTOM would require the timer's `bottomMargin` to *guess* the
 * offset row's rendered height. Two stacked rows make the separation
 * a layout invariant, mirroring the Windows overlay's two-row pack.
 */
class OverlayHudView(context: Context) : LinearLayout(context) {
    private val timerLabel = TextView(context)
    private val offsetRow = LinearLayout(context)
    private val offsetLeftLabel = TextView(context)
    private val offsetRightLabel = TextView(context)
    private var offsetCount: Int = 0
    /**
     * User-selected overlay scale, mirroring the Windows 50–300 % slider
     * (`AppSettings.overlay_scale`). 100 % is the default fixed
     * geometry; text sizes AND padding scale together so the box
     * hugs the digits at every scale, matching the Windows behaviour
     * where the window box tracks the font.
     */
    private var scalePercent: Int = SCALE_DEFAULT_PERCENT

    private val scaleFactor: Float
        get() = scalePercent / 100f

    init {
        orientation = VERTICAL
        background = GradientDrawable().apply {
            // Hard rectangle — matches the Windows floating timer.
            cornerRadius = 0f
            // Solid fill (alpha = 0xFF). The palette colour already
            // includes the FF alpha byte; calling setAlpha here would be
            // a no-op but documents intent for future readers.
            setColor(ContextCompat.getColor(context, R.color.overlay_box))
            setStroke(dp(1), ContextCompat.getColor(context, R.color.overlay_border))
            alpha = 255
        }
        // Tight padding so the box hugs the digits — 8 dp horizontal
        // gives the strokes some breathing room without looking baggy,
        // 3 dp vertical keeps the rectangle short.
        setPadding(dp(8), dp(3), dp(8), dp(3))

        timerLabel.apply {
            gravity = Gravity.CENTER
            setTextColor(ContextCompat.getColor(context, R.color.overlay_text))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, TIMER_SP_NORMAL)
            typeface = TimerTypefaces.timerTypeface(context)
            fontFeatureSettings = "tnum"
            includeFontPadding = false
            letterSpacing = 0.03f
            text = "15:00:00"
        }
        addView(
            timerLabel,
            LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
                gravity = Gravity.CENTER_HORIZONTAL
            },
        )

        // Offset row sits BELOW the timer. Initially has zero height
        // (children are GONE), so the no-advanced-mode layout is
        // visually identical to the previous single-TextView setup.
        // When offsets are enabled, [renderOffsets] makes the children
        // visible and adds the row's content to the box height — but
        // never on the same Y as the timer.
        offsetRow.orientation = HORIZONTAL
        configureOffsetLabel(offsetLeftLabel)
        configureOffsetLabel(offsetRightLabel)
        offsetRow.addView(
            offsetLeftLabel,
            LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, 0f),
        )
        // Spacer between left and right readouts. weight=1 makes it
        // consume all leftover horizontal space, pinning the left
        // label to the start and the right label to the end.
        val spacer = android.view.View(context)
        offsetRow.addView(
            spacer,
            LayoutParams(0, 1, 1f),
        )
        offsetRow.addView(
            offsetRightLabel,
            LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, 0f),
        )
        addView(
            offsetRow,
            LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
                topMargin = dp(2)
            },
        )
        // Default: hide the offset row entirely. Switching to GONE
        // (vs INVISIBLE) collapses the row's height so the no-advanced
        // box doesn't reserve unused space below the timer.
        offsetRow.visibility = GONE
    }

    private fun configureOffsetLabel(label: TextView) {
        label.apply {
            setTextColor(ContextCompat.getColor(context, R.color.overlay_offset_text))
            // ~10sp is the smallest comfortably-readable digit pair
            // against the dark box; large enough to read at arm's
            // length, small enough not to compete with the main
            // readout.
            setTextSize(TypedValue.COMPLEX_UNIT_SP, OFFSET_SP)
            typeface = TimerTypefaces.timerTypeface(context)
            fontFeatureSettings = "tnum"
            includeFontPadding = false
            letterSpacing = 0.02f
            visibility = GONE
            text = "00"
        }
    }

    /**
     * Re-size the main timer based on whether offsets are visible.
     * With zero offsets the timer fills the box at [TIMER_SP_NORMAL].
     * With one or two offsets the timer drops to [TIMER_SP_ADVANCED]
     * — the offset row sits in its own LinearLayout child below the
     * timer, so vertical separation is a layout invariant rather
     * than a margin guess. The shrink keeps the overall box from
     * growing taller than the no-advanced version.
     */
    private fun applyTimerLayout(count: Int) {
        if (count == offsetCount) return
        offsetCount = count
        refreshScaledMetrics()
    }

    /**
     * Apply a user-selected overlay scale (percent, clamped to
     * [SCALE_MIN_PERCENT]..[SCALE_MAX_PERCENT]). Safe to call while the
     * overlay window is attached: the window uses WRAP_CONTENT in both
     * axes, so the requestLayout triggered by the size changes
     * re-measures the box around the rescaled content automatically.
     */
    fun applyScale(percent: Int) {
        val clamped = percent.coerceIn(SCALE_MIN_PERCENT, SCALE_MAX_PERCENT)
        if (clamped == scalePercent) return
        scalePercent = clamped
        refreshScaledMetrics()
    }

    /** Re-apply every scale-dependent metric for the current state. */
    private fun refreshScaledMetrics() {
        setPadding(scaledDp(8), scaledDp(3), scaledDp(8), scaledDp(3))
        (offsetRow.layoutParams as? LayoutParams)?.let { params ->
            params.topMargin = scaledDp(2)
            offsetRow.layoutParams = params
        }
        val timerSp = if (offsetCount == 0) TIMER_SP_NORMAL else TIMER_SP_ADVANCED
        timerLabel.setTextSize(TypedValue.COMPLEX_UNIT_SP, timerSp * scaleFactor)
        offsetLeftLabel.setTextSize(TypedValue.COMPLEX_UNIT_SP, OFFSET_SP * scaleFactor)
        offsetRightLabel.setTextSize(TypedValue.COMPLEX_UNIT_SP, OFFSET_SP * scaleFactor)
        requestLayout()
    }

    fun render(timerText: String) {
        timerLabel.text = timerText
    }

    /**
     * Update the offset readouts. Pass an empty list to hide the
     * offset row entirely (collapsing its height); one entry →
     * bottom-left only with the right slot hidden; two entries →
     * both slots visible. Surface size grows only by the offset row's
     * line height plus a 2 dp gap when offsets are enabled.
     */
    fun renderOffsets(offsets: List<String>) {
        applyTimerLayout(offsets.size.coerceAtMost(2))
        when (offsets.size) {
            0 -> {
                offsetRow.visibility = GONE
                offsetLeftLabel.visibility = GONE
                offsetRightLabel.visibility = GONE
            }
            1 -> {
                offsetRow.visibility = VISIBLE
                offsetLeftLabel.text = offsets[0]
                offsetLeftLabel.visibility = VISIBLE
                offsetRightLabel.visibility = INVISIBLE
            }
            else -> {
                offsetRow.visibility = VISIBLE
                offsetLeftLabel.text = offsets[0]
                offsetLeftLabel.visibility = VISIBLE
                offsetRightLabel.text = offsets[1]
                offsetRightLabel.visibility = VISIBLE
            }
        }
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()

    /** dp helper that also applies the user-selected overlay scale. */
    private fun scaledDp(value: Int): Int =
        (value * scaleFactor * resources.displayMetrics.density).toInt()

    companion object {
        /** Scale bounds — keep identical to the Windows slider range
         *  (`AppSettings.overlay_scale`, 50–300 %, default 100 %). */
        const val SCALE_MIN_PERCENT = 50
        const val SCALE_MAX_PERCENT = 300
        const val SCALE_DEFAULT_PERCENT = 100

        /** Main timer text size when advanced mode is OFF. */
        private const val TIMER_SP_NORMAL = 22f

        /**
         * Main timer text size when one or two offsets share the
         * overlay. Sized smaller than [TIMER_SP_NORMAL] so that the
         * combined height (timer + offset row + 2 dp gap) doesn't
         * grow taller than the no-advanced box.
         */
        private const val TIMER_SP_ADVANCED = 16f

        /** Offset readout text size — small enough not to compete with
         *  the main digits but readable at arm's length. */
        private const val OFFSET_SP = 10f
    }
}
