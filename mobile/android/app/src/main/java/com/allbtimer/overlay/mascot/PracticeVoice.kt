package com.allbtimer.overlay.mascot

import android.content.Context
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.widget.TextView
import com.allbtimer.overlay.PracticeScene
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * Her start call in battle practice:
 * audio and a subtitle only, never her figure (the practice field is the
 * player's whole screen, and her body over the cards would cover the calls
 * the round is about). The one practice event with a battle trigger is the
 * round's start ([PracticeEvent]); the call plays at that instant, after the
 * countdown, picked by the round's seed ([callFor]) and passed through
 * [callAllowed] when it is due. Only her manifest is read (no figure, no
 * texture); nothing loads in a build without her.
 */
class PracticeVoice(
    private val context: Context,
    private val subtitle: TextView,
    private val players: ClipPlayers = MediaClipPlayers(context),
    /** Her manifest's clips (null: a build without her); read off the main thread. */
    private val loadClips: () -> Map<String, ClipMeta>? = {
        if (!MascotAssets.available(context)) null
        else MascotAssets.manifestSource(context)?.clips
    },
) {
    private var clips: Map<String, ClipMeta>? = null
    private var player: ClipPlayer? = null
    private val handler = Handler(Looper.getMainLooper())
    private val start = Runnable { reanchor() }
    private var pending: Armed? = null

    private class Armed(
        val seed: Long,
        val localeTag: String,
        val elapsedMs: () -> Long,
        val allowed: () -> Boolean,
    ) {
        fun canStart() = allowed() && elapsedMs() in 0L until PracticeScene.BANNER_MS
    }

    /** Reads her manifest once (off the main thread); a build without her stays silent. */
    suspend fun prepare() {
        if (clips != null) return
        clips = withContext(Dispatchers.IO) { loadClips() }.orEmpty()
        reanchor()
    }

    /** [elapsedMs] is raw round time, negative during the countdown. */
    fun armStart(seed: Long, localeTag: String, elapsedMs: () -> Long, allowed: () -> Boolean) {
        stop()
        pending = Armed(seed, localeTag, elapsedMs, allowed)
        reanchor()
    }

    /** Uptime only schedules a wake; [Armed.elapsedMs] decides. */
    fun reanchor() {
        val a = pending ?: return
        val c = clips ?: return
        handler.removeCallbacks(start)
        val elapsed = a.elapsedMs()
        if (elapsed < 0 && c.isNotEmpty()) {
            handler.postDelayed(start, -elapsed)
            return
        }
        pending = null
        val moment = PracticeEvent.ROUND_START.moment ?: return
        val id = callFor(c, moment, a.seed) ?: return
        val clip = c[id] ?: return
        if (a.canStart()) play(clip, a)
    }

    private fun play(clip: ClipMeta, a: Armed) {
        val pages = clip.pages[a.localeTag] ?: clip.pages["en"].orEmpty()
        var startedAt = 0L
        player = players.open(
            clip.file,
            prepared = prepared@{ p ->
                if (player !== p) return@prepared
                // Preparation is asynchronous. The real battle may have
                // entered PREP or the Go banner disappeared meanwhile.
                if (!a.canStart()) {
                    stop()
                    return@prepared
                }
                startedAt = SystemClock.uptimeMillis()
                p.start()
                if (com.allbtimer.overlay.BuildConfig.DEBUG) android.util.Log.i(MascotStageState.VOICE_TAG, "practice ${clip.file}")
                showPages(pages, clip.turns, startedAt, a)
            },
            done = { p, ended ->
                if (player === p) {
                    // Cut off after it began (headphones out, an error): the subtitles go on to the clip's end.
                    if (ended || startedAt == 0L) release()
                    else {
                        p.release()
                        player = null
                        handler.postAtTime({ release() }, TOKEN, startedAt + (clip.duration * 1000).toLong())
                    }
                }
            },
        )
    }

    /** Each subtitle page from its turn (s into the clip), phrased in ja / zh; the last one lingers [LINGER_MS] past the clip. */
    private fun showPages(pages: List<String>, turns: DoubleArray, startedAt: Long, a: Armed) {
        if (pages.isEmpty()) return
        for ((i, page) in pages.withIndex()) {
            val at = if (i == 0) 0L else (turns.getOrNull(i - 1) ?: 0.0).times(1000).toLong()
            handler.postAtTime({ subtitle.text = com.allbtimer.overlay.wizard.phrased(page, a.localeTag); subtitle.animate().alpha(1f).setDuration(FADE_MS).start() }, TOKEN, startedAt + at)
        }
    }

    private fun release() {
        player?.release()
        player = null
        handler.removeCallbacksAndMessages(TOKEN)
        handler.postDelayed({ hideSubtitle() }, LINGER_MS)
    }

    private fun hideSubtitle() {
        subtitle.animate().alpha(0f).setDuration(FADE_MS).start()
    }

    /** Ends a call in flight or armed (MENU, round end or leaving the screen). */
    fun stop() {
        handler.removeCallbacksAndMessages(null)
        pending = null
        player?.release()
        player = null
        subtitle.animate().cancel()
        subtitle.alpha = 0f
        subtitle.text = null
    }

    companion object {
        private val TOKEN = Any()
        private const val FADE_MS = 160L
        private const val LINGER_MS = 1_200L

        /** The platform's silent and vibrate modes silence her (ringer not normal). */
        fun silenced(context: Context): Boolean {
            val audio = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return false
            return audio.ringerMode != AudioManager.RINGER_MODE_NORMAL
        }
    }
}
