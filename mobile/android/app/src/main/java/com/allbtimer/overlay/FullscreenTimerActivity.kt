package com.allbtimer.overlay

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ActivityInfo
import android.os.Build
import android.os.Bundle
import android.view.KeyEvent
import android.view.WindowManager
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.ContextCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.allbtimer.overlay.databinding.ActivityFullscreenTimerBinding
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch
import java.time.ZoneId
import kotlin.math.min

/** Fraction of the screen height the fitted timer may occupy. Width is the
 * binding constraint on every 16:9-ish landscape screen; the cap only kicks
 * in on unusually wide or short windows, as in freeform mode,
 * where a pure width fit would push the digits past the screen edges. */
internal const val FULLSCREEN_HEIGHT_CAP_FRACTION = 0.5f

/**
 * Largest text size (px) whose rendered line fits ``availableWidthPx``,
 * capped at [FULLSCREEN_HEIGHT_CAP_FRACTION] of ``availableHeightPx``.
 *
 * The scaling calculation needs only one sample. The timer face is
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
    private lateinit var binding: ActivityFullscreenTimerBinding
    private lateinit var face: FullscreenFace
    // Updated when ACTION_TIMEZONE_CHANGED fires so a mid-session
    // zone switch reinterprets battle wall-clock against the new zone.
    private var timeline: SessionTimeline = SessionTimeline(
        battleTime = SessionTimeline.defaultBattleTime(),
        zoneId = ZoneId.systemDefault(),
    )
    private var battleTime: String = SessionTimeline.defaultBattleTime()
    /** Sanitised advanced-mode offsets — empty list means "advanced off". */
    private var offsetsMs: List<Long> = emptyList()

    /** Current timer readout. */
    internal val battleTimeForTest: String get() = battleTime
    internal val offsetsForTest: List<Long> get() = offsetsMs
    internal val zoneForTest: ZoneId get() = timeline.zoneId
    // "Show ms" toggle, read from the persisted pref at launch. The
    // fullscreen text is centred by the layout, so a shorter MM:SS line
    // stays centred automatically.
    private var showMs: Boolean = true

    // Only real changes reach the views (`setText` re-measures and
    // invalidates even for an identical value): the main readout through the
    // timeline's own change check, the offsets through identity compares.
    // Up to six readouts. Each "SS" text comes from the static
    // "00".."99" table, so an identity compare is a real-change check with
    // no allocation per frame.
    private val lastOffsetTexts = arrayOfNulls<String>(OverlayHudView.MAX_READOUTS)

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
        // Only one live timer surface at a time: stop any running floating
        // overlay so it never draws on top of the full-screen digits.
        stopService(Intent(this, OverlayService::class.java))
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        WindowCompat.setDecorFitsSystemWindows(window, false)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            // The ground fills the screen beside a notch too (Android 9-14 letterbox a
            // landscape window by default); `face.setCutout` keeps the digits clear of it.
            window.attributes = window.attributes.apply {
                layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
        }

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
        // The face applies the bundled Inter typeface when available, else
        // keeps the XML fallback (platform bold monospace), then the stored
        // fullscreen look (the built-in look matches 1.2.x).
        face = FullscreenFace(binding)
        val store = ConfigStore(this)
        face.applyLook(
            LiveLook.resolve(
                store.fullscreenLook,
                Customization.SURFACE_FULLSCREEN,
                Customization.FULLSCREEN_HOST_LOOK,
                ContextCompat.getColor(this, R.color.fullscreen_offset_text),
            ),
        )

        // The saved config and the system zone, as the overlay reads them: a
        // recreated activity (process death, restore) never brings back the
        // zone or battle time of its original launch.
        val config = store.load()
        battleTime = config.battleTime
        timeline = SessionTimeline(battleTime = battleTime, zoneId = ZoneId.systemDefault())
        offsetsMs = config.effectiveOffsets()
        showMs = store.showMs
        face.setRhythm(store.rhythm)
        face.configureOffsets(
            offsetsMs.size,
            sides = store.offsetLayout == Customization.OFFSET_LAYOUT_SIDES,
            tagTexts = if (NanahoCore.offsetTagsVisible(store.offsetTags.toLong(), offsetsMs.size.toLong(), Customization.SURFACE_FULLSCREEN)) {
                offsetsMs.map(LiveLook::offsetTag)
            } else {
                null
            },
        )

        // Scale-to-fit: the digits fill the screen width (like the iOS
        // fullscreen surface) instead of sitting at a fixed sp size that
        // looks tiny on tablets. Refit on real size changes only
        // (rotation, freeform resize, cutout inset delivery) plus digit-
        // count changes in the tick loop - never per frame.
        binding.root.addOnLayoutChangeListener { _, l, t, r, b, ol, ot, oldR, oldB ->
            if ((r - l) != (oldR - ol) || (b - t) != (oldB - ot)) face.refit()
        }
        ViewCompat.setOnApplyWindowInsetsListener(binding.root) { _, insets ->
            val cutout = insets.getInsets(WindowInsetsCompat.Type.displayCutout())
            face.setCutout(cutout.left, cutout.top, cutout.right, cutout.bottom)
            insets
        }

        // After process death Android can restore this Activity first: seed
        // the saved frame rate, calibration and warm start like setup does.
        ClockSeed.seed(this)
        registerReceiver(
            timezoneChangedReceiver,
            IntentFilter(Intent.ACTION_TIMEZONE_CHANGED),
        )
        startTimerLoop()
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean =
        event.escapeAsBack(onBackPressedDispatcher::onBackPressed) || super.onKeyDown(keyCode, event)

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
        // Rhythm aids follow the clock in every phase while the activity is started.
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                val cue = face.cueView ?: return@repeatOnLifecycle
                cue.setBattleStart(timeline.battleStartUtcMs(SharedRemoteClock.currentNowUtcMs()))
                cue.setLive(true)
                try {
                    SharedRemoteClock.anchors.collect { cue.reanchor() }
                } finally {
                    cue.setLive(false)
                }
            }
        }
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                // The current grid frame first, then the loop's frames. The flow
                // first replays the frame it held when the loop parked (screen
                // off, backgrounded), so that one is skipped.
                renderFrame(SharedRemoteClock.currentNowUtcMs())
                SharedRemoteClock.nowUtcMs.drop(1).collect { nowUtcMs -> renderFrame(nowUtcMs) }
            }
        }
    }

    /**
     * One frame. One native call (Rust core); the readout reaches the label
     * from the timeline's reused char buffer, only on a real change (no
     * allocation per frame).
     */
    private fun renderFrame(nowUtcMs: Long) {
        val tl = timeline
        if (tl.render(nowUtcMs, showMs, offsetsMs)) {
            // Digit-count changes (a far-out WAITING phase grows the minutes
            // field past 2 digits, and it shrinks back as the battle nears)
            // refit inside the face: at most once per minute boundary.
            face.render(tl.frameChars, tl.frameTextLength)
        }
        face.cueView?.setBattleStart(tl.battleStartUtcMs(nowUtcMs))
        for (i in 0 until tl.frameOffsetCount) {
            val text = tl.frameOffsetText(i)
            if (text !== lastOffsetTexts[i]) {
                lastOffsetTexts[i] = text
                face.renderOffset(i, text)
            }
        }
    }
}
