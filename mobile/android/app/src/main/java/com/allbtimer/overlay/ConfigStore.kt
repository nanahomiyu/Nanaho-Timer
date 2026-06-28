package com.allbtimer.overlay

import android.content.Context

/**
 * Persistent prefs for Nanaho Timer on Android.
 *
 * Keys live in the ``nanaho_timer`` SharedPreferences file. Saved battle
 * time, locale tag, and theme preference all survive reinstalls within
 * the same app data scope.
 */
class ConfigStore(context: Context) {
    private val prefs = context.getSharedPreferences("nanaho_timer", Context.MODE_PRIVATE)

    fun load(): TimerConfig {
        val rawOffsets = prefs.getString(KEY_OFFSETS_MS, "") ?: ""
        val offsets = SessionTimeline.sanitizeOffsets(
            rawOffsets.split(',')
                .map { it.trim() }
                .filter { it.isNotEmpty() }
                .map { it.toLongOrNull() },
        )
        return TimerConfig(
            battleTime = prefs.getString(KEY_BATTLE_TIME, SessionTimeline.defaultBattleTime())
                ?: SessionTimeline.defaultBattleTime(),
            advancedModeEnabled = prefs.getBoolean(KEY_ADVANCED_ENABLED, false),
            offsetsMs = offsets,
        )
    }

    fun save(config: TimerConfig) {
        prefs.edit()
            .putString(KEY_BATTLE_TIME, config.battleTime)
            .putBoolean(KEY_ADVANCED_ENABLED, config.advancedModeEnabled)
            .putString(KEY_OFFSETS_MS, config.offsetsMs.joinToString(","))
            .apply()
    }

    /** Persisted user-selected locale tag (e.g. ``en``, ``zh-Hant``). */
    var locale: String
        get() = prefs.getString(KEY_LOCALE, "") ?: ""
        set(value) {
            prefs.edit().putString(KEY_LOCALE, value).apply()
        }

    /**
     * Persisted theme preference. Values: ``light``, ``dark``, ``system``.
     * Default is ``system`` so first-run users follow the OS dark mode.
     */
    var themeMode: String
        get() = prefs.getString(KEY_THEME, THEME_SYSTEM) ?: THEME_SYSTEM
        set(value) {
            val sanitized = if (value == THEME_LIGHT || value == THEME_DARK) value else THEME_SYSTEM
            prefs.edit().putString(KEY_THEME, sanitized).apply()
        }

    /**
     * Overlay scale percent, mirroring the Windows
     * `AppSettings.overlay_scale` slider (50–300, default 100). Clamped
     * on both read and write so a hand-edited prefs file cannot produce
     * an unreadably tiny or screen-filling overlay.
     */
    var overlayScale: Int
        get() = prefs.getInt(KEY_OVERLAY_SCALE, OverlayHudView.SCALE_DEFAULT_PERCENT)
            .coerceIn(OverlayHudView.SCALE_MIN_PERCENT, OverlayHudView.SCALE_MAX_PERCENT)
        set(value) {
            val clamped = value.coerceIn(
                OverlayHudView.SCALE_MIN_PERCENT,
                OverlayHudView.SCALE_MAX_PERCENT,
            )
            prefs.edit().putInt(KEY_OVERLAY_SCALE, clamped).apply()
        }

    /**
     * Manual-calibration lead in ms, snapped/clamped on read and write.
     * Defaults to 0 on a fresh install; the user sets it from the setup
     * slider. (There is no emulator-specific default: the former hidden
     * ~120 ms emulator compensation was removed - it was an unverified
     * hand-picked constant, and the manual calibration covers the same
     * need on any device.)
     */
    var calibrationMs: Long
        get() = SessionTimeline.sanitizeCalibrationMs(prefs.getLong(KEY_CALIBRATION_MS, 0L))
        set(value) {
            prefs.edit()
                .putLong(KEY_CALIBRATION_MS, SessionTimeline.sanitizeCalibrationMs(value))
                .apply()
        }

