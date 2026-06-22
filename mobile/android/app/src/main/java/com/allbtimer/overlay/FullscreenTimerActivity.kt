package com.allbtimer.overlay

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ActivityInfo
import android.os.Bundle
import android.util.Log
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.WindowCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.allbtimer.overlay.databinding.ActivityFullscreenTimerBinding
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import java.time.ZoneId

class FullscreenTimerActivity : AppCompatActivity() {
    companion object {
        const val EXTRA_BATTLE_TIME = "battleTime"
        const val EXTRA_TIME_ZONE = "timeZone"
        const val EXTRA_OFFSETS_MS = "offsetsMs"
    }

    private lateinit var binding: ActivityFullscreenTimerBinding
    // Updated when ACTION_TIMEZONE_CHANGED fires so a mid-session
    // zone switch reinterprets battle wall-clock against the new zone.
    private var timeline: SessionTimeline = SessionTimeline(
        battleTime = SessionTimeline.defaultBattleTime(),
        zoneId = ZoneId.systemDefault(),
    )
    private var battleTime: String = SessionTimeline.defaultBattleTime()
    /** Sanitised advanced-mode offsets — empty list means "advanced off". */
    private var offsetsMs: List<Long> = emptyList()

    private val timezoneChangedReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != Intent.ACTION_TIMEZONE_CHANGED) return
            timeline = SessionTimeline(
                battleTime = battleTime,
                zoneId = ZoneId.systemDefault(),
            )
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        WindowCompat.setDecorFitsSystemWindows(window, false)

        binding = ActivityFullscreenTimerBinding.inflate(layoutInflater)
        setContentView(binding.root)
        // Apply the bundled Inter typeface when available, else keep the
        // XML fallback (platform bold monospace). Either way tabular digits
        // keep the readout fixed-width.
        binding.fullscreenTimerText.typeface = TimerTypefaces.timerTypeface(this)

        battleTime = intent.getStringExtra(EXTRA_BATTLE_TIME) ?: SessionTimeline.defaultBattleTime()
        // Mirrors ``OverlayService.onStartCommand``: ``ZoneId.of`` throws
        // ``DateTimeException`` on a malformed identifier; fall back to
        // ``systemDefault()`` so a stale or hostile launcher Intent does
        // not crash the activity.
        val rawZoneExtra = intent.getStringExtra(EXTRA_TIME_ZONE)
        val zoneId = rawZoneExtra?.let { raw ->
            runCatching { ZoneId.of(raw) }.getOrElse { e ->
                Log.w("FullscreenTimer", "Bad EXTRA_TIME_ZONE \"$raw\"; using system default", e)
                ZoneId.systemDefault()
            }
        } ?: ZoneId.systemDefault()
        timeline = SessionTimeline(battleTime = battleTime, zoneId = zoneId)
        offsetsMs = SessionTimeline.sanitizeOffsets(
            (intent.getLongArrayExtra(EXTRA_OFFSETS_MS) ?: LongArray(0)).toList().map { it as Long? },
        )
        applyOffsetVisibility()

        SharedRemoteClock.ensureStarted()
        registerReceiver(
            timezoneChangedReceiver,
            IntentFilter(Intent.ACTION_TIMEZONE_CHANGED),
        )
        startTimerLoop()
    }

    private fun applyOffsetVisibility() {
        binding.fullscreenOffsetLeft.typeface = TimerTypefaces.timerTypeface(this)
        binding.fullscreenOffsetRight.typeface = TimerTypefaces.timerTypeface(this)
        binding.fullscreenOffsetLeft.visibility =
            if (offsetsMs.isNotEmpty()) android.view.View.VISIBLE else android.view.View.INVISIBLE
        binding.fullscreenOffsetRight.visibility =
            if (offsetsMs.size >= 2) android.view.View.VISIBLE else android.view.View.INVISIBLE
    }

    override fun onDestroy() {
        runCatching { unregisterReceiver(timezoneChangedReceiver) }
        super.onDestroy()
    }

    private fun startTimerLoop() {
        // ``repeatOnLifecycle(STARTED)`` suspends collection while the
        // activity is in STOPPED — the screen is off, the user has
        // backgrounded the app, or another window covers ours. The pre-
        // fix raw ``CoroutineScope`` kept ``collectLatest`` running at
        // 100 Hz across these states, calling ``TextView.setText`` on
        // an invisible TextView and burning battery for nothing. The
        // ``lifecycleScope`` itself is cancelled in ``onDestroy``, so
        // we no longer need a manually-managed ``activityScope``.
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                SharedRemoteClock.nowUtcMs.collectLatest { nowUtcMs ->
                    binding.fullscreenTimerText.text = timeline.formatRemaining(nowUtcMs)
                    if (offsetsMs.isNotEmpty()) {
                        binding.fullscreenOffsetLeft.text =
                            timeline.formatOffsetSeconds(nowUtcMs, offsetsMs[0])
                    }
                    if (offsetsMs.size >= 2) {
                        binding.fullscreenOffsetRight.text =
                            timeline.formatOffsetSeconds(nowUtcMs, offsetsMs[1])
                    }
                }
            }
        }
    }
}
