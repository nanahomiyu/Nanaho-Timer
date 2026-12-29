package com.allbtimer.overlay

import androidx.compose.runtime.Immutable

/**
 * Android customisation rules wrap the shared
 * Rust core (`docs/core-contracts.md` sections 11-13). [ConfigStore] persists
 * appearance, overlay position and rhythm aids edited in setup.
 */
object Customization {
    private const val CONSTANT_COUNT = 8 + 7 + 8

    private val K: LongArray = LongArray(CONSTANT_COUNT).also {
        check(NanahoCore.customConstants(it) == CONSTANT_COUNT) { "nanaho_core custom constants mismatch" }
    }

    /** Stored colour / opacity / position value meaning "unset" (the built-in look). */
    val UNSET: Long = K[0]
    val POSITION_SCALE: Int = K[1].toInt()
    val OUTLINE_BELOW_OPACITY_PCT: Int = K[2].toInt()
    val CONTRAST_LOW_X100: Int = K[3].toInt()
    val RHYTHM_CONFIG_LEN: Int = K[4].toInt().also {
        check(it == Rhythm.CONFIG_LEN && K[5] == Rhythm.PLAN_FLAT_LEN.toLong() && K[6] == Rhythm.MAX_TARGETS.toLong()) {
            "nanaho_core rhythm lengths mismatch"
        }
    }
    val DIGIT_PRESETS: List<Long> = (8 until 15).map { K[it] }
    val GROUND_PRESETS: List<Long> = (15 until 23).map { K[it] }

    /** Timer face ids in core order (assets/fonts/manifest.json); index 0 is the default. */
    val TIMER_FONT_IDS: List<String> =
        listOf("inter", "flex", "chiron", "atkinson", "b612", "overpass", "jetbrains", "seg7").also { ids ->
            check(ids.size.toLong() == K[7] && ids.indices.all { NanahoCore.timerFontIndex(ids[it]) == it }) {
                "nanaho_core timer font ids mismatch"
            }
        }

    const val SURFACE_OVERLAY = 0
    const val SURFACE_FULLSCREEN = 1

    /** Core offset layouts (`sanitize_offset_layout`): auto, below, sides. */
    const val OFFSET_LAYOUT_AUTO = 0
    const val OFFSET_LAYOUT_BELOW = 1
    const val OFFSET_LAYOUT_SIDES = 2

    /** Core offset tags (`sanitize_offset_tags`): off (the default) or on. */
    const val OFFSET_TAGS_OFF = 0
    const val OFFSET_TAGS_ON = 1

    /** The overlay lock (no drag) is on until the user turns it off. */
    const val OVERLAY_LOCKED_DEFAULT = true

    /** Built-in looks (res/values/colors.xml): what an unset field resolves to. */
    val OVERLAY_HOST_LOOK = HostLook(digitRgba = 0xF8FBFFFFL, groundRgba = 0x0B0E15FFL, opacityPct = 100)
    val FULLSCREEN_HOST_LOOK = HostLook(digitRgba = 0xF8FBFFFFL, groundRgba = 0x0D111AFFL, opacityPct = 100)

    data class HostLook(val digitRgba: Long, val groundRgba: Long, val opacityPct: Int)

    /** Stored appearance of one surface (colours / opacity [UNSET] = built-in). */
    @Immutable
    data class SurfaceLook(
        val font: String = TIMER_FONT_IDS[0],
        val digitRgba: Long = UNSET,
        val groundRgba: Long = UNSET,
        val opacityPct: Long = UNSET,
    ) {
        /** Every field through the core sanitizers (unknown font: inter, bad value: unset). */
        fun sanitized(): SurfaceLook = SurfaceLook(
            font = TIMER_FONT_IDS[NanahoCore.timerFontIndex(font).coerceIn(0, TIMER_FONT_IDS.lastIndex)],
            digitRgba = NanahoCore.sanitizeRgba(digitRgba),
            groundRgba = NanahoCore.sanitizeGroundRgba(groundRgba),
            opacityPct = NanahoCore.sanitizeOpacityPct(opacityPct),
        )
    }

