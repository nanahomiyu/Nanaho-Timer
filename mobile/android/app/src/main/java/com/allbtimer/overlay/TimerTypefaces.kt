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
 *
 * The default `inter` face uses the full `Inter-Bold.ttf`
 * (the 1.2.x face, byte for byte); the other seven are the digit subsets
 * from `assets/fonts/ttf/NanahoTimer-*.ttf` (about 4-17 KB each, copied
 * into the APK by the `copyTimerFonts` Gradle task). A face loads on first
 * use only, and an unknown id or a missing file falls back to the default.
 */
object TimerTypefaces {
    private const val BUNDLED_ASSET_PATH: String = "fonts/Inter-Bold.ttf"

    /** Core timer face id -> asset (the `inter` default is [BUNDLED_ASSET_PATH]). */
    private val FACE_ASSETS: Map<String, String> = mapOf(
        "flex" to "fonts/timer/NanahoTimer-Flex.ttf",
        "chiron" to "fonts/timer/NanahoTimer-Chiron.ttf",
        "atkinson" to "fonts/timer/NanahoTimer-Atkinson.ttf",
        "b612" to "fonts/timer/NanahoTimer-B612.ttf",
        "overpass" to "fonts/timer/NanahoTimer-Overpass.ttf",
        "jetbrains" to "fonts/timer/NanahoTimer-JetBrains.ttf",
        "seg7" to "fonts/timer/NanahoTimer-Seg7.ttf",
    )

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

    /** The typeface of a core timer face id (unknown or missing: [timerTypeface]). */
    fun timerTypeface(context: Context, fontId: String): Typeface {
        val path = FACE_ASSETS[fontId] ?: return timerTypeface(context)
        cache[path]?.let { return it }
        val loaded = runCatching { Typeface.createFromAsset(context.assets, path) }.getOrNull()
            ?: return timerTypeface(context)
        cache[path] = loaded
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
