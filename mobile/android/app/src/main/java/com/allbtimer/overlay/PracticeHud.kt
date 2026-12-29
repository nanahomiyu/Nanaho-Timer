package com.allbtimer.overlay

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.os.Build
import android.view.View
import androidx.core.view.ViewCompat
import androidx.core.view.accessibility.AccessibilityNodeInfoCompat
import kotlin.math.max

/** Strings the scene draws (resolved once per locale, never per frame). */
class PracticeHudText(
    val menu: String,
    val home: String,
    val call: String,
    val inWindow: String,
    val leader: String,
    val go: String,
    val time: String,
)

/** The two legions, fixed text in every language: the Japanese face has their letters. */
internal const val LEGION_LEFT = "バシャンドレ"
internal const val LEGION_RIGHT = "クエレブレ"

/** A CSS blur of [b] px as an Android shadow radius (Skia: sigma = 0.57735 radius + 0.5). */
internal fun shadowRadius(b: Float): Float = max(0.01f, (b / 2f - 0.5f) / 0.57735f)

/** A glow or shadow of [b] CSS px. Before API 28 a hardware canvas drops it on shapes, never on text. */
internal fun Paint.shade(b: Float, color: Int, dy: Float = 0f) {
    if (Build.VERSION.SDK_INT >= 28 || typeface != null) setShadowLayer(shadowRadius(b), 0f, dy, color)
}

/** The baseline that centres a line of this paint on [cy], as a CSS line box does. */
internal fun Paint.baseline(cy: Float): Float = cy - (ascent() + descent()) / 2f

internal fun strokePaint(width: Float = 0f, colour: Int = Color.WHITE) = Paint(Paint.ANTI_ALIAS_FLAG).apply {
    style = Paint.Style.STROKE
    strokeWidth = width
    color = colour
}

/** The dark plate of the top row, AUTO and the log. */
internal class Plate(private val geo: PracticeLayout) {
    private val ground = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = PracticeArt.PLATE }
    private val foot = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = PracticeArt.PLATE_FOOT }
    private val line = strokePaint(colour = PracticeArt.PLATE_LINE)

    fun draw(c: Canvas, x: Float, y: Float, w: Float, h: Float) {
        val corner = 2f * geo.u
        val dp = geo.dp(1f)
        c.drawRoundRect(x, y, x + w, y + h, corner, corner, ground)
        c.drawRect(x, y + h - 1.5f * dp, x + w, y + h, foot)
        line.strokeWidth = dp
        c.drawRoundRect(x + dp / 2f, y + dp / 2f, x + w - dp / 2f, y + h - dp / 2f, corner, corner, line)
    }

    fun draw(c: Canvas, p: Place) = draw(c, p.x, p.y, p.w, p.h)
}

/** The game's narrow capitals (HOME, MENU, AUTO), out of the UI face, with their soft glow. */
internal class Caps(context: Context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = UiFonts.typeface(context, bold = false)
        textAlign = Paint.Align.CENTER
        textScaleX = 0.72f
        letterSpacing = 0.03f
        color = PracticeArt.CAPS
    }

    fun draw(c: Canvas, text: String, on: Place, size: Float) {
        if (paint.textSize != size) {
            paint.textSize = size
            paint.shade(0.22f * size, PracticeArt.CAPS_GLOW)
        }
        c.drawText(text, on.cx, paint.baseline(on.cy), paint)
    }
}

/**
 * The scene's still parts, as the real battle draws them at their places: the legions' names,
 * MENU (only drawn), both scores, the pill with the round's own time, the hits ring, the emblem,
 * the streak and the last calls. Redrawn on events and once a second. What moves has a view of
 * its own, so a frame repaints only that.
 */
