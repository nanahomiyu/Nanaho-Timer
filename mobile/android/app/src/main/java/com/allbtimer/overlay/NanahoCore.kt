package com.allbtimer.overlay

import java.io.File

/**
 * Kotlin facade over the shared Rust core (`core/bindings/jni`, spec
 * `docs/core-contracts.md`). Every timer rule lives there; this object only
 * declares the native entry points. Callers go through [SessionTimeline].
 *
 * The library is `libnanaho_jni.so`, cross-built per ABI by the Gradle
 * `cargoNdkBuild` task. JVM unit tests point the `nanaho.core.lib` system
 * property at a host-built dylib instead; it is copied to a fresh temp file
 * before loading because Robolectric loads this class once per sandbox
 * classloader and the JVM refuses to bind one native file to two loaders.
 */
object NanahoCore {
    init {
        val hostLib = System.getProperty("nanaho.core.lib")
        if (hostLib.isNullOrEmpty()) {
            System.loadLibrary("nanaho_jni")
        } else {
            val source = File(hostLib)
            val copy = File.createTempFile("nanaho_jni", "." + source.extension)
            copy.deleteOnExit()
            source.copyTo(copy, overwrite = true)
            System.load(copy.absolutePath)
        }
    }

    /** Byte layout of the `renderFrame` out buffer (mirrors `lib.rs`). */
    const val OUT_PHASE = 0
    const val OUT_OFFSET_COUNT = 1
    const val OUT_OFFSETS = 2
    const val FRAME_OFFSET_CAPACITY = 8
    const val OUT_TEXT_LEN = OUT_OFFSETS + FRAME_OFFSET_CAPACITY
    const val OUT_TEXT = OUT_TEXT_LEN + 1
    const val OUT_LEN = OUT_TEXT + 24

    /** `constants()` slots. */
    private const val CONSTANT_COUNT = 8 + 5 + 1

    /**
     * `[PREP, BATTLE, OFFSET_LIMIT, MAX_OFFSETS, CAL_LIMIT, CAL_STEP,
     * FRAME_OFFSET_CAPACITY, OUT_LEN, ...FPS_PRESETS, FPS_DEFAULT]`.
     */
    val constantTable: LongArray = LongArray(CONSTANT_COUNT).also {
        check(constants(it) == CONSTANT_COUNT) { "nanaho_core constants layout mismatch" }
        check(it[6] == FRAME_OFFSET_CAPACITY.toLong() && it[7] == OUT_LEN.toLong()) {
            "nanaho_core frame layout mismatch"
        }
    }

    @JvmStatic external fun constants(out: LongArray): Int

    /**
     * The per-frame call: fills [out] (length >= [OUT_LEN]) and returns the
     * remaining ms. Allocates nothing on either side.
     */
    @JvmStatic external fun renderFrame(
        nowMs: Long,
        battleStartMs: Long,
        showCentiseconds: Boolean,
        offsets: LongArray?,
        offsetCount: Int,
        out: ByteArray,
    ): Long

    @JvmStatic external fun formatTimer(remainingMs: Long, showCentiseconds: Boolean): String

    @JvmStatic external fun offsetSeconds(remainingMs: Long, offsetMs: Long): Int

    /**
     * Seconds field (0-59) of offset readout [offsetMs] at [nowMs] for the
     * battle at [battleStartMs]: one primitive call, no buffer (the setup
     * screen's live offset preview).
     */
    @JvmStatic external fun frameOffsetSeconds(nowMs: Long, battleStartMs: Long, offsetMs: Long): Int

    @JvmStatic external fun chooseBattleStartMs(
        yesterdayMs: Long,
        todayMs: Long,
        tomorrowMs: Long,
        nowMs: Long,
    ): Long

    @JvmStatic external fun scheduleNeedsRefresh(
        nowMs: Long,
        computedAtMs: Long,
        battleStartMs: Long,
    ): Boolean

