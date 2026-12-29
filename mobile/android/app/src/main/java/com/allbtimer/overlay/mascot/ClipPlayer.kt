package com.allbtimer.overlay.mascot

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat

/**
 * One of her clips playing through a [MediaPlayer].
 * Main thread only.
 */
interface ClipPlayer {
    val playing: Boolean
    val positionMs: Int
    fun start()
    fun pause()
    fun seekTo(ms: Int)
    /** Over now for its host (none of its callbacks runs afterwards); a voice that still sounds fades out over [VOICE_FADE_MS] first. */
    fun release()
}

/** A voice stopped while it sounds fades out over this long (voice.ts): no click. */
const val VOICE_FADE_MS = 150L
private const val FADE_STEPS = 10

/** Opens her clips (`assets/mascot/<file>`), each prepared asynchronously. */
fun interface ClipPlayers {
    /**
     * A player for [file] being prepared: [prepared] runs once it can start, [done] when its
     * sound is over (on the main thread, never after [ClipPlayer.release]): true as the recording
     * ended, false as it was cut off (an error, headphones pulled out). null: it could not be
     * opened (nothing is left open).
     */
    fun open(file: String, prepared: (ClipPlayer) -> Unit, done: (ClipPlayer, Boolean) -> Unit): ClipPlayer?
}

/** Her clips through [MediaPlayer], read from the APK's assets. */
class MediaClipPlayers(private val context: Context) : ClipPlayers {
    override fun open(file: String, prepared: (ClipPlayer) -> Unit, done: (ClipPlayer, Boolean) -> Unit): ClipPlayer? {
        val mp = runCatching { MediaPlayer() }.getOrNull() ?: return null
        val clip = MediaClip(context.applicationContext, mp, done)
        val opened = runCatching {
            mp.setAudioAttributes(
                AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build(),
            )
            context.assets.openFd("mascot/$file").use { afd -> mp.setDataSource(afd.fileDescriptor, afd.startOffset, afd.length) }
            mp.setOnPreparedListener { if (!clip.released) prepared(clip) }
            mp.setOnCompletionListener { clip.finish(ended = true) }
            mp.setOnErrorListener { _, _, _ ->
                clip.finish(ended = false)
                true
            }
            mp.prepareAsync()
        }.isSuccess
        if (!opened) {
            clip.release()
            return null
        }
        return clip
    }
}

internal class MediaClip(
    private val context: Context,
    private val mp: MediaPlayer,
    private val done: (ClipPlayer, Boolean) -> Unit,
) : ClipPlayer {
    private var listening = false
    private val noisy = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (listening && intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) finish(ended = false)
        }
    }

    private fun unlisten() {
        if (!listening) return
        listening = false
        runCatching { context.unregisterReceiver(noisy) }
    }

    fun finish(ended: Boolean) {
        if (released) return
        // Cut off (headphones out): silent now, no fade.
        if (!ended) runCatching { mp.pause() }
        try {
            done(this, ended)
        } finally {
            release()
        }
    }

    var released = false
        private set

    override val playing: Boolean get() = !released && runCatching { mp.isPlaying }.getOrDefault(false)
    override val positionMs: Int get() = if (released) 0 else runCatching { mp.currentPosition }.getOrDefault(0)

    override fun start() {
        if (released) return
        runCatching {
            if (!listening) {
                ContextCompat.registerReceiver(
                    context, noisy, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY), ContextCompat.RECEIVER_NOT_EXPORTED,
                )
                listening = true
            }
            mp.start()
        }.onFailure { finish(ended = false) }
    }

    override fun pause() {
        unlisten()
        if (!released) runCatching { if (mp.isPlaying) mp.pause() }
    }

    override fun seekTo(ms: Int) {
        if (!released) runCatching { mp.seekTo(ms) }
    }

    override fun release() {
        if (released) return
        val sounding = playing
        released = true
        unlisten()
        if (!sounding) return free()
        val main = Handler(Looper.getMainLooper())
        for (i in 1 until FADE_STEPS) {
            val volume = 1f - i.toFloat() / FADE_STEPS
            main.postDelayed({ runCatching { mp.setVolume(volume, volume) } }, i * VOICE_FADE_MS / FADE_STEPS)
        }
        main.postDelayed(::free, VOICE_FADE_MS)
    }

    private fun free() {
        runCatching { mp.stop() }
        runCatching { mp.release() }
    }
}
