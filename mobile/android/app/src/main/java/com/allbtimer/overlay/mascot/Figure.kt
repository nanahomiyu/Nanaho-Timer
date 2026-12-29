package com.allbtimer.overlay.mascot

import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/*
 * Her figure, played as the animators made it (no views, no clock of its own).
 * The figure follows `ui/src/mascot/live/figure.ts` and the expression, selection
 * and staging rules in `expression.ts`, `mascotModel.ts` and `staging.ts`.
 * The animation state in `SpineState.kt` supplies every bone pose. Only the
 * face parts and gaze change on top.
 */

const val FIGURE_FORMAT = "nanaho-figure/2"

/* ----------------------------------------------------------- expression */

enum class Brow(val key: String) { CALM("calm"), FIRM("firm"), WORRIED("worried") }
enum class Eyes(val key: String) {
    EYE1("eye1"), HALF("half"), EYE3("eye3"), EYE4("eye4"), STAR("star"),

    /** Half-lidded with the sparkle: a blink's only. */
    STAR_HALF("starHalf"),
}
enum class Mouth(val key: String) { SOFT("soft"), OPEN("open"), STRAIGHT("straight"), WRY("wry") }

/** A brow, eyes, the mouth shape she talks with and the one she rests in (expression.ts FaceSpec). */
class FaceSpec(val brows: Brow, val eyes: Eyes, val mouth: Mouth, val rest: Mouth = mouth)

/** Faces in `expression.ts` order. The cheek flag controls blush independently of the face. */
enum class Face(val spec: FaceSpec) {
    CALM(FaceSpec(Brow.CALM, Eyes.EYE1, Mouth.SOFT)),
    BEAM(FaceSpec(Brow.CALM, Eyes.EYE4, Mouth.SOFT)),
    CROSS(FaceSpec(Brow.FIRM, Eyes.EYE1, Mouth.OPEN)),
    DOWNCAST(FaceSpec(Brow.WORRIED, Eyes.EYE1, Mouth.STRAIGHT)),
    STARTLED(FaceSpec(Brow.CALM, Eyes.EYE1, Mouth.OPEN, Mouth.WRY)),
    PAINED(FaceSpec(Brow.WORRIED, Eyes.EYE4, Mouth.OPEN, Mouth.STRAIGHT)),
    DREAMY(FaceSpec(Brow.CALM, Eyes.EYE3, Mouth.SOFT)),
    BASHFUL(FaceSpec(Brow.WORRIED, Eyes.EYE4, Mouth.SOFT)),
    UNSURE(FaceSpec(Brow.WORRIED, Eyes.EYE1, Mouth.OPEN, Mouth.WRY)),
    SULKY(FaceSpec(Brow.FIRM, Eyes.HALF, Mouth.SOFT)),
    FIRM(FaceSpec(Brow.FIRM, Eyes.EYE1, Mouth.SOFT)),
    WRY(FaceSpec(Brow.WORRIED, Eyes.EYE1, Mouth.SOFT)),
    HUM(FaceSpec(Brow.CALM, Eyes.EYE3, Mouth.OPEN)),
    EARNEST(FaceSpec(Brow.CALM, Eyes.EYE1, Mouth.STRAIGHT)),
    BRIGHT(FaceSpec(Brow.CALM, Eyes.STAR, Mouth.SOFT));

    val key: String = name.lowercase()

    companion object {
        fun of(key: String?): Face? = entries.firstOrNull { it.key == key }
    }
}

enum class Gesture {
    NOD, SHAKE, PONDER, CHEER, READY, DEMURE, STARTLE, STANCE1, STANCE2, STANCE3;

    val key: String = name.lowercase()

    companion object {
        fun of(key: String?): Gesture? = entries.firstOrNull { it.key == key }
    }
}

/** Blink over a face's eyes (pose.ts blinkFace): open and sparkling eyes shut, then half open (the sparkle stays); half-lidded, shut and smiling ones never blink. */
fun blinkFace(eyes: Eyes, phase: Int): Eyes = when {
    phase == 0 || eyes != Eyes.EYE1 && eyes != Eyes.STAR -> eyes
    phase == 2 -> Eyes.EYE3
    else -> if (eyes == Eyes.STAR) Eyes.STAR_HALF else Eyes.HALF
}

/* --------------------------------------------------------------- figure */