    /**
     * Overlay render-rate cap (frames/sec). ``0`` (default) is the smooth
     * sentinel - the overlay ticks at the 100 Hz centisecond cadence; a
     * preset throttles the redraw to save power. Sanitized on read and
     * write so a hand-edited or forward-version prefs file degrades to
     * smooth. Mirrors the Windows `AppSettings.overlay_fps`.
     */
    var overlayFps: Int
        get() = SessionTimeline.sanitizeOverlayFps(prefs.getInt(KEY_OVERLAY_FPS, 0))
        set(value) {
            prefs.edit()
                .putInt(KEY_OVERLAY_FPS, SessionTimeline.sanitizeOverlayFps(value))
                .apply()
        }

    /**
     * "Show ms" toggle for the overlay/fullscreen timer. Default `true`
     * renders the full `MM:SS:CC`; `false` drops the centisecond field to
     * `MM:SS` and the WRAP_CONTENT box re-measures to hug it. Mirrors the
     * Windows `AppSettings.show_ms`.
     */
    var showMs: Boolean
        get() = prefs.getBoolean(KEY_SHOW_MS, true)
        set(value) {
            prefs.edit().putBoolean(KEY_SHOW_MS, value).apply()
        }

    /**
     * Manual NTP sync-region override. Values come from
     * [SyncRegion.VALUES] (``detect`` default); anything unrecognized
     * degrades to ``detect`` so a restored or hand-edited prefs file
     * can never strand the user on a non-existent pool.
     */
    var syncRegion: String
        get() = SyncRegion.sanitize(prefs.getString(KEY_SYNC_REGION, SyncRegion.DETECT))
        set(value) {
            prefs.edit().putString(KEY_SYNC_REGION, SyncRegion.sanitize(value)).apply()
        }

    /**
     * Warm-start offset cache. Returns `null` on first run or if any
     * required key is missing. The schema mirrors Python
     * [OffsetCache] and Apple `UserDefaults` keys.
     */
    fun loadOffsetCache(): OffsetCache? {
        if (!prefs.contains(KEY_OFFSET_WALLCLOCK_MS)) return null
        return OffsetCache(
            offsetMs = prefs.getFloat(KEY_OFFSET_MS, 0f).toDouble(),
            uncertaintyMs = prefs.getFloat(KEY_OFFSET_UNCERTAINTY_MS, 999f).toDouble(),
            driftPpm = prefs.getFloat(KEY_OFFSET_DRIFT_PPM, 0f).toDouble(),
            wallclockAtSaveUtcMs = prefs.getLong(KEY_OFFSET_WALLCLOCK_MS, 0L),
        )
    }

    fun saveOffsetCache(cache: OffsetCache) {
        prefs.edit()
            .putFloat(KEY_OFFSET_MS, cache.offsetMs.toFloat())
            .putFloat(KEY_OFFSET_UNCERTAINTY_MS, cache.uncertaintyMs.toFloat())
            .putFloat(KEY_OFFSET_DRIFT_PPM, cache.driftPpm.toFloat())
            .putLong(KEY_OFFSET_WALLCLOCK_MS, cache.wallclockAtSaveUtcMs)
            .apply()
    }

    companion object {
        const val THEME_LIGHT = "light"
        const val THEME_DARK = "dark"
        const val THEME_SYSTEM = "system"

        private const val KEY_BATTLE_TIME = "battleTime"
        private const val KEY_LOCALE = "locale"
        private const val KEY_THEME = "themeMode"
        private const val KEY_SYNC_REGION = "syncRegion"
        private const val KEY_OVERLAY_SCALE = "overlayScale"
        private const val KEY_OFFSET_MS = "offsetCache.offsetMs"
        private const val KEY_OFFSET_UNCERTAINTY_MS = "offsetCache.uncertaintyMs"
        private const val KEY_OFFSET_DRIFT_PPM = "offsetCache.driftPpm"
        private const val KEY_OFFSET_WALLCLOCK_MS = "offsetCache.wallclockAtSaveUtcMs"
        private const val KEY_ADVANCED_ENABLED = "advancedModeEnabled"
        private const val KEY_OFFSETS_MS = "advancedModeOffsetsMs"
        private const val KEY_CALIBRATION_MS = "calibrationMs"
        private const val KEY_OVERLAY_FPS = "overlayFps"
        private const val KEY_SHOW_MS = "showMs"
    }
}
