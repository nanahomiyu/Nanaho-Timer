package com.allbtimer.overlay

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.os.Build
import android.view.View
import kotlin.math.max

/**
 * The judgement word where the CALL stood, or beside one that is up: line 1 the
 * judgement in its tone, line 2 (judged taps) the offset, on a dark plate.
 * Its picture is laid out and drawn once per event; per frame only its
 * alpha, scale and translation change (render-node properties, no redraw).
 * It sits under the player's timer and is never shown once the round is
 * finished. Screen readers get the judgement from the activity's own
 * transparent live region (a view at alpha 0, as this one starts each
 * event, is hidden from TalkBack).
 */
class PracticeWordView(context: Context) : View(context) {
    private val density = resources.displayMetrics.density
    private val plate = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = PracticeArt.WORD_PLATE }
    private val titlePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { typeface = UiFonts.typeface(context, bold = true); textAlign = Paint.Align.CENTER }
    private val detailPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = UiFonts.typeface(context, bold = true); textAlign = Paint.Align.CENTER; color = 0xFFFFFFFF.toInt()
    }
    private val rect = RectF()
    private var title = ""
    private var detail: String? = null
    private var em = 22f
    private var room = 0f
    /** The feedback serial this picture shows. */
    var serial = -1
        private set

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        alpha = 0f
        if (Build.VERSION.SDK_INT >= 28) plate.setShadowLayer(14f * density, 0f, 4f * density, PracticeArt.WORD_SHADOW)
        locales(context)
    }

    private fun locales(context: Context) {
        val l = context.resources.configuration.locales
        titlePaint.textLocales = l
        detailPaint.textLocales = l
    }

    /** A new event: lay out the word for a [fieldW] x [fieldH] field (once per event). */
    fun show(f: PracticeScene.Feedback, fieldW: Float, fieldH: Float) {
        serial = f.serial
        title = f.title
        detail = f.detail
        room = fieldW * if (f.beside) 0.32f else 0.86f
        em = if (f.beside) (0.037f * fieldH).coerceIn(13f * density, 26f * density) else PracticeScene.wordFontSize(fieldW, fieldH, density)
        titlePaint.color = PracticeArt.JUDGE_TONE[f.tone.coerceIn(0, 5)]
        requestLayout()
        invalidate()
    }

    private val margin get() = 18f * density

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        // One line each, never wrapped: the plate fits its words and its room.
        titlePaint.textSize = em
        detailPaint.textSize = max(13f * density, 0.5f * em)
        val padX = 0.6f * em
        var textW = titlePaint.measureText(title)
        detail?.let { textW = max(textW, detailPaint.measureText(it)) }
        val maxPlate = if (room > 0f) room else Float.MAX_VALUE
        if (textW + 2f * padX > maxPlate && textW > 0f) {
            val k = (maxPlate - 2f * padX) / textW
            titlePaint.textSize *= k
            detailPaint.textSize *= k
            textW *= k
        }
        val plateW = textW + 2f * padX
        val plateH = plateHeight()
        setMeasuredDimension((plateW + 2f * margin).toInt() + 1, (plateH + 2f * margin).toInt() + 1)
    }

    private fun plateHeight(): Float {
        var h = 0.22f * em + titlePaint.textSize * 1.1f + 0.3f * em
        if (detail != null) h += 2f * density + detailPaint.textSize * 1.1f
        return h
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        pivotX = w / 2f
        pivotY = h / 2f
    }

    @androidx.annotation.VisibleForTesting
    internal fun drawContent(canvas: Canvas) = onDraw(canvas)

    override fun onDraw(canvas: Canvas) {
        if (title.isEmpty()) return
        val m = margin
        rect.set(m, m, width - m, height - m)
        val radius = 0.45f * em
        canvas.drawRoundRect(rect, radius, radius, plate)
        val cx = width / 2f
        var y = m + 0.22f * em + titlePaint.textSize * 1.1f / 2f + titlePaint.textSize * 0.36f
        canvas.drawText(title, cx, y, titlePaint)
        val d = detail ?: return
        y = m + 0.22f * em + titlePaint.textSize * 1.1f + 2f * density + detailPaint.textSize * 1.1f / 2f + detailPaint.textSize * 0.36f
        canvas.drawText(d, cx, y, detailPaint)
    }
}

/** Per frame of the practice round: the word's properties at [e] (no draw, no allocation; laid out once per event). */
internal fun applyFeedbackFrame(scene: PracticeScene, word: PracticeWordView, geo: PracticeLayout, e: Long) {
    val f = scene.feedback
    if (f.at != Long.MIN_VALUE && f.serial != word.serial) word.show(f, geo.canvasW, geo.h)
    val a = scene.wordAlpha(e)
    word.alpha = a
    if (a <= 0f) return
    val s = scene.wordScale(e)
    word.scaleX = s
    word.scaleY = s
    // The CALL's place, or beside a CALL that is up.
    val on = geo.at.call
    word.translationX = (if (f.beside) (geo.canvasX + on.x) / 2f else on.cx) - word.width / 2f
    word.translationY = on.cy - word.height / 2f + geo.dp(scene.wordDy(e))
}