class FigureParts(
    val bones: Map<String, List<String>>,
    val clips: Map<String, List<String>>,
    val faceSlots: List<String>,
    val brows: Map<String, List<Pair<String, String>>>,
    val eyes: Map<String, List<Pair<String, String>>>,
    val mouths: Map<String, Map<String, List<Pair<String, String>>>>,
    val blush: List<Pair<String, String>>,
)

class Figure(val data: SkeletonData, val parts: FigureParts, val idle: Animation, val chains: Map<Gesture, Array<Animation>>) {
    val idleS: Double get() = idle.duration

    /** The range every clip keys on the face-turn control ([x0, x1, y0, y1] from setup, 0 included): the gaze stays inside it. */
    val faceRange: DoubleArray = parts.bones["face"]?.singleOrNull()?.let { keyedTranslateRange(data, it) } ?: DoubleArray(4)

    companion object {
        /** Parses figure.json (call off the main thread: about 490 KB). */
        fun load(text: String): Figure = load(MiniJson.parse(text))

        @Suppress("UNCHECKED_CAST")
        fun load(raw: Any?): Figure {
            val p = raw as? Map<String, Any?>
            if (p == null || p["format"] != FIGURE_FORMAT || p["atlas"] !is String) throw SpineFormatException("not a $FIGURE_FORMAT figure")
            val data = loadSkeletonData(p["skeleton"], parseAtlas(p["atlas"] as String))
            val partsRaw = p["parts"] as? Map<String, Any?> ?: throw SpineFormatException("figure: no parts")
            fun names(v: Any?): List<String> = when (v) {
                is String -> listOf(v)
                is List<*> -> v.map { it as String }
                else -> emptyList()
            }
            fun pairs(v: Any?): List<Pair<String, String>> = (v as? List<*>)?.map { (it as List<*>).let { q -> q[0] as String to q[1] as String } } ?: emptyList()
            val bones = (partsRaw["bones"] as Map<String, Any?>).mapValues { names(it.value) }
            val clips = (partsRaw["clips"] as Map<String, Any?>).mapValues { names(it.value) }
            val face = partsRaw["face"] as Map<String, Any?>
            val parts = FigureParts(
                bones, clips, names(face["slots"]),
                (face["brows"] as Map<String, Any?>).mapValues { pairs(it.value) },
                (face["eyes"] as Map<String, Any?>).mapValues { pairs(it.value) },
                (face["mouths"] as Map<String, Any?>).mapValues { m -> (m.value as Map<String, Any?>).mapValues { pairs(it.value) } },
                pairs(face["blush"]),
            )
            fun clip(n: String) = data.animations[n] ?: throw SpineFormatException("figure: clip $n missing")
            val chains = LinkedHashMap<Gesture, Array<Animation>>()
            for ((g, ns) in clips) {
                if (g == "idle") continue
                Gesture.of(g)?.let { chains[it] = ns.map(::clip).toTypedArray() }
            }
            if (chains[Gesture.NOD] == null) throw SpineFormatException("figure: no nod")
            return Figure(data, parts, clip(clips["idle"]!!.first()), chains)
        }
    }
}

/** figure.ts keyedTranslateRange: the min / max every clip keys on `bone`'s translation ([x0, x1, y0, y1]). */
fun keyedTranslateRange(data: SkeletonData, bone: String): DoubleArray {
    val r = DoubleArray(4)
    for (a in data.animations.values) for (tl in a.timelines) {
        if (tl !is VectorTimeline || tl.scale || data.bones[tl.bone].name != bone) continue
        var i = 0
        while (i < tl.frames.size) {
            r[0] = min(r[0], tl.frames[i + 1].toDouble())
            r[1] = max(r[1], tl.frames[i + 1].toDouble())
            r[2] = min(r[2], tl.frames[i + 2].toDouble())
            r[3] = max(r[3], tl.frames[i + 2].toDouble())
            i += 3
        }
    }
    return r
}

/** A motion's clip lengths (actor.ts motionClips): `loop` and `end` 0 for a motion without a loop. */
fun motionClips(fig: Figure, g: Gesture): MotionClips {
    val c = fig.chains[g]
    fun s(i: Int) = c?.getOrNull(i)?.duration ?: 0.0
    return MotionClips(s(0), s(1), s(2))
}

/** Gaze: -1..1 each way (right and up positive, from her head), and its weight 0..1. */
class Look(@JvmField var dx: Double = 0.0, @JvmField var dy: Double = 0.0, @JvmField var w: Double = 0.0)