@SuppressLint("ViewConstructor")
class PracticeHudView(
    context: Context,
    private val scene: PracticeScene,
    private val geo: PracticeLayout,
    private val text: PracticeHudText,
) : View(context) {
    var drawAt = 0L
    /** The battle effects' level beside the time, empty when they are off. */
    var level = ""

    // Every word and count in the body face of the app's language, light as in the game; the
    // pill's time and the last calls in the number face.
    private val regular: Typeface = UiFonts.typeface(context, bold = false)
    private val plate = Plate(geo)
    private val caps = Caps(context)
    private val name = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = UiFonts.typeface(context, listOf(UiFonts.Script.LATIN, UiFonts.Script.JP), bold = false)
        color = Color.WHITE
    }
    private val word = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = regular
        fontFeatureSettings = "tnum"
        textAlign = Paint.Align.CENTER
        color = Color.WHITE
    }
    private val num = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = UiFonts.numberTypeface(context, bold = true)
        fontFeatureSettings = "tnum"
        color = Color.WHITE
    }
    private val score = Paint(word).apply { textSkewX = SKEW }
    private val count = Paint(word)
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val line = strokePaint()
    private val round = strokePaint().apply {
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }
    private val disc = Paint(Paint.ANTI_ALIAS_FLAG)
    private val haze = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        val dark = PracticeArt.STREAK_HAZE and 0xFFFFFF
        shader = RadialGradient(
            0f, 0f, 1.41421f, intArrayOf(dark or (0x75 shl 24), dark or (0x57 shl 24), dark), floatArrayOf(0.2f, 0.48f, 0.71f), Shader.TileMode.CLAMP,
        )
    }
    private val digits = Digits()

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    // Its shapes never lie over each other's words, so the entry needs no layer of its own.
    override fun hasOverlappingRendering() = false

    @androidx.annotation.VisibleForTesting
    internal fun drawContent(canvas: Canvas) = onDraw(canvas)

    override fun onDraw(canvas: Canvas) {
        val at = geo.at
        drawName(canvas, at.nameLeft, LEGION_LEFT, PracticeArt.NAME_LEFT)
        drawName(canvas, at.nameRight, LEGION_RIGHT, PracticeArt.NAME_RIGHT)
        plate.draw(canvas, at.menu)
        caps.draw(canvas, text.menu, at.menu, at.text.menu)
        drawScore(canvas, at.scoreLeft, scene.score, PracticeArt.GLOW_YOU, PracticeArt.SCORE_YOU, right = false)
        drawScore(canvas, at.scoreRight, scene.par, PracticeArt.GLOW_PAR, PracticeArt.SCORE_PAR, right = true)
        drawPill(canvas, at)
        drawLog(canvas, at)
        drawEmblem(canvas, at.emblem)
        drawRing(canvas, at)
        drawStreak(canvas, at)
    }

    private fun drawName(c: Canvas, on: Place, label: String, tint: Int) {
        val t = geo.at.text
        plate.draw(c, on)
        val k = t.nameSquare / 16f
        c.save()
        c.translate(on.x + t.namePad, on.cy - t.nameSquare / 2f)
        c.scale(k, k)
        fill.color = tint
        fill.alpha = 77
        c.drawPath(PracticeArt.NAME_BACK, fill)
        fill.alpha = 255
        line.color = tint
        line.strokeWidth = 1.6f
        line.shade(2f * geo.us / k, (tint and 0xFFFFFF) or (0x8F shl 24))
        c.drawPath(PracticeArt.NAME_CORNERS, line)
        line.clearShadowLayer()
        c.drawPath(PracticeArt.NAME_FRONT, fill)
        c.restore()
        name.textSize = t.name
        c.drawText(label, on.x + t.namePad + t.nameSquare + t.nameGap, name.baseline(on.cy), name)
    }

    /** Four soft glows in the side's colour, no outline, slanted about the line's middle. */
    private fun drawScore(c: Canvas, on: Place, points: Int, glow: Int, ink: Int, right: Boolean) {
        val us = geo.us
        val size = geo.at.text.score
        score.textSize = size
        score.textAlign = if (right) Paint.Align.RIGHT else Paint.Align.LEFT
        val y = score.baseline(on.cy)
        val x = (if (right) on.right - 4f * geo.u else on.x + 2f * geo.u) + SKEW * (y - on.cy)
        digits.clear().grouped(points)
        score.color = glow
        score.shade(5f * us, glow)
        c.drawText(digits.chars, 0, digits.len, x, y, score)
        score.shade(1.6f * us, glow)
        c.drawText(digits.chars, 0, digits.len, x, y, score)
        score.color = ink
        score.shade(2.6f * us, glow)
        c.drawText(digits.chars, 0, digits.len, x, y, score)
    }

    private fun drawPill(c: Canvas, at: PracticePlaces) {
        val on = at.pill
        val r = on.h / 2f
        val dp = geo.dp(1f)
        fill.color = PracticeArt.PILL
        c.drawRoundRect(on.x, on.y, on.right, on.bottom, r, r, fill)
        line.color = PracticeArt.PILL_LINE
        line.strokeWidth = dp
        c.drawRoundRect(on.x + dp / 2f, on.y + dp / 2f, on.right - dp / 2f, on.bottom - dp / 2f, r, r, line)
        val e = drawAt
        val left = PracticeScene.roundClockSeconds(scene.sessionMs, e, scene.finishedAt != Long.MIN_VALUE && e >= scene.finishedAt).toInt()
        digits.clear().int(left / 60).char(':').two(left % 60)
        num.textSize = at.text.pillTime
        num.letterSpacing = 0.02f
        val timeW = num.measureText(digits.chars, 0, digits.len)
        word.textSize = at.text.pillLevel
        word.textAlign = Paint.Align.LEFT
        val levelW = if (level.isEmpty()) 0f else word.measureText(level) + 0.55f * word.textSize
        val x = on.cx - (levelW + timeW) / 2f
        if (levelW > 0f) {
            word.color = PracticeArt.PILL_LEVEL
            c.drawText(level, x, word.baseline(on.cy), word)
            word.color = Color.WHITE
        }
        word.textAlign = Paint.Align.CENTER
        num.color = Color.WHITE
        c.drawText(digits.chars, 0, digits.len, x + levelW, num.baseline(on.cy), num)
        num.letterSpacing = 0f
    }

    /** The last calls under MENU, the newest first; one that does not fit is left out. */
    private fun drawLog(c: Canvas, at: PracticePlaces) {
        val n = scene.chipCount
        if (n == 0) return
        val on = at.log
        val em = max(geo.dp(11f), 14f * geo.u)
        num.textSize = em
        val label = num.measureText(TWO_DIGITS, 0, 2)
        val w = label + 2.2f * em
        val h = 1.6f * em
        val gap = geo.dp(4f)
        var fits = n
        while (fits > 1 && fits * (w + gap) - gap > on.w) fits--
        var x = on.right - fits * (w + gap) + gap
        for (i in 0 until fits) {
            val mark = scene.chipMarks[i].coerceIn(0, 3)
            plate.draw(c, x, on.cy - h / 2f, w, h)
            num.color = PracticeArt.TONE[mark]
            digits.clear().two(scene.chipLabels[i])
            c.drawText(digits.chars, 0, digits.len, x + 0.5f * em, num.baseline(on.cy), num)
            val k = em / 24f
            c.save()
            c.translate(x + 0.7f * em + label, on.cy - em / 2f)
            c.scale(k, k)
            round.color = num.color
            round.strokeWidth = 3.2f
            c.drawPath(if (mark < 2) PracticeArt.MARK_CHECK else if (mark == 2) PracticeArt.MARK_CLOSE else PracticeArt.MARK_CROSS, round)
            c.restore()
            x += w + gap
        }
    }

    /** Only drawn, as in the game: our own crest on a dark disc. */
    private fun drawEmblem(c: Canvas, on: Place) {
        val u = geo.u
        val r = on.w / 2f
        disc.color = PracticeArt.EMBLEM_GROUND
        disc.shade(4f * u, PracticeArt.DISC_SHADOW)
        c.drawCircle(on.cx, on.cy, r, disc)
        line.color = PracticeArt.EMBLEM_BEZEL
        line.strokeWidth = 4f * u
        c.drawCircle(on.cx, on.cy, r - 2f * u, line)
        line.color = PracticeArt.EMBLEM_LINE
        line.strokeWidth = u
        c.drawCircle(on.cx, on.cy, r - 4.5f * u, line)
        c.save()
        c.translate(on.x, on.y)
        c.scale(on.w / 85f, on.w / 85f)
        line.color = PracticeArt.EMBLEM_TICK
        line.strokeWidth = 1.6f
        c.drawPath(PracticeArt.EMBLEM_TICKS, line)
        c.restore()
        val k = 0.62f * on.w / 48f
        c.save()
        c.translate(on.cx - 24f * k, on.cy - 24f * k)
        c.scale(k, k)
        fill.color = PracticeArt.EMBLEM_FILL
        c.drawPath(PracticeArt.CREST, fill)
        line.color = PracticeArt.EMBLEM_INK
        line.strokeWidth = 1.4f
        c.drawPath(PracticeArt.CREST, line)
        c.drawPath(PracticeArt.CREST_LINES, line)
        c.restore()
    }

    /** Calls hit in the window, from noon, filling counterclockwise. */
    private fun drawRing(c: Canvas, at: PracticePlaces) {
        val on = at.ring
        val k = on.w / 92f
        disc.color = PracticeArt.RING_GROUND
        disc.shade(5f * geo.u, PracticeArt.DISC_SHADOW)
        c.drawCircle(on.cx, on.cy, on.w / 2f, disc)
        line.color = PracticeArt.RING_TRACK
        line.strokeWidth = 10f * k
        c.drawCircle(on.cx, on.cy, 41f * k, line)
        val part = scene.gaugeFill()
        if (part > 0f) {
            val r = 43.2f * k
            line.color = PracticeArt.RING_ARC
            line.strokeWidth = 4.8f * k
            c.drawArc(on.cx - r, on.cy - r, on.cx + r, on.cy + r, -90f, -360f * part, false, line)
        }
        val t = at.text
        val gap = 4f * geo.u
        val labelH = if (t.showRingLabel) t.ringLabel + gap else 0f
        word.textSize = t.ringCount * if (scene.closed >= 10) 0.8f else 1f
        digits.clear().int(scene.hits).char('/').int(scene.closed)
        c.drawText(digits.chars, 0, digits.len, on.cx, word.baseline(on.cy - labelH / 2f), word)
        if (t.showRingLabel) {
            ringLabelFit()
            c.drawText(text.inWindow, on.cx, word.baseline(on.cy + (t.ringCount + gap) / 2f), word)
        }
    }

    /** Sets the ring label's size, smaller where a long one (en) would touch the arc. Returns that room. */
    @androidx.annotation.VisibleForTesting
    internal fun ringLabelFit(): Float {
        val t = geo.at.text
        word.textSize = t.ringLabel
        val r = 40f * geo.at.ring.w / 92f
        val low = (t.ringCount + 4f * geo.u + 0.6f * t.ringLabel) / 2f
        val room = 2f * kotlin.math.sqrt(max(0f, r * r - low * low))
        val width = word.measureText(text.inWindow)
        if (width > room) word.textSize *= room / width
        return room
    }

    @androidx.annotation.VisibleForTesting
    internal fun ringLabelWidth(): Float = word.measureText(text.inWindow)

    /** Hits in a row: five segments, full after five, then over again. */
    private fun drawStreak(c: Canvas, at: PracticePlaces) {
        val on = at.streak
        val k = on.w / 48f
        c.save()
        c.translate(on.cx, on.cy)
        c.scale(on.w / 2f, on.w / 2f)
        c.drawCircle(0f, 0f, 1f, haze)
        c.restore()
        val r = 21.5f * k
        val lit = PracticeScene.streakLit(scene.streak)
        line.color = Color.WHITE
        for (i in 0 until 5) {
            line.alpha = 128
            line.strokeWidth = 1.4f * k
            c.drawArc(on.cx - r, on.cy - r, on.cx + r, on.cy + r, -90f + i * 72f, 57.6f, false, line)
            if (i >= lit) continue
            line.alpha = 255
            line.strokeWidth = 2.6f * k
            c.drawArc(on.cx - r, on.cy - r, on.cx + r, on.cy + r, -90f + i * 72f, 57.6f, false, line)
        }
        if (scene.streak > 0) {
            count.textSize = at.text.streak
            count.color = PracticeArt.STREAK_COUNT
            count.shade(4f * geo.us, PracticeArt.STREAK_SHADE)
            digits.clear().char('×').int(scene.streak)
            c.drawText(digits.chars, 0, digits.len, on.cx, count.baseline(on.cy), count)
            return
        }
        val s = on.w / 64f
        c.save()
        c.translate(on.cx - 16f * s, on.cy - 16f * s)
        c.scale(s, s)
        line.color = PracticeArt.STREAK_IDLE
        line.strokeWidth = 3f
        c.drawPath(PracticeArt.SWAP, line)
        c.restore()
    }

    private companion object {
        /** 12 degrees, as the figures lean in the game. */
        const val SKEW = -0.21256f
        val TWO_DIGITS = charArrayOf('8', '8')
    }
}