    data class ResolvedLook(
        val font: String,
        val digitRgba: Long,
        /** Alpha byte = the effective background opacity. */
        val groundRgba: Long,
        val opacityPct: Int,
        val outline: Boolean,
        val contrastX100: Int,
    )

    fun resolveLook(look: SurfaceLook, surface: Int, host: HostLook): ResolvedLook {
        val out = LongArray(6)
        NanahoCore.resolveLook(
            surface,
            NanahoCore.timerFontIndex(look.font),
            look.digitRgba,
            look.groundRgba,
            look.opacityPct,
            host.digitRgba,
            host.groundRgba,
            host.opacityPct,
            out,
        )
        return ResolvedLook(
            font = TIMER_FONT_IDS.getOrElse(out[0].toInt()) { TIMER_FONT_IDS[0] },
            digitRgba = out[1],
            groundRgba = out[2],
            opacityPct = out[3].toInt(),
            outline = out[4] != 0L,
            contrastX100 = out[5].toInt(),
        )
    }

    /** Saved position axis -> top-left px of a [boxPx] box in [areaPx] (invalid: centre). */
    fun positionToPx(fraction: Int, areaPx: Int, boxPx: Int): Int =
        NanahoCore.positionToPx(fraction.toLong(), areaPx.toLong(), boxPx.toLong()).toInt()

    /** A box's top-left px -> saved fraction of the free travel (clamped first). */
    fun positionFromPx(originPx: Int, areaPx: Int, boxPx: Int): Int =
        NanahoCore.positionFromPx(originPx.toLong(), areaPx.toLong(), boxPx.toLong()).toInt()

    /** Keep a dragged box on screen. */
    fun clampAxisPx(originPx: Int, areaPx: Int, boxPx: Int): Int =
        NanahoCore.clampAxisPx(originPx.toLong(), areaPx.toLong(), boxPx.toLong()).toInt()

    /** A stored position pair: both axes valid, or both [UNSET] (default placement). */
    fun sanitizePosition(x: Long, y: Long): Pair<Long, Long> {
        val sx = NanahoCore.sanitizePositionAxis(x)
        val sy = NanahoCore.sanitizePositionAxis(y)
        return if (sx == UNSET || sy == UNSET) UNSET to UNSET else sx to sy
    }

    fun sanitizeOffsetLayout(value: Long): Int = NanahoCore.sanitizeOffsetLayout(value).toInt()
    fun sanitizeOffsetTags(value: Long): Int = NanahoCore.sanitizeOffsetTags(value).toInt()

    /** Sanitized packed v2 rhythm config; a 24-int v1 config migrates, anything else unreadable is the default. */
    fun rhythmSanitize(packed: IntArray): IntArray = Rhythm.sanitize(packed)

    /** The default packed rhythm config (Window Accent on, every second, `:90-:80`). */
    val RHYTHM_DEFAULT: IntArray get() = Rhythm.DEFAULT

    /**
     * Rhythm aids v2 (docs/core-contracts.md section 13): the packed layout,
     * checked against the core at first use, and the cue plan read into
     * reusable arrays. Every rule (sanitizer, migration, plan, motion gate)
     * is the core's.
     */
    object Rhythm {
        const val VERSION = 2
        const val CONFIG_LEN = 51
        const val V1_CONFIG_LEN = 24
        const val MAX_TARGETS = 8
        const val PLAN_CAPACITY = 72
        const val PLAN_HEADER_LEN = 4
        const val SEG_HEADER_LEN = 8
        const val SEG_LEN = 23
        const val MAX_KEYS = 5
        const val MAX_COPIES = 4
        const val PLAN_FLAT_LEN = 1660
        const val SAMPLE_LEN = PLAN_CAPACITY * MAX_COPIES
        const val ONE_SHOT_LEAD_MS = 2_000L
        const val SAMPLE_NONE = Int.MIN_VALUE
        const val FIELD_SPEC_LEN = 6
        const val FIELD_COUNT = 42