    /**
     * `hour * 60 + minute`, or -1 outside the grammar. Text crosses as UTF-8
     * bytes with an explicit length (`encodeToByteArray()`), never as a JNI
     * string: modified UTF-8 is not UTF-8 and portable JNI does not promise a
     * terminator.
     */
    fun parseBattleTime(text: String): Int = parseBattleTimeUtf8(text.encodeToByteArray())

    /** Packed battle time, or -1 hour / -2 minute / -3 meridiem / -4 other. */
    fun composeBattleTime(hour12: String, minute: String, meridiem: String): Int =
        composeBattleTimeUtf8(hour12.encodeToByteArray(), minute.encodeToByteArray(), meridiem.encodeToByteArray())

    @JvmStatic private external fun parseBattleTimeUtf8(text: ByteArray?): Int

    @JvmStatic private external fun composeBattleTimeUtf8(hour12: ByteArray?, minute: ByteArray?, meridiem: ByteArray?): Int

    @JvmStatic external fun defaultBattleTime(localHour: Int): Int

    /** Canonical `hh:mm AM` text of a packed battle time, null when out of range. */
    @JvmStatic external fun battleTimeText(minutesOfDay: Int): String?

    @JvmStatic external fun sanitizeCalibrationMs(value: Double): Long

    @JvmStatic external fun sanitizeOverlayFps(value: Long): Long

    @JvmStatic external fun offsetInRange(offsetMs: Long): Boolean

    @JvmStatic external fun snapUtcMsToCentisecond(utcMs: Long): Long

    /**
     * Display instant of a raw clock reading (core `display_utc_ms`): floor
     * [utcNs] to ms, add the calibration [leadMs], centisecond snap.
     */
    @JvmStatic external fun displayUtcMs(utcNs: Long, leadMs: Long): Long

    /**
     * Frame grid (docs/core-contracts.md section 9): writes `[frameMs,
     * renderMs, nextFrameMs, waitNs]` into [out] (length >= 4) and returns
     * `renderMs` (`Long.MIN_VALUE`, nothing written, when [out] is short).
     * Allocates nothing; [FrameGrid] wraps it for the tick loop.
     */
    @JvmStatic external fun frameTick(utcNs: Long, leadMs: Long, fps: Long, out: LongArray): Long

    // ------------------------------------------------------------ time sync
    // docs/core-contracts.md section 10; SyncEngine.kt wraps these. Results
    // land in caller-owned arrays (doubles as raw IEEE bits), so no call here
    // allocates on either heap.

    /** `long[]` lengths of the sync out arrays (mirror `sync.rs`). */
    const val SYNC_STATUS_WORDS = 7
    const val SYNC_REPORT_WORDS = 7 + SYNC_STATUS_WORDS
    const val SYNC_MODEL_WORDS = 6
    const val SYNC_SNAPSHOT_WORDS = 4
    const val SYNC_POLL_WORDS = 3

    /** [syncName] kinds. */
    const val NAME_HOST = 0
    const val NAME_FAMILY = 1
    const val NAME_ROUND_KIND = 2
    const val NAME_STATE = 3
    const val NAME_REJECT = 4

    /** ASCII name of a core code into [out]; its length, or -1 when [out] is short. */
    @JvmStatic external fun syncName(kind: Int, code: Int, out: ByteArray): Int

    @JvmStatic external fun syncHostCount(): Int

    /** Cold-start family code of an IANA zone id (`auto` = 0 for null). */
    fun selectPoolByTz(tzId: String?): Int = selectPoolByTzUtf8(tzId?.encodeToByteArray())

    /** Family code a Sync Region value forces, or -1 (`detect` / unknown). */
    fun forcedFamily(region: String?): Int = forcedFamilyUtf8(region?.encodeToByteArray())

    @JvmStatic private external fun selectPoolByTzUtf8(tz: ByteArray?): Int

    @JvmStatic private external fun forcedFamilyUtf8(region: ByteArray?): Int

    /** The 48-byte NTP request for [t1WallNs] into [out]; 48, or -1 when short. */
    @JvmStatic external fun syncRequestPacket(t1WallNs: Long, out: ByteArray): Int

