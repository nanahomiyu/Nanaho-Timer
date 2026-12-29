package com.allbtimer.overlay.mascot

import android.os.SystemClock
import android.util.Log

/** The guide's line typing out: its length ([Talk.length]) and start (uptime ms; -inf once a press showed it whole). */
data class GuideTalk(val len: Int, val at: Double)

/**
 * Her stage in guide mode (the setup wizard's figure; the desktop MascotStage
 * `guide` prop): no lines of her own, no taps, no intros, no greeting. Each step
 * stages its line's record once per guide run (a remount, such as the Activity
 * recreated by a language switch, never stages or voices it again): its face
 * holds for the whole step, its motion loops until the next step, which waits for this one's
 * end; a record naming a `cue` (the welcome alone) plays that short cue as its motion begins, once per run
 * of the guide (going Back to it types the line without her voice), never
 * with her voice off or the ringer silent, her mouth on the cue's track while it plays
 * and shut after (a cue without its sound after [MascotStageState.VOICE_LATE_MS] is let go: the line types); every other step's mouth follows the guide's typing.
 *
 * Main thread only. Owned by a [MascotStageState] made for the guide.
 */
class GuideStage internal constructor(private val stage: MascotStageState) {
    /** The guide bubble's typing (set by the guide page; null: the line shows at once). */
    var talk: GuideTalk? = null
        set(value) {
            if (field == value) return
            field = value
            stage.wake.value++
        }

    /** The step on the page and its line's key. */
    var step: String? = null
        private set
    private var lineKey = ""
    private var stepFace: Pair<Face, Boolean>? = null

    // The step's cue: its own player, when its sound started (stage ms, NaN before) and its mouth track.
    private var player: ClipPlayer? = null
    private var ready = false
    private var at = Double.NaN
    /** When a cue still without its sound is given up (stage ms, NaN: none waits). */
    internal var lateAt = Double.NaN
        private set
    private var track = ""
    private var file = ""
    /** The step that owns the playing cue (identity: a new staging of the same step owns a new one). */
    private var owner: Any? = null
    /** The step whose cue played: her mouth stays shut on the rest of its line. */
    private var voiced: Any? = null
    private var token: Any? = null
    private var run = 0

    private fun record(): StageRecord = stage.assets?.staging?.lines?.get(lineKey) ?: UNSTAGED

    /**
     * A step is on the page (the desktop's `nod` effect): its face always, and once per
     * `run:step` its motion and its cue.
     */
    fun show(run: Int, step: String, lineKey: String) {
        if (stage.paused || stage.hidden) return
        this.run = run
        this.step = step
        this.lineKey = lineKey
        val r = record()
        stepFace = recordFace(r)
        val key = "$run:$step"
        if (key == lastStaged) return
        lastStaged = key
        voiced = null
        token = Any()
        stopCue()
        // Guide steps are text-only: cut straight to the step's own face and motion with no waiting intro/end clip.
        stage.cutMotion(r)
        r.cue?.takeIf { run != voicedRun }?.let { cue -> startCue(cue) }
        stage.wake.value++
    }

    private fun startCue(utter: String) {
        val a = stage.assets
        val id = a?.let { cueClipFor(it.manifest.clips, utter) }
        val clip = id?.let { a.manifest.clips[it] }
        if (clip == null || !stage.voiceOn || stage.paused || stage.silenced()) return
        val mine = token
        owner = mine
        track = clip.track
        at = Double.NaN
        file = clip.file
        player = stage.players.open(
            clip.file,
            prepared = prepared@{ p ->
                if (player !== p || owner !== mine) return@prepared
                ready = true
                if (!stage.paused) startPlayback()
            },
            done = done@{ p, _ ->
                if (player !== p) return@done
                stopCue()
                stage.wake.value++
            },
        )
        if (player == null) owner = null else lateAt = stage.now() + MascotStageState.VOICE_LATE_MS
    }

    /** The cue's sound did not come in time: the line goes on typing, a later sound is never played. */
    internal fun checkLate(nowMs: Double) {
        if (nowMs >= lateAt) stopCue()
    }

    private fun startPlayback() {
        val p = player ?: return
        lateAt = Double.NaN
        p.start()
        if (player !== p) return
        at = stage.now()
        voiced = owner
        voicedRun = run
        if (stage.stats) Log.i(MascotStageState.VOICE_TAG, "cue $file")
        stage.wake.value++
    }

    private fun stopCue() {
        val p = player
        player = null
        ready = false
        owner = null
        at = Double.NaN
        lateAt = Double.NaN
        p?.release()
    }

    /** Her voice switched off: the cue stops (the line stays). */
    fun voiceOff() = stopCue()

    fun pause() {
        if (at.isNaN()) stopCue() else player?.pause()
    }

    fun resume(d: Double) {
        at += d
        lateAt += d
        if (ready && !at.isNaN()) player?.start()
    }

    /** The guide closed (her stage detached). */
    fun stop() {
        stopCue()
        talk = null
    }

    /** The step's face (null: none staged). */
    val face: Pair<Face, Boolean>? get() = stepFace

    /**
     * Her mouth on the step's line at [nowMs] and whether it moves (wake often): the cue's
     * track while it plays (shut once a played cue ended), else the guide's typing.
     */
    fun mouth(nowMs: Double, reducedMotion: Boolean): Pair<Int, Boolean> {
        if (reducedMotion || record().mouth != MouthRule.TALK) return 0 to false
        val o = owner
        if (o != null && o === token || voiced != null && voiced === token) {
            // Shut and no wake of its own until the cue sounds (its start wakes the stage), and
            // none past its length: a player that never reports its end must not hold her at 60 fps.
            if (o == null || at.isNaN()) return 0 to false
            val since = (nowMs - at) / 1000
            return mouthAt(track, since) to (since * TRACK_RATE < track.length)
        }
        val t = talk ?: return 0 to false
        // The typing runs on the platform's uptime (the guide's clock), not her shiftable stage clock.
        val since = Talk.wholeMs(typingNow() - t.at)
        return Talk.mouth(since, t.len) to (since < Talk.endMs(t.len))
    }

    /** The typing clock (uptime ms). */
    internal var typingNow: () -> Double = { SystemClock.uptimeMillis().toDouble() }

    companion object {
        /** The last `run:step` staged in this process: a remounted guide never stages it again. */
        private var lastStaged: String? = null

        /** The run whose cue has sounded. */
        private var voicedRun = 0
    }
}
