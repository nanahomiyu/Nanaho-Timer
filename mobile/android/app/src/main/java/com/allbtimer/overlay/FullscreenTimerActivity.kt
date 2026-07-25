package com.allbtimer.overlay

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ActivityInfo
import android.os.Bundle
import android.text.TextPaint
import android.util.Log
import android.util.TypedValue
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.allbtimer.overlay.databinding.ActivityFullscreenTimerBinding
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import java.time.ZoneId
import kotlin.math.abs
import kotlin.math.min

/** Fraction of the screen height the fitted timer may occupy. Width is the
 * binding constraint on every 16:9-ish landscape screen; the cap only kicks
 * in on unusually wide/short windows (freeform resize, ultra-wide emulator)
 * where a pure width fit would push the digits past the screen edges. */
internal const val FULLSCREEN_HEIGHT_CAP_FRACTION = 0.5f

/**
 * Largest text size (px) whose rendered line fits ``availableWidthPx``,
 * capped at [FULLSCREEN_HEIGHT_CAP_FRACTION] of ``availableHeightPx``.
 *
 * Pure scaling math, extracted file-level for JVM tests: the timer face is
 * tabular-digit with em-based letter spacing, so line width is linear in
 * text size and one reference measurement determines the whole family.
 * Returns 0 for degenerate inputs (caller keeps the current size).
 */
internal fun fitTimerTextSizePx(
    measuredWidthAtRefSize: Float,
    refSizePx: Float,
    availableWidthPx: Float,
    availableHeightPx: Float,
): Float {
    if (measuredWidthAtRefSize <= 0f || refSizePx <= 0f) return 0f
    if (availableWidthPx <= 0f || availableHeightPx <= 0f) return 0f
    val widthFit = refSizePx * availableWidthPx / measuredWidthAtRefSize
    return min(widthFit, availableHeightPx * FULLSCREEN_HEIGHT_CAP_FRACTION)
}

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
    // "Show ms" toggle, read from the persisted pref at launch. The
    // fullscreen text is centred by the layout, so a shorter MM:SS line
    // stays centred automatically.
    private var showMs: Boolean = true

    // Suppress redundant `TextView.setText` on the 100 Hz clock stream -
    // setText re-measures/invalidates even for an identical string. One
    // gate per TextView, mirroring `OverlayService`'s inline lastText
    // guards: the main readout's gate mainly spares work in the static
    // DONE phase, while the once-per-second "SS" offset readouts skip
    // ~9 of every 10 redundant sets.
    private val timerTextGate = TextChangeGate()
    private val offsetLeftGate = TextChangeGate()
    private val offsetRightGate = TextChangeGate()

    // Horizontal display-cutout inset (left + right, px), tracked so the
    // fitted digits never run under a camera notch in landscape.
    private var cutoutHorizontalPx = 0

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
        // Fully immersive: hide the system bars (swipe reveals them
        // transiently). Edge-to-edge alone left the status bar over the
        // digits and let the corner offset labels collide with the gesture
        // pill in landscape.
        WindowCompat.getInsetsController(window, binding.root).apply {
            systemBarsBehavior =
                WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            hide(WindowInsetsCompat.Type.systemBars())
        }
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
        showMs = ConfigStore(this).showMs
        applyOffsetVisibility()

        // Scale-to-fit: the digits fill the screen width (like the iOS
        // fullscreen surface) instead of sitting at a fixed sp size that
        // looks tiny on tablets/emulators. Refit on real size changes only
        // (rotation, freeform resize, cutout inset delivery) plus digit-
        // count changes in the tick loop - never per frame.
        binding.root.addOnLayoutChangeListener { _, l, t, r, b, ol, ot, oldR, oldB ->
            if ((r - l) != (oldR - ol) || (b - t) != (oldB - ot)) refitTimerText()
        }
        ViewCompat.setOnApplyWindowInsetsListener(binding.root) { _, insets ->
            val cutout = insets.getInsets(WindowInsetsCompat.Type.displayCutout())
            val horizontal = cutout.left + cutout.right
            if (horizontal != cutoutHorizontalPx) {
                cutoutHorizontalPx = horizontal
                refitTimerText()
            }
            insets
        }

        SharedRemoteClock.ensureStarted()
        registerReceiver(
            timezoneChangedReceiver,
            IntentFilter(Intent.ACTION_TIMEZONE_CHANGED),
        )
        startTimerLoop()
    }

    /**
     * Fit the main readout to the current window. Measures the CURRENT text
     * at a reference size with a copy of the view's own paint (typeface,
     * tnum, em letter-spacing all carry over) and scales linearly - see
     * [fitTimerTextSizePx]. The 24dp side padding mirrors the iOS surface's
     * horizontal breathing room; display-cutout insets are subtracted on
     * top so a landscape notch never covers a digit.
     */
    private fun refitTimerText() {
        val text = binding.fullscreenTimerText.text?.toString().orEmpty()
        if (text.isEmpty()) return
        val density = resources.displayMetrics.density
        val available = binding.root.width - cutoutHorizontalPx - 2f * (24f * density)
        val refSizePx = 100f
        val paint = TextPaint(binding.fullscreenTimerText.paint)
        paint.textSize = refSizePx
        val target = fitTimerTextSizePx(
            measuredWidthAtRefSize = paint.measureText(text),
            refSizePx = refSizePx,
            availableWidthPx = available,
            availableHeightPx = binding.root.height.toFloat(),
        )
        // Sub-pixel jitter guard: setTextSize re-measures the whole view.
        if (target > 0f && abs(target - binding.fullscreenTimerText.textSize) >= 0.5f) {
            binding.fullscreenTimerText.setTextSize(TypedValue.COMPLEX_UNIT_PX, target)
        }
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
        // backgrounded the app, or another window covers ours. A raw
        // ``CoroutineScope`` (not lifecycle-bound) would keep
        // ``collectLatest`` running at 100 Hz across these states,
        // calling ``TextView.setText`` on an invisible TextView and
        // burning battery for nothing. The ``lifecycleScope`` itself is
        // cancelled in ``onDestroy``, so no manually-managed scope is
        // needed.
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                SharedRemoteClock.nowUtcMs.collectLatest { nowUtcMs ->
                    val timerText = timeline.formatRemaining(nowUtcMs, showMs)
                    if (timerTextGate.accept(timerText)) {
                        // Digit-count changes (a far-out WAITING phase grows
                        // the minutes field past 2 digits, and it shrinks
                        // back as the battle nears) change the line width,
                        // so the fitted size must be recomputed. Rare by
                        // construction: at most once per minute boundary.
                        val lengthChanged =
                            binding.fullscreenTimerText.text?.length != timerText.length
                        binding.fullscreenTimerText.text = timerText
                        if (lengthChanged) refitTimerText()
                    }
                    if (offsetsMs.isNotEmpty()) {
                        val left = timeline.formatOffsetSeconds(nowUtcMs, offsetsMs[0])
                        if (offsetLeftGate.accept(left)) {
                            binding.fullscreenOffsetLeft.text = left
                        }
                    }
                    if (offsetsMs.size >= 2) {
                        val right = timeline.formatOffsetSeconds(nowUtcMs, offsetsMs[1])
                        if (offsetRightGate.accept(right)) {
                            binding.fullscreenOffsetRight.text = right
                        }
                    }
                }
            }
        }
    }
}