    /** NTP timestamp of [utcNs] into `out[at until at + 8]`; 8, or -1. */
    @JvmStatic external fun syncEncodeTimestamp(utcNs: Long, out: ByteArray, at: Int): Int

    /**
     * Validates `bytes[0 until len]` as the reply to a request sent at
     * [t1WallNs]: 0 ok (`out` = t2, t3, stratum, leap), 1 Kiss-o'-Death (`out`
     * = code as big-endian Int, backoff s), 2 rejected (`out[0]` = reason).
     */
    @JvmStatic external fun syncParseReply(bytes: ByteArray, len: Int, t1WallNs: Long, out: LongArray): Int

    /** Disciplined UTC ns at [mono] from a copied clock model: the per-frame read. */
    @JvmStatic external fun clockUtcNs(
        utcRef: Long,
        monoRef: Long,
        driftPpm: Double,
        slewStart: Long,
        slewEnd: Long,
        slewTotal: Long,
        mono: Long,
    ): Long

    @JvmStatic external fun syncEngineNew(mono: Long, wall: Long, detected: Int, forced: Int): Long
    @JvmStatic external fun syncEngineFree(handle: Long)
    @JvmStatic external fun syncEngineSeed(
        handle: Long,
        offsetMs: Double,
        uncertaintyMs: Double,
        driftPpm: Double,
        savedWallMs: Long,
        mono: Long,
        wall: Long,
    ): Boolean
    @JvmStatic external fun syncEngineSetDetected(handle: Long, detected: Int)
    @JvmStatic external fun syncEngineSetRegion(handle: Long, detected: Int, forced: Int)
    @JvmStatic external fun syncEngineRequestResync(handle: Long)
    @JvmStatic external fun syncEngineManualBusy(handle: Long): Boolean
    /** 0 send (`out` = host, token, timeoutMs), 1 round done, 2 wait (`out[0]` = until). */
    @JvmStatic external fun syncEnginePoll(handle: Long, now: Long, out: LongArray): Int
    @JvmStatic external fun syncEngineOnReply(
        handle: Long,
        token: Int,
        bytes: ByteArray,
        len: Int,
        t1Wall: Long,
        t1Mono: Long,
        t4Wall: Long,
        t4Mono: Long,
    ): Int
    @JvmStatic external fun syncEngineOnNoReply(handle: Long, token: Int)
    /**
     * A detected suspend of [sleptNs], noticed at monotonic [atMono];
     * [monoCounted] = the monotonic clock kept counting. Replies to requests
     * sent before [atMono] are refused from then on (spec 10.1).
     */
    @JvmStatic external fun syncEngineOnResume(handle: Long, sleptNs: Long, monoCounted: Boolean, atMono: Long): Boolean
    @JvmStatic external fun syncEngineClock(handle: Long, out: LongArray): Boolean
    @JvmStatic external fun syncEngineStatus(handle: Long, mono: Long, out: LongArray): Boolean
    @JvmStatic external fun syncEngineLastReport(handle: Long, out: LongArray): Boolean
    @JvmStatic external fun syncEngineSnapshot(handle: Long, mono: Long, wall: Long, out: LongArray): Boolean

    @JvmStatic external fun roundClockNew(mono: Long, wall: Long): Long
    @JvmStatic external fun roundClockFree(handle: Long)
    @JvmStatic external fun roundClockAddExchange(
        handle: Long,
        host: Int,
        t1Wall: Long,
        t1Mono: Long,
        t2: Long,
        t3: Long,
        t4Wall: Long,
        t4Mono: Long,
    ): Boolean
    /** `accepted | (applied ? 256 : 0)`. */
    @JvmStatic external fun roundClockEndRound(handle: Long): Int
    @JvmStatic external fun roundClockOnResume(handle: Long, sleptNs: Long, monoCounted: Boolean, atMono: Long): Boolean
    @JvmStatic external fun roundClockSeed(
        handle: Long,
        offsetMs: Double,
        uncertaintyMs: Double,
        driftPpm: Double,
        savedWallMs: Long,
        mono: Long,
        wall: Long,
    ): Boolean
    @JvmStatic external fun roundClockStatus(handle: Long, mono: Long, out: LongArray): Boolean
    @JvmStatic external fun roundClockUtcNs(handle: Long, mono: Long): Long

