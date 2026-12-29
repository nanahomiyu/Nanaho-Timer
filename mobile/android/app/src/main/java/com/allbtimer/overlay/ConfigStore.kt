package com.allbtimer.overlay

import android.content.Context
import com.allbtimer.overlay.wizard.WizardModel

/**
 * Persistent prefs for Nanaho Timer on Android.
 *
 * Keys live in the ``nanaho_timer`` SharedPreferences file. Saved battle
 * time, locale tag, and theme preference all survive reinstalls within
 * the same app data scope.
 */
class ConfigStore(context: Context) {
    private val prefs = context.getSharedPreferences("nanaho_timer", Context.MODE_PRIVATE)

    init {
        // Decide the wizard state before writing new settings. Otherwise the new
        // keys would hide a 1.2.x upgrade on the next launch.
        if (!runCatching { prefs.contains(KEY_WIZARD_SEEN) }.getOrDefault(true)) decideWizard()
    }

    private fun decideWizard() {
        val all = runCatching { prefs.all }.getOrNull() ?: return
        val (seen, upgrade) = WizardModel.decide(all, KEY_WIZARD_SEEN, KEY_WIZARD_UPGRADE, LEGACY_KEYS)
        prefs.edit().putString(KEY_WIZARD_SEEN, seen).putBoolean(KEY_WIZARD_UPGRADE, upgrade).apply()
    }

    /** The wizard version finished or skipped ("" = never: it opens on launch). */
    var wizardSeen: String
        get() = WizardModel.sanitizeSeen(runCatching { prefs.all[KEY_WIZARD_SEEN] }.getOrNull())
        set(value) {
            prefs.edit().putString(KEY_WIZARD_SEEN, WizardModel.sanitizeSeen(value)).apply()
        }

    /** The stored settings came from 1.2.x: the launch wizard is the short "what's new" walk. */
    val wizardUpgrade: Boolean
        get() = runCatching { prefs.all[KEY_WIZARD_UPGRADE] }.getOrNull() == true

