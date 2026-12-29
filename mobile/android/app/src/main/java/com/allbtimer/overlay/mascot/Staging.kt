package com.allbtimer.overlay.mascot

/*
 * How she stages a line: Kotlin port of
 * ui/src/mascot/staging.ts. Each line names a motion, a face, the cheek, how
 * the mouth moves; a blank (null) motion or
 * face keeps what is on screen. The records use the `nanaho-staging/2`
 * format in `assets/mascot/staging.json`.
 *
 * A motion plays its intro once, then loops while the line is visible. Closing the
 * line starts the end clip as soon as the intro finishes. Return to idle after
 * the end clip, or straight after the intro if the motion has no loop. Clips never blend.
 */

const val STAGING_FORMAT = "nanaho-staging/2"

/** The staging word for her base loop (a record's `motion`: release what plays). */
private const val IDLE_MOTION = "idle"

/** What a record does to her body (staging.ts `motion`; Apple's `MascotMotion`). A null motion keeps what plays. */
sealed interface StageMotion {
    /** Back to her idle: what plays is released. */
    data object Idle : StageMotion

    /** One of her gestures, staged at her clock's current grid step. */
    data class Play(val gesture: Gesture) : StageMotion

    companion object {
        /** A staging word: `idle` or a gesture key; null for anything else. */
        fun of(key: String): StageMotion? = if (key == IDLE_MOTION) Idle else Gesture.of(key)?.let(::Play)
    }
}

enum class MouthRule(val key: String) {
    /** Moves with her voice while it plays, else with the text as it types out ([Talk]). */
    TALK("talk"),
    /** Closed for the whole line. */
    SHUT("shut");

    companion object {
        fun of(key: Any?): MouthRule? = entries.firstOrNull { it.key == key }
    }
}

class StageRecord(
    /** null: keep the motion on screen. */
    val motion: StageMotion?,
    /** null: keep the face on screen. */
    val face: Face?,
    val cheek: Boolean,
    val mouth: MouthRule,
    /** Optional cue for the opening of a spoken line. */
    val cue: String? = null,
)

/** A line nobody staged: her calm self, the body still. */
val UNSTAGED = StageRecord(null, null, false, MouthRule.TALK)

class Staging(
    val arrival: StageRecord,
    /** By i18n key (wizard and setup-screen lines). */
    val lines: Map<String, StageRecord>,
    /** Voice lines by clip ID. */
    val clips: Map<String, StageRecord>,
) {
    companion object {
        fun parse(text: String): Staging = load(MiniJson.parse(text))

        @Suppress("UNCHECKED_CAST")
        fun load(raw: Any?): Staging {
            val s = raw as? Map<String, Any?>
            if (s == null || s["format"] != STAGING_FORMAT) throw SpineFormatException("not a $STAGING_FORMAT table")
            fun map(o: Any?, what: String): Map<String, StageRecord> =
                ((o as? Map<String, Any?>) ?: emptyMap()).mapValues { record(it.value, "$what ${it.key}") }
            // The table's `idle` weights (her old idle variety) are not read: her motions come only with a line.
            return Staging(record(s["arrival"], "arrival"), map(s["lines"], "line"), map(s["clips"], "clip"))
        }

        @Suppress("UNCHECKED_CAST")
        private fun record(raw: Any?, where: String): StageRecord {
            val r = raw as? Map<String, Any?> ?: throw SpineFormatException("staging: $where")
            val word = r["motion"] as String?
            val motion = word?.let { StageMotion.of(it) ?: throw SpineFormatException("staging: $where motion $it") }
            val faceKey = r["face"] as String?
            val face = faceKey?.let { Face.of(it) ?: throw SpineFormatException("staging: $where face $it") }
            val mouth = MouthRule.of(r["mouth"]) ?: throw SpineFormatException("staging: $where mouth")
            return StageRecord(motion, face, r["cheek"] == true, mouth, (r["cue"] as? String)?.takeIf { it.isNotEmpty() })
        }
    }
}

/** The face and cheek a record shows for its whole line (one face per line), or null: keep (staging.ts recordFace). */
fun recordFace(r: StageRecord): Pair<Face, Boolean>? = r.face?.let { it to r.cheek }

/** A motion's clip lengths (s): `loop` and `end` 0 for a motion without a loop. */
class MotionClips(val intro: Double, val loop: Double, val end: Double)

enum class SegmentKind(val key: String) { INTRO("intro"), LOOP("loop"), END("end"), IDLE("idle") }

/** One clip on her track: seconds after the motion started that it starts, and ends (POSITIVE_INFINITY: the idle after). */
class Segment(val kind: SegmentKind, val from: Double, val to: Double)

/**
 * The clips her body plays for a line of `lineS` seconds (stage.ts stageTimeline, pure): the
 * intro once, whole; its loop while the line shows; the end clip at once when it closes; the
 * idle when the end has played. A motion without a loop plays its intro and goes back to the
 * idle, whatever the line does.
 */
fun stageTimeline(c: MotionClips, lineS: Double): List<Segment> {
    val out = ArrayList<Segment>(4)
    var at = c.intro
    out += Segment(SegmentKind.INTRO, 0.0, at)
    if (c.loop > 0) {
        if (lineS > at) {
            out += Segment(SegmentKind.LOOP, at, lineS)
            at = lineS
        }
        out += Segment(SegmentKind.END, at, at + c.end)
        at += c.end
    }
    out += Segment(SegmentKind.IDLE, at, Double.POSITIVE_INFINITY)
    return out
}

/** Seconds from the motion's start until the idle is back. */
fun backOnIdle(c: MotionClips, lineS: Double): Double = stageTimeline(c, lineS).last().from