    // -------------------------------------------------------- customisation
    // docs/core-contracts.md sections 11-13; Customization.kt wraps these.
    // Colours are sRGB 0xRRGGBBAA in a Long (UNSET = -1); results land in
    // caller-owned arrays, so nothing here allocates.

    /**
     * `[UNSET, POSITION_SCALE, OUTLINE_BELOW_OPACITY_PCT, CONTRAST_LOW_X100,
     * RHYTHM_CONFIG_LEN, PLAN_FLAT_LEN, MAX_TARGETS, FONT_COUNT,
     * ...DIGIT_PRESETS(7), ...GROUND_PRESETS(8)]` into [out]; the count, or -1.
     */
    @JvmStatic external fun customConstants(out: LongArray): Int

    /** Timer face index of a stored id (unknown or invalid: 0, `inter`). */
    fun timerFontIndex(id: String?): Int = timerFontIndexUtf8(id?.encodeToByteArray())

    @JvmStatic private external fun timerFontIndexUtf8(id: ByteArray?): Int

    @JvmStatic external fun sanitizeRgba(value: Long): Long
    @JvmStatic external fun sanitizeGroundRgba(value: Long): Long
    @JvmStatic external fun sanitizeOpacityPct(value: Long): Long

    /**
     * Effective look of [surface] (0 overlay, 1 fullscreen, 2 PiP) into [out]
     * (length >= 6): `[font, digitRgba, groundRgba (alpha = opacity),
     * opacityPct, outline 0/1, contrastX100]`; 6, or -1 when [out] is short.
     */
    @JvmStatic external fun resolveLook(
        surface: Int,
        font: Int,
        digitRgba: Long,
        groundRgba: Long,
        opacityPct: Long,
        hostDigitRgba: Long,
        hostGroundRgba: Long,
        hostOpacityPct: Int,
        out: LongArray,
    ): Int

    @JvmStatic external fun contrastX100(aRgba: Long, bRgba: Long): Int
    @JvmStatic external fun sanitizeOffsetLayout(value: Long): Long
    @JvmStatic external fun sanitizeOffsetTags(value: Long): Long
    @JvmStatic external fun offsetTagsVisible(setting: Long, offsetCount: Long, surface: Int): Boolean

    @JvmStatic external fun sanitizePositionAxis(value: Long): Long
    @JvmStatic external fun positionFromPx(originPx: Long, areaPx: Long, boxPx: Long): Long
    @JvmStatic external fun positionToPx(fraction: Long, areaPx: Long, boxPx: Long): Long
    @JvmStatic external fun clampAxisPx(originPx: Long, areaPx: Long, boxPx: Long): Long

    // Rhythm aids v2 (section 13). Every cue call takes the packed config
    // (51 ints, or a 24-int v1 config the core migrates) and re-plans inside
    // the core, so the plan instant must be passed along with the sample one.

    /** `rhythm::CONSTANTS` (16 layout values) into [out]; the count, or -1. */
    @JvmStatic external fun rhythmConstants(out: LongArray): Int

    /** `FIELD_SPECS` flat, `[slot, kind, min, max, step, default]` per field; the count, or -1. */
    @JvmStatic external fun rhythmFieldSpecs(out: IntArray): Int

    /** Sanitized (or v1-migrated) packed config into [out]; the count, or -1. */
    @JvmStatic external fun rhythmSanitize(config: IntArray, out: IntArray): Int

    /** The flat cue plan at [tMs] into [out] (PLAN_FLAT_LEN is always enough); ints written, or -1. */
    @JvmStatic external fun cuePlan(tMs: Long, battleStartMs: Long, config: IntArray, env: Int, out: IntArray): Int