    fun load(): TimerConfig {
        // Each field read through `prefs.all`: a wrongly typed key (a
        // restored or hand-edited prefs file) reads as that field's default.
        // The typed getters throw ClassCastException, and the setup screen
        // then never loaded.
        val all = runCatching { prefs.all }.getOrNull().orEmpty()
        val rawOffsets = all[KEY_OFFSETS_MS] as? String ?: ""
        val offsets = SessionTimeline.sanitizeOffsets(
            rawOffsets.split(',')
                .map { it.trim() }
                .filter { it.isNotEmpty() }
                .map { it.toLongOrNull() },
        )
        return TimerConfig(
            // Canonical text: what a previous release stored keeps its wall
            // time (the 1.2.x parser accepted more than the core grammar);
            // anything unreadable falls back to the default. Each pref is its
            // own key, so this never touches another setting.
            battleTime = (all[KEY_BATTLE_TIME] as? String)
                ?.let { SessionTimeline.migrateBattleTime(it) }
                ?: SessionTimeline.defaultBattleTime(),
            advancedModeEnabled = all[KEY_ADVANCED_ENABLED] as? Boolean ?: false,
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
        get() = runCatching { prefs.getString(KEY_LOCALE, "") }.getOrNull() ?: ""
        set(value) {
            prefs.edit().putString(KEY_LOCALE, value).apply()
        }

    /**
     * On Android 13+ the system owns the per-app language: true once [locale] (a choice
     * made on an older Android or app version) was offered to it. Never set before API 33,
     * so an OS upgrade still migrates.
     */
    var localeMigratedApi33: Boolean
        get() = runCatching { prefs.all[KEY_LOCALE_MIGRATED_API33] }.getOrNull() == true
        set(value) {
            prefs.edit().putBoolean(KEY_LOCALE_MIGRATED_API33, value).apply()
        }

    /**
     * Persisted theme preference. Values: ``light``, ``dark``, ``system``.
     * Default is ``system`` so first-run users follow the OS dark mode.
     */
    var themeMode: String
        get() = sanitizeTheme(runCatching { prefs.getString(KEY_THEME, THEME_SYSTEM) }.getOrNull())
        set(value) {
            prefs.edit().putString(KEY_THEME, sanitizeTheme(value)).apply()
        }

    // Read and written the same way, so a stored value outside the three
    // loads as `system` (what every caller already drew it as) instead of
    // reaching the setup state as is.
    private fun sanitizeTheme(value: String?): String =
        if (value == THEME_LIGHT || value == THEME_DARK) value else THEME_SYSTEM

    /**
     * Overlay scale percent, mirroring the Windows
     * `AppSettings.overlay_scale` slider (50–300, default 100). Clamped
     * on both read and write so a hand-edited prefs file cannot produce
     * an unreadably tiny or screen-filling overlay.
     */
    var overlayScale: Int
        get() = runCatching { prefs.getInt(KEY_OVERLAY_SCALE, OverlayHudView.SCALE_DEFAULT_PERCENT) }
            .getOrDefault(OverlayHudView.SCALE_DEFAULT_PERCENT)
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
     * slider. The same default applies to every device.
     */
    var calibrationMs: Long
        get() = SessionTimeline.sanitizeCalibrationMs(storedLong(KEY_CALIBRATION_MS) ?: 0L)
        set(value) {
            prefs.edit()
                .putLong(KEY_CALIBRATION_MS, SessionTimeline.sanitizeCalibrationMs(value))
                .apply()
        }

    /**
     * Every platform defaults to 10 fps on the frame grid aligned with the
     * synced second. Keep presets 10/15/30/60/120. The legacy smooth option
     * (0), missing keys and other invalid values fall back to the default.
     * Sanitized on read and write. Mirrors the Windows
     * `AppSettings.overlay_fps`.
     */
    var overlayFps: Int
        get() = SessionTimeline.sanitizeOverlayFps(
            runCatching { prefs.getInt(KEY_OVERLAY_FPS, SessionTimeline.OVERLAY_FPS_DEFAULT) }
                .getOrDefault(SessionTimeline.OVERLAY_FPS_DEFAULT),
        )
        set(value) {
            prefs.edit()
                .putInt(KEY_OVERLAY_FPS, SessionTimeline.sanitizeOverlayFps(value))
                .apply()
        }

    /**
     * "Show ms" toggle for the overlay/fullscreen timer. Default `true`
     * renders the full `MM:SS:CC`; `false` drops the centisecond field to
     * `MM:SS` and the overlay refits around its top-centre anchor. Mirrors the
     * Windows `AppSettings.show_ms`.
     */
    var showMs: Boolean
        get() = runCatching { prefs.all[KEY_SHOW_MS] }.getOrNull() as? Boolean ?: true
        set(value) {
            prefs.edit().putBoolean(KEY_SHOW_MS, value).apply()
        }

    /** Nanaho on the setup screen (the header button; default shown, as the desktop). */
    var mascotShown: Boolean
        get() = runCatching { prefs.all[KEY_MASCOT_SHOWN] }.getOrNull() as? Boolean ?: true
        set(value) {
            prefs.edit().putBoolean(KEY_MASCOT_SHOWN, value).apply()
        }

    /** Her voice with her lines (the bubble's toggle; default on, as the desktop). */
    var mascotVoice: Boolean
        get() = runCatching { prefs.all[KEY_MASCOT_VOICE] }.getOrNull() as? Boolean ?: true
        set(value) {
            prefs.edit().putBoolean(KEY_MASCOT_VOICE, value).apply()
        }

    /**
     * The topics whose intro she has given (mascot/MascotTopic keys, comma
     * separated; never repeated, even after a restart). Unknown or malformed
     * entries are dropped, a wrongly typed key reads as none (prefs.all).
     */
    var mascotSeen: Set<String>
        get() = (runCatching { prefs.all[KEY_MASCOT_SEEN] }.getOrNull() as? String)
            ?.split(',')?.filter { it.isNotEmpty() }?.toSet().orEmpty()
        set(value) {
            prefs.edit().putString(KEY_MASCOT_SEEN, value.sorted().joinToString(",")).apply()
        }

    /**
     * Manual NTP sync-region override. Values come from
     * [SyncRegion.VALUES] (``detect`` default); anything unrecognized
     * degrades to ``detect`` so a restored or hand-edited prefs file
     * can never strand the user on a non-existent pool.
     */
    var syncRegion: String
        get() = SyncRegion.sanitize(
            runCatching { prefs.getString(KEY_SYNC_REGION, SyncRegion.DETECT) }.getOrNull(),
        )
        set(value) {
            prefs.edit().putString(KEY_SYNC_REGION, SyncRegion.sanitize(value)).apply()
        }

    /**
     * Warm-start offset cache (core `WarmCache`, docs/core-contracts.md
     * 10.8). Returns `null` on first run or if any key is missing or
     * unreadable; the core validates the values when it seeds. Keys are
     * unchanged from 1.2.x, which stored the three doubles as `Float`: those
     * still load, and every save now writes them as `Long` raw IEEE bits
     * (SharedPreferences has no double), so a wall-clock offset of hours
     * keeps its sub-ms precision.
     */
    fun loadOffsetCache(): OffsetCache? {
        val all = runCatching { prefs.all }.getOrNull() ?: return null
        val wall = all[KEY_OFFSET_WALLCLOCK_MS] as? Long ?: return null
        return OffsetCache(
            offsetMs = storedDouble(all[KEY_OFFSET_MS]) ?: return null,
            uncertaintyMs = storedDouble(all[KEY_OFFSET_UNCERTAINTY_MS]) ?: return null,
            driftPpm = storedDouble(all[KEY_OFFSET_DRIFT_PPM]) ?: return null,
            wallclockAtSaveUtcMs = wall,
        )
    }

    fun saveOffsetCache(cache: OffsetCache) {
        prefs.edit()
            .putLong(KEY_OFFSET_MS, cache.offsetMs.toRawBits())
            .putLong(KEY_OFFSET_UNCERTAINTY_MS, cache.uncertaintyMs.toRawBits())
            .putLong(KEY_OFFSET_DRIFT_PPM, cache.driftPpm.toRawBits())
            .putLong(KEY_OFFSET_WALLCLOCK_MS, cache.wallclockAtSaveUtcMs)
            .apply()
    }

    // ------------------------------------------------ Customisation
    // Rules are the core's (Customization.kt); every value is sanitized on
    // read and write, and an absent or wrongly typed key reads as the
    // default, so a 1.2.x prefs file loads the 1.2.x look unchanged.

    /** Appearance of the floating overlay ([Customization.SURFACE_OVERLAY]). */
    var overlayLook: Customization.SurfaceLook
        get() = loadLook(LOOK_OVERLAY)
        set(value) = saveLook(LOOK_OVERLAY, value)

    /** Appearance of the fullscreen timer ([Customization.SURFACE_FULLSCREEN]). */
    var fullscreenLook: Customization.SurfaceLook
        get() = loadLook(LOOK_FULLSCREEN)
        set(value) = saveLook(LOOK_FULLSCREEN, value)

    /** Offset layout (0 auto, 1 below, 2 sides). */
    var offsetLayout: Int
        get() = Customization.sanitizeOffsetLayout(storedLong(KEY_OFFSET_LAYOUT) ?: 0L)
        set(value) {
            prefs.edit().putInt(KEY_OFFSET_LAYOUT, Customization.sanitizeOffsetLayout(value.toLong())).apply()
        }

    /** Offset tags (0 off, the default; 1 on). */
    var offsetTags: Int
        get() = Customization.sanitizeOffsetTags(storedLong(KEY_OFFSET_TAGS) ?: 0L)
        set(value) {
            prefs.edit().putInt(KEY_OFFSET_TAGS, Customization.sanitizeOffsetTags(value.toLong())).apply()
        }

    /**
     * Rhythm aids as the sanitized packed v2 config (core `CFG_*` order,
     * Window Accent on by default), stored as comma-joined ints. Every length
     * reaches the core as stored: its one rule (exactly 51 slots with version 2
     * is v2, exactly 24 is the legacy v1 layout, which migrates,
     * anything else the default) is the same on every host; the next write
     * stores v2.
     */
    var rhythm: IntArray
        get() {
            val raw = runCatching { prefs.getString(KEY_RHYTHM, null) }.getOrNull()
                ?: return Customization.RHYTHM_DEFAULT
            val parsed = raw.split(',').map { it.trim().toIntOrNull() }
            if (parsed.any { it == null }) {
                return Customization.RHYTHM_DEFAULT
            }
            return Customization.rhythmSanitize(parsed.map { it ?: 0 }.toIntArray())
        }
        set(value) {
            prefs.edit()
                .putString(KEY_RHYTHM, Customization.rhythmSanitize(value).joinToString(","))
                .apply()
        }

    /**
     * Saved overlay position for one orientation as core fractions `(x, y)` of
     * the free travel (0..[Customization.POSITION_SCALE]), or null for that
     * orientation's default placement. Portrait and landscape are independent.
     * Both axes or neither: one bad axis drops the pair.
     */
    fun overlayPosition(landscape: Boolean): Pair<Int, Int>? {
        val (kx, ky) = positionKeys(landscape)
        val (x, y) = Customization.sanitizePosition(
            storedLong(kx) ?: Customization.UNSET,
            storedLong(ky) ?: Customization.UNSET,
        )
        return if (x == Customization.UNSET) null else x.toInt() to y.toInt()
    }

    fun setOverlayPosition(landscape: Boolean, value: Pair<Int, Int>?) {
        val (kx, ky) = positionKeys(landscape)
        val (x, y) = Customization.sanitizePosition(
            value?.first?.toLong() ?: Customization.UNSET,
            value?.second?.toLong() ?: Customization.UNSET,
        )
        val edit = prefs.edit()
        if (x == Customization.UNSET || y == Customization.UNSET) {
            edit.remove(kx).remove(ky)
        } else {
            edit.putInt(kx, x.toInt()).putInt(ky, y.toInt())
        }
        edit.apply()
    }

    /** One orientation back to its default placement (the lock is left as it is). */
    fun resetOverlayPosition(landscape: Boolean) {
        setOverlayPosition(landscape, null)
    }

    private fun positionKeys(landscape: Boolean): Pair<String, String> =
        if (landscape) KEY_POS_LANDSCAPE_X to KEY_POS_LANDSCAPE_Y else KEY_POS_PORTRAIT_X to KEY_POS_PORTRAIT_Y

    /** Overlay position lock (no drag); on by default. */
    var overlayLocked: Boolean
        get() = (runCatching { prefs.all[KEY_OVERLAY_LOCKED] }.getOrNull() as? Boolean)
            ?: Customization.OVERLAY_LOCKED_DEFAULT
        set(value) {
            prefs.edit().putBoolean(KEY_OVERLAY_LOCKED, value).apply()
        }

    /** Whether the unlocked overlay's in-game toolbar is hidden (toggled by tapping the timer). */
    var overlayPadHidden: Boolean
        get() = (runCatching { prefs.all[KEY_OVERLAY_PAD_HIDDEN] }.getOrNull() as? Boolean) ?: false
        set(value) {
            prefs.edit().putBoolean(KEY_OVERLAY_PAD_HIDDEN, value).apply()
        }

    private fun loadLook(prefix: String): Customization.SurfaceLook {
        val font = runCatching { prefs.all["$prefix.font"] }.getOrNull() as? String
        return Customization.SurfaceLook(
            font = font ?: Customization.TIMER_FONT_IDS[0],
            digitRgba = storedLong("$prefix.digitRgba") ?: Customization.UNSET,
            groundRgba = storedLong("$prefix.groundRgba") ?: Customization.UNSET,
            opacityPct = storedLong("$prefix.opacityPct") ?: Customization.UNSET,
        ).sanitized()
    }

    private fun saveLook(prefix: String, look: Customization.SurfaceLook) {
        val clean = look.sanitized()
        prefs.edit()
            .putString("$prefix.font", clean.font)
            .putLong("$prefix.digitRgba", clean.digitRgba)
            .putLong("$prefix.groundRgba", clean.groundRgba)
            .putLong("$prefix.opacityPct", clean.opacityPct)
            .apply()
    }

    /** An integer pref of either width (a typed getter of the other type throws). */
    private fun storedLong(key: String): Long? = when (val v = runCatching { prefs.all[key] }.getOrNull()) {
        is Long -> v
        is Int -> v.toLong()
        else -> null
    }

    /** A cache double stored as raw `Long` bits or a 1.2.x `Float`. */
    private fun storedDouble(value: Any?): Double? = when (value) {
        is Long -> Double.fromBits(value)
        is Float -> value.toDouble()
        else -> null
    }

    companion object {
        const val THEME_LIGHT = "light"
        const val THEME_DARK = "dark"
        const val THEME_SYSTEM = "system"

        private const val KEY_BATTLE_TIME = "battleTime"
        private const val KEY_LOCALE = "locale"
        private const val KEY_LOCALE_MIGRATED_API33 = "locale_migrated_api33"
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
        private const val KEY_MASCOT_SHOWN = "mascotShown"
        private const val KEY_MASCOT_VOICE = "mascotVoice"
        private const val KEY_MASCOT_SEEN = "mascotSeen"
        private const val LOOK_OVERLAY = "look.overlay"
        private const val LOOK_FULLSCREEN = "look.fullscreen"
        private const val KEY_OFFSET_LAYOUT = "offsetLayout"
        private const val KEY_OFFSET_TAGS = "offsetTags"
        private const val KEY_RHYTHM = "rhythm"
        private const val KEY_POS_PORTRAIT_X = "overlayPosition.portrait.x"
        private const val KEY_POS_PORTRAIT_Y = "overlayPosition.portrait.y"
        private const val KEY_POS_LANDSCAPE_X = "overlayPosition.landscape.x"
        private const val KEY_POS_LANDSCAPE_Y = "overlayPosition.landscape.y"
        private const val KEY_OVERLAY_LOCKED = "overlayLocked"
        private const val KEY_OVERLAY_PAD_HIDDEN = "overlayPadHidden"
        private const val KEY_WIZARD_SEEN = "wizardSeen"
        private const val KEY_WIZARD_UPGRADE = "wizardUpgrade"

        /** Every key a 1.2.x build wrote: a store holding only these is an upgrader's. */
        private val LEGACY_KEYS = setOf(
            KEY_BATTLE_TIME, KEY_LOCALE, KEY_THEME, KEY_SYNC_REGION, KEY_OVERLAY_SCALE,
            KEY_OFFSET_MS, KEY_OFFSET_UNCERTAINTY_MS, KEY_OFFSET_DRIFT_PPM, KEY_OFFSET_WALLCLOCK_MS,
            KEY_ADVANCED_ENABLED, KEY_OFFSETS_MS, KEY_CALIBRATION_MS, KEY_OVERLAY_FPS, KEY_SHOW_MS,
        )
    }
}
