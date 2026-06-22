package com.allbtimer.overlay

import android.content.Context
import android.graphics.Typeface
import java.util.concurrent.ConcurrentHashMap

/**
 * Shared typeface resolver for every timer surface on Android.
 *
 * We load fonts from `assets/fonts/` at runtime rather than `res/font/` so
 * the app compiles even when the font asset has not been staged yet.
 * Missing asset = graceful runtime fallback to the system bold monospace.
 *
 * All surfaces (overlay HUD, fullscreen timer, any future setup text) go
 * through [timerTypeface] so if the font ever changes we only edit one
 * file.
 */
object TimerTypefaces {
    private const val BUNDLED_ASSET_PATH: String = "fonts/Inter-Bold.ttf"

    private val cache: MutableMap<String, Typeface> = ConcurrentHashMap()

    /**
     * Returns the preferred timer typeface (Inter Bold) if the bundled
     * asset loaded, otherwise a synthesized bold monospace so digits still
     * render at a fixed advance width.
     */
    fun timerTypeface(context: Context): Typeface {
        cache[BUNDLED_ASSET_PATH]?.let { return it }
        val loaded = runCatching {
            Typeface.createFromAsset(context.assets, BUNDLED_ASSET_PATH)
        }.getOrNull() ?: Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
        cache[BUNDLED_ASSET_PATH] = loaded
        return loaded
    }

    /** True when we resolved the bundled Inter asset (not the fallback). */
    fun bundledFontAvailable(context: Context): Boolean {
        // Best-effort probe: the asset list is cheap to read.
        return runCatching {
            context.assets.list("fonts")?.contains("Inter-Bold.ttf") == true
        }.getOrDefault(false)
    }
}