/** Gaze reach in skeleton units at full weight (figure.ts LOOK): the face-turn control and the pupils. */
const val LOOK_FACE_X = 22.0
const val LOOK_FACE_Y = 34.0
const val LOOK_EYE_X = 7.0
const val LOOK_EYE_Y = 13.0

/** Picture pacing (figure.ts pictureStep): every step while lively, every IDLE_DRAW_EVERY-th while she only idles. */
const val IDLE_DRAW_EVERY = 2

fun pictureStep(k: Long, lively: Boolean): Long = if (lively) k else k - (k % IDLE_DRAW_EVERY)

/** The gaze is still easing toward `want` (null: home) (figure.ts gazeMoving). */
fun gazeMoving(want: Look?, look: Look): Boolean {
    val tw = want?.w ?: 0.0
    val tdx = want?.dx ?: look.dx
    val tdy = want?.dy ?: look.dy
    return abs(tw - look.w) > 0.02 || abs(tdx - look.dx) > 0.01 || abs(tdy - look.dy) > 0.01
}

/**
 * One figure on its own animation state (actor.ts FigureActor on its MotionTrack): the idle on
 * track 0, gestures as authored clips, the face parts and the gaze on top. No procedural bone
 * motion or blending. Every clip starts where the one before it
 * ends, and a loop is left by a hard cut into its end clip. Clock-injected: [update] advances
 * her animation; not stepping it holds her (a pause). One owner thread; allocates nothing per
 * frame once each face was seen.
 */
class FigureActor(private val fig: Figure) {
    val skeleton = Skeleton(fig.data)
    val state = AnimationState(AnimationStateData(fig.data))
    /** Seconds of her clock the animation has advanced. */
    var now = 0.0
        private set
    private val faceBone: Bone?
    private val neck: Bone?
    private val lookBone: Bone?
    private val faceSlots: IntArray
    private val faceCache = HashMap<Int, Array<Attachment?>>()

    /** The motion staged now (null: the idle, or one released), and its current loop cycle (null: a motion without a loop). */
    private class Staged(val gesture: Gesture, var loop: TrackEntry?)

    /** A clip's place in its motion: 0 intro, 1 loop, 2 end. */
    private class Part(val gesture: Gesture, val i: Int)

    private var staged: Staged? = null
    /** The clip a line waits for (its intro, or the idle), until it is on stage. */
    private var awaited: TrackEntry? = null
    private val parts = HashMap<Animation, Part>().apply {
        for ((g, seq) in fig.chains) seq.forEachIndexed { i, clip -> put(clip, Part(g, i)) }
    }

    init {
        val b = fig.parts.bones
        fun one(k: String): Bone? = b[k]?.singleOrNull()?.let { skeleton.findBone(it) }
        faceBone = one("face")
        neck = one("neck")
        lookBone = one("look")
        faceSlots = fig.parts.faceSlots.map { skeleton.findSlotIndex(it) }.filter { it >= 0 }.toIntArray()
        state.setAnimation(0, fig.idle.name, true)
    }

    /** The part of a motion on stage (null: the idle). */
    private val part: Part? get() = state.getCurrent(0)?.let { parts[it.animation] }

    /** More than the idle shows. */
    val moving: Boolean get() = part != null

    /**
     * The motion on stage, from its staging (the end before it may still play) until its release
     * (null: the idle, a motion released, or one without a loop that has played through).
     */
    val motion: Gesture? get() = if (moving) staged?.gesture else null

    /** The motion staged last (or the idle, after [release]) has not begun: what was on stage still comes to its end. */
    val waiting: Boolean get() = awaited != null

    /**
     * Her expression holds: an intro still plays that a later line, or none, follows. The next
     * expression comes with the clip after it, so her face and her body always change together.
     */
    val held: Boolean get() = waiting && part?.i == 0

    /** She takes a tap: no intro and no end clip plays (she stands on the idle or in a loop). */
    val open: Boolean get() = part.let { it == null || it.i == 1 }

    /**
     * What is on stage comes to its end, and whatever was to follow it is off: an intro plays to
     * its end, then its end clip; a loop cuts to its end clip now; an end clip plays out. Returns
     * the seconds that takes (0: the idle).
     */
    private fun finish(): Double {
        val on = part ?: return 0.0
        var cur = state.getCurrent(0)!!
        val end = fig.chains[on.gesture]!!.getOrNull(2)
        if (on.i == 1) cur = state.setAnimation(0, end!!.name, false)
        state.clearNext(cur)
        var left = cur.animation.duration - cur.trackTime
        if (on.i == 0 && end != null) left += state.addAnimation(0, end.name, false).animation.duration
        return max(0.0, left)
    }