/** The bottom row: AUTO, the four signs and the chat line that repeats the call. Only drawn. */
@SuppressLint("ViewConstructor")
class PracticeChatView(
    context: Context,
    private val scene: PracticeScene,
    private val geo: PracticeLayout,
    private val text: PracticeHudText,
) : View(context) {
    var drawAt = 0L
    private val plate = Plate(geo)
    private val caps = Caps(context)
    private val line = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = UiFonts.typeface(context, bold = false)
        fontFeatureSettings = "tnum"
    }
    private val ink = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }
    private val shapes = arrayOf(PracticeArt.CHAT_LIST, PracticeArt.CHAT_FACE, PracticeArt.CHAT_PENCIL, PracticeArt.CHAT_BUBBLE)
    private val signs = Array(4) { Path() }
    private var strip: Bitmap? = null
    private val blit = Paint(Paint.FILTER_BITMAP_FLAG)
    private val digits = Digits(2)
    private var built: PracticePlaces? = null

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    /** The signs at their places and the strip's soft edges: once per layout. */
    private fun build(at: PracticePlaces) {
        built = at
        val m = Matrix()
        for (i in 0 until 4) {
            val on = when (i) { 0 -> at.list; 1 -> at.emote; 2 -> at.pencil; else -> at.bubble }
            m.setScale(on.w, on.h)
            m.postTranslate(on.x, on.y)
            shapes[i].transform(m, signs[i])
        }
        strip?.recycle()
        val on = at.chatStrip
        val w = on.w.toInt()
        val h = on.h.toInt()
        strip = if (w <= 0 || h <= 0) null else Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888).also { image ->
            val c = Canvas(image)
            val soft = 8f * geo.u
            val stops = { size: Float -> floatArrayOf(0f, soft / size, 1f - soft / size, 1f) }
            val solid = intArrayOf(0, Color.BLACK, Color.BLACK, 0)
            val mask = Paint()
            mask.shader = LinearGradient(0f, 0f, on.w, 0f, IntArray(4) { if (solid[it] == 0) 0 else 0x33000000 }, stops(on.w), Shader.TileMode.CLAMP)
            c.drawPaint(mask)
            mask.shader = LinearGradient(0f, 0f, 0f, on.h, solid, stops(on.h), Shader.TileMode.CLAMP)
            mask.xfermode = PorterDuffXfermode(PorterDuff.Mode.DST_IN)
            c.drawPaint(mask)
        }
    }

    @androidx.annotation.VisibleForTesting
    internal fun drawContent(canvas: Canvas) = onDraw(canvas)

    override fun onDraw(canvas: Canvas) {
        val at = geo.at
        if (built !== at) build(at)
        val us = geo.us
        strip?.let { canvas.drawBitmap(it, at.chatStrip.x, at.chatStrip.y, blit) }
        plate.draw(canvas, at.auto)
        caps.draw(canvas, "AUTO", at.auto, at.text.auto)
        for (sign in signs) {
            ink.shade(1.2f * us, PracticeArt.SHADE_WIDE, 0.8f * us)
            canvas.drawPath(sign, ink)
            ink.shade(2.5f * us, 0x59FFFFFF)
            canvas.drawPath(sign, ink)
        }
        if (scene.callLabel < 0) return
        val p = scene.said(drawAt)
        if (p <= 0f) return
        val on = at.chatText
        line.textSize = at.text.chat
        val em = line.textSize
        val y = line.baseline(on.cy) + 10f * geo.u * (1f - p)
        line.color = PracticeArt.LEADER
        // The shadow of a colour with an alpha of its own does not follow the paint's.
        line.shade(3f * us, faded(PracticeArt.SHADE, p), us)
        line.alpha = (255f * p).toInt()
        canvas.drawText(text.leader, on.x, y, line)
        var x = on.x + line.measureText(text.leader) + 0.6f * em
        canvas.drawText(":", x, y, line)
        x += line.measureText(":") + 0.6f * em
        line.color = PracticeArt.LEADER_CALL
        line.alpha = (255f * p).toInt()
        digits.clear().two(scene.callLabel)
        canvas.drawText(digits.chars, 0, digits.len, x, y, line)
    }

    private fun faded(colour: Int, p: Float) = (colour and 0xFFFFFF) or ((Color.alpha(colour) * p).toInt() shl 24)
}

