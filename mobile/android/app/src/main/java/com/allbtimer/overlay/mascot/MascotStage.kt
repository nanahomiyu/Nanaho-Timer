package com.allbtimer.overlay.mascot

import android.content.Context
import android.os.SystemClock
import android.util.Log
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.allbtimer.overlay.ConfigStore
import com.allbtimer.overlay.Resync
import com.allbtimer.overlay.SharedRemoteClock
import java.util.Calendar
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.flow.MutableStateFlow

/*
 * Nanaho on the Android setup screen: the desktop
 * stage's rules (ui/src/mascot/MascotStage.tsx) in Compose. She stands in the
 * window's bottom-right corner over the column, her FULL figure at 0.40 of the
 * window's height (phones cap it at 2.2 x the width, like the desktop), the
 * canvas reaching past her box for her hands. Only her silhouette takes a tap;
 * the rest of her box passes it to the control below. The gaze follows a finger
 * only while it moves. Her bubble opens beside her (or above her on a narrow
 * screen), its tail on her head.
 *
 * Her lines: a tap on her says a recorded line (voice and subtitles); the
 * first use of a setup topic brings its intro (text only, once per topic ever,
 * at most one per 3 s, never over a line; MascotTopic, SetupState.onUse), as
 * the desktop's MascotHost. Every line types out and her mouth moves with her
 * voice while it plays, else with the typing (Talk);
 * a press anywhere shows the rest; her bubble stays through a scroll. As her voice
 * ends (a line without a recording: as its bubble closes) her face is calm again and her motion
 * ends into her idle; the bubble lingers a moment longer. After half a minute with
 * no interaction she says a line on her own (LineTiming).
 *
 * [FigureActor.open] blocks taps during intro and end clips. The old voice fades
 * out and its bubble goes at once, the new line's face shows with the end clip, her
 * mouth at rest, and the new voice, bubble, mouth and intro start together when what
 * was on stage has finished ([FigureActor.waiting]); the voice is prepared meanwhile.
 * Her own recorded lines wait the same way; the newest one is said. A text the user has
 * to read (a setting's intro, a guide step) shows at once and only her body and its cue
 * follow; the battle's start call is said on its moment. With reduced motion there is no
 * body to wait for: every line starts at once.
 *
 * A sheet, dialog or menu over her ends her line ([setSheet]); her idle goes on behind it.
 * Reduced motion: the text at once, her mouth still.
 *
 * A recorded line begins with its sound: until then her motion and face hold with her mouth at
 * rest and no bubble. Without a sound after [VOICE_LATE_MS] it goes on as text, and a later sound is
 * never played. A line that still waits for her body as the app goes away is dropped.
 *
 * Voiced lines (the desktop's rules): a line whose
 * record names a `cue` plays that short recorded cue as it starts, on its own
 * player as her motion begins, her mouth on its track and shut after; she greets
 * once a process by the hour when she first appears; at the real battle's
 * start, live on the setup screen, she says the team match's start call
 * ([callAllowed] is the gate: foreground, voice on, ringer normal; asked again as its sound is
 * ready), also when her figure could not be loaded ([manifest]).
 *
 * Presence (mascotModel.ts mascotPresence): live while the setup screen is on
 * screen (started); paused (nothing stepped or drawn, the last picture kept, her
 * voice paused) while it is not or while an editor sheet hides all of her; absent when hidden from the header or the window
 * is too narrow. Absent releases the view and its GPU resources. The floating timer
 * up does not quiet her: only a hidden app keeps her silent.
 */

