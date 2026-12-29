package com.allbtimer.overlay

import android.annotation.SuppressLint
import android.content.Context
import android.os.Bundle
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewGroup
import androidx.core.view.AccessibilityDelegateCompat
import androidx.core.view.ViewCompat
import androidx.core.view.accessibility.AccessibilityNodeInfoCompat

/**
 * The practice timer: the production overlay surface ([OverlayHudView],
 * ink-boxed, with the user's face, look, scale and offset readouts). It shares
 * the battle overlay's place and behaviour: its
 * saved landscape position, or its default (centred horizontally, top at 0.8 %
 * of the usable height) when none is saved, as the battle overlay's own fractions
 * (the stage = the display minus the cutout, the box = the battle-fitted HUD,
 * [OverlayPlacement]), so it lands on the same pixels in battle and the other
 * way round. Its lock too: [locked], every touch passes to what is under it
 * (the cards), as `FLAG_NOT_TOUCHABLE` does in battle; unlocked, it drags past
 * the touch slop and the in-game pad nudges it ([nudge], [commitNudge]). The
 * whole fitted HUD stays inside the travel.
 */
@SuppressLint("ViewConstructor")
class PracticeTimerBox(context: Context, private val geo: PracticeLayout) : ViewGroup(context) {
    val hud = OverlayHudView(context)

    /** Called when a drag or a pad press ends with the new position (core fractions). */
    var onMoved: ((x: Int, y: Int) -> Unit)? = null

    /** Called whenever the box moves (placed, dragged, nudged): the pad follows. */
    var onPlaced: (() -> Unit)? = null
    internal var onMoveStarted: (() -> Unit)? = null

    /** A tap on the unlocked box, in the stage's place (toggles toolbar or reaches HOME under it). */
    internal var onTap: ((x: Float, y: Float) -> Unit)? = null

    /** TalkBack click action on the unlocked box: toggles the toolbar. */
    internal var onToggleToolbar: (() -> Unit)? = null

    /** The battle overlay's lock: locked, touches pass through to the cards. */
    var locked = Customization.OVERLAY_LOCKED_DEFAULT
        set(value) {
            field = value
            describe()
            ownEdgeDrags(!value)
            if (value) cancelDrag()
        }

    private var nudged = false

    private val slop = ViewConfiguration.get(context).scaledTouchSlop
    private val drag = OverlayDrag()
    private val measure = OverlayMeasure()
    private var lastScreen: PlacementScreen? = null
    private var dragging = false
    private var tapCandidate = false
    private var fraction: Pair<Int, Int>? = null

    init {
        clipChildren = false
        clipToPadding = false
        layoutDirection = LAYOUT_DIRECTION_LTR
        describe()
        hud.pivotX = 0f
        hud.pivotY = 0f
        addView(hud)
    }