    /** Plays [clip] when what is on stage has finished (at once from the idle). */
    private fun follow(clip: Animation, loop: Boolean) {
        awaited = if (moving) state.addAnimation(0, clip.name, loop) else null
        if (awaited == null) state.setAnimation(0, clip.name, loop)
    }

    /**
     * Stages a line's motion (MotionTrack.stage): once what is on stage has finished ([finish]),
     * its intro, then its loop until another motion or [release], or the idle right after the
     * intro for a motion without a loop. The same motion again does the same. One staged before
     * that has not begun by then never shows.
     *
     * The seconds until its intro starts; null if the figure has no such motion.
     */
    fun stage(g: Gesture): Double? {
        val seq = fig.chains[g]
        if (seq.isNullOrEmpty()) return null
        val left = finish()
        follow(seq[0], false)
        val loop = seq.getOrNull(1)
        val entry = state.addAnimation(0, (loop ?: fig.idle).name, loop == null)
        staged = Staged(g, if (loop != null) entry else null)
        return left
    }

    /**
     * Back to the idle (MotionTrack.release): a line is over and none follows at once. What is on
     * stage finishes first ([finish]). The seconds until the idle is back.
     */
    fun release(): Double {
        staged = null
        if (!moving) return 0.0
        val left = finish()
        follow(fig.idle, true)
        return left
    }

    /** On the idle at once, whatever plays: for when nobody can see her (MotionTrack.settle). */
    fun rest() {
        staged = null
        awaited = null
        if (!moving) return
        state.tracks[0] = null
        state.setAnimation(0, fig.idle.name, true)
    }

    /**
     * Cuts straight to [g] on this frame with no waiting intro and no end clip (MotionTrack.cut),
     * used for text-only lines and setup guide steps.
     */
    fun cut(g: Gesture): Boolean {
        val seq = fig.chains[g]
        if (seq.isNullOrEmpty()) return false
        awaited = null
        state.tracks[0] = null
        state.setAnimation(0, seq[0].name, false)
        val loop = seq.getOrNull(1)
        val entry = state.addAnimation(0, (loop ?: fig.idle).name, loop == null)
        staged = Staged(g, if (loop != null) entry else null)
        return true
    }

    /** Cuts straight to the idle with no waiting intro or end clip. */
    fun cutToIdle() {
        rest()
    }

    /** Advances her animation by `dt` seconds. */
    fun update(dt: Double) {
        now += dt
        val s = staged
        val loop = s?.loop
        if (s != null && loop != null) {
            // Each loop cycle is an entry of its own, queued once the one before
            // it shows (a cycle's last frame holds until the next starts, never
            // wrapping for a frame).
            val cur = state.getCurrent(0)
            if (cur != null && cur.animation === loop.animation && cur.next == null) {
                s.loop = state.addAnimation(0, loop.animation.name, false)
            }
        }
        state.update(dt)
        if (state.getCurrent(0) === awaited) awaited = null
    }

    /** Per face slot (in faceSlots order) the attachment a face shows, built once per combination. */
    private fun faceMap(f: FaceSpec, eyes: Eyes, open: Int, cheek: Boolean): Array<Attachment?> {
        // 0: the face's rest mouth (its rest shape's first opening); 1-3: the talking shape's openings.
        val shape = if (open == 0) f.rest else f.mouth
        val n = if (open == 0) 1 else open
        val key = ((f.brows.ordinal * 8 + eyes.ordinal) * 8 + shape.ordinal) * 8 + n * 2 + if (cheek) 1 else 0
        return faceCache.getOrPut(key) {
            val p = fig.parts
            val pairs = ArrayList<Pair<String, String>>()
            pairs += p.brows[f.brows.key] ?: p.brows["calm"].orEmpty()
            pairs += p.eyes[eyes.key] ?: p.eyes["eye1"].orEmpty()
            pairs += (p.mouths[shape.key] ?: p.mouths["soft"])?.get("$n").orEmpty()
            if (cheek) pairs += p.blush
            val on = HashMap<Int, String>()
            for ((s, a) in pairs) on[skeleton.findSlotIndex(s)] = a
            Array(faceSlots.size) { i -> on[faceSlots[i]]?.let { skeleton.attachment(faceSlots[i], it) } }
        }
    }

