package com.allbtimer.overlay

import android.content.Context
import android.hardware.input.InputManager
import android.os.Build
import androidx.compose.runtime.Immutable
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * Android 12+ lets touches pass through a locked (`FLAG_NOT_TOUCHABLE`) overlay only while the
 * window's alpha is at most [InputManager.getMaximumObscuringOpacityForTouch] (0.8 by default).
 * Because SurfaceFlinger multiplies the whole window buffer by `layoutParams.alpha`, drawing the
 * ground at `effectivePct / windowAlpha` gives the eye the exact shown opacity (60% is 60%,
 * not 48%) up to the real system limit (80%). Android 11 and older, unlocked overlays, and
 * fullscreen have no limit.
 */
object OverlayOpacity {
    /** Maximum window alpha while locked on this device (1f when unlimited). */
    fun lockedWindowAlpha(context: Context): Float {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return 1f
        val raw = context.getSystemService(InputManager::class.java)?.maximumObscuringOpacityForTouch ?: 0.8f
        return if (raw.isFinite() && raw > 0f) raw.coerceAtMost(1f) else 0.8f
    }

    /** Whole-percent ceiling of the opacity slider while locked (100 when unlimited). */
    fun lockedLimitPct(context: Context): Int = limitPctFor(lockedWindowAlpha(context))

    fun limitPctFor(windowAlpha: Float): Int =
        floor(windowAlpha.coerceIn(0f, 1f) * 100.0 + 1e-4).toInt().coerceIn(0, 100)

    /** Effective background opacity seen by the eye (capped to the locked ceiling). */
    fun effectivePct(resolvedPct: Int, locked: Boolean, limitPct: Int): Int =
        if (locked && limitPct < 100) resolvedPct.coerceIn(0, limitPct) else resolvedPct.coerceIn(0, 100)

    /**
     * Alpha byte (0..255) to draw into the window buffer so that after SurfaceFlinger multiplies
     * by [windowAlpha], the ground has [effectivePct] % real opacity.
     */
    fun bufferAlpha(effectivePct: Int, windowAlpha: Float): Int {
        if (effectivePct <= 0 || windowAlpha <= 0f) return 0
        val ratio = (effectivePct / 100.0) / windowAlpha.toDouble()
        return (ratio * 255.0).roundToInt().coerceIn(0, 255)
    }

    /** Window alpha for an overlay surface given [locked] (1f when unlocked or unlimited). */
    fun windowAlpha(context: Context, locked: Boolean): Float =
        if (locked) lockedWindowAlpha(context) else 1f
}

/**
 * What a live timer surface paints, resolved once per
 * settings change, never per frame. The core decides every resolved field
 * (`resolveLook`: face, digits, ground with its effective alpha, outline);
 * the colours the core does not encode follow the desktop rule
 * (`ui/src/lib/look.ts` `lookVars`): with custom digits the colons, offset
 * readouts and tags are the digit colour mixed with the opaque ground at
 * 72 / 78 / 62 %; with the built-in digits the surface keeps its own colours
 * (on Android the colon is the digit colour, the offsets `overlay_offset_text`).
 *
 * Colours are Android ARGB ints.
 */
@Immutable
data class LiveLook(
    val font: String,
    val digit: Int,
    val colon: Int,
    val offset: Int,
    val tag: Int,
    /** Background with the effective opacity in its alpha. */
    val ground: Int,
    val opacityPct: Int,
    /** Digit halo below the core outline threshold, else null. */
    val halo: Int?,
    /** True when every stored field is unset: the 1.2.x look, drawn by the 1.2.x path. */
    val isBuiltIn: Boolean,
) {
    /** Faces that carry tabular figures as a feature (the monos are tabular already). */
    val usesTnum: Boolean get() = font == "inter" || font == "flex"

    /** The colons need their own colour (custom digits only). */
    val tintsColons: Boolean get() = colon != digit

    companion object {
        fun resolve(
            stored: Customization.SurfaceLook,
            surface: Int,
            host: Customization.HostLook,
            builtInOffset: Int,
        ): LiveLook {
            val r = Customization.resolveLook(stored, surface, host)
            val digit = argb(r.digitRgba)
            val opaqueGround = argb(r.groundRgba or 0xFFL)
            val custom = stored.digitRgba != Customization.UNSET
            return LiveLook(
                font = r.font,
                digit = digit,
                colon = if (custom) mix(digit, opaqueGround, 72) else digit,
                offset = if (custom) mix(digit, opaqueGround, 78) else builtInOffset,
                tag = mix(if (custom) digit else builtInOffset, opaqueGround, 62),
                ground = argb(r.groundRgba),
                opacityPct = r.opacityPct,
                halo = if (r.outline) haloFor(digit) else null,
                isBuiltIn = stored == Customization.SurfaceLook(),
            )
        }

        /** `0xRRGGBBAA` (core) to Android `0xAARRGGBB`. */
        fun argb(rgba: Long): Int {
            val v = rgba and 0xFFFFFFFFL
            return (((v and 0xFF) shl 24) or (v ushr 8)).toInt()
        }

        /** sRGB mix like CSS `color-mix(in srgb, a p%, b)`, opaque. */
        fun mix(a: Int, b: Int, pct: Int): Int {
            fun ch(shift: Int): Int {
                val x = (a ushr shift) and 0xFF
                val y = (b ushr shift) and 0xFF
                return ((x * pct + y * (100 - pct)) / 100.0).roundToInt().coerceIn(0, 255)
            }
            return (0xFF shl 24) or (ch(16) shl 16) or (ch(8) shl 8) or ch(0)
        }

        /** WCAG relative luminance of the RGB part. */
        fun luminance(argb: Int): Double {
            fun lin(c: Int): Double {
                val s = c / 255.0
                return if (s <= 0.04045) s / 12.92 else ((s + 0.055) / 1.055).pow(2.4)
            }
            return 0.2126 * lin((argb ushr 16) and 0xFF) +
                0.7152 * lin((argb ushr 8) and 0xFF) +
                0.0722 * lin(argb and 0xFF)
        }

        /** Dark halo around light digits, light around dark (desktop `--thalo`). */
        fun haloFor(digit: Int): Int = if (luminance(digit) > 0.4) HALO_DARK else HALO_LIGHT

        /** `oklch(10% 0.03 266 / 0.9)` and `oklch(99% 0 0 / 0.9)` in sRGB. */
        const val HALO_DARK: Int = 0xE601030C.toInt()
        const val HALO_LIGHT: Int = 0xE6FCFCFC.toInt()

        /** Offset tag text (`+8s`, `-1.5s`): how far ahead of the timer the readout is. */
        fun offsetTag(ms: Long): String {
            val sign = if (ms < 0) "-" else "+"
            val hundredths = (abs(ms) + 5) / 10
            val whole = hundredths / 100
            val frac = (hundredths % 100).toInt()
            val body = when {
                frac == 0 -> "$whole"
                frac % 10 == 0 -> "$whole.${frac / 10}"
                else -> "$whole.${frac.toString().padStart(2, '0')}"
            }
            return "$sign${body}s"
        }
    }
}