/**
 * The score bar: both sides hang on the seam, so one place moves the whole bar. Its own small
 * view, since it moves for a moment after each call. [lively]: the sparks beside the seam.
 */
@SuppressLint("ViewConstructor")
class PracticeBarView(context: Context, private val scene: PracticeScene, private val geo: PracticeLayout) : View(context) {
    var drawAt = 0L
    var lively = true
    private val tube = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.BLACK }
    private val you = Paint(Paint.ANTI_ALIAS_FLAG)
    private val par = Paint(Paint.ANTI_ALIAS_FLAG)
    private val youSheen = sheen(0x6B, 0x33, 0x29, 0x57)
    private val parSheen = sheen(0x4D, 0x24, 0x1F, 0x42)
    private val glow = Paint()
    private val spark = Paint()
    private val ink = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = PracticeArt.SEAM }
    private val line = strokePaint(2.2f)
    private var built: PracticePlaces? = null

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    override fun hasOverlappingRendering() = false

    /** White, strong at the edges of a unit tall tube and clear in its middle. */
    private fun sheen(a: Int, b: Int, c: Int, d: Int) = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = LinearGradient(
            0f, 0f, 0f, 1f, IntArray(6) { (intArrayOf(a, b, 0, 0, c, d)[it] shl 24) or 0xFFFFFF },
            floatArrayOf(0f, 0.1f, 0.32f, 0.68f, 0.9f, 1f), Shader.TileMode.CLAMP,
        )
    }

    private fun build(at: PracticePlaces) {
        built = at
        val u = at.u
        val w = at.scoreBar.w
        you.shader = LinearGradient(-w, 0f, 0f, 0f, PracticeArt.BAR_YOU, floatArrayOf(0f, 1f - 130f * u / w, 1f - 60f * u / w, 1f), Shader.TileMode.CLAMP)
        par.shader = LinearGradient(0f, 0f, w, 0f, PracticeArt.BAR_PAR, floatArrayOf(0f, 16f * u / w, 85f * u / w, 1f), Shader.TileMode.CLAMP)
        glow.shader = LinearGradient(-30f * u, 0f, 30f * u, 0f, intArrayOf(0xFFFFFF, Color.WHITE, 0xFFFFFF), null, Shader.TileMode.CLAMP)
        line.shade(2f * geo.us / (0.95f * u), 0x8CFFFFFF.toInt())
    }

    @androidx.annotation.VisibleForTesting
    internal fun drawContent(canvas: Canvas) = onDraw(canvas)

    override fun onDraw(canvas: Canvas) {
        val at = geo.at
        if (built !== at) build(at)
        val on = at.scoreBar
        val u = at.u
        val r = on.h / 2f
        val seam = on.w * scene.share(drawAt)
        val left = -seam
        val right = on.w - seam
        canvas.save()
        // From here everything is measured from the seam.
        canvas.translate(on.x - x + seam, on.y - y)
        canvas.drawRoundRect(left, 0f, right, on.h, r, r, tube)
        side(canvas, left, 0f, left, right, on.h, you, youSheen)
        side(canvas, 0f, right, left, right, on.h, par, parSheen)
        val t = scene.seam(drawAt)
        canvas.save()
        canvas.clipRect(left + r / 2f, 0f, right - r / 2f, on.h)
        if (t >= 0f) {
            glow.alpha = (255f * if (t < 0.167f) t / 0.167f else (1f - t) / 0.833f).toInt()
            canvas.drawRect(-30f * u, 0f, 30f * u, on.h, glow)
        }
        if (lively) {
            // Away from the seam and out of it again: they end where they started.
            val way = 15f * u * if (t < 0f) 0f else if (t < 0.5f) 2f * t else 2f * t - 2f
            val shown = if (t < 0f) 1f else kotlin.math.abs(1f - 2f * t)
            for (i in SPARKS.indices step 4) {
                val side = if (SPARKS[i] < 0f) -1f else 1f
                spark.color = if (side < 0f) PracticeArt.SPARK_YOU else PracticeArt.SPARK_PAR
                spark.alpha = (255f * SPARKS[i + 3] * shown).toInt()
                val x = SPARKS[i] * u + way * side
                val y = SPARKS[i + 1] * on.h
                val size = SPARKS[i + 2] * u
                canvas.drawRect(x, y, x + size, y + size, spark)
            }
        }
        canvas.restore()
        canvas.translate(-9.5f * u, -8f * u)
        canvas.scale(0.95f * u, 0.95f * u)
        canvas.drawPath(PracticeArt.SEAM_MARK, ink)
        canvas.drawPath(PracticeArt.SEAM_MARK, line)
        canvas.drawPath(PracticeArt.SEAM_LINE, line)
        canvas.restore()
    }

    private fun side(c: Canvas, from: Float, to: Float, left: Float, right: Float, h: Float, colour: Paint, sheen: Paint) {
        if (to - from <= 0f) return
        val r = h / 2f
        c.save()
        c.clipRect(from, 0f, to, h)
        c.drawRoundRect(left, 0f, right, h, r, r, colour)
        c.scale(1f, h)
        c.drawRoundRect(left, 0f, right, 1f, r, 0.5f, sheen)
        c.restore()
    }

    internal companion object {
        /** What the seam's mark and its glow need around the bar, canvas units. */
        const val REACH = 14f

        /** x from the seam, y as a share of the bar, size, opacity. */
        private val SPARKS = floatArrayOf(
            -10f, 0.55f, 4f, 0.6f, -27f, 0.45f, 5f, 0.5f, -48f, 0.75f, 3.5f, 0.35f, -70f, 0.2f, 3f, 0.25f,
            7f, 0.25f, 3f, 0.8f, 21f, 0.5f, 5f, 0.6f, 43f, 0.72f, 4f, 0.5f, 66f, 0.22f, 3.5f, 0.35f,
        )
    }
}

