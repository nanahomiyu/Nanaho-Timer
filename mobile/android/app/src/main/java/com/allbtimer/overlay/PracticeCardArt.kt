package com.allbtimer.overlay

import android.graphics.Bitmap
import android.graphics.BlurMaskFilter
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * The memoria card face, the web's (`ui/src/app/practice/cards.css`): a glass disc in its
 * element's colour, a white stroke sigil, a white rim and a sharp square badge on its corner;
 * its element's light around a card that counts more; the cooldown and the light of a press
 * under the rim and the badge, so both stay bright. One unit `s` is a 96th of the diameter.
 *
 * Every static part is rendered once per card diameter into a bitmap, so nothing is allocated
 * or blurred per frame. The CSS blurs are drawn as radial gradients sampled from the Gaussian
 * profile ([Glow]), the same rule on Apple (`PracticeSprites`).
 */
class PracticeCardArt(private val density: Float) {
    /** Card diameter in px (`--d`). */
    var d = 0f
        private set
    private var s = 0f
    private val body = arrayOfNulls<Bitmap>(3)
    private val sigils = arrayOfNulls<Bitmap>(PracticeArt.SIGIL_DATA.size)
    private val rings = arrayOfNulls<Bitmap>(3)
    private val halos = arrayOfNulls<Bitmap>(1)
    /** Over every light. The lights and the rest shadow stop inside the rim, so it is the body's. */
    private val badges = arrayOfNulls<Bitmap>(3)
    private var bodyHalf = 0f
    private var sigilHalf = 0f
    private var ringHalf = 0f
    private var haloHalf = 0f
    private var badgeHalf = 0f
    private val blit = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val rest = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = PracticeArt.REST }
    private val dst = RectF()
    private val oval = RectF()
    // radial-gradient(#fff 20%, #f3e6ff 90%), to the box's corner.
    private val wash = fill(
        RadialGradient(0f, 0f, SQRT2, intArrayOf(Color.WHITE, 0xFFF3E6FF.toInt()), floatArrayOf(0.2f, 0.9f), Shader.TileMode.CLAMP),
    )

    private fun px(v: Float) = v * density

    /** Builds the bitmaps for diameter [dPx] (a size change only). */
    fun resize(dPx: Float) {
        if (dPx == d || dPx <= 0f) return
        release()
        d = dPx
        s = d / 96f
        bodyHalf = ceil(48f * s + 9f * s + 1f)
        sigilHalf = ceil(0.28f * d + 2f * s + 1f)
        ringHalf = ceil(0.56f * d + 18f * s + 1f)
        haloHalf = ceil(66f * s + 1f)
        badgeHalf = ceil(0.1952f * SQRT2 * d + 4.5f * s + 1f)
        for (i in sigils.indices) sigils[i] = render(sigilHalf) { drawSigil(it, i) }
        halos[0] = render(haloHalf, ::drawHalo)
        for (el in 0..2) {
            body[el] = render(bodyHalf) { drawBody(it, el) }
            rings[el] = render(ringHalf) { drawRing(it, el) }
            badges[el] = render(badgeHalf) { drawBadge(it, el) }
        }
    }

    /** Frees the bitmaps (the view left the window). */
    fun release() {
        for (a in arrayOf(body, sigils, rings, halos, badges)) for (i in a.indices) {
            a[i]?.recycle()
            a[i] = null
        }
        d = 0f
    }

    /**
     * Draws card [kind] centred at ([cx], [cy]), [scale] times the diameter, at opacity [alpha]:
     * the ring at [ring] (0 = none), and the rest shadow with
     * [restLit] of the sweep lit (-1 = not resting).
     */
    fun draw(
        canvas: Canvas, kind: Int, cx: Float, cy: Float, scale: Float, alpha: Float, ring: Float, restLit: Float,
        restAlpha: Float = PracticeArt.REST_ALPHA,
        flash: Float = 0f, halo: Float = 0f, haloScale: Float = 1f,
    ) {
        if (d <= 0f || alpha <= 0f) return
        val el = elementOf(kind)
        val r = (d / 2f - 1.6f * s) * scale
        // Fade the composite once. Fading each sprite separately would show
        // the sigil through the badge and keep the overlapping light opaque.
        if (alpha < 1f) {
            val h = max(ringHalf, haloHalf * haloScale) * scale
            canvas.saveLayerAlpha(cx - h, cy - h, cx + h, cy + h, (255 * alpha + 0.5f).toInt())
        }
        blit(canvas, body[el], bodyHalf, cx, cy, scale, 1f)
        blit(canvas, sigils[PracticeArt.sigilOf(kind)], sigilHalf, cx, cy, scale, 1f)
        if (ring > 0f) blit(canvas, rings[el], ringHalf, cx, cy, scale, ring)
        if (restLit >= 0f && restLit < 1f && restAlpha > 0f) {
            rest.alpha = (255 * restAlpha + 0.5f).toInt().coerceIn(0, 255)
            oval.set(cx - r, cy - r, cx + r, cy + r)
            // Canvas angles increase clockwise from three. Paint only the
            // remaining dark sector, starting at the leading edge of the light.
            val lit = 360f * restLit
            canvas.drawArc(oval, -90f + lit, 360f - lit, true, rest)
        }
        if (flash > 0f) {
            wash.alpha = (flash * 255f).toInt()
            canvas.save()
            canvas.translate(cx, cy)
            canvas.scale(r, r)
            canvas.drawCircle(0f, 0f, 1f, wash)
            canvas.restore()
        }
        if (halo > 0f) blit(canvas, halos[0], haloHalf, cx, cy, scale * haloScale, halo)
        blit(canvas, badges[el], badgeHalf, cx + 38f * s * scale, cy - 32f * s * scale, scale, 1f)
        if (alpha < 1f) canvas.restore()
    }

    private fun blit(canvas: Canvas, bmp: Bitmap?, half: Float, cx: Float, cy: Float, scale: Float, alpha: Float) {
        bmp ?: return
        val h = half * scale
        dst.set(cx - h, cy - h, cx + h, cy + h)
        blit.alpha = (255 * alpha).toInt().coerceIn(0, 255)
        canvas.drawBitmap(bmp, null, dst, blit)
    }

    private inline fun render(half: Float, draw: (Canvas) -> Unit): Bitmap {
        val side = (2f * half).toInt().coerceAtLeast(1)
        val bmp = Bitmap.createBitmap(side, side, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        c.translate(side / 2f, side / 2f)
        draw(c)
        return bmp
    }

    private fun fill(shader: Shader? = null, color: Int = Color.BLACK) = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = color
        this.shader = shader
    }

    private fun stroke(width: Float, color: Int) = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = width
        this.color = color
    }

    private fun circle(r: Float) = Path().apply { addCircle(0f, 0f, r, Path.Direction.CW) }

    /** `.pr-gem` in its `.pr-rim`, whose drop shadow lies under it. */
    private fun drawBody(c: Canvas, el: Int) {
        val r = d / 2f
        // 0 1.5s 5s rgb(6 10 26 / 42 %), outside the disc only.
        c.save()
        c.clipOutPath(circle(r))
        val shadowR = r + 7.5f * s
        c.drawCircle(0f, 1.5f * s, shadowR, fill(Glow.radial(0f, 1.5f * s, shadowR, 0x6B060A1A, r, 2.5f * s, inward = false)))
        c.restore()
        // linear-gradient(168deg, hi -22%, mid 22%, low 108%) along the CSS gradient line.
        val a = Math.toRadians(168.0)
        val dx = sin(a).toFloat()
        val dy = -cos(a).toFloat()
        val line = d * (abs(dx) + abs(dy))
        c.drawCircle(
            0f, 0f, r,
            fill(
                LinearGradient(
                    -0.72f * line * dx, -0.72f * line * dy, 0.58f * line * dx, 0.58f * line * dy,
                    intArrayOf(PracticeArt.HI[el], PracticeArt.MID[el], PracticeArt.LOW[el]), floatArrayOf(0f, 0.44f / 1.3f, 1f), Shader.TileMode.CLAMP,
                ),
            ),
        )
        // radial-gradient(circle, transparent 52%, hi 55 % at 71%), to the box's corner.
        val hi = PracticeArt.HI[el] and 0xFFFFFF
        c.drawCircle(
            0f, 0f, r,
            fill(RadialGradient(0f, 0f, r * SQRT2, intArrayOf(hi, hi or (0x8C shl 24)), floatArrayOf(0.52f, 0.71f), Shader.TileMode.CLAMP)),
        )
        // The rim's inset 1.9s.
        c.drawCircle(0f, 0f, r - 0.95f * s, stroke(1.9f * s, Color.WHITE))
    }

    /** `.pr-sigil`: inset 22 %, a 48 box stroked white 2.3. */
    private fun drawSigil(c: Canvas, i: Int) {
        val k = 0.56f * d / 48f
        c.scale(k, k)
        c.translate(-24f, -24f)
        c.drawPath(PracticeArt.SIGILS[i], stroke(2.3f, Color.WHITE).apply { strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND })
    }

    /** `.pr-badge`: a sharp square on its corner, its sign upright. */
    private fun drawBadge(c: Canvas, el: Int) {
        val h = 0.1952f * d
        val box = RectF(-h, -h, h, h)
        c.save()
        c.rotate(45f)
        c.drawRect(box, fill(color = 0x66060922).apply { maskFilter = Glow.blur(1.5f * s) })
        c.drawRect(box, fill(LinearGradient(-h, -h, h, h, PracticeArt.BADGE_A[el], PracticeArt.BADGE_B[el], Shader.TileMode.CLAMP)))
        box.inset(1.3f * s, 1.3f * s)
        c.drawRect(box, stroke(2.6f * s, 0x42FFFFFF))
        c.restore()
        val k = 0.62f * 2f * h / 24f
        c.scale(k, k)
        c.translate(-12f, -12f)
        if (el == Practice.ELEMENT_WIND) {
            c.drawPath(PracticeArt.GLYPHS[el], stroke(2.6f, Color.WHITE).apply { strokeCap = Paint.Cap.ROUND })
        } else {
            c.drawPath(PracticeArt.GLYPHS[el], fill(color = Color.WHITE))
        }
    }

    /** `.pr-ring`: inset -6 %, a border of max(2dp, 4s) and a glow of 12s in the badge's colour. */
    private fun drawRing(c: Canvas, el: Int) {
        val colour = PracticeArt.BADGE_A[el]
        val r = 0.56f * d
        val width = max(px(2f), 4f * s)
        glowOut(c, colour, r, 6f * s)
        c.drawCircle(0f, 0f, r - width / 2f, stroke(width, colour))
    }

    /** `.pr-halo`: a pale ring of 2.5s around the disc, its glow outside and inside. */
    private fun drawHalo(c: Canvas) {
        val r = d / 2f
        glowOut(c, 0xB0A6EEFF.toInt(), r + 4f * s, 4.5f * s, from = r)
        c.drawCircle(0f, 0f, r, fill(Glow.radial(0f, 0f, r, 0xA1A6EEFF.toInt(), r, 5f * s, inward = true)))
        c.drawCircle(0f, 0f, r + 1.25f * s, stroke(2.5f * s, 0xFFE6FBFF.toInt()))
    }

    /** A box shadow without offset: a disc of radius [edge] blurred by [sigma], drawn outside [from] only. */
    private fun glowOut(c: Canvas, colour: Int, edge: Float, sigma: Float, from: Float = edge) {
        c.save()
        c.clipOutPath(circle(from))
        val reach = edge + 3f * sigma
        c.drawCircle(0f, 0f, reach, fill(Glow.radial(0f, 0f, reach, colour, edge, sigma, inward = false)))
        c.restore()
    }

    private fun elementOf(kind: Int): Int = ELEMENTS[Math.floorMod(kind, ELEMENTS.size)]

    companion object {
        private const val SQRT2 = 1.4142135f
        private val ELEMENTS: IntArray by lazy { IntArray(20) { Practice.cardElement(it).coerceIn(0, 2) } }
    }
}