    /** Poses the skeleton for this instant: the clips, the gaze, the face. World transforms are up to date after. */
    fun apply(face: FaceSpec, eyes: Eyes, open: Int, look: Look?, cheek: Boolean = false) {
        skeleton.setToSetupPose()
        state.apply(skeleton)
        finish(face, eyes, open, look, cheek)
    }

    /** Reduced motion: the idle's first pose and the face (nothing moves). */
    fun applyStill(face: FaceSpec, eyes: Eyes, open: Int, cheek: Boolean = false) {
        skeleton.setToSetupPose()
        for (tl in fig.idle.timelines) applyTimeline(tl, skeleton, 0.0, 1.0, Base.SETUP)
        finish(face, eyes, open, null, cheek)
    }

    private fun finish(face: FaceSpec, eyes: Eyes, open: Int, l: Look?, cheek: Boolean) {
        if (l != null && l.w > 0.001) {
            faceBone?.let {
                // Added to the clips' keys, clamped to the range they key (figure.ts finish).
                val r = fig.faceRange
                it.x = min(it.data.x + r[1], max(it.data.x + r[0], it.x + l.dy * LOOK_FACE_X * l.w))
                it.y = min(it.data.y + r[3], max(it.data.y + r[2], it.y - l.dx * LOOK_FACE_Y * l.w))
            }
            lookBone?.let {
                it.x = it.data.x + l.dy * LOOK_EYE_X * l.w
                it.y = it.data.y - l.dx * LOOK_EYE_Y * l.w
            }
        }
        val on = faceMap(face, eyes, open, cheek)
        for (i in faceSlots.indices) skeleton.slots[faceSlots[i]].attachment = on[i]
        skeleton.updateWorldTransform()
    }

    /** Her head (world units), for the gaze; false when the figure has none. */
    fun headWorld(out: DoubleArray): Boolean {
        val f = faceBone ?: neck ?: return false
        out[0] = f.worldX
        out[1] = f.worldY
        return true
    }
}

/* ------------------------------------------------------------ the model */

enum class TapRegion { BODY, HEAD, ORNAMENT }

/** mascotModel.ts regionAt (skeleton units, y up). */
fun regionAt(x: Double, y: Double): TapRegion {
    if (x >= -224 && x <= -96 && y >= 540 && y <= 700) return TapRegion.ORNAMENT
    if (y > 400 && x >= -240 && x <= 240) return TapRegion.HEAD
    return TapRegion.BODY
}

/** mascotModel.ts LineRule: when a clip plays. */
sealed class LineRule {
    object Pool : LineRule()
    class Season(val months: IntArray, val prio: Int) : LineRule()
    class Date(val date: String, val prio: Int) : LineRule()
    class Hour(val from: Int, val to: Int) : LineRule()
    class Head(val order: Int) : LineRule()
    object Ornament : LineRule()
    class Greet(val from: Int, val to: Int) : LineRule()
    class Cue(val utter: String) : LineRule()
    class Call(val moment: String) : LineRule()
    /** A kind this build does not know: never played. */
    object Unknown : LineRule()
}

class ClipMeta(
    val file: String,
    val duration: Double,
    /** Her mouth per 1/30 s ([mouthAt]). */
    val track: String,
    /** Subtitle pages per locale; empty on a cue (the line it voices is its text). */
    val pages: Map<String, List<String>>,
    val turns: DoubleArray,
    val rule: LineRule,
)

