package com.allbtimer.overlay

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Shader
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.widget.FrameLayout
import androidx.core.view.ViewCompat
import androidx.core.view.accessibility.AccessibilityNodeInfoCompat
import androidx.customview.widget.ExploreByTouchHelper
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/** A line of words over the scene (the start call's subtitle, the drag hint): white on a rounded [ground], hidden. */
internal fun practicePill(context: Context, sizeSp: Float, insetDp: Float, ground: Int) = android.widget.TextView(context).apply {
    val dp = resources.displayMetrics.density
    textLocales = resources.configuration.locales
    typeface = UiFonts.typeface(context, bold = true)
    textSize = sizeSp
    setTextColor(Color.WHITE)
    gravity = android.view.Gravity.CENTER
    // The font's extra room sits above the words only, which left them low in the pill.
    includeFontPadding = false
    setPadding((insetDp * dp).toInt(), (6 * dp).toInt(), (insetDp * dp).toInt(), (6 * dp).toInt())
    background = android.graphics.drawable.GradientDrawable().apply {
        cornerRadius = insetDp * dp
        setColor(ground)
    }
    alpha = 0f
}

/** Formats small non-negative numbers into a reused CharArray (no String per frame). */
internal class Digits(capacity: Int = 16) {
    val chars = CharArray(capacity)
    var len = 0
        private set

    fun clear(): Digits { len = 0; return this }

    fun char(c: Char): Digits { if (len < chars.size) chars[len++] = c; return this }

    fun two(v: Int): Digits = char('0' + (v / 10) % 10).char('0' + v % 10)

    /** With a comma between thousands. */
    fun grouped(v: Int): Digits {
        if (v >= 1_000) grouped(v / 1_000).char(',').char('0' + v / 100 % 10).two(v % 100) else int(v)
        return this
    }

    fun int(v: Int): Digits {
        if (v < 0) { char('-'); return int(-v) }
        if (v >= 10) int(v / 10)
        return char('0' + v % 10)
    }
}

/**
 * The court ([PracticeCourt]): stage-sized pictures decoded off the main thread on each size
 * change and freed when the view detaches (practice closing). The pages have the plain court,
 * the round the darkened one ([dark]). The night window background shows until they land; the
 * shake moves the view by translation, it never repaints it.
 */
class PracticeFieldView(context: Context) : View(context) {
    private var court: PracticeCourt.Courts? = null

    /** How much of the round's darkened court lies over the plain one. */
    var dark = 0f
        set(value) {
            if (field == value) return
            field = value
            invalidate()
        }
    private var generation = 0
    private val dst = RectF()
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG)

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) = load(w, h)

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        if (court == null) load(width, height)
    }

    private fun load(w: Int, h: Int) {
        if (w <= 0 || h <= 0) return
        val mine = ++generation
        val app = context.applicationContext
        if (synchronousDecode) {
            show(mine, PracticeCourt.decode(app, w, h))
            return
        }
        Thread({
            val bitmap = PracticeCourt.decode(app, w, h)
            post { show(mine, bitmap) }
        }, "nanaho-court").apply { priority = Thread.NORM_PRIORITY - 1 }.start()
    }

    private fun show(mine: Int, bitmap: PracticeCourt.Courts?) {
        if (mine != generation || (!isAttachedToWindow && !synchronousDecode)) {
            bitmap?.recycle()
            return
        }
        court?.recycle()
        court = bitmap
        invalidate()
    }

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        generation++
        court?.recycle()
        court = null
    }

    @androidx.annotation.VisibleForTesting
    internal val courts: PracticeCourt.Courts? get() = court

    @androidx.annotation.VisibleForTesting
    internal fun drawContent(canvas: Canvas) = onDraw(canvas)

    override fun onDraw(canvas: Canvas) {
        val b = court ?: return
        // Same aspect as the view: the bitmap is the cover crop at the view's
        // size, or smaller where the court holds fewer pixels.
        dst.set(0f, 0f, width.toFloat(), height.toFloat())
        if (dark < 1f) canvas.drawBitmap(b.plain, null, dst, paint)
        if (dark <= 0f) return
        paint.alpha = (255f * dark).toInt()
        canvas.drawBitmap(b.dark, null, dst, paint)
        paint.alpha = 255
    }

    companion object {
        @androidx.annotation.VisibleForTesting
        @JvmStatic
        internal var synchronousDecode = false
    }
}