/**
 * The battle clock. A second one in [red] lies on the white one for the last three minutes and
 * only its opacity changes, so the beat draws no text.
 */
@SuppressLint("ViewConstructor")
class PracticeClockView(context: Context, private val geo: PracticeLayout, private val red: Boolean) : View(context) {
    private val ink = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = UiFonts.typeface(context, bold = false)
        fontFeatureSettings = "tnum"
        textAlign = Paint.Align.CENTER
        letterSpacing = 0.1f
        color = if (red) PracticeArt.CLOCK_RED else Color.WHITE
    }
    private val digits = Digits(6)

    /** Whole seconds left of the battle. */
    var seconds = -1
        set(value) {
            if (field == value) return
            field = value
            invalidate()
        }

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        if (red) alpha = 0f
    }

    override fun hasOverlappingRendering() = false

    @androidx.annotation.VisibleForTesting
    internal fun drawContent(canvas: Canvas) = onDraw(canvas)

    override fun onDraw(canvas: Canvas) {
        if (seconds < 0) return
        val on = geo.at.battleClock
        val us = geo.us
        ink.textSize = geo.at.text.battleClock
        digits.clear().two(seconds / 60).char(':').two(seconds % 60)
        val cx = on.cx - x
        val y = ink.baseline(on.cy - y)
        if (!red) {
            ink.shade(6f * us, PracticeArt.SHADE_WIDE)
            canvas.drawText(digits.chars, 0, digits.len, cx, y, ink)
            ink.shade(3f * us, PracticeArt.SHADE, us)
        }
        canvas.drawText(digits.chars, 0, digits.len, cx, y, ink)
    }

    internal companion object {
        /** The shadow's reach around the clock, canvas units. */
        const val REACH = 10f
    }
}