        /** The core's `rhythm::CONSTANTS`, in order. */
        val CONSTANTS = longArrayOf(
            VERSION.toLong(), CONFIG_LEN.toLong(), V1_CONFIG_LEN.toLong(), MAX_TARGETS.toLong(),
            PLAN_CAPACITY.toLong(), PLAN_HEADER_LEN.toLong(), SEG_HEADER_LEN.toLong(), SEG_LEN.toLong(),
            MAX_KEYS.toLong(), MAX_COPIES.toLong(), PLAN_FLAT_LEN.toLong(), SAMPLE_LEN.toLong(),
            ONE_SHOT_LEAD_MS, SAMPLE_NONE.toLong(), FIELD_SPEC_LEN.toLong(), FIELD_COUNT.toLong(),
        )

        init {
            val core = LongArray(CONSTANTS.size)
            check(NanahoCore.rhythmConstants(core) == CONSTANTS.size && core.contentEquals(CONSTANTS)) {
                "nanaho_core rhythm layout mismatch"
            }
        }

        // Config slots (core `CFG_*`); the rest are described by [FIELD_SPECS].
        const val CFG_VERSION = 0
        const val CFG_AIDS = 1
        const val CFG_WHEN = 2
        const val CFG_WINDOW_START_CS = 3
        const val CFG_WINDOW_END_CS = 4
        const val CFG_CUE_FPS = 5
        const val CFG_ALLOW_MOTION = 6
        const val CFG_TARGET_RGB = 7
        const val CFG_ACCENT_RGB = 8
        const val CFG_ACCENT_OPACITY = 9
        const val CFG_ACCENT_SIZE = 10
        const val CFG_ACCENT_STYLE = 11
        const val CFG_ACCENT_READY_MS = 12
        const val CFG_ACCENT_LIGHT_BAR = 13
        const val CFG_HIGHWAY_RGB = 14
        const val CFG_HIGHWAY_OPACITY = 15
        const val CFG_HIGHWAY_SIZE = 16
        const val CFG_HIGHWAY_APPROACH_MS = 17
        const val CFG_HIGHWAY_SHAPE = 18
        const val CFG_HIGHWAY_SIDE = 19
        const val CFG_HIGHWAY_LANE = 20
        const val CFG_HIGHWAY_ZONE = 21
        const val CFG_BRACKETS_RGB = 22
        const val CFG_BRACKETS_OPACITY = 23
        const val CFG_BRACKETS_SIZE = 24
        const val CFG_BRACKETS_APPROACH_MS = 25
        const val CFG_BRACKETS_TRAVEL = 26
        const val CFG_BOUNCE_RGB = 27
        const val CFG_BOUNCE_OPACITY = 28
        const val CFG_BOUNCE_SIZE = 29
        const val CFG_BOUNCE_FALL_MS = 30
        const val CFG_PULSE_RGB = 31
        const val CFG_PULSE_OPACITY = 32
        const val CFG_PULSE_SIZE = 33
        const val CFG_PULSE_HOLD_MS = 34
        const val CFG_PULSE_FADE_MS = 35
        const val CFG_RING = 36
        const val CFG_RING_APPROACH_MS = 37
        const val CFG_RING_RGB = 38
        const val CFG_RING_OPACITY = 39
        const val CFG_RING_WIDTH = 40
        const val CFG_RING_START = 41
        const val CFG_TARGET_COUNT = 42
        const val CFG_TARGETS = 43

        const val ACCENT_UNDERLINE = 0
        const val ACCENT_BOX = 1
        const val ACCENT_DIGITS = 2

        /** Note shapes in `CFG_HIGHWAY_SHAPE` order. */
        const val SHAPE_CAPSULE = 0
        const val SHAPE_BAR = 1
        const val SHAPE_DISC = 2
        const val SHAPE_RING = 3
        const val SHAPE_DIAMOND = 4
        const val SHAPE_CHEVRON = 5
        const val SHAPE_STAR = 6
        const val SHAPE_COUNT = 7

        /** Moving-aid frame-rate presets (core `CUE_FPS_PRESETS`; 0 = the display rate). */
        val CUE_FPS_PRESETS = intArrayOf(30, 60, 0)