/**
 * Battle distraction from the core plan (8 ints per event: kind, start,
 * duration, x %, y %, size vmax, hue, amplitude permille). Draws only the
 * events live at [PracticeScene]'s instant; the plan already holds the
 * flash cap (at most 3 luminance peaks per second). Shake moves the field
 * view only, never the HUD.
 */
class PracticeFxView(context: Context, private val scene: PracticeScene) : View(context) {
    var plan: IntArray = IntArray(0)
        set(value) { field = value; first = 0; invalidate() }
    var drawAt = 0L
    /**
     * Effects level Real (3): flashes and bursts get a hard hot core, the
     * sharper `glowFrames` curves and (white flashes) an edge vignette over the
     * field, with the plan's own durations. Off / Light / Medium, and every level
     * under reduced motion (the soft fades), are unchanged.
     */
    var real = false

    private val sharp: Boolean get() = real && !scene.reducedMotion
    private var first = 0
    private val flash = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = RadialGradient(0f, 0f, 1f, intArrayOf(0xFFFFFFFF.toInt(), 0x99FFF6FC.toInt(), 0x00FFFFFF), floatArrayOf(0f, 0.45f, 1f), Shader.TileMode.CLAMP)
    }
    private val blooms = Array(4) { i ->
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            val c = PracticeArt.FX_HUE[i]
            shader = RadialGradient(0f, 0f, 1f, intArrayOf(c, c and 0x00FFFFFF), null, Shader.TileMode.CLAMP)
        }
    }
    // Real: white 0-12 %, the colour at 26 %, clear by 68 % (closest-side radial).
    private val hotFlash = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = RadialGradient(
            0f, 0f, 1f, intArrayOf(0xFFFFFFFF.toInt(), 0xFFFFFFFF.toInt(), 0xFFFFFFFF.toInt(), 0x00FFFFFF),
            floatArrayOf(0f, 0.12f, 0.26f, 0.68f), Shader.TileMode.CLAMP,
        )
    }
    private val hotBlooms = Array(4) { i ->
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            val c = PracticeArt.FX_HUE[i] or 0xFF000000.toInt()
            shader = RadialGradient(
                0f, 0f, 1f, intArrayOf(0xFFFFFFFF.toInt(), 0xFFFFFFFF.toInt(), c, c and 0x00FFFFFF),
                floatArrayOf(0f, 0.12f, 0.26f, 0.68f), Shader.TileMode.CLAMP,
            )
        }
    }
    // Real white flash: the field's edges light too (ellipse 75 % x 70 %, clear to 58 %).
    private val edge = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = RadialGradient(0f, 0f, 1f, intArrayOf(0x00FFFFFF, 0x00FFFFFF, 0xD9FFFFFF.toInt()), floatArrayOf(0f, 0.58f, 1f), Shader.TileMode.CLAMP)
    }

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    private fun dur(i: Int): Int {
        val kind = plan[i]; val d = plan[i + 2]
        return when {
            sharp && kind != 2 -> d
            !scene.reducedMotion -> d
            kind == 0 -> RM_FLASH_MS
            kind == 1 -> d * 8 / 5
            else -> 0
        }
    }

    /** True while an event is live at [e] (the driver keeps frames coming then). */
    fun active(e: Long): Boolean {
        advance(e)
        var i = first
        while (i < plan.size) {
            val start = plan[i + 1]
            if (start > e) return false
            if (e < start + dur(i) && plan[i] != 2) return true
            i += Practice.DISTRACTION_EVENT_LEN
        }
        return false
    }

    /** Next event start after [e], or Long.MAX_VALUE. */
    fun nextStart(e: Long): Long {
        var i = first
        while (i < plan.size) {
            val start = plan[i + 1].toLong()
            if (start > e) return start
            i += Practice.DISTRACTION_EVENT_LEN
        }
        return Long.MAX_VALUE
    }

    /** Field shake offset at [e] (px, x then y packed), 0 when still; none under reduced motion. */
    fun shakeX(e: Long, unit: Float): Float = shake(e, unit, true)
    fun shakeY(e: Long, unit: Float): Float = shake(e, unit, false)

    private fun shake(e: Long, unit: Float, x: Boolean): Float {
        if (scene.reducedMotion) return 0f
        var i = first
        while (i < plan.size) {
            val start = plan[i + 1]
            if (start > e) return 0f
            if (plan[i] == 2 && e < start + plan[i + 2]) {
                val t = (e - start).toFloat() / plan[i + 2]
                val k = (t * 4f).toInt().coerceIn(0, 3)
                return unit * if (x) SHAKE_X[k] else SHAKE_Y[k]
            }
            i += Practice.DISTRACTION_EVENT_LEN
        }
        return 0f
    }

    private fun advance(e: Long) {
        while (first < plan.size && plan[first + 1] + MAX_LIVE_MS < e) first += Practice.DISTRACTION_EVENT_LEN
    }

    @androidx.annotation.VisibleForTesting
    internal fun drawContent(canvas: Canvas) = onDraw(canvas)

    override fun onDraw(canvas: Canvas) {
        val e = drawAt
        advance(e)
        val vmax = max(width, height) / 100f
        var i = first
        while (i < plan.size) {
            val kind = plan[i]; val start = plan[i + 1]
            if (start > e) break
            val d = dur(i)
            if (d > 0 && e < start + d && kind != 2) {
                val t = (e - start).toFloat() / d
                val cx = width * plan[i + 3] / 100f
                val cy = height * plan[i + 4] / 100f
                if (sharp) {
                    drawReal(canvas, i, kind, t, cx, cy, vmax)
                } else if (kind == 0) {
                    val amp = plan[i + 7] / 1000f
                    val size = (30 + plan[i + 3] % 16) * vmax / 2f
                    val alpha: Float
                    val scale: Float
                    if (scene.reducedMotion) {
                        alpha = (if (t < 0.5f) t / 0.5f else (1f - t) / 0.5f) * amp * 0.4f
                        scale = 1f
                    } else {
                        alpha = (if (t < 0.25f) t / 0.25f else (1f - t) / 0.75f) * min(1f, amp * 2.2f)
                        scale = if (t < 0.25f) 0.8f + 0.2f * t / 0.25f else 1f + 0.12f * (t - 0.25f) / 0.75f
                    }
                    draw(canvas, flash, cx, cy, size * scale, alpha)
                } else {
                    val size = plan[i + 5] * vmax / 2f
                    val alpha = if (t < 0.35f) t / 0.35f else (1f - t) / 0.65f
                    val scale = if (t < 0.35f) 0.55f + 0.35f * t / 0.35f else 0.9f + 0.3f * (t - 0.35f) / 0.65f
                    draw(canvas, blooms[plan[i + 6].coerceIn(0, 3)], cx, cy, size * scale, alpha)
                }
            }
            i += Practice.DISTRACTION_EVENT_LEN
        }
    }

    /** One Real event at progress [t]: `glowFrames(kind, opacity, true)`, no scale. */
    private fun drawReal(canvas: Canvas, i: Int, kind: Int, t: Float, cx: Float, cy: Float, vmax: Float) {
        if (kind == 0) {
            val peak = min(1f, plan[i + 7] / 1000f * 2.2f)
            val a = if (t < 0.3f) peak * (1f - 0.7f * t / 0.3f) else peak * 0.3f * (1f - (t - 0.3f) / 0.7f)
            draw(canvas, hotFlash, cx, cy, (30 + plan[i + 3] % 16) * vmax / 2f, a)
            edge.alpha = (a.coerceIn(0f, 1f) * 255).toInt()
            val w = width.toFloat(); val h = height.toFloat()
            canvas.save()
            canvas.translate(w / 2f, h / 2f)
            canvas.scale(w * 0.75f, h * 0.7f)
            canvas.drawRect(-1f / 1.5f, -1f / 1.4f, 1f / 1.5f, 1f / 1.4f, edge)
            canvas.restore()
        } else {
            val peak = REAL_BURST_PEAK
            val a = when {
                t < 0.12f -> peak * t / 0.12f
                t < 0.45f -> peak * (1f - 0.75f * (t - 0.12f) / 0.33f)
                else -> peak * 0.25f * (1f - (t - 0.45f) / 0.55f)
            }
            draw(canvas, hotBlooms[plan[i + 6].coerceIn(0, 3)], cx, cy, plan[i + 5] * vmax / 2f, a)
        }
    }

    private fun draw(canvas: Canvas, paint: Paint, cx: Float, cy: Float, radius: Float, alpha: Float) {
        paint.alpha = (alpha.coerceIn(0f, 1f) * 255).toInt()
        canvas.save()
        canvas.translate(cx, cy)
        canvas.scale(radius, radius)
        canvas.drawCircle(0f, 0f, 1f, paint)
        canvas.restore()
    }

    companion object {
        const val RM_FLASH_MS = 600
        private const val REAL_BURST_PEAK = 0.7f
        private const val MAX_LIVE_MS = 1_400
        private val SHAKE_X = floatArrayOf(-5f, 4f, -3f, 0f)
        private val SHAKE_Y = floatArrayOf(2f, -3f, 1f, 0f)
    }
}