/** HOME: the one press besides the cards. It takes its whole corner; only its plate is drawn. */
@SuppressLint("ViewConstructor")
class PracticeHomeButton(context: Context, private val geo: PracticeLayout, private val label: String) : View(context) {
    private val plate = Plate(geo)
    private val caps = Caps(context)
    private val focus = strokePaint(geo.dp(2f))
    private val down = Paint().apply { color = 0x29FFFFFF }

    init {
        contentDescription = label
        isClickable = true
        isFocusable = true
        isSoundEffectsEnabled = false
        defaultFocusHighlightEnabled = false
        ViewCompat.setAccessibilityDelegate(this, object : androidx.core.view.AccessibilityDelegateCompat() {
            override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfoCompat) {
                super.onInitializeAccessibilityNodeInfo(host, info)
                info.className = "android.widget.Button"
            }
        })
    }

    override fun hasOverlappingRendering() = false

    override fun drawableStateChanged() {
        super.drawableStateChanged()
        invalidate()
    }

    @androidx.annotation.VisibleForTesting
    internal fun drawContent(canvas: Canvas) = onDraw(canvas)

    override fun onDraw(canvas: Canvas) {
        val on = geo.at.home
        canvas.save()
        canvas.translate(-x, -y)
        plate.draw(canvas, on)
        if (isPressed) canvas.drawRect(on.x, on.y, on.right, on.bottom, down)
        caps.draw(canvas, label, on, geo.at.text.menu)
        // Inside the plate: outside it the view and the screen's edge would cut the ring.
        if (isFocused && !isInTouchMode) {
            val by = geo.dp(3f)
            canvas.drawRect(on.x + by, on.y + by, on.right - by, on.bottom - by, focus)
        }
        canvas.restore()
    }
}