/** Everything one mounted stage holds (remembered by the setup screen). */
class MascotStageState(
    val context: Context,
    internal val players: ClipPlayers = MediaClipPlayers(context),
    /** Made for the setup wizard's figure: guide mode ([GuideStage]), no lines of her own. */
    guided: Boolean = false,
) : MascotTouchTarget {
    /** Guide mode's half (null: her setup-screen corner). */
    val guide: GuideStage? = if (guided) GuideStage(this) else null

    var assets by mutableStateOf<MascotAssets?>(null)
    /** Her lines when her figure could not be loaded: the battle's call needs no picture of her. */
    var manifest by mutableStateOf<MascotManifest?>(null)
    /** Her assets' load has finished, loaded or not (the wizard keeps her room until then). */
    var assetsLoadEnded by mutableStateOf(false)
    var live: MascotLive? = null
        private set

    /** Her box in the layer (px). */
    var boxLeft = 0f
    /** Her slip's leftmost x and topmost y (px; 0 = the window's edge margin): the side column on a wide screen. */
    var slipMinX = 0f
    var slipMinY = 0f
    /** What her slip stays above where it can (px): the navigation bar. */
    var slipMaxY = Float.POSITIVE_INFINITY
    var boxTop = 0f
    var boxW = 0f
    var boxH = 0f
    /** The fixed setup dock in the same window pixels as her box. */
    var dockBox by mutableStateOf(androidx.compose.ui.geometry.Rect.Zero)
    /** The page header's height (px): her head stays below it ([MascotLayout.top]). */
    var headerH by mutableStateOf(0)
    /** Room at the end of the scroll (dp, [MascotLayout.room]): state, so [MascotRoom] follows it. */
    var roomDp by mutableStateOf(0f)
    /** Her box for TalkBack (px, null: she is not on screen): state, so [MascotA11yNode] follows it. */
    var a11yBox by mutableStateOf<androidx.compose.ui.geometry.Rect?>(null)

    /** Whether a picture has been drawn since she mounted. */
    var hasPicture = false

    /** What she says now (null: no bubble), and how many of its characters show (it types out). */
    var bubble by mutableStateOf<String?>(null)
    var typed by mutableStateOf(0)
    var present by mutableStateOf(false)
    /** Live (not paused): only then does a topic bring its intro. */
    var awake = false
    /** The keyboard is up or the window lacks focus (a dialog, a picker): it counts as interaction. */
    var typing = false
    /**
     * A window over the page (an editor's sheet, a dialog, a menu: PageCover) covers her: she idles on behind it, starts
     * nothing of her own (state: her layer's greeting follows it), and unseen feature intros hold until it closes.
     */
    var sheetOpen by mutableStateOf(false)
        private set
    /** The page's settings as they stand, compared across a sheet (null: every edit counts as a change). */
    var settings: (() -> Any)? = null
    private var settingsBefore: Any? = null
    private var introsBefore = emptySet<MascotTopic>()

    /** The screen is out of sight (ON_STOP), known before any composition. */
    internal var hidden = false
        private set

    /** ON_STOP: she stops here. */
    internal fun screenStopped() {
        hidden = true
        pause()
    }

    internal fun screenStarted() {
        hidden = false
    }

    /** The battle's call may be said: on the setup page, not covered, not leaving. Her picture is not asked for. */
    internal val callable: Boolean
        get() = guide == null && present && awake && !sheetOpen && !paused && !hidden && MascotPrefs.shown.value != false

    /** She may act on her own: she is there too. */
    private val up: Boolean get() = live != null && callable

    /**
     * The one guard of the taps on her (TalkBack's click too): she is also drawn. What it turns away is dropped, never kept for later.
     */
    internal val reachable: Boolean get() = up && hasPicture && boxW > 0f

    private val pendingIntros = linkedSetOf<MascotTopic>()
    private val introStore by lazy { ConfigStore(context) }

    fun setSheet(open: Boolean, advancedEnabled: Boolean, showMs: Boolean) {
        if (!advancedEnabled) pendingIntros.remove(MascotTopic.ADVANCED)
        if (showMs) pendingIntros.remove(MascotTopic.SHOW_MS)
        if (sheetOpen == open) return
        sheetOpen = open
        if (open) {
            settingsBefore = settings?.invoke()
            introsBefore = pendingIntros.toSet()
            // Nobody reads a bubble under the scrim: her line is over, and nothing there is hers to look at.
            endSpeech()
            live?.lookAway()
        } else {
            val now = settings?.invoke()
            // Edits put back in the sheet changed nothing: no introduction of theirs.
            if (now != null && now == settingsBefore) pendingIntros.retainAll(introsBefore)
        }
        wake.value++
    }

    /** Her clock when her last line ended, and of the last interaction (LineTiming). */
    private var lastLineEnd = Double.NaN
    private var lastInteraction = Double.NaN
    /** Each topic's intro text in the screen's language (set by her layer). */
    var introText: (MascotTopic) -> String = { "" }
    private var lastIntro = Double.NEGATIVE_INFINITY

    private var memory = debugMemory ?: TapMemory()
    private var speech: Speech? = null
    private var player: ClipPlayer? = null
    /** The line's player is prepared (it can start). */
    private var playerReady = false
    /** It has started: the line's clock is its sound's. */
    private var playerStarted = false
    /** When a voice still without its sound is given up (uptime ms, NaN: none waits). */
    private var voiceLateAt = Double.NaN
    private var cueLateAt = Double.NaN
    /** What starts when the motion staged last does (a recorded line, a cue), given her clock then. */
    private var begin: ((Double) -> Unit)? = null
    /** The cue voicing a line's opening: its own player, when its sound started (uptime ms, NaN before) and its mouth track. */
    private var cuePlayer: ClipPlayer? = null
    private var cueReady = false
    /** Uptime ms she paused at (NaN: running). */
    private var pausedAtMs = Double.NaN
    private var cueAt = Double.NaN
    private var cueTrack = ""
    private var cueOwner: Speech? = null
    /** Switched on, whatever still plays is over (no clip half-way for its return); either way she is drawn anew. */
    var reducedMotion = false
        set(value) {
            if (field == value) return
            field = value
            if (value) live?.rest()
            wake.value++
        }
    var localeTag = "en"
    var voiceOn = true
    /** Ask the frame loop to run now (a tap, a line). */
    val wake = MutableStateFlow(0)

    /** A recorded line (`clip`) or a setup-screen intro (text only); [audible]: its clip may play aloud. */
    private class Speech(
        val clip: ClipMeta?,
        val record: StageRecord,
        var pages: List<String>,
        var lasts: Double,
        val audible: Boolean = true,
        /** An intro's topic (its text follows a language switch). */
        val topic: MascotTopic? = null,
        /** (the battle's call) Whether it may still be said, asked as it begins. */
        val gate: (() -> Boolean)? = null,
    ) {
        /** Her body is ready for it (its motion began); before, only its face is hers. */
        var begun = false
        /** Her clock when it was first heard, or shown as text (NaN: it waits for her body or its sound). */
        var startedAt = Double.NaN
        val said: Boolean get() = !startedAt.isNaN()
        /** Its recording cannot be had (failed, or too late): never opened again. */
        var lost = false
        var page = -1
        /** The face (and cheek) the line shows (a blank record: the line's before; null once her voice is over). */
        var lineFace: Pair<Face, Boolean>? = null
        /** The page shown: its length ([Talk]) and its start (s into the line). */
        var pageLen = 0
        var pageFrom = 0.0
        /** The page whose typing a press finished (-1: none). */
        var skipped = -1
        /** Her voice (or the clip's clock) ended: her mouth is shut, her face calm and her body on its way back while the bubble lingers. */
        var over = false
        /** Its cue played: her mouth stays shut once the cue ends. */
        var voiced = false
    }

    fun attach(a: MascotAssets) {
        if (live != null) return
        val v = a.manifest
        live = MascotLive(a.figure, v.viewX, v.viewY, v.viewW, v.viewH)
        val t = now()
        lastLineEnd = t
        lastInteraction = t
    }

    fun detach() {
        endSpeech()
        guide?.stop()
        live = null
        hasPicture = false
        pausedAtMs = Double.NaN
    }

    /** She is paused (nothing stepped, her voice paused); [resume] carries on from here. */
    val paused: Boolean get() = !pausedAtMs.isNaN()

    /** Her clock (uptime ms), independent of the system clock. */
    internal var clock: () -> Double = { SystemClock.uptimeMillis().toDouble() }

    internal fun now() = clock()

    /** A silent or vibrating ringer keeps an unprompted cue to its text (her greeting's rule). */
    internal var silenced: () -> Boolean = { PracticeVoice.silenced(context) }

    /** Whether a Re-sync the user asked for runs now. */
    internal var resyncing: () -> Boolean = { SharedRemoteClock.resync.value == Resync.ASKED }

    private fun speechT(nowMs: Double): Double {
        val sp = speech ?: return 0.0
        val p = player
        if (p != null && p.playing) return p.positionMs / 1000.0
        return (nowMs - sp.startedAt) / 1000
    }

    /** One frame of her face and body; returns ms to the next wake (-1: none, also while she is stopped). */
    fun frame(view: (Skeleton) -> Unit): Long {
        val l = live
        if (paused || hidden || l == null && speech == null) return -1
        val nowMs = now()
        // Her body first: a line that waited for it begins on the very frame its motion does.
        if (!reducedMotion) l?.advance(nowMs)
        if (!bodyBusy()) beginNow(nowMs)
        if (nowMs >= voiceLateAt) voiceLost()
        if (nowMs >= cueLateAt) stopCue()
        guide?.checkLate(nowMs)
        if (typing || sheetOpen) lastInteraction = nowMs
        // Before what may follow: an introduction due now takes over in this frame, face to face.
        speech?.let {
            if (nowMs - it.startedAt >= it.lasts) endSpeech()
            else if (it.clip != null && !it.over && !playerStarted && speechT(nowMs) >= it.clip.duration) voiceOver(it)
        }
        // Her line about a Re-sync asks to wait for it: too late, it stays due for the next one.
        if (MascotTopic.RESYNC in pendingIntros && !resyncing()) pendingIntros.remove(MascotTopic.RESYNC)
        if (idleLinesOn()) {
            if (pendingIntros.isNotEmpty()) {
                if (nowMs - lastIntro >= INTRO_COOLDOWN_MS) introduceNext(nowMs)
            } else if (nowMs >= idleDue()) idleLine()
        }
        var face: Face? = null
        var cheek = false
        var mouth = 0
        var talking = false
        val sp = speech
        if (sp != null && sp.said) {
            // One face for the whole line, starting on the same frame as its sound/bubble.
            // While a recording is still loading she stays calm/idle.
            face = sp.lineFace?.first
            cheek = sp.lineFace?.second ?: false
        }
        if (sp != null && sp.said) {
            val t = speechT(nowMs)
            val clip = sp.clip
            val page = if (clip != null) pageAt(clip.turns, t) else 0
            if (page != sp.page) {
                sp.page = page
                val text = sp.pages.getOrNull(min(page, sp.pages.size - 1)) ?: sp.pages.firstOrNull() ?: ""
                sp.pageLen = Talk.length(text)
                sp.pageFrom = if (clip != null && page > 0) clip.turns[page - 1] else 0.0
                typed = 0
                bubble = text
            }
            // The page types out from its start; a press or reduced motion shows it whole.
            val ms = Talk.wholeMs((t - sp.pageFrom) * 1000)
            val whole = reducedMotion || sp.skipped == page
            val n = if (whole) sp.pageLen else Talk.revealCount(ms, sp.pageLen)
            if (n != typed) typed = n
            // Her mouth: with her voice while it plays; on a voiced line with its cue
            // (then shut); else with the typing (never "shut").
            if (!reducedMotion && !sp.over && sp.record.mouth == MouthRule.TALK) {
                if (clip != null && playerStarted) {
                    mouth = mouthAt(clip.track, t)
                    talking = true
                } else if (sp.voiced || cueOwner === sp) {
                    if (cueOwner === sp && !cueAt.isNaN()) {
                        mouth = mouthAt(cueTrack, (nowMs - cueAt) / 1000)
                        talking = true
                    }
                } else if (!whole) {
                    mouth = Talk.mouth(ms, sp.pageLen)
                    talking = ms < Talk.endMs(sp.pageLen)
                }
            }
            if (n < sp.pageLen) talking = true
        }
        // Guide mode: the step's line, typed by the guide's bubble (its face holds the whole step).
        val g = guide
        if (sp == null && g != null) {
            val (m, moving) = g.mouth(nowMs, reducedMotion)
            mouth = m
            talking = moving
        }
        val rest = if (sp == null) g?.face else null
        var wait = l?.frame(nowMs, face, cheek, mouth, reducedMotion, rest?.first, rest?.second ?: false) ?: -1
        if (talking) wait = if (wait < 0) TALK_WAKE_MS else min(wait, TALK_WAKE_MS)
        fun by(atMs: Double) {
            if (atMs.isNaN()) return
            val due = max(1L, kotlin.math.ceil(atMs - nowMs).toLong())
            wait = if (wait < 0) due else min(wait, due)
        }
        by(voiceLateAt)
        by(cueLateAt)
        guide?.let { by(it.lateAt) }
        speech?.takeIf { it.said }?.let { s ->
            by(s.startedAt + s.lasts)
            // The next page, also when nothing of her moves.
            val t = speechT(nowMs)
            s.clip?.turns?.firstOrNull { it > t }?.let { by(nowMs + (it - t) * 1000) }
        }
        if (idleLinesOn()) {
            // Her idle line rides the frame loop's own wait (no timer of its own).
            val next = if (pendingIntros.isNotEmpty()) lastIntro + INTRO_COOLDOWN_MS else idleDue()
            by(next)
        }
        if (l != null && l.dirty) {
            view(l.actor.skeleton)
            pictureCount++
            if (!hasPicture && stats) Log.i(TAG, "first picture ${SystemClock.uptimeMillis() - android.os.Process.getStartUptimeMillis()} ms after process start")
            hasPicture = true
            if (stats) count(nowMs)
        }
        return wait
    }

    /** Debug builds: pictures and missed grid frames per 60 s of live time (the desktop's drop counter, 2 steps allowed). */
    internal val stats = com.allbtimer.overlay.BuildConfig.DEBUG
    private var windowStart = Double.NaN
    private var lastPicture = Double.NaN
    private var pictures = 0
    /** Pictures handed to the view since the start. */
    internal var pictureCount = 0
        private set
    private var missed = 0

    private fun count(nowMs: Double) {
        if (windowStart.isNaN()) windowStart = nowMs
        if (!lastPicture.isNaN()) missed += max(0, Math.round((nowMs - lastPicture) / MascotLive.FRAME_MS).toInt() - IDLE_DRAW_EVERY)
        lastPicture = nowMs
        pictures++
        if (nowMs - windowStart >= 60_000) {
            Log.i(TAG, "stats pictures=$pictures missed=$missed window=${(nowMs - windowStart).roundToInt()}ms")
            windowStart = nowMs
            pictures = 0
            missed = 0
        }
    }

    /**
     * She pauses (not live): her clocks stop here and her voice pauses. Idempotent: a second
     * call (the surface changing while paused) keeps the first instant. What still waited to begin
     * is dropped, a battle's call not yet heard too: nothing old is said on her return.
     */
    fun pause() {
        if (paused) return
        pausedAtMs = now()
        lastPicture = Double.NaN
        windowStart = Double.NaN
        pictures = 0
        missed = 0
        if (guide != null) begin = null
        speech?.let { if (!it.said) endSpeech() }
        if (cuePlayer != null && cueAt.isNaN()) stopCue()
        player?.pause()
        cuePlayer?.pause()
        guide?.pause()
    }

    /**
     * A sheet hides all of her: whatever still plays is over. One last picture of her calm idle,
     * so nothing of the old line shows as the sheet slides away, then she pauses.
     */
    fun conceal(view: (Skeleton) -> Unit) {
        endSpeech()
        // Hidden while already paused (the app was away): her clocks catch up first.
        resume()
        live?.rest()
        frame(view)
        pause()
    }

    /**
     * She is live again: every clock moves on by the pause (her grid and schedules, the line,
     * the cue), then her voice resumes where it was. Runs before any frame of the return, so
     * the first picture back is the one she paused on and a line mid-way carries on.
     */
    fun resume() {
        if (!paused) return
        val d = now() - pausedAtMs
        pausedAtMs = Double.NaN
        // Back on screen: the quiet half minute starts again.
        lastInteraction = now()
        live?.shift(d)
        speech?.let { it.startedAt += d }
        voiceLateAt += d
        cueLateAt += d
        cueAt += d
        // Only resume voices/cues that had already started before the pause; unsounded ones were dropped on pause.
        if (playerStarted) player?.start()
        if (cueReady && !cueAt.isNaN()) cuePlayer?.start()
        guide?.resume(d)
        wake.value++
    }

    /** A finger moved over the screen (layer px): she looks toward it. */
    override fun pointer(x: Float, y: Float) {
        if (boxW <= 0f || reducedMotion || sheetOpen) return
        live?.pointer(((x - boxLeft) / boxW).toDouble(), ((y - boxTop) / boxH).toDouble(), now())
    }

    /** The finger scrolls the page: she stops following it. */
    override fun scrolled() {
        live?.lookAway()
    }

    /** Whether her currently posed figure covers this point (layer px), including canvas overhang. */
    override fun hits(x: Float, y: Float): Boolean {
        val a = assets ?: return false
        val l = live ?: return false
        if (!present || !hasPicture || paused || hidden || sheetOpen || boxW <= 0f || boxH <= 0f) return false
        if (dockBox.contains(androidx.compose.ui.geometry.Offset(x, y))) return false
        val fx = ((x - boxLeft) / boxW).toDouble()
        val fy = ((y - boxTop) / boxH).toDouble()
        if (fx < -MascotLive.REACH_X || fx > 1.0 + MascotLive.REACH_X || fy < -MascotLive.REACH_TOP || fy > 1.0) return false
        val v = a.manifest
        val wx = v.viewX + fx * v.viewW
        val wy = v.viewY + (1.0 - fy) * v.viewH
        return l.hitTestWorld(wx, wy, a.texture)
    }

    /** A tap selects a line by region in layer pixels. Ignore taps during intro and end clips. */
    override fun tap(x: Float, y: Float) {
        if (!reachable) return
        val a = assets ?: return
        val l = live ?: return
        if (!reducedMotion && !l.actor.open) return
        val region = l.regionAtBox(((x - boxLeft) / boxW).toDouble(), ((y - boxTop) / boxH).toDouble())
        val cal = Calendar.getInstance()
        val (id, next) = chooseLine(a.manifest.clips, region, cal.get(Calendar.MONTH) + 1, cal.get(Calendar.DAY_OF_MONTH), cal.get(Calendar.HOUR_OF_DAY), memory, Math::random)
        memory = next
        if (id != null) say(id)
    }

    /** Someone touched, scrolled or typed: her idle line waits another half minute. */
    override fun interacted() {
        lastInteraction = now()
    }

    // Not [reachable]: her first frame decides the loop's wait before its picture is drawn.
    private fun idleLinesOn(): Boolean = up && speech == null && !lastLineEnd.isNaN()

    private fun idleDue(): Double = LineTiming.idleLineAt(lastInteraction, lastLineEnd)

    /**
     * Her line after a quiet half minute, picked as a tap on her body picks it. Unprompted, so
     * a silent or vibrating ringer keeps it to its subtitle (her greeting's rule).
     */
    private fun idleLine() {
        val a = assets ?: return
        val cal = Calendar.getInstance()
        val (id, next) = chooseLine(a.manifest.clips, TapRegion.BODY, cal.get(Calendar.MONTH) + 1, cal.get(Calendar.DAY_OF_MONTH), cal.get(Calendar.HOUR_OF_DAY), memory, Math::random)
        memory = next
        if (id != null) say(id, audible = !silenced()) else lastLineEnd = now()
    }

    private val clips: Map<String, ClipMeta>? get() = (assets?.manifest ?: manifest)?.clips

    /** One of her recorded lines ([record]: staged as another line, her arrival for a greeting; [atOnce]: its moment is now). */
    internal fun say(id: String, record: StageRecord? = null, audible: Boolean = true, atOnce: Boolean = false, gate: (() -> Boolean)? = null) {
        val clip = clips?.get(id) ?: return
        val pages = clip.pages[localeTag] ?: clip.pages["en"] ?: return
        val r = record ?: assets?.staging?.clips?.get(id) ?: UNSTAGED
        speak(Speech(clip, r, pages, clip.duration * 1000 + LINGER_MS, audible, gate = gate), atOnce)
    }

    /**
     * Her arrival greeting for this hour (once a process: [greeted]), staged as her arrival.
     * Unprompted, so a silent or vibrating ringer keeps it to its subtitle (a tap is the user's
     * own request and plays as media).
     */
    fun greet(hour: Int) {
        // Covered or out of sight she keeps her greeting for when she is seen.
        if (greeted || !up) return
        greeted = true
        val a = assets ?: return
        val id = greetingFor(a.manifest.clips, hour) ?: return
        val arrival = a.staging?.arrival
        say(id, arrival?.let { StageRecord(it.motion, it.face, it.cheek, it.mouth) }, audible = !silenced())
    }

    /** The start call at the real battle's start (the caller checked the moment); [allowed] is asked again as it begins. */
    fun call(dayNumber: Long, allowed: (() -> Boolean)? = null) {
        if (!callable) return
        callFor(clips ?: return, CALL_START, dayNumber)?.let { say(it, atOnce = true, gate = allowed) }
    }

    /** A new line, over whatever she said: text-only cuts at once; recordings wait for body and sound before moving. */
    private fun speak(sp: Speech, atOnce: Boolean = false) {
        if (paused || hidden) return
        // Only a line whose moment is now is said without her figure.
        if (live == null && !atOnce) return
        val clip = sp.clip
        sp.lineFace = recordFace(sp.record)
        endSpeech(next = true)
        speech = sp
        val cue = sp.record.cue
        if (clip == null) {
            // Text-only line: cuts at once to its own single face and motion in the frame its text appears.
            cutMotion(sp.record)
            sp.begun = true
            textAlone(sp)
            if (cue != null && voiceOn) startCue(sp, cue)
        } else if (voiceOn && sp.audible && !sp.lost) {
            // Recorded line with audio: finish any previous clip back to idle while audio prepares;
            // motion, face, bubble and sound start together once ready (or on 1.5 s text fallback).
            if (!reducedMotion) live?.release()
            startAudio(sp, clip)
            if (player == null) {
                sp.lost = true
                if (atOnce) {
                    sp.begun = true
                    textAlone(sp)
                } else {
                    stageMotion(sp.record) { beginRecorded(sp, it, stageMotionNow = false) }
                }
            } else {
                begin = { beginRecorded(sp, it, stageMotionNow = true) }
                if (atOnce || !bodyBusy()) beginNow(now())
            }
        } else if (atOnce) {
            sp.begun = true
            textAlone(sp)
        } else {
            // Keep the motion order even with the voice off or silenced.
            stageMotion(sp.record) { beginRecorded(sp, it, stageMotionNow = false) }
        }
        wake.value++
    }

    /** Her body is ready for a recorded line: start with its sound once prepared, else wait up to [VOICE_LATE_MS]. */
    private fun beginRecorded(sp: Speech, nowMs: Double, stageMotionNow: Boolean = true) {
        if (speech !== sp) return
        sp.begun = true
        val clip = sp.clip
        if (stats && clip != null) Log.i(VOICE_TAG, "begin ${clip.file}")
        if (clip != null && voiceOn && sp.audible && !sp.lost) {
            if (player == null) startAudio(sp, clip) else if (playerReady) startVoice(sp, stageMotionNow)
            if (player != null || sp.said) {
                if (player != null && !playerStarted) voiceLateAt = nowMs + VOICE_LATE_MS
                return
            }
        }
        if (speech === sp) textAlone(sp, stageMotionNow)
    }

    /** The line goes on without a sound, from now if none of it was heard. */
    private fun textAlone(sp: Speech, stageMotionNow: Boolean = true) {
        if (!sp.begun || sp.said) return
        if (sp.gate?.invoke() == false) return endSpeech()
        if (stageMotionNow && sp.clip != null && !reducedMotion) live?.stage(sp.record.motion)
        sp.startedAt = if (paused) pausedAtMs else now()
        wake.value++
    }

    /** No sound in time: the line goes on as text and its player is let go. */
    private fun voiceLost() {
        speech?.lost = true
        mute()
    }

    /** What was on stage still comes to its end (reduced motion: nothing to wait for). */
    private fun bodyBusy(): Boolean = !reducedMotion && live?.actor?.waiting == true

    private fun beginNow(nowMs: Double) {
        val start = begin ?: return
        begin = null
        start(nowMs)
    }

    /** A line's record: its motion staged now (none with reduced motion); [then] runs as it begins. */
    internal fun stageMotion(r: StageRecord, then: ((Double) -> Unit)? = null) {
        if (!reducedMotion) live?.stage(r.motion)
        begin = then
        if (!bodyBusy()) beginNow(now())
    }

    /** Cuts straight to [r]'s motion with no waiting intro or end clip (text-only lines and guide steps). */
    internal fun cutMotion(r: StageRecord) {
        begin = null
        if (!reducedMotion) live?.cut(r.motion)
    }

    // Collect distinct edits even while loading, covered, or speaking. Only a
    // live frame can spend a topic, so a drag cannot queue multiple copies.
    fun use(topic: MascotTopic) {
        val seen = MascotPrefs.seen ?: return
        if (guide != null || MascotPrefs.shown.value == false || topic in seen) return
        if (pendingIntros.add(topic)) wake.value++
    }

    /** She was hidden from the header: nothing waits for her return. */
    internal fun clearIntros() {
        pendingIntros.clear()
    }

    private fun introduceNext(nowMs: Double) {
        val a = assets ?: return
        val seen = MascotPrefs.seen ?: return
        pendingIntros.removeAll(seen)
        val topic = pendingIntros.firstOrNull() ?: return
        pendingIntros.remove(topic)
        val text = introText(topic).ifEmpty { return }
        val record = a.staging?.lines?.get("mascot_intro_${topic.key}") ?: UNSTAGED
        speak(Speech(null, record, listOf(text), introMs(text).toDouble(), topic = topic))
        lastIntro = nowMs
        seen += topic
        introStore.mascotSeen = seen.mapTo(LinkedHashSet()) { it.key }
    }

    /**
     * The screen's language changed: a line on show reads its pages (or its intro text) in the
     * new language at once, on the same page and at the same point of its typing.
     */
    fun relocale(tag: String) {
        localeTag = tag
        val sp = speech ?: return
        val clip = sp.clip
        sp.pages = when {
            clip != null -> clip.pages[tag] ?: clip.pages["en"] ?: sp.pages
            sp.topic != null -> listOf(introText(sp.topic).ifEmpty { return })
            else -> return
        }
        // The next frame lays the page out again from the line's clock.
        sp.page = -1
        wake.value++
    }

    /** A press anywhere (not consumed): the page being typed shows whole. */
    override fun press() {
        val sp = speech ?: return
        if (typed >= sp.pageLen) return
        sp.skipped = sp.page
        wake.value++
    }

    /**
     * Her voice for a line. It sounds once it is prepared and the line has begun, and only while
     * she is live; paused, [resume] starts it.
     */
    private fun startAudio(sp: Speech, clip: ClipMeta) {
        stopAudio()
        player = players.open(
            clip.file,
            prepared = prepared@{ p ->
                if (player !== p || speech !== sp) return@prepared
                playerReady = true
                if (!paused && sp.begun) startVoice(sp)
            },
            done = done@{ p, ended ->
                if (player !== p) return@done
                if (!ended) {
                    // Cut off (headphones out, an error): the line goes on without her voice.
                    voiceLost()
                    wake.value++
                    return@done
                }
                // Hold the last page a moment after her voice ends.
                if (speech === sp) {
                    sp.lasts = now() - sp.startedAt + LINGER_MS
                    voiceOver(sp)
                }
                stopAudio()
                wake.value++
            },
        )
        if (player == null) sp.lost = true
    }

    /** The prepared voice sounds and the line's clock follows it; mid-line (her voice turned on) it joins where the line is now. */
    private fun startVoice(sp: Speech, stageMotionNow: Boolean = true) {
        val p = player ?: return
        if (paused || hidden) return
        if (sp.gate?.invoke() == false) return endSpeech()
        val firstStart = !sp.said
        val from = if (sp.said) speechT(now()) else 0.0
        if (sp.clip == null || from >= sp.clip.duration - 0.3) return stopAudio()
        voiceLateAt = Double.NaN
        if (from > 0) p.seekTo((from * 1000).toInt())
        p.start()
        // It could not start after all: the line went on as text ([voiceLost]).
        if (player !== p) return
        playerStarted = true
        if (firstStart && stageMotionNow && !reducedMotion) live?.stage(sp.record.motion)
        sp.startedAt = now() - from * 1000
        if (stats) Log.i(VOICE_TAG, "line ${sp.clip.file}")
        wake.value++
    }

    /** Her voice stops; the line goes on from where it was, on the clip's clock. */
    private fun mute() {
        val sp = speech
        if (playerStarted && sp != null && !paused) sp.startedAt = now() - speechT(now()) * 1000
        stopAudio()
        sp?.let(::textAlone)
    }

    private fun stopAudio() {
        val p = player ?: return
        player = null
        playerReady = false
        playerStarted = false
        voiceLateAt = Double.NaN
        if (stats) Log.i(VOICE_TAG, "voice let go")
        p.release()
    }

    /** The cue voicing [sp]'s opening; the line counts as voiced once its sound starts. */
    private fun startCue(sp: Speech, utter: String) {
        val a = assets ?: return
        val id = cueClipFor(a.manifest.clips, utter) ?: return
        val clip = a.manifest.clips[id] ?: return
        stopCue()
        cueOwner = sp
        cueTrack = clip.track
        cueAt = Double.NaN
        cueFile = clip.file
        cuePlayer = players.open(
            clip.file,
            prepared = prepared@{ p ->
                if (cuePlayer !== p || cueOwner !== sp || speech !== sp) return@prepared
                cueReady = true
                if (!paused) startCuePlayback()
            },
            done = done@{ p, _ ->
                if (cuePlayer !== p) return@done
                stopCue()
                wake.value++
            },
        )
        if (cuePlayer == null) cueOwner = null else cueLateAt = now() + VOICE_LATE_MS
    }

    private var cueFile = ""

    /** The prepared cue's sound starts: her mouth follows its track from now. */
    private fun startCuePlayback() {
        val p = cuePlayer ?: return
        cueLateAt = Double.NaN
        p.start()
        if (cuePlayer !== p) return
        cueAt = now()
        if (stats) Log.i(VOICE_TAG, "cue $cueFile")
        cueOwner?.voiced = true
        wake.value++
    }

    private fun stopCue() {
        val p = cuePlayer
        cuePlayer = null
        cueReady = false
        cueOwner = null
        cueAt = Double.NaN
        cueLateAt = Double.NaN
        p?.release()
    }

    /** Her voice toggle: off stops her voice (the subtitles stay on the clip's clock); on picks the line up where it is. */
    fun setVoice(on: Boolean) {
        voiceOn = on
        val sp = speech
        if (!on) {
            mute()
            stopCue()
            guide?.voiceOff()
            return
        }
        val clip = sp?.clip ?: return
        if (player != null || !sp.audible || sp.over || sp.lost || paused) return
        if (sp.said && speechT(now()) >= clip.duration - 0.3) return
        startAudio(sp, clip)
        if (sp.begun && player != null && !playerStarted) voiceLateAt = now() + VOICE_LATE_MS
    }

    /**
     * Her voice is over: her mouth rests, and her face is calm again as the motion's end starts
     * (in its intro, once that has played), and she goes back to her idle. The bubble alone stays a moment longer.
     */
    private fun voiceOver(sp: Speech) {
        sp.over = true
        sp.lineFace = null
        live?.release()
    }

    /**
     * Her line's bubble closes; without a recording's end before it, she goes back to her idle
     * now. [next]: another line takes over from the motion on stage instead.
     */
    fun endSpeech(next: Boolean = false) {
        val sp = speech
        if (sp != null) {
            // Paused, her clock stands at the pause: [resume] moves all of it on together.
            val t = if (paused) pausedAtMs else now()
            if (!next && !sp.over) voiceOver(sp)
            lastLineEnd = t
            if (pendingIntros.isNotEmpty()) wake.value++
        }
        speech = null
        begin = null
        stopAudio()
        stopCue()
        bubble = null
        typed = 0
    }

    companion object {
        /** Debug builds only (MainActivity's `mascotMemory` extra): her tap memory at the start. */
        var debugMemory: TapMemory? = null
        /** She greeted in this process (her first appearance). */
        private var greeted = false
        /** The start call plays only this late after the battle's start (a frozen loop that wakes later stays silent). */
        const val CALL_LATE_MS = 2_000L
        const val TAG = "NanahoMascot"
        /** Debug builds log each voiced clip when playback starts. */
        const val VOICE_TAG = "NanahoVoice"
        const val LINGER_MS = 1500.0
        /** A sound this late is given up: the line goes on as text (voice.ts). */
        const val VOICE_LATE_MS = 1500.0
        /** Her arrival fade (alpha only; the desktop's --t-state). */
        const val ARRIVAL_FADE_MS = 320L
        /** A wait this short rides the display's frames; longer ones (e.g. 30 fps idle) sleep on a timer. */
        const val FRAME_WAIT_MS = 17L
        /** While she talks or types, wake at least this often. */
        const val TALK_WAKE_MS = 33L
        /** At most one intro this often (the desktop's MascotHost). */
        const val INTRO_COOLDOWN_MS = 3_000.0
        /** A finger moving this far (dp) over the page is a scroll. */
        const val SCROLL_DP = 24f
    }
}