/**
 * The scene's stage. Every part that moves by itself has a view just large enough for it, so a
 * frame damages only that much of the screen. The timer and its pad lie over everything but the HOME box.
 */
internal class PracticeStage(context: Context, private val geo: PracticeLayout, private val row: PracticeRowView) :
    FrameLayout(context) {
    /** The start call's line; its place follows the call and the player's timer. */
    var subtitle: android.widget.TextView? = null
    var bar: PracticeBarView? = null
    var clocks: List<PracticeClockView> = emptyList()
    var home: PracticeHomeButton? = null
    /** The HOME box is up: it takes the presses instead of the cards. */
    var asking = false

    override fun dispatchTouchEvent(event: MotionEvent): Boolean = when {
        // Pressed before the round stood still, delivered after: still a tap on the card.
        !row.enabledForInput && row.press(event, 0f) -> true
        else -> (row.enabledForInput || asking) && super.dispatchTouchEvent(event)
    }

    /** The insets or the timer's resting place changed what stands where. */
    fun followTimer() {
        for (i in 0 until childCount) getChildAt(i).invalidate()
        placeSubtitle()
    }

    private fun placeSubtitle() {
        val line = subtitle ?: return
        val on = geo.at.subtitle
        line.x = on.cx - line.width / 2f
        line.y = on.cy - line.height / 2f
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        super.onLayout(changed, left, top, right, bottom)
        placeSubtitle()
    }

    private fun seat(view: View?, on: Place, reach: Float) {
        (view?.layoutParams as? LayoutParams)?.apply {
            leftMargin = floor(on.x - reach).toInt()
            topMargin = floor(on.y - reach).toInt()
            width = (on.w + 2f * reach).toInt() + 2
            height = (on.h + 2f * reach).toInt() + 2
        }
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        geo.update(MeasureSpec.getSize(widthMeasureSpec).toFloat(), MeasureSpec.getSize(heightMeasureSpec).toFloat())
        val at = geo.at
        // The hand's band: a burst at its widest, and the new card rising from below.
        val reach = max(geo.d * 0.85f, 2.4f * (geo.d / 2f - geo.dp(1.5f) + geo.dp(10f)))
        val top = floor(geo.cardCy - reach - 1f).toInt().coerceAtLeast(0)
        val bottom = min(geo.h, geo.cardCy + geo.pitch * PracticeHandMotion.ENTRY_PITCHES + reach + 1f)
        (row.layoutParams as LayoutParams).apply {
            topMargin = top
            height = (bottom.toInt() - top).coerceAtLeast(0)
        }
        seat(bar, at.scoreBar, PracticeBarView.REACH * geo.u)
        for (clock in clocks) seat(clock, at.battleClock, PracticeClockView.REACH * geo.us)
        seat(home, at.homeTouch, 0f)
        subtitle?.apply {
            maxWidth = at.subtitle.w.toInt().coerceAtLeast(1)
            val size = max(geo.dp(12f), 17f * geo.u)
            if (textSize != size) {
                setTextSize(android.util.TypedValue.COMPLEX_UNIT_PX, size)
                setPadding(size.toInt(), (0.35f * size).toInt(), size.toInt(), (0.35f * size).toInt())
            }
        }
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
    }
}