    /** Locked, it cannot be dragged and does not say so; unlocked, TalkBack exposes toolbar toggle. */
    private fun describe() {
        contentDescription = context.getString(if (locked) R.string.wizard_surface_title else R.string.practice_timer_a11y)
        if (locked) {
            isClickable = false
            ViewCompat.setAccessibilityDelegate(this, null)
        } else {
            val label = context.getString(R.string.overlay_toggle_toolbar)
            isClickable = true
            ViewCompat.setAccessibilityDelegate(this, object : AccessibilityDelegateCompat() {
                override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfoCompat) {
                    super.onInitializeAccessibilityNodeInfo(host, info)
                    info.isClickable = true
                    info.addAction(
                        AccessibilityNodeInfoCompat.AccessibilityActionCompat(
                            AccessibilityNodeInfoCompat.ACTION_CLICK,
                            label,
                        ),
                    )
                }

                override fun performAccessibilityAction(host: View, action: Int, args: Bundle?): Boolean {
                    if (action == AccessibilityNodeInfoCompat.ACTION_CLICK) {
                        onToggleToolbar?.invoke()
                        return true
                    }
                    return super.performAccessibilityAction(host, action, args)
                }
            })
        }
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        // The stage gives this WRAP_CONTENT child its full bounds. Measure
        // the HUD unconstrained first: a constrained rail can clip its tags
        // before a scale is calculated. Only the visible box takes touches.
        geo.update(MeasureSpec.getSize(widthMeasureSpec).toFloat(), MeasureSpec.getSize(heightMeasureSpec).toFloat())
        val screen = geo.placementScreen()
        if (screen != lastScreen) {
            cancelDrag()
            lastScreen = screen
        }
        hud.measureNatural()
        // The overlay's own size: it may cover anything here, as it does over the game.
        val fit = measure.fit(hud, screen.areaW, screen.areaH)
        hud.scaleX = fit.scale
        hud.scaleY = fit.scale
        hud.cueView?.projectLane(fit.scale)
        setMeasuredDimension(fit.width, fit.height)
    }

    internal fun cancelDrag() {
        drag.reset()
        if (dragging) {
            dragging = false
            hud.alpha = 1f
            place(fraction)
        }
    }

    /** The stored place changed elsewhere (the notification): a drag or a held arrow goes on and stores its own. */
    fun follow(position: Pair<Int, Int>?) {
        if (position == fraction) return
        if (dragging || nudged) fraction = position else place(position)
    }

    fun place(position: Pair<Int, Int>?) {
        fraction = position
        nudged = false
        if (width == 0 || geo.w == 0f) return
        val s = geo.placementScreen()
        // Never placed: the default for the box as drawn (shrunk only when it would not fit).
        val o = if (position == null) {
            OverlayPlacement.defaultOrigin(s, width, height, OverlayPlacement.portraitTopPx(resources.displayMetrics.density))
        } else {
            OverlayPlacement.origin(position, s, width, height, 0)
        }
        x = OverlayPlacement.clampX(o.x, s, width).toFloat()
        y = OverlayPlacement.clampY(o.y, s, height).toFloat()
        rested()
        onPlaced?.invoke()
    }

    /** The pill and the subtitle make room where the box stops, never while it moves. */
    private fun rested() {
        if (geo.setTimer(Place(x, y, width.toFloat(), height.toFloat()))) (parent as? PracticeStage)?.followTimer()
    }

    /** The reach of the box's corner on each axis: the overlay's travel. */
    fun travel(): Pair<IntRange, IntRange> {
        val s = geo.placementScreen()
        return OverlayPlacement.xRange(s, width) to OverlayPlacement.yRange(s, height)
    }

    /** The in-game pad's arrows: [dx] / [dy] px, clamped; stored by [commitNudge]. */
    fun nudge(dx: Int, dy: Int) {
        if (locked || dragging) return
        if (!nudged) onMoveStarted?.invoke()
        val s = geo.placementScreen()
        x = OverlayPlacement.clampX(x.toInt() + dx, s, width).toFloat()
        y = OverlayPlacement.clampY(y.toInt() + dy, s, height).toFloat()
        nudged = true
        onPlaced?.invoke()
    }

    /** Centre horizontally on the stage (sets X anchor to 5,000; preserves Y). */
    fun centreHorizontally() {
        if (locked || dragging || width == 0) return
        nudged = false
        val s = geo.placementScreen()
        val saved = OverlayPlacement.centredFractions(fraction, y.toInt(), s)
        fraction = saved
        val o = OverlayPlacement.origin(saved, s, width, height, 0)
        x = o.x.toFloat()
        y = o.y.toFloat()
        rested()
        onMoved?.invoke(saved.first, saved.second)
        onPlaced?.invoke()
    }

    fun isCentred(): Boolean = width > 0 && x.toInt() == OverlayPlacement.centreX(geo.placementScreen(), width)

    fun isAtDefault(): Boolean = fraction == null && !nudged

    /** Stores a pad press's place once, on release (as the battle overlay's pad does). */
    fun commitNudge() {
        if (!nudged) return
        nudged = false
        store()
    }

    private fun store() {
        val (fx, fy) = OverlayPlacement.fractions(x.toInt(), y.toInt(), geo.placementScreen(), width, height)
        fraction = fx to fy
        rested()
        onMoved?.invoke(fx, fy)
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        hud.layout(0, 0, hud.measuredWidth, hud.measuredHeight)
        if (changed) ownEdgeDrags(!locked)
        if (!dragging && !nudged) place(fraction)
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        // Locked: not ours, the cards under the box take it (battle's FLAG_NOT_TOUCHABLE).
        if (locked && !dragging) return false
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                drag.begin(event, x, y)
                dragging = false
                tapCandidate = true
                return true
            }
            MotionEvent.ACTION_POINTER_DOWN -> {
                tapCandidate = false
                return true
            }
            MotionEvent.ACTION_POINTER_UP -> drag.lift(event, x, y)
            MotionEvent.ACTION_MOVE -> follow(event)
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                // The lift has a place of its own, past the last move.
                if (event.actionMasked == MotionEvent.ACTION_UP) follow(event)
                drag.reset()
                if (dragging) {
                    dragging = false
                    tapCandidate = false
                    hud.alpha = 1f
                    if (event.actionMasked == MotionEvent.ACTION_CANCEL) {
                        place(fraction)
                        return true
                    }
                    store()
                } else if (event.actionMasked == MotionEvent.ACTION_UP && tapCandidate) {
                    tapCandidate = false
                    onTap?.invoke(x + event.x, y + event.y)
                } else {
                    tapCandidate = false
                }
                return true
            }
        }
        return true
    }

    private fun follow(event: MotionEvent) {
        if (!drag.move(event)) return
        val dx = drag.dx
        val dy = drag.dy
        if (!dragging && dx * dx + dy * dy >= slop * slop) {
            dragging = true
            tapCandidate = false
            onMoveStarted?.invoke()
            hud.alpha = 0.92f
        }
        if (dragging) {
            // The overlay's reach, and never a part of this box off the travel.
            val s = geo.placementScreen()
            x = OverlayPlacement.clampX((drag.startX + dx).toInt(), s, width).toFloat()
            y = OverlayPlacement.clampY((drag.startY + dy).toInt(), s, height).toFloat()
            onPlaced?.invoke()
        }
    }
}