/** The game's panel, for the CALL popup and the HOME box: two round corners, a lit edge, a lip, a hatched tab. */
internal class PanelLook(
    val radius: Float, val edge: Float, val glow: Float, val spread: Float, val lip: Float, val tab: Float, val tabInset: Float,
    val ground: Int, val glowColour: Int, val lipColour: Int, val shadow: Float = 0f,
) {
    /** What the picture needs around the panel. */
    val margin: Float get() = max(lip, 0.45f * shadow) + 1.5f * shadow + 2f

    private fun shape(x: Float, y: Float, w: Float, h: Float, r: Float) = Path().apply {
        addRoundRect(RectF(x, y, x + w, y + h), floatArrayOf(0f, 0f, r, r, 0f, 0f, r, r), Path.Direction.CW)
    }

    /** One picture of a [w] x [h] panel, [margin] larger on every side: the blurs are drawn once. */
    fun render(w: Float, h: Float): Bitmap {
        val m = margin
        val image = Bitmap.createBitmap((w + 2f * m).toInt() + 1, (h + 2f * m).toInt() + 1, Bitmap.Config.ARGB_8888)
        val c = Canvas(image)
        c.translate(m, m)
        val body = shape(0f, 0f, w, h, radius)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        c.save()
        c.clipOutPath(body)
        if (shadow > 0f) {
            paint.color = PracticeArt.PANEL_SHADOW
            paint.maskFilter = Glow.blur(shadow / 2f)
            c.drawPath(shape(0f, shadow * 4f / 18f, w, h, radius), paint)
            paint.maskFilter = null
        }
        paint.color = lipColour
        c.drawPath(shape(0f, lip, w, h, radius), paint)
        c.restore()
        c.save()
        c.clipPath(body)
        paint.color = ground
        c.drawPath(body, paint)
        paint.color = glowColour
        paint.maskFilter = Glow.blur(glow / 2f)
        val inner = shape(spread, spread, w - 2f * spread, h - 2f * spread, max(0f, radius - spread))
        inner.addRect(-w, -h, 2f * w, 2f * h, Path.Direction.CW)
        inner.fillType = Path.FillType.EVEN_ODD
        c.drawPath(inner, paint)
        paint.maskFilter = null
        c.restore()
        c.drawPath(shape(edge / 2f, edge / 2f, w - edge, h - edge, max(0f, radius - edge / 2f)), strokePaint(edge, PracticeArt.PANEL_EDGE))
        c.translate(tabInset, tabInset)
        val dark = 3f * tab
        val period = max(4f * tab, dark + 0.5f)
        val way = period * 0.70711f
        paint.shader = LinearGradient(
            way, way, 0f, 0f, intArrayOf(PracticeArt.TAB_DARK, PracticeArt.TAB_DARK, PracticeArt.TAB_LIGHT, PracticeArt.TAB_LIGHT),
            floatArrayOf(0f, dark / period, dark / period, 1f), Shader.TileMode.REPEAT,
        )
        paint.color = Color.BLACK
        c.drawRect(0f, 0f, 30f * tab, 8.5f * tab, paint)
        return image
    }
}