/**
 * The five memoria cards: stationary hit targets, moving faces, their rings, the cooldown and
 * the ring burst from the tapped card (with the Perfect glint). Takes touches on the discs only,
 * reporting each press with its input event's own instant ([onCardDown]: uptime ns; false: refused).
 */
@SuppressLint("ViewConstructor")
class PracticeRowView(
    context: Context,
    private val scene: PracticeScene,
    private val geo: PracticeLayout,
) : View(context) {
    var drawAt = 0L
    var onCardDown: ((slot: Int, eventUptimeNs: Long) -> Boolean)? = null
    var enabledForInput = false
        set(value) {
            if (field == value) return
            field = value
            cardNodes.invalidateRoot()
        }

    private val elements = IntArray(20) { Practice.cardElement(it).coerceIn(0, 2) }
    /** The web's gem cards, rendered once per diameter ([PracticeCardArt]). */
    private val art = PracticeCardArt(context.resources.displayMetrics.density)
    // Burst: the rings' stroke, a hit's 10 dp glow (a prebuilt radial annulus per element, scaled
    // with the ring like the web's transform, never a per-frame blur) and the Perfect glint.
    private val burst = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }
    private val burstGlow = Array(3) { Paint(Paint.ANTI_ALIAS_FLAG) }
    /** The glow's reach beyond the ring, as a share of the ring's radius (built per size). */
    private var glowReach = 0.3f
    private val glint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = RadialGradient(
            0f, 0f, 1f,
            intArrayOf(0xFFFFFFFF.toInt(), 0xFFFFFFFF.toInt(), 0xB0FFFBE8.toInt(), 0x00FFFBE8),
            floatArrayOf(0f, 0.3f, 0.55f, 1f),
            Shader.TileMode.CLAMP,
        )
    }
    private val focus = strokePaint(geo.dp(3f))

    // Screen readers: one virtual node per card in row order (element, ring,
    // whole-row rest), activating one taps that card. Nodes are built only
    // when a service asks; the per-frame draw never touches them.
    private val cardNodes = CardNodes()

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_YES
        ViewCompat.setAccessibilityDelegate(this, cardNodes)
        isFocusable = true
        defaultFocusHighlightEnabled = false
    }

    private var cardDiameter = 0f

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        // Insets can change without changing the diameter or the window size.
        if (cardDiameter != geo.d) resizeCards() else cardNodes.invalidateRoot()
    }

    private fun resizeCards() {
        cardDiameter = geo.d
        art.resize(cardDiameter)
        cardNodes.invalidateRoot()
        val ringR = geo.d / 2f - geo.dp(1.5f)
        if (ringR > 0f) {
            glowReach = geo.dp(10f) / ringR
            val outer = 1f + glowReach
            for (el in 0..2) {
                val c = PracticeArt.BURST[el]
                val clear = c and 0x00FFFFFF
                burstGlow[el].shader = RadialGradient(
                    0f, 0f, 1f,
                    intArrayOf(clear, (c and 0x00FFFFFF) or 0x99000000.toInt(), clear),
                    floatArrayOf(((1f - glowReach) / outer).coerceAtLeast(0f), 1f / outer, 1f),
                    Shader.TileMode.CLAMP,
                )
            }
        }
    }

    /** The hand changed (a new round, a card used, input on / off): re-read the card nodes. Scene events only. */
    fun cardsChanged() = cardNodes.invalidateRoot()

    override fun dispatchHoverEvent(event: MotionEvent): Boolean =
        cardNodes.dispatchHoverEvent(event) || super.dispatchHoverEvent(event)

    // A hardware keyboard walks the cards one by one and presses with Enter.
    override fun dispatchKeyEvent(event: KeyEvent): Boolean = cardNodes.dispatchKeyEvent(event) || super.dispatchKeyEvent(event)

    override fun onFocusChanged(gainFocus: Boolean, direction: Int, previouslyFocusedRect: Rect?) {
        super.onFocusChanged(gainFocus, direction, previouslyFocusedRect)
        cardNodes.onFocusChanged(gainFocus, direction, previouslyFocusedRect)
        invalidate()
    }

    /** The cards a screen reader visits, in order (slots, left to right). */
    @androidx.annotation.VisibleForTesting
    internal fun cardFocusOrder(): IntArray {
        val ids = ArrayList<Int>(Practice.HAND_SIZE)
        cardNodes.visible(ids)
        return ids.toIntArray()
    }

    private fun cardDescription(slot: Int): String {
        val card = scene.cardAt(slot) ?: return ""
        val res = context.resources
        val element = res.getString(
            when (elements[card.kind.coerceIn(0, 19)]) {
                0 -> R.string.practice_element_fire
                1 -> R.string.practice_element_wind
                else -> R.string.practice_element_water
            },
        )
        var text = res.getString(R.string.practice_card_a11y, slot + 1, Practice.HAND_SIZE, element)
        if (card.ringed) text = res.getString(R.string.practice_card_ringed, text)
        if (scene.resting(drawAt)) text = res.getString(R.string.practice_card_resting, text)
        return text
    }

    private inner class CardNodes : ExploreByTouchHelper(this@PracticeRowView) {
        private val box = Rect()

        fun visible(out: MutableList<Int>) = getVisibleVirtualViews(out)

        override fun getVirtualViewAt(x: Float, y: Float): Int {
            val slot = geo.slotAt(x, y + top)
            return if (slot >= 0 && scene.cardAt(slot) != null) slot else INVALID_ID
        }

        override fun getVisibleVirtualViews(virtualViewIds: MutableList<Int>) {
            for (slot in 0 until Practice.HAND_SIZE) if (scene.cardAt(slot) != null) virtualViewIds.add(slot)
        }

        override fun onPopulateNodeForVirtualView(virtualViewId: Int, node: AccessibilityNodeInfoCompat) {
            val reach = geo.d * 0.6f
            val cx = geo.cardCx(virtualViewId.toFloat())
            box.set((cx - reach).toInt(), (geo.cardCy - reach).toInt(), (cx + reach).toInt(), (geo.cardCy + reach).toInt())
            box.offset(0, -top)
            if (box.isEmpty) box.set(0, 0, 1, 1)
            @Suppress("DEPRECATION")
            node.setBoundsInParent(box)
            node.contentDescription = cardDescription(virtualViewId)
            node.hintText = context.getString(R.string.practice_cards_a11y)
            if (enabledForInput) {
                node.isClickable = true
                node.addAction(AccessibilityNodeInfoCompat.AccessibilityActionCompat.ACTION_CLICK)
            }
        }

        override fun onVirtualViewKeyboardFocusChanged(virtualViewId: Int, hasFocus: Boolean) = invalidate()

        override fun onPerformActionForVirtualView(virtualViewId: Int, action: Int, arguments: Bundle?): Boolean {
            if (action != AccessibilityNodeInfoCompat.ACTION_CLICK || !enabledForInput || scene.cardAt(virtualViewId) == null) return false
            // The activation's own instant on the input clock (MotionEvent's base).
            return onCardDown?.invoke(virtualViewId, SystemClock.uptimeMillis() * 1_000_000L) == true
        }
    }

    @androidx.annotation.VisibleForTesting
    internal fun drawContent(canvas: Canvas) = onDraw(canvas)

    override fun onDraw(canvas: Canvas) {
        val e = drawAt
        val g = geo
        canvas.save()
        canvas.translate(0f, -top.toFloat())
        val hand = scene.handMotion
        val frame = hand.frameAt(e.toDouble())
        // Even the Perfect glint stays behind the face and its element badge.
        drawBurst(canvas, e)
        // The draw passes behind the right neighbour. Clip it to the actual
        // court, not the inset HUD margin, and leave the seated glows alone.
        val last = Practice.HAND_SIZE - 1
        val rise = frame.dy(last)
        if (rise > 0f) {
            val draw = frame.card(last)
            if (draw != null) {
                canvas.save()
                canvas.clipRect(0f, 0f, g.w, g.h)
                art.draw(
                    canvas, draw.kind, g.cardCx(last.toFloat()), g.cardCy + g.pitch * rise,
                    1f, scene.enter(e, 60L * (last + 1)), lit(draw), frame.openFraction,
                )
                canvas.restore()
            }
        }
        val seated = if (rise > 0f) last else Practice.HAND_SIZE
        for (slot in 0 until seated) {
            val card = frame.card(slot) ?: continue
            art.draw(
                canvas, card.kind, g.cardCx(slot + frame.dx(slot)), g.cardCy,
                1f, scene.enter(e, 60L * (slot + 1)), lit(card), frame.openFraction,
            )
        }
        val used = frame.used
        if (used != null) {
            art.draw(
                canvas, used.kind, g.cardCx(hand.tappedSlot.toFloat()), g.cardCy,
                frame.scale, frame.usedAlpha, lit(used), -1f,
                flash = frame.flash, halo = frame.halo, haloScale = frame.haloScale,
            )
        }
        val at = cardNodes.keyboardFocusedVirtualViewId
        if (at >= 0 && isFocused && !isInTouchMode) canvas.drawCircle(g.cardCx(at.toFloat()), g.cardCy, g.d / 2f + g.dp(6.5f), focus)
        canvas.restore()
    }

    /** A card that counts more wears its element's light, steady. */
    private fun lit(card: PracticeHandMotion.Card) = if (card.ringed) 1f else 0f

    private fun alpha(p: Paint, a: Float, base: Int = 255) {
        p.alpha = (base * a).toInt().coerceIn(0, 255)
    }

    /** The ring burst from the tapped card: two glowing rings on a hit, one plain on a miss, plus the Perfect glint. */
    private fun drawBurst(canvas: Canvas, e: Long) {
        val f = scene.feedback
        if (scene.feedbackAge(e) < 0L || f.element < 0) return
        val g = geo
        val cx = g.cardCx(f.slot.toFloat())
        val cy = g.cardCy
        val rad = g.d / 2f
        val hit = f.tone < 3
        val colour = if (hit) PracticeArt.BURST[f.element.coerceIn(0, 2)] else PracticeArt.JUDGE_TONE[3]
        val ga = scene.glintAlpha(e)
        if (ga > 0f) {
            val r = rad * scene.glintScale(e)
            canvas.save(); canvas.translate(cx, cy); canvas.scale(r, r)
            alpha(glint, ga); canvas.drawCircle(0f, 0f, 1f, glint)
            canvas.restore()
        }
        for (ring in 0..1) {
            val a = scene.burstAlpha(ring, e)
            if (a <= 0f) continue
            val sc = scene.burstScale(ring, e)
            val r = (rad - g.dp(1.5f)) * sc
            if (hit) {
                val glow = burstGlow[f.element.coerceIn(0, 2)]
                val outer = r * (1f + glowReach)
                canvas.save(); canvas.translate(cx, cy); canvas.scale(outer, outer)
                alpha(glow, a); canvas.drawCircle(0f, 0f, 1f, glow)
                canvas.restore()
            }
            burst.color = colour
            // The ring scales as one shape (a CSS transform), so its stroke scales with it.
            burst.strokeWidth = g.dp(if (hit && ring == 0) 3f else 2f) * sc
            alpha(burst, a)
            canvas.drawCircle(cx, cy, r, burst)
        }
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        val action = event.actionMasked
        if (action != MotionEvent.ACTION_DOWN && action != MotionEvent.ACTION_POINTER_DOWN) {
            return action != MotionEvent.ACTION_DOWN && enabledForInput && geo.slotAt(event.x, event.y + top) >= 0
        }
        if (!enabledForInput) return false
        val i = event.actionIndex
        if (geo.slotAt(event.getX(i), event.getY(i) + top) < 0) return action == MotionEvent.ACTION_POINTER_DOWN
        press(event, top.toFloat())
        return true
    }

    /** A finger going down on a card, [dy] below the stage's top: whether the round took it. */
    fun press(event: MotionEvent, dy: Float): Boolean {
        val action = event.actionMasked
        if (action != MotionEvent.ACTION_DOWN && action != MotionEvent.ACTION_POINTER_DOWN) return false
        val i = event.actionIndex
        val slot = geo.slotAt(event.getX(i), event.getY(i) + dy)
        if (slot < 0) return false
        val ns = if (Build.VERSION.SDK_INT >= 34) event.eventTimeNanos else event.eventTime * 1_000_000L
        return onCardDown?.invoke(slot, ns) == true
    }

}