/**
 * CSS box-shadow blurs on circles as radial gradients: a blur of B is a Gaussian of
 * sigma B / 2 (CSS Backgrounds 3), and across a circle's edge its profile is the normal CDF.
 * Apple's `PracticeGlow` is the same rule.
 */
internal object Glow {
    /** Standard normal CDF (Abramowitz and Stegun 7.1.26, error below 1.5e-7). */
    fun cdf(x: Double): Double {
        val z = abs(x) / sqrt(2.0)
        val t = 1.0 / (1.0 + 0.3275911 * z)
        val erf = 1.0 - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * exp(-z * z)
        return if (x >= 0) 0.5 * (1.0 + erf) else 0.5 * (1.0 - erf)
    }

    /**
     * Alpha of [color] (its own alpha times the profile) at distance rho from the centre: a
     * shadow of a circle of radius [edge] blurred by [sigma], outside it ([inward] false: full
     * inside, fading out) or an inset shadow (full outside [edge], fading in towards the centre).
     */
    fun alphaAt(rho: Float, edge: Float, sigma: Float, inward: Boolean): Float {
        val x = (if (inward) rho - edge else edge - rho) / sigma
        return cdf(x.toDouble()).toFloat()
    }

    /** The profile as gradient stops over [0, radius], 25 samples across +-3 sigma. */
    fun stops(radius: Float, color: Int, edge: Float, sigma: Float, inward: Boolean): Pair<IntArray, FloatArray> {
        val rhos = ArrayList<Float>(28)
        rhos.add(0f)
        for (i in 0..24) {
            val rho = edge - 3f * sigma + 6f * sigma * i / 24f
            if (rho > rhos.last() + 1e-4f && rho < radius) rhos.add(rho)
        }
        if (radius > rhos.last()) rhos.add(radius)
        val a = Color.alpha(color) / 255f
        val colors = IntArray(rhos.size) { (((a * alphaAt(rhos[it], edge, sigma, inward)) * 255f + 0.5f).toInt().coerceIn(0, 255) shl 24) or (color and 0xFFFFFF) }
        val pos = FloatArray(rhos.size) { rhos[it] / radius }
        return colors to pos
    }

    fun radial(x: Float, y: Float, radius: Float, color: Int, edge: Float, sigma: Float, inward: Boolean): RadialGradient {
        val (colors, pos) = stops(radius, color, edge, sigma, inward)
        return RadialGradient(x, y, radius, colors, pos, Shader.TileMode.CLAMP)
    }

    /** A mask blur of Gaussian [sigma] px (Skia: sigma = 0.57735 radius + 0.5). */
    fun blur(sigma: Float): BlurMaskFilter = BlurMaskFilter(max(0.01f, (sigma - 0.5f) / 0.57735f), BlurMaskFilter.Blur.NORMAL)
}