class MascotManifest(
    val viewX: Double, val viewY: Double, val viewW: Double, val viewH: Double,
    val clips: Map<String, ClipMeta>,
    /** Her silhouette: [x, y, w, h] cells of a hitW x hitH grid over her box. */
    val hitW: Int, val hitH: Int, val hitRects: IntArray,
) {
    companion object {
        @Suppress("UNCHECKED_CAST")
        fun parse(text: String): MascotManifest {
            val m = MiniJson.parse(text) as Map<String, Any?>
            if (m["format"] != "nanaho-mascot/3") throw SpineFormatException("not a nanaho-mascot/3 manifest")
            val box = m["box"] as Map<String, Any?>
            val view = box["view"] as Map<String, Any?>
            val clips = LinkedHashMap<String, ClipMeta>()
            for ((id, raw) in m["clips"] as Map<String, Any?>) {
                val c = raw as Map<String, Any?>
                val r = c["rule"] as Map<String, Any?>
                val int = { k: String -> (r[k] as Double).toInt() }
                val rule = when (r["kind"]) {
                    "pool" -> LineRule.Pool
                    "season" -> LineRule.Season((r["months"] as List<*>).map { (it as Double).toInt() }.toIntArray(), int("prio"))
                    "date" -> LineRule.Date(r["date"] as String, int("prio"))
                    "hour" -> LineRule.Hour(int("from"), int("to"))
                    "head" -> LineRule.Head(int("order"))
                    "ornament" -> LineRule.Ornament
                    "greet" -> LineRule.Greet(int("from"), int("to"))
                    "cue" -> LineRule.Cue(r["utter"] as String)
                    "call" -> LineRule.Call(r["moment"] as String)
                    else -> LineRule.Unknown
                }
                clips[id] = ClipMeta(
                    c["file"] as String, c["duration"] as Double, c["track"] as String,
                    (c["pages"] as? Map<String, Any?>)?.mapValues { p -> (p.value as List<*>).map { it as String } } ?: emptyMap(),
                    (c["turns"] as? List<*>)?.map { it as Double }?.toDoubleArray() ?: DoubleArray(0),
                    rule,
                )
            }
            val hit = box["hit"] as? Map<String, Any?>
            val rects = (hit?.get("rects") as? List<*>)?.flatMap { (it as List<*>).map { v -> (v as Double).toInt() } }?.toIntArray() ?: IntArray(0)
            return MascotManifest(
                view["x"] as Double, view["y"] as Double, view["width"] as Double, view["height"] as Double, clips,
                (hit?.get("w") as? Double)?.toInt() ?: 0, (hit?.get("h") as? Double)?.toInt() ?: 0, rects,
            )
        }
    }

    /** Whether her silhouette covers a point of her box (fractions, y down). */
    fun hits(fx: Double, fy: Double): Boolean {
        if (hitW <= 0 || hitH <= 0) return false
        val x = fx * hitW
        val y = fy * hitH
        var i = 0
        while (i + 3 < hitRects.size) {
            if (x >= hitRects[i] && x < hitRects[i] + hitRects[i + 2] && y >= hitRects[i + 1] && y < hitRects[i + 1] + hitRects[i + 3]) return true
            i += 4
        }
        return false
    }
}

/** mascotModel.ts TapMemory: [played] holds the special rows (date / season) said this session. */
class TapMemory(
    val headTaps: Int = 0,
    val last: String? = null,
    val queue: List<String> = emptyList(),
    val played: List<String> = emptyList(),
)

/** Parse the debug tap history from `played=a,b;queue=c,d`. */
fun parseTapMemory(text: String): TapMemory {
    val parts = text.split(';').associate { it.substringBefore('=').trim() to it.substringAfter('=', "").split(',').map(String::trim).filter(String::isNotEmpty) }
    return TapMemory(queue = parts["queue"].orEmpty(), played = parts["played"].orEmpty())
}

/** `from` <= hour < `to`, wrapping past midnight (23 to 6). */
fun inHours(h: Int, from: Int, to: Int): Boolean = if (from <= to) h >= from && h < to else h >= from || h < to

/**
 * mascotModel.ts specialsFor: today's special rows in the order they play, the
 * highest priority first, a day before a season on a tie, then id.
 */
fun specialsFor(clips: Map<String, ClipMeta>, month: Int, day: Int): List<String> {
    val md = "%02d-%02d".format(java.util.Locale.ROOT, month, day)
    fun prio(r: LineRule) = when (r) { is LineRule.Date -> r.prio; is LineRule.Season -> r.prio; else -> 0 }
    fun rank(r: LineRule) = if (r is LineRule.Date) 0 else 1
    return clips.entries.filter { e ->
        when (val r = e.value.rule) {
            is LineRule.Date -> r.date == md
            is LineRule.Season -> month in r.months
            else -> false
        }
    }.sortedWith(compareBy<Map.Entry<String, ClipMeta>>({ -prio(it.value.rule) }, { rank(it.value.rule) }, { it.key })).map { it.key }
}

/** mascotModel.ts generalFor: every pool line and the hour line whose window holds now (none 16:00-16:59), by id. */
fun generalFor(clips: Map<String, ClipMeta>, hour: Int): List<String> =
    clips.entries.filter { e ->
        when (val r = e.value.rule) {
            is LineRule.Pool -> true
            is LineRule.Hour -> inHours(hour, r.from, r.to)
            else -> false
        }
    }.map { it.key }.sorted()

