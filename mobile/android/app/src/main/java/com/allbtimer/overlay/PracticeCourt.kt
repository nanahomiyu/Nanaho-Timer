package com.allbtimer.overlay

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapRegionDecoder
import android.graphics.Canvas
import android.graphics.ImageDecoder
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.Shader
import android.os.Build
import kotlin.math.PI
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.tan

/**
 * The court behind the practice stage (`assets/practice/court.webp`,
 * 5200 x 2080 overscan image): cropped with the game's camera FOV framing
 * (narrower than 16:9 keeps horizontal framing fixed and adds top/bottom;
 * wider than 16:9 keeps vertical framing fixed and adds left/right), decoded
 * straight to the stage's pixels, the round's darkening painted into a second copy, so the
 * field is one static bitmap. Same crop and shade as the web
 * (`ui/src/app/practice/court.ts`) and Apple (`PracticeCourt.swift`): keep the
 * stops equal on all three.
 */
object PracticeCourt {
    const val ASSET = "practice/court.webp"
    const val WIDTH = 5200
    const val HEIGHT = 2080
    /** The tallest decode on every host: a 1440p screen's own rows (web, Android, Apple). */
    const val MAX_ROWS = 1440
    private const val CAMERA_BASE_ASPECT = 1334.0 / 750.0
    private const val CAMERA_BASE_VFOV_DEG = 10.0
    private const val CAMERA_FOCAL_MASTER_PX = 12818.8133
    private const val CAMERA_MASTER_HEIGHT = 3200.0

    /**
     * The round's darkening, black over the full height (alpha 0-255) as in the game: behind
     * the top row and the bottom row, the middle clear. Every host draws these stops.
     */
    const val SCRIM_RGB = 0x000000
    val SCRIM_STOPS = floatArrayOf(0f, 0.02f, 0.08f, 0.16f, 0.25f, 0.3f, 0.72f, 0.8f, 0.88f, 0.94f, 1f)
    val SCRIM_ALPHAS = intArrayOf(191, 168, 120, 66, 15, 0, 0, 28, 82, 138, 191)

    /** The plain court for the pages (under their own veil) and the darkened one for the round. */
    class Courts(val plain: Bitmap, val dark: Bitmap) {
        fun recycle() {
            plain.recycle()
            dark.recycle()
        }
    }

    /**
     * The centred camera-FOV source rect (left, top, width, height) inside the
     * overscan court image for the stage's aspect (5:4 to 32:9 exact; extreme
     * aspects clamp to the source bounds while preserving the stage's aspect).
     */
    fun coverCrop(srcW: Int, srcH: Int, dstW: Int, dstH: Int): FloatArray {
        if (srcW <= 0 || srcH <= 0 || dstW <= 0 || dstH <= 0) return floatArrayOf(0f, 0f, srcW.toFloat(), srcH.toFloat())
        val r = dstW.toDouble() / dstH.toDouble()
        val focal = CAMERA_FOCAL_MASTER_PX * (srcH.toDouble() / CAMERA_MASTER_HEIGHT)
        val vfovDeg = if (r < CAMERA_BASE_ASPECT) CAMERA_BASE_VFOV_DEG * CAMERA_BASE_ASPECT / r else CAMERA_BASE_VFOV_DEG
        var ch = 2.0 * focal * tan(vfovDeg * PI / 360.0)
        var cw = ch * r
        if (cw > srcW) {
            cw = srcW.toDouble()
            ch = cw / r
        }
        if (ch > srcH) {
            ch = srcH.toDouble()
            cw = ch * r
        }
        val w = min(srcW.toDouble(), max(1.0, cw)).toFloat()
        val h = min(srcH.toDouble(), max(1.0, ch)).toFloat()
        return floatArrayOf((srcW - w) / 2f, (srcH - h) / 2f, w, h)
    }

    /** The decoded size: the stage's pixels, never more than the crop holds nor [MAX_ROWS] rows. */
    fun pixels(crop: FloatArray, dstW: Int, dstH: Int): IntArray {
        val scale = min(min(1f, MAX_ROWS / crop[3]), max(dstW / crop[2], dstH / crop[3]))
        return intArrayOf(max(1, (crop[2] * scale).roundToInt()), max(1, (crop[3] * scale).roundToInt()))
    }

    /**
     * Decodes the court for a [w] x [h] stage, or null when the asset is missing or
     * undecodable. The darkening is painted into the round's copy here, once: no layer is
     * blended over the court in a frame. Blocking: call it off the main thread.
     */
    fun decode(context: Context, w: Int, h: Int): Courts? = runCatching {
        val crop = coverCrop(WIDTH, HEIGHT, w, h)
        val out = pixels(crop, w, h)
        val bitmap = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) decodeScaled(context, crop, out) else decodeRegion(context, crop, out)
        bitmap?.let {
            // A hardware copy keeps one texture instead of a heap bitmap plus its upload.
            val plain = it.copy(Bitmap.Config.HARDWARE, false) ?: it.copy(Bitmap.Config.ARGB_8888, false)
            scrim(it)
            val dark = it.copy(Bitmap.Config.HARDWARE, false)
            if (dark != null) it.recycle()
            Courts(plain, dark ?: it)
        }
    }.getOrNull()

    /** API 28+: the court decoded at the crop's scale, then cut to the crop. */
    @androidx.annotation.VisibleForTesting
    internal fun decodeScaled(context: Context, crop: FloatArray, out: IntArray): Bitmap {
        val source = ImageDecoder.createSource(context.assets, ASSET)
        return ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
            val sx = out[0] / crop[2]
            val tw = max(out[0], (info.size.width * sx).roundToInt())
            val th = max(out[1], (info.size.height * sx).roundToInt())
            decoder.setTargetSize(tw, th)
            val left = ((tw - out[0]) / 2f).roundToInt()
            val top = ((th - out[1]) / 2f).roundToInt()
            decoder.crop = Rect(left, top, left + out[0], top + out[1])
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            decoder.isMutableRequired = true
        }
    }

    /** API 26-27: the crop region at a power-of-two sample, then drawn to the stage's size. */
    @androidx.annotation.VisibleForTesting
    internal fun decodeRegion(context: Context, crop: FloatArray, out: IntArray): Bitmap? {
        @Suppress("DEPRECATION")
        val region = context.assets.open(ASSET).use { BitmapRegionDecoder.newInstance(it, false) } ?: return null
        try {
            var sample = 1
            while (crop[2] / (sample * 2) >= out[0]) sample *= 2
            val rect = Rect(crop[0].roundToInt(), crop[1].roundToInt(), (crop[0] + crop[2]).roundToInt(), (crop[1] + crop[3]).roundToInt())
            val part = region.decodeRegion(rect, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
            // Always a fresh mutable target (the shade draws into it), filtered down once.
            val target = Bitmap.createBitmap(out[0], out[1], Bitmap.Config.ARGB_8888)
            Canvas(target).drawBitmap(part, null, Rect(0, 0, out[0], out[1]), Paint(Paint.FILTER_BITMAP_FLAG))
            part.recycle()
            return target
        } finally {
            region.recycle()
        }
    }

    private fun scrim(bitmap: Bitmap) {
        val colors = IntArray(SCRIM_ALPHAS.size) { (SCRIM_ALPHAS[it] shl 24) or SCRIM_RGB }
        val paint = Paint().apply {
            shader = LinearGradient(0f, 0f, 0f, bitmap.height.toFloat(), colors, SCRIM_STOPS, Shader.TileMode.CLAMP)
        }
        Canvas(bitmap).drawRect(0f, 0f, bitmap.width.toFloat(), bitmap.height.toFloat(), paint)
    }
}