    /** Every element copy's value at [tMs] in the plan of [planTMs] into [out]; ints written, or -1. */
    @JvmStatic external fun cueSample(
        planTMs: Long,
        battleStartMs: Long,
        config: IntArray,
        env: Int,
        tMs: Long,
        out: IntArray,
    ): Int

    /** [tMs] while something moves, else the next motion start; `Long.MAX_VALUE` = never. */
    @JvmStatic external fun cueNextMotion(planTMs: Long, battleStartMs: Long, config: IntArray, env: Int, tMs: Long): Long

    /** Aid bits a surface draws under [env] (reduced motion: moving aids become the pulse), `| 1 shl 8` with the approach circle. */
    @JvmStatic external fun drawnAids(config: IntArray, env: Int): Int

    /** A typed target (UTF-8 `MM:SS`): seconds left, or a negative `TARGET_ERR_*`. */
    @JvmStatic external fun parseTargetUtf8(text: ByteArray): Int

    /** [seconds] can join [existing]: 0, else a negative `TARGET_ERR_*`. */
    @JvmStatic external fun targetAddCheck(existing: IntArray, seconds: Int): Int

    /** `[startCs, endCs, widthMs, centreMs, crosses 0/1]` of a window pair into [out]; 5, or -1. */
    @JvmStatic external fun windowGeometry(startCs: Int, endCs: Int, out: IntArray): Int

    // ------------------------------------------------------------ practice
    // docs/core-contracts.md section 14; Practice.kt wraps these. Sessions are
    // handles in the core's generation-checked table (0 = none); records land
    // in caller-owned arrays in the core's slot order, so a poll or a tap
    // allocates nothing.

    /** Layout constants (core `CONSTANTS` order, 16 longs) into [out]; false when short. */
    @JvmStatic external fun practiceConstants(out: LongArray): Boolean

    /** A new round (config sanitized by the core); 0 when every slot is taken. */
    @JvmStatic external fun practiceNew(seed: Int, minutes: Long, cooldown: Boolean, startCs: Long, endCs: Long): Long
    @JvmStatic external fun practiceFree(handle: Long)

    /** One schedule event at [elapsedMs] into [out] (EVENT_LEN); false for a bad handle or short array. */
    @JvmStatic external fun practicePoll(handle: Long, elapsedMs: Long, out: LongArray): Boolean

    /** A card tap into [out] (EVENT_LEN); false for a bad handle or short array. */
    @JvmStatic external fun practiceTap(handle: Long, slot: Long, elapsedMs: Long, out: LongArray): Boolean
    @JvmStatic external fun practiceState(handle: Long, out: LongArray): Boolean
    @JvmStatic external fun practiceReport(handle: Long, out: LongArray, histogram: IntArray): Boolean
    @JvmStatic external fun practiceRemainingMs(r0: Long, elapsedMs: Long): Long
    @JvmStatic external fun practiceBattleStartElapsed(r0: Long, elapsedMs: Long): Long
    @JvmStatic external fun practiceSanitize(minutes: Long, startCs: Long, endCs: Long, out: LongArray): Boolean

    /** Recommendations into [out] (4 x (code, a, b), zero padded); the count, or -1. */
    @JvmStatic external fun practiceRecommend(
        report: LongArray,
        calibrationMs: Long,
        highwayOn: Boolean,
        highwayApproachMs: Long,
        distraction: Int,
        out: LongArray,
    ): Int
    /** Judged taps more than the histogram range off for [report] (core `far_off_slots`). */
    @JvmStatic external fun practiceFarOff(report: LongArray): Long
    @JvmStatic external fun practiceCardElement(kind: Int): Int
    @JvmStatic external fun practiceCardHasEffect(kind: Int): Boolean

    /** Ints [distractionPlan] needs for a [sessionMs] round at [level] (0: an empty plan, nothing to size). */
    @JvmStatic external fun distractionCapacity(level: Int, sessionMs: Long): Int

    /** The plan into [out] (8 ints per event); the event count, or -1 when [out] is short. */
    @JvmStatic external fun distractionPlan(seed: Int, level: Int, sessionMs: Long, out: IntArray): Int
}