/** `chooseLine` in `mascotModel.ts` uses local time. */
fun chooseLine(
    clips: Map<String, ClipMeta>, region: TapRegion, month: Int, day: Int, hour: Int, memory: TapMemory, rand: () -> Double,
): Pair<String?, TapMemory> {
    val entries = clips.entries.toList()
    if (region == TapRegion.ORNAMENT) {
        entries.firstOrNull { it.value.rule is LineRule.Ornament }?.let {
            return it.key to TapMemory(memory.headTaps, it.key, memory.queue, memory.played)
        }
    }
    if (region == TapRegion.HEAD || region == TapRegion.ORNAMENT) {
        val heads = entries.filter { it.value.rule is LineRule.Head }.sortedBy { (it.value.rule as LineRule.Head).order }
        if (heads.isNotEmpty()) {
            val id = heads[memory.headTaps % heads.size].key
            return id to TapMemory(memory.headTaps + 1, id, memory.queue, memory.played)
        }
    }
    val special = specialsFor(clips, month, day).firstOrNull { it !in memory.played }
    if (special != null) return special to TapMemory(memory.headTaps, special, memory.queue, memory.played + special)
    val eligible = generalFor(clips, hour)
    if (eligible.isEmpty()) return null to memory
    var queue = memory.queue.filter { it in eligible }.toMutableList()
    if (queue.isEmpty()) {
        queue = eligible.toMutableList()
        for (i in queue.size - 1 downTo 1) {
            val j = floor(rand() * (i + 1)).toInt()
            val t = queue[i]; queue[i] = queue[j]; queue[j] = t
        }
        if (queue.size > 1 && queue[0] == memory.last) queue.add(queue.removeAt(0))
    }
    val id = queue.removeAt(0)
    return id to TapMemory(memory.headTaps, id, queue, memory.played)
}

const val TRACK_RATE = 30

fun pageAt(turns: DoubleArray, t: Double): Int {
    var k = 0
    while (k < turns.size && t >= turns[k]) k++
    return k
}

/** Her mouth `t` s into a track (speech.ts mouthAt): the opening it names, 0 (her rest mouth) in a silence, before and after. */
fun mouthAt(track: String, t: Double): Int {
    if (t < 0) return 0
    val k = (track.getOrNull(floor(t * TRACK_RATE).toInt()) ?: '0') - '0'
    return if (k in 1..3) k else 0
}

/**
 * Eyes stay open for 1.5 to 2.5 s, shut for 0.05 to 0.1 s, then half shut for 0.05 s.
 * Return 0 for open, 1 for half shut and 2 for shut for a
 * blink that started `since` s ago and stays shut `shutS` s.
 */
fun blinkPhase(since: Double, shutS: Double): Int {
    if (since < 0 || since >= shutS + BLINK_HALF_S) return 0
    return if (since < shutS) 2 else 1
}

const val BLINK_HALF_S = 0.05

fun nextBlinkShut(rand: () -> Double): Double = 0.05 + rand() * 0.05

/** Seconds her eyes stay open after a blink. */
fun nextBlinkGap(rand: () -> Double): Double = 1.5 + rand()

fun introMs(text: String): Long = min(9000, max(4000, text.codePointCount(0, text.length) * 90)).toLong()

/** mascotModel.ts mascotPresence. */
enum class Presence { LIVE, PAUSED, ABSENT }

/**
 * Live while the setup screen is on screen; paused (kept as she was) while it is not; absent
 * when her assets are missing, she is hidden from the header or the window is too narrow.
 * The floating timer and the window focus never pause or remove her (a setup screen in view
 * beside the game keeps her live, and the overlay up does not quiet her).
 */
fun mascotPresence(available: Boolean, shown: Boolean, fits: Boolean, visible: Boolean): Presence {
    if (!available || !shown || !fits) return Presence.ABSENT
    return if (visible) Presence.LIVE else Presence.PAUSED
}

/** Seeded generator for reproducible poses. */
class Lcg(seed: Int) : () -> Double {
    private var s = seed.toLong() and 0xffffffffL
    override fun invoke(): Double {
        s = (s * 1664525L + 1013904223L) and 0xffffffffL
        return s / 4294967296.0
    }
}