/** The centre of the stage: the CALL popup, and the countdown, Go and Time in its place. */
@SuppressLint("ViewConstructor")
class PracticeCentreView(
    context: Context,
    private val scene: PracticeScene,
    private val geo: PracticeLayout,
    private val text: PracticeHudText,
) : View(context) {
    var drawAt = 0L
    private val word = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = UiFonts.typeface(context, bold = true)
        textAlign = Paint.Align.CENTER
    }
    private val num = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = UiFonts.numberTypeface(context, bold = true)
        fontFeatureSettings = "tnum"
        textAlign = Paint.Align.CENTER
    }
    private val label = Paint(word).apply { letterSpacing = 0.18f }
    private val blit = Paint(Paint.FILTER_BITMAP_FLAG)
    private val digits = Digits(2)
    private var panel: Bitmap? = null
    private var margin = 0f
    private var panelW = 0f
    private var panelH = 0f

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    private fun build(w: Float, h: Float) {
        panelW = w
        panelH = h
        val c = h / 142f
        val dp = geo.dp(1f)
        val look = PanelLook(
            radius = 21f * c, edge = max(1.2f * dp, 2f * c), glow = 11f * c, spread = 2.5f * c, lip = max(2f * dp, 4.5f * c),
            tab = max(c, 0.47f * dp), tabInset = 2f * c,
            ground = PracticeArt.PANEL, glowColour = PracticeArt.PANEL_GLOW, lipColour = PracticeArt.PANEL_LIP, shadow = 18f * c,
        )
        margin = look.margin
        panel?.recycle()
        panel = look.render(w, h)
    }

    @androidx.annotation.VisibleForTesting
    internal fun drawContent(canvas: Canvas) = onDraw(canvas)

    override fun onDraw(canvas: Canvas) {
        val on = geo.at.call
        // Ready before the first call, not on its first frame.
        if (panelW != on.w || panelH != on.h) build(on.w, on.h)
        drawBanner(canvas, drawAt)
        drawCall(canvas, on, drawAt)
    }

    private fun drawCall(c: Canvas, on: Place, e: Long) {
        val shown = scene.callAlpha(e)
        val image = panel
        if (shown <= 0f || image == null) return
        val a = (255f * shown).toInt()
        val k = on.h / 142f
        val dy = scene.callDy(e) * on.h
        blit.alpha = a
        c.drawBitmap(image, on.x - margin, on.y - margin + dy, blit)
        label.textSize = max(geo.dp(12f), 21f * k)
        label.color = PracticeArt.CALL_LABEL
        label.alpha = a
        num.textSize = 84f * k
        num.color = Color.WHITE
        num.alpha = a
        val figures = 0.86f * num.textSize
        val top = on.cy - (label.textSize + 2f * k + figures) / 2f + dy
        c.drawText(text.call, on.cx, label.baseline(top + label.textSize / 2f), label)
        digits.clear().two(scene.callLabel)
        c.drawText(digits.chars, 0, digits.len, on.cx, num.baseline(top + label.textSize + 2f * k + figures / 2f), num)
    }

    private fun drawBanner(c: Canvas, e: Long) {
        val which = scene.banner(e)
        if (which == 0) return
        val a = scene.bannerAlpha(e)
        if (a <= 0f) return
        val s = scene.bannerScale(e)
        val w = geo.canvasW
        val h = geo.h
        // Over the CALL, so in the middle of the canvas beside a cutout too.
        val cx = geo.at.call.cx
        // Centred at 49 % of the height, sized to its text.
        val cy = h * PracticeScene.CENTRE_Y
        c.save()
        c.scale(s, s, cx, cy)
        if (which == PracticeScene.BANNER_GO || which == PracticeScene.BANNER_TIME) {
            val said = if (which == PracticeScene.BANNER_GO) text.go else text.time
            word.textSize = PracticeScene.bannerFontSize(said, w, h, geo.dp(1f))
            ink(word, a)
            c.drawText(said, cx, word.baseline(cy), word)
        } else {
            digits.clear().int(which)
            num.textSize = PracticeScene.bannerBase(w, h, geo.dp(1f))
            ink(num, a)
            c.drawText(digits.chars, 0, digits.len, cx, num.baseline(cy), num)
            num.clearShadowLayer()
        }
        c.restore()
    }

    private fun ink(paint: Paint, a: Float) {
        paint.color = PracticeArt.BANNER_INK
        paint.alpha = (255f * a).toInt()
        paint.setShadowLayer(geo.dp(14f), 0f, 0f, PracticeArt.BANNER_HALO)
    }
}