        /** [drawnAids] flag: the approach circle is drawn. */
        const val DRAWN_RING = 1 shl 8

        const val AID_ACCENT = 1
        const val AID_HIGHWAY = 2
        const val AID_BRACKETS = 4
        const val AID_BOUNCE = 8
        const val AID_PULSE = 16
        const val WHEN_EVERY_SECOND = 0
        const val WHEN_TARGETS = 1

        /** Runtime env bits for [CuePlan.plan]. */
        const val ENV_REDUCED_MOTION = 1
        const val ENV_SYNC_VOID = 2

        // Flat plan: header, then [SEG_LEN] ints per segment from [PLAN_HEADER_LEN].
        const val PLAN_COUNT = 0
        const val PLAN_VALID_FOR = 1
        const val PLAN_FLAGS = 2
        /** 1 = valid until an input changes; 0 = valid for [PLAN_VALID_FOR] ms. */
        const val PLAN_NEVER = 3
        const val PLAN_REDUCED = 1
        const val PLAN_SYNC_VOID = 2
        const val SEG_ELEMENT = 0
        const val SEG_PROP = 1
        const val SEG_FLAGS = 2
        const val SEG_COPIES = 3
        const val SEG_COUNT = 4
        const val SEG_PERIOD_MS = 5
        const val SEG_ORIGIN = 6
        const val SEG_KEY_COUNT = 7
        const val SEG_KEYS = 8
        const val SEG_EMPH = 1

        const val EL_ACCENT = 0
        const val EL_READY = 1
        const val EL_NOTE = 2
        const val EL_BRACKET = 3
        const val EL_BRACKET_FLASH = 4
        const val EL_DOT = 5
        const val EL_FLOOR_FLASH = 6
        const val EL_PIP = 7
        const val EL_RING = 8
        const val PROP_OPACITY = 0
        const val PROP_TX = 1
        const val PROP_TY = 2
        const val PROP_SCALE = 3
        const val EASE_LINEAR = 0
        const val EASE_STEP = 1
        const val EASE_QUAD_IN = 2
        const val EASE_QUAD_OUT = 3

        const val TARGET_ERR_EMPTY = -1
        const val TARGET_ERR_FORMAT = -2
        const val TARGET_ERR_SECONDS = -3
        const val TARGET_ERR_RANGE = -4
        const val TARGET_ERR_DUPLICATE = -5
        const val TARGET_ERR_FULL = -6

        /** Window presets of every setup screen, `startCs to endCs` (core `WINDOW_PRESETS`). */
        val WINDOW_PRESETS = listOf(90 to 80, 95 to 85, 0 to 90, 95 to 80, 50 to 40)

        /** `[slot, kind, min, max, step, default]` per field, flat, in slot order (controls build from it). */
        val FIELD_SPECS: IntArray = IntArray(FIELD_COUNT * FIELD_SPEC_LEN).also {
            check(NanahoCore.rhythmFieldSpecs(it) == it.size) { "nanaho_core rhythm field specs mismatch" }
        }

        fun sanitize(packed: IntArray): IntArray = IntArray(CONFIG_LEN).also { NanahoCore.rhythmSanitize(packed, it) }

        /** The aid bits drawn under [env] (core `drawn_aids`), `| DRAWN_RING` when the approach circle is. */
        fun drawnAids(config: IntArray, env: Int): Int = NanahoCore.drawnAids(config, env)

        /** `[min, max, step, default]` of config slot [slot] (core `FIELD_SPECS`), or null. */
        fun fieldRange(slot: Int): IntArray? {
            var i = 0
            while (i < FIELD_COUNT) {
                val b = i * FIELD_SPEC_LEN
                if (FIELD_SPECS[b] == slot) return intArrayOf(FIELD_SPECS[b + 2], FIELD_SPECS[b + 3], FIELD_SPECS[b + 4], FIELD_SPECS[b + 5])
                i++
            }
            return null
        }