/**
 * The early / late bar just above the hand: +-250 ms, the window shaded, a white middle, one
 * mark per judged tap in its tone, held and then fading in ten steps over 6 s.
 */
@SuppressLint("ViewConstructor")
class PracticeHitBarView(context: Context, private val geo: PracticeLayout) : View(context) {
    private val early = context.getString(R.string.practice_hist_early)
    private val late = context.getString(R.string.practice_hist_late)
    private val label = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = UiFonts.typeface(context, bold = true)
        textLocales = resources.configuration.locales
    }
    var windowMs = 100L
    var drawAt = 0L
    private val offsets = LongArray(MARKS)
    private val markAt = LongArray(MARKS) { Long.MIN_VALUE }
    private val tones = IntArray(MARKS)
    private var next = 0
    private val ground = unit(intArrayOf(0x061128, GROUND, GROUND, 0x061128), floatArrayOf(0f, 0.08f, 0.92f, 1f))
    private val track = unit(intArrayOf(0x7368CDFF, 0x2BFFFFFF, 0x73FF89BB), null)
    private val win = Paint().apply { color = 0x8A50CFFF.toInt() }
    private val ink = Paint(Paint.ANTI_ALIAS_FLAG)

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    /** A gradient across a box of width 1. */
    private fun unit(colors: IntArray, stops: FloatArray?) = Paint().apply {
        shader = LinearGradient(0f, 0f, 1f, 0f, colors, stops, Shader.TileMode.CLAMP)
    }

    fun add(offsetMs: Long, color: Int, at: Long) {
        offsets[next] = offsetMs
        markAt[next] = at
        tones[next] = color
        next = (next + 1) % MARKS
        invalidate()
    }

    fun clear() {
        markAt.fill(Long.MIN_VALUE)
        invalidate()
    }

    /** Next instant a mark changes its step (the driver redraws then), or Long.MAX_VALUE. */
    fun nextChange(e: Long): Long {
        var n = Long.MAX_VALUE
        for (at in markAt) {
            if (at == Long.MIN_VALUE || e - at >= FADE_MS) continue
            val step = Math.floorDiv(e - at - HOLD_MS, STEP_MS)
            n = min(n, at + HOLD_MS + (max(-1L, step) + 1) * STEP_MS)
        }
        return n
    }

    @androidx.annotation.VisibleForTesting
    internal fun drawContent(canvas: Canvas) = onDraw(canvas)

    private fun strip(canvas: Canvas, x: Float, y: Float, w: Float, h: Float, paint: Paint) {
        canvas.save()
        canvas.translate(x, y)
        canvas.scale(w, 1f)
        canvas.drawRect(0f, 0f, 1f, h, paint)
        canvas.restore()
    }

    override fun onDraw(canvas: Canvas) {
        val on = geo.at.timingBar
        val dp = geo.dp(1f)
        strip(canvas, on.x, on.y, on.w, on.h, ground)
        label.textSize = geo.at.text.timing
        val em = label.textSize
        val base = label.baseline(on.cy)
        val x0 = on.x + 1.8f * em + label.measureText(early)
        val lateX = on.right - em - label.measureText(late)
        val x1 = lateX - 0.8f * em
        label.color = PracticeArt.EARLY
        canvas.drawText(early, on.x + em, base, label)
        label.color = PracticeArt.LATE
        canvas.drawText(late, lateX, base, label)
        val w = x1 - x0
        val mid = (x0 + x1) / 2f
        val half = 0.15f * on.h
        strip(canvas, x0, on.cy - half, w, 2f * half, track)
        val open = w * (windowMs / 500f).coerceAtMost(1f) / 2f
        canvas.drawRect(mid - open, on.cy - half, mid + open, on.cy + half, win)
        val top = on.cy - half - 3f * dp
        val bottom = on.cy + half + 3f * dp
        ink.color = Color.WHITE
        canvas.drawRect(mid - dp, top, mid + dp, bottom, ink)
        // Oldest first, so a new tap at the same offset stays bright.
        for (j in 0 until MARKS) {
            val i = (next + j) % MARKS
            val at = markAt[i]
            if (at == Long.MIN_VALUE) continue
            val age = drawAt - at
            if (age < 0 || age >= FADE_MS) continue
            val step = if (age < HOLD_MS) 0L else (age - HOLD_MS) / STEP_MS + 1
            val alpha = (255 * (1f - step / 10f)).toInt().coerceIn(0, 255)
            val x = x0 + w * (0.5f + offsets[i] / 500f).coerceIn(0.01f, 0.99f)
            val last = j == MARKS - 1
            ink.color = EDGE
            ink.alpha = alpha
            if (last) diamond(canvas, x, top + 4f * dp, 4f * dp)
            canvas.drawRoundRect(x - 2.5f * dp, top - dp, x + 2.5f * dp, bottom + dp, 3f * dp, 3f * dp, ink)
            ink.color = tones[i]
            ink.alpha = alpha
            canvas.drawRoundRect(x - 1.5f * dp, top, x + 1.5f * dp, bottom, 2f * dp, 2f * dp, ink)
            if (last) diamond(canvas, x, top + 4f * dp, 3f * dp)
        }
    }

    private fun diamond(canvas: Canvas, x: Float, y: Float, half: Float) {
        canvas.save()
        canvas.rotate(45f, x, y)
        canvas.drawRect(x - half, y - half, x + half, y + half, ink)
        canvas.restore()
    }

    companion object {
        private const val MARKS = 8
        private const val FADE_MS = 6_000L
        private const val HOLD_MS = 2_100L
        private const val STEP_MS = 390L
        private const val GROUND = 0x9E061128.toInt()
        private const val EDGE = 0xFF0A1224.toInt()
    }
}