        /** The targets of a packed config (seconds left, descending as the core sorts them). */
        fun targets(config: IntArray): IntArray {
            val n = config.getOrElse(CFG_TARGET_COUNT) { 0 }.coerceIn(0, MAX_TARGETS)
            return IntArray(n) { config[CFG_TARGETS + it] }
        }

        /**
         * A copy of [config] with [changes] (slot to value) and, when given, [targets]
         * replacing the list; sanitized by the core.
         */
        fun with(config: IntArray, changes: Map<Int, Int> = emptyMap(), targets: IntArray? = null): IntArray {
            val next = config.copyOf(CONFIG_LEN)
            for ((slot, v) in changes) if (slot in 0 until CONFIG_LEN) next[slot] = v
            if (targets != null) {
                val n = minOf(targets.size, MAX_TARGETS)
                next[CFG_TARGET_COUNT] = n
                for (j in 0 until MAX_TARGETS) next[CFG_TARGETS + j] = if (j < n) targets[j] else 0
            }
            return sanitize(next)
        }

        val DEFAULT: IntArray get() = sanitize(IntArray(0))

        /** A typed target (`MM:SS`): seconds left in BATTLE, or a negative `TARGET_ERR_*`. */
        fun parseTarget(text: String): Int = NanahoCore.parseTargetUtf8(text.encodeToByteArray())

        /** 0 when [seconds] can join [existing], else a negative `TARGET_ERR_*`. */
        fun targetAddCheck(existing: IntArray, seconds: Int): Int = NanahoCore.targetAddCheck(existing, seconds)

        /** A sanitized window pair (`:90-:80` when invalid), its width and contact (ms into the second). */
        data class Window(val startCs: Int, val endCs: Int, val widthMs: Int, val centreMs: Int, val crosses: Boolean)

        fun windowGeometry(startCs: Int, endCs: Int): Window {
            val out = IntArray(5)
            NanahoCore.windowGeometry(startCs, endCs, out)
            return Window(out[0], out[1], out[2], out[3], out[4] != 0)
        }

        /**
         * One host's cue plan in reusable arrays: [plan] once, then draw from
         * [flat] until [validUntilMs] (or a config / battle-time / clock change).
         * [sample] and [nextMotion] re-plan inside the core, so they read the
         * config copied here. Nothing allocates per call; one thread only.
         */
        class CuePlan {
            val flat = IntArray(PLAN_FLAT_LEN)
            val samples = IntArray(SAMPLE_LEN)
            private val config = IntArray(CONFIG_LEN)
            private var battleStartMs = 0L
            private var env = 0

            var tMs = Long.MIN_VALUE
                private set

            val segmentCount: Int get() = flat[PLAN_COUNT]

            /** Display ms to plan again at; null = never (header [PLAN_NEVER], so a finite
             * deadline is never read as "never"; saturates at `Long.MAX_VALUE`). */
            val validUntilMs: Long?
                get() {
                    if (flat[PLAN_NEVER] != 0) return null
                    val wait = flat[PLAN_VALID_FOR].toLong()
                    return if (tMs > Long.MAX_VALUE - wait) Long.MAX_VALUE else tMs + wait
                }

            /** Plans at display instant [tMs]; the ints written into [flat]. */
            fun plan(tMs: Long, battleStartMs: Long, config: IntArray, env: Int): Int {
                NanahoCore.rhythmSanitize(config, this.config)
                this.tMs = tMs
                this.battleStartMs = battleStartMs
                this.env = env
                return NanahoCore.cuePlan(tMs, battleStartMs, this.config, env, flat).also { check(it >= 0) }
            }

            /** Every element copy's value at [atMs] into [samples] ([SAMPLE_NONE] = not drawn); the count. */
            fun sample(atMs: Long): Int = NanahoCore.cueSample(tMs, battleStartMs, config, env, atMs, samples)

            /** [atMs] while something moves, else the next motion start; `Long.MAX_VALUE` = never
             * (a later instant is at most `Long.MAX_VALUE - 1`). */
            fun nextMotion(atMs: Long): Long = NanahoCore.cueNextMotion(tMs, battleStartMs, config, env, atMs)
        }
    }
}
