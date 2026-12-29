package com.allbtimer.overlay

import android.app.Activity
import android.content.Context
import android.content.res.Configuration
import android.graphics.drawable.ColorDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Choreographer
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.TextView
import androidx.activity.OnBackPressedCallback
import androidx.appcompat.app.AppCompatActivity
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.ComposeView
import androidx.compose.ui.platform.ViewCompositionStrategy
import androidx.compose.ui.unit.dp
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.input.key.Key
import androidx.core.content.ContextCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.allbtimer.overlay.PracticeBattle.Companion.NS_PER_MS
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.random.Random

/**
 * In landscape, the player taps a card within the window for each called
 * second. The report shows the score and one-tap setting suggestions.
 * [PracticeRound] uses the Rust core's rules (docs/core-contracts.md section 14).
 *
 * One Activity holds every practice screen. The court is one
 * persistent view behind them all and the screens cross-fade over it, so a
 * screen change never shows a white or black frame. The pages follow the light or
 * dark theme and the window behind the court wears their ground, so the entry from the
 * portrait setup screen does not flash either.
 *
 * Foreground only (lightweight-app rule): the wake loop, the frame pacing
 * and the timer collection stop with the Activity. Leaving discards only
 * an unfinished round.
 */
class PracticeActivity : AppCompatActivity(), PracticeRound.Listener, PracticeReportActions {

    enum class Screen { INTRO, HOME, PLAYING, REPORT, HISTORY }

    /** Compose-visible state (main thread). */
    var screen by mutableStateOf(Screen.HOME)
        private set
    /** The HOME box is up ([PracticeHomeBox]). */
    var homeOpen by mutableStateOf(false)
        private set
    /**
     * Practice is landscape only (the game is never portrait).
     * `sensorLandscape` locks it where the system lets it; a window taller than
     * wide (Android 16 may ignore the lock on large screens; split screen, freeform)
     * shows one message over every screen: no round starts, and a running round
     * stands still (as behind the HOME box) until it is landscape again.
     */
    var portrait by mutableStateOf(false)
        private set
    var multiWindow by mutableStateOf(false)
        private set
    var report by mutableStateOf<PracticeReportData?>(null)
        private set
    var settingsGeneration by mutableStateOf(0)
        private set
    private var historyFrom = Screen.HOME
    /** One for the pages, the scene and the HOME box over it: they are one window. */
    internal val keys = KeyNavigation()

    /** The battle overlay's lock, which the practice timer shares (ConfigStore.overlayLocked). */
    var timerLocked = Customization.OVERLAY_LOCKED_DEFAULT
        private set
    private var padHidden = false

    lateinit var store: PracticeStore
        private set
    private lateinit var config: ConfigStore

    /** The debug demo player (`--ez demo true`); always null in release. */
    private var demo: PracticeDemo? = null
    private val scene = PracticeScene()
    private lateinit var geo: PracticeLayout
    private lateinit var field: PracticeFieldView
    private lateinit var fx: PracticeFxView
    private lateinit var hud: PracticeHudView
    private lateinit var chat: PracticeChatView
    private lateinit var bar: PracticeBarView
    private lateinit var clock: PracticeClockView
    private lateinit var clockRed: PracticeClockView
    private lateinit var home: PracticeHomeButton
    private lateinit var centre: PracticeCentreView
    /** What the HOME box hides while it is up: the CALL, the timing bar, the subtitle, the banner, the word. */
    private lateinit var cues: FrameLayout
    private lateinit var homeBox: ComposeView
    private lateinit var homeShade: View
    private lateinit var row: PracticeRowView
    private lateinit var word: PracticeWordView
    private lateinit var timerBox: PracticeTimerBox
    private lateinit var hitBar: PracticeHitBarView
    /** The battle overlay's in-game pad, shown under the timer while it is unlocked. */
    private lateinit var pad: OverlayNudgePad
    private lateinit var hint: TextView
    private lateinit var callLive: TextView
    /** The judgement for screen readers (the stage's one status region; the word itself is drawn). */
    private lateinit var judgeLive: TextView
    /** Her start call's subtitle (bottom centre) and its player ([PracticeVoice]: audio and text, never her figure). */
    private lateinit var voiceLine: TextView
    private lateinit var voice: com.allbtimer.overlay.mascot.PracticeVoice
    private lateinit var stage: PracticeStage

    private var round: PracticeRound? = null
    private lateinit var battle: PracticeBattle
    private var roundMinutes = PracticeStore.DEFAULT_MINUTES
    private var roundEffects = Practice.DISTRACTION_DEFAULT
    private val timeline = SessionTimeline(SessionTimeline.defaultBattleTime(), java.time.ZoneOffset.UTC)
    private var showMs = true
    private var offsetsMs: List<Long> = emptyList()
    private val lastOffsetTexts = arrayOfNulls<String>(OverlayHudView.MAX_READOUTS)
    private val ringsScratch = BooleanArray(Practice.HAND_SIZE)
    private val kindsScratch = IntArray(Practice.HAND_SIZE)

    private var loopJob: Job? = null
    private var timerJob: Job? = null
    private val rearm = Channel<Unit>(Channel.CONFLATED)
    private val handler = Handler(Looper.getMainLooper())
    private var framesPosted = false
    private var delayedFrame = false
    private var lastFrameNs = 0L
    private val rowPace = RowPace()
    private val redPace = RowPace()
    private var lastHudKey = Long.MIN_VALUE
    private var centreWas = false
    private var barWas = false
    private var chatWas = false
    private var enteringWas = false
    private var fxWasLive = false
    private var shakeWas = false
    private var reportPending: Runnable? = null
    /** The drag hint is up (the countdown of a round whose timer was never placed). */
    private var hintShown = false

    private val frameCallback = Choreographer.FrameCallback { frameNs -> onFrame(frameNs) }
    private val wakeFrames = Runnable { requestFrames() }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        ClockSeed.seed(this)
        store = PracticeStore(this)
        config = ConfigStore(this)
        geo = PracticeLayout(resources.displayMetrics.density)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        applyBarAppearance()
        // Portrait setup -> landscape practice: crossfade the rotation instead
        // of the default rotate (which shows a black letterbox mid-turn).
        window.attributes = window.attributes.apply {
            rotationAnimation = WindowManager.LayoutParams.ROTATION_ANIMATION_CROSSFADE
        }
        WindowInsetsControllerCompat(window, window.decorView).apply {
            hide(WindowInsetsCompat.Type.systemBars())
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
        if (Build.VERSION.SDK_INT >= 28) {
            window.attributes = window.attributes.apply {
                layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
        }
        if (Build.VERSION.SDK_INT >= 34) {
            overrideActivityTransition(Activity.OVERRIDE_TRANSITION_OPEN, android.R.anim.fade_in, android.R.anim.fade_out)
            overrideActivityTransition(Activity.OVERRIDE_TRANSITION_CLOSE, android.R.anim.fade_in, android.R.anim.fade_out)
        }
        multiWindow = isInMultiWindowMode
        setContentView(buildRoot())
        warmStage()
        // The lock or the place changed elsewhere (the overlay's notification, the setup card): follow it.
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                launch {
                    OverlayPositionBus.positionGeneration.collect {
                        if (round != null) timerBox.follow(config.overlayPosition(landscape = true))
                    }
                }
                launch {
                    OverlayPositionBus.locked.collect { value ->
                        if (value != null && value != timerLocked) {
                            timerLocked = value
                            padHidden = false
                            timerBox.locked = value
                            syncPad()
                        }
                    }
                }
                OverlayPositionBus.padHidden.collect { value ->
                    if (value != null && !timerLocked && value != padHidden) {
                        padHidden = value
                        syncPad()
                    }
                }
            }
        }
        demo = if (intent.getBooleanExtra(EXTRA_DEMO, false)) practiceDemoFor(this) else null
        screen = if (store.introSeen) Screen.HOME else Screen.INTRO
        val back = object : OnBackPressedCallback(!backLeaves) {
            override fun handleOnBackPressed() = onBack()
        }
        onBackPressedDispatcher.addCallback(this, back)
        // Where Back only leaves, it is the system's own, with its preview of the page behind.
        lifecycleScope.launch { snapshotFlow { backLeaves }.collect { back.isEnabled = !it } }
    }

    private val backLeaves get() = portrait || screen == Screen.HOME

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        // The theme changes in place.
        applyBarAppearance()
    }

    /** The window's ground, and the bars over it where the system keeps them (split screen, a swipe). */
    private fun applyBarAppearance() {
        val ground = ContextCompat.getColor(this, R.color.practice_ground)
        val dark = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
        window.setBackgroundDrawable(ColorDrawable(ground))
        @Suppress("DEPRECATION")
        if (Build.VERSION.SDK_INT < 35) {
            window.statusBarColor = ground
            window.navigationBarColor = ground
        }
        WindowCompat.getInsetsController(window, window.decorView).apply {
            isAppearanceLightStatusBars = !dark
            isAppearanceLightNavigationBars = !dark
        }
    }

    // The scene's own views are no part of a composition that watches the keys.
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        keys.key(Key(event.keyCode))
        return super.dispatchKeyEvent(event)
    }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) keys.on = false
        return super.dispatchTouchEvent(event)
    }

    override fun dispatchGenericMotionEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_SCROLL) keys.on = false
        return super.dispatchGenericMotionEvent(event)
    }

    private fun buildRoot(): View {
        // No root background: the window background (the pages' ground) shows
        // until the court is decoded, and the field covers it after.
        val root = FrameLayout(this)
        val hudText = PracticeHudText(
            menu = getString(R.string.practice_hud_menu),
            home = getString(R.string.practice_hud_home),
            call = getString(R.string.practice_hud_call),
            inWindow = getString(R.string.practice_hud_in_window),
            leader = getString(R.string.practice_hud_leader),
            go = getString(R.string.practice_go),
            time = getString(R.string.practice_time_up),
        )
        field = PracticeFieldView(this)
        fx = PracticeFxView(this, scene)
        hud = PracticeHudView(this, scene, geo, hudText)
        chat = PracticeChatView(this, scene, geo, hudText)
        bar = PracticeBarView(this, scene, geo)
        clock = PracticeClockView(this, geo, red = false)
        clockRed = PracticeClockView(this, geo, red = true)
        home = PracticeHomeButton(this, geo, hudText.home).apply { setOnClickListener { showHome(true) } }
        centre = PracticeCentreView(this, scene, geo, hudText)
        hitBar = PracticeHitBarView(this, geo)
        row = PracticeRowView(this, scene, geo).apply {
            onCardDown = ::onCardDown
        }
        word = PracticeWordView(this)
        timerBox = PracticeTimerBox(this, geo).apply {
            // A move here is the battle overlay's own (practice is always landscape): the
            // setup card and a running overlay follow through the bus.
            onMoved = { x, y ->
                config.setOverlayPosition(landscape = true, x to y)
                OverlayPositionBus.positionChanged()
            }
            onPlaced = ::syncPad
            onMoveStarted = ::hideHint
            // Tap toggles the toolbar (or reaches HOME if parked directly over it); never a card press.
            onTap = { x, y -> if (geo.at.homeTouch.contains(x, y)) showHome(true) else togglePad() }
            onToggleToolbar = ::togglePad
        }
        pad = OverlayNudgePad(
            this,
            onNudge = { dx, dy -> timerBox.nudge(dx, dy) },
            onLock = { lockTimer(true) },
            onRelease = { timerBox.commitNudge() },
            onCentre = { timerBox.centreHorizontally() },
            onReset = ::resetTimerPosition,
            onResize = { timerBox.hud.applyScale(it) },
        ).apply { visibility = View.GONE }
        hint = practicePill(this, 12.5f, 10f, ContextCompat.getColor(this, R.color.practice_hint)).apply {
            visibility = View.GONE
            addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> if (hintShown) positionHint() }
            text = com.allbtimer.overlay.wizard.phrased(getString(R.string.practice_drag_hint), localeTag())
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        callLive = TextView(this).apply {
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
            // Alpha zero also hides the live region from TalkBack.
            setTextColor(android.graphics.Color.TRANSPARENT)
            textSize = 1f
        }
        judgeLive = TextView(this).apply {
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
            setTextColor(android.graphics.Color.TRANSPARENT)
            textSize = 1f
        }
        voiceLine = practicePill(this, 14f, 12f, 0xB3070D1C.toInt()).apply {
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        voice = com.allbtimer.overlay.mascot.PracticeVoice(applicationContext, voiceLine)
        lifecycleScope.launch { voice.prepare() }
        val match = ViewGroup.LayoutParams.MATCH_PARENT
        val wrap = ViewGroup.LayoutParams.WRAP_CONTENT
        // The field overhangs by the shake reach (5 dp), so a shake never shows an edge.
        val reach = -geo.dp(8f).toInt()
        root.addView(field, FrameLayout.LayoutParams(match, match).apply { setMargins(reach, reach, reach, reach) })
        root.addView(fx, FrameLayout.LayoutParams(match, match))
        cues = FrameLayout(this).apply {
            addView(hitBar, FrameLayout.LayoutParams(match, match))
            addView(word, FrameLayout.LayoutParams(wrap, wrap))
            addView(centre, FrameLayout.LayoutParams(match, match))
            addView(voiceLine, FrameLayout.LayoutParams(wrap, wrap))
        }
        homeShade = View(this).apply {
            visibility = View.GONE
            alpha = 0f
            setBackgroundColor(android.graphics.Color.BLACK)
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            // Nothing under it takes a press, and one beside the box closes nothing.
            isClickable = true
            isFocusable = false
        }
        homeBox = ComposeView(this).apply {
            visibility = View.GONE
            setViewCompositionStrategy(ViewCompositionStrategy.DisposeOnViewTreeLifecycleDestroyed)
            setContent {
                PracticeTheme(keys) {
                    PracticeHomeBox(
                        homeOpen, { (geo.u / resources.displayMetrics.density).dp }, scene.reducedMotion,
                        keep = { showHome(false) }, report = ::endWithReport, quit = ::quitRound,
                        gone = {
                            visibility = View.GONE
                            homeShade.visibility = View.GONE
                            homeShade.alpha = 0f
                        },
                        shade = { homeShade.alpha = 0.4f * it },
                    )
                }
            }
        }
        stage = PracticeStage(this, geo, row).apply {
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
            alpha = 0f
            visibility = View.INVISIBLE
            addView(hud, FrameLayout.LayoutParams(match, match))
            addView(chat, FrameLayout.LayoutParams(match, match))
            addView(this@PracticeActivity.bar, FrameLayout.LayoutParams(wrap, wrap))
            addView(clock, FrameLayout.LayoutParams(wrap, wrap))
            addView(clockRed, FrameLayout.LayoutParams(wrap, wrap))
            addView(this@PracticeActivity.home, FrameLayout.LayoutParams(wrap, wrap))
            addView(row, FrameLayout.LayoutParams(match, match))
            addView(cues, FrameLayout.LayoutParams(match, match))
            addView(homeShade, FrameLayout.LayoutParams(match, match))
            // The player's timer lies over everything but the HOME box, and still moves beside that.
            addView(timerBox, FrameLayout.LayoutParams(wrap, wrap))
            addView(pad, FrameLayout.LayoutParams(wrap, wrap))
            addView(hint, FrameLayout.LayoutParams(wrap, wrap))
            addView(homeBox, FrameLayout.LayoutParams(match, match))
            addView(callLive, FrameLayout.LayoutParams(wrap, wrap))
            addView(judgeLive, FrameLayout.LayoutParams(wrap, wrap))
            subtitle = voiceLine
            bar = this@PracticeActivity.bar
            clocks = listOf(clock, clockRed)
            home = this@PracticeActivity.home
        }
        root.addView(stage, FrameLayout.LayoutParams(match, match))
        val compose = ComposeView(this).apply {
            setViewCompositionStrategy(ViewCompositionStrategy.DisposeOnViewTreeLifecycleDestroyed)
            setContent { PracticeScreens(this@PracticeActivity) }
        }
        root.addView(compose, FrameLayout.LayoutParams(match, match))
        root.addOnLayoutChangeListener { _, l, t, r, b, _, _, _, _ -> stageResized(r - l, b - t) }
        ViewCompat.setOnApplyWindowInsetsListener(root) { _, insets ->
            val cut = insets.getInsets(WindowInsetsCompat.Type.displayCutout())
            // Only a bar on show moves the scene. The swipe zone under it stays free of cards.
            val nav = insets.getInsets(WindowInsetsCompat.Type.navigationBars())
            val swipe = insets.getInsets(WindowInsetsCompat.Type.mandatorySystemGestures())
            if (geo.setInsets(sceneInsets(cut), sceneInsets(nav, swipe.bottom))) {
                stage.requestLayout()
                row.requestLayout()
                timerBox.requestLayout()
                stage.followTimer()
                invalidateScene()
            }
            insets
        }
        return root
    }

    private fun sceneInsets(i: androidx.core.graphics.Insets, indicator: Int = 0) =
        SceneInsets(i.left.toFloat(), i.right.toFloat(), i.top.toFloat(), i.bottom.toFloat(), indicator.toFloat())

    /**
     * Draws the stage once, invisibly (1 % under the screens' scrim), while
     * the first screen opens: the first frames of a stage otherwise compile
     * its shaders and upload its glyphs during the Start fade, which then
     * jumps instead of fading on the first round of a process.
     */
    private fun warmStage() {
        val hand = IntArray(Practice.HAND_SIZE) { it * 4 }
        scene.reset(hand, BooleanArray(Practice.HAND_SIZE) { it % 2 == 1 }, 180_000L)
        timerBox.hud.render("00:00:00")
        stage.alpha = 0.01f
        stage.visibility = View.VISIBLE
        stage.postOnAnimation {
            stage.postOnAnimation {
                if (round == null) {
                    stage.alpha = 0f
                    stage.visibility = View.INVISIBLE
                }
            }
        }
    }

    // ------------------------------------------------------------ screens

    override fun onResume() {
        super.onResume()
        report?.edits?.refresh(config.calibrationMs)
    }

    override fun show(next: Screen) {
        if (next == Screen.REPORT) report?.edits?.refresh(config.calibrationMs)
        if (next == Screen.HOME) settingsGeneration++
        if (next == Screen.HISTORY && screen != Screen.HISTORY) historyFrom = screen
        screen = next
    }

    /** History steps back to the report it was opened from (web `Practice.tsx` back()), else home. */
    fun historyBack() = show(if (historyFrom == Screen.REPORT && report != null) Screen.REPORT else Screen.HOME)

    fun finishIntro() {
        store.introSeen = true
        show(Screen.HOME)
    }

    override fun onMultiWindowModeChanged(isInMultiWindowMode: Boolean, newConfig: Configuration) {
        super.onMultiWindowModeChanged(isInMultiWindowMode, newConfig)
        multiWindow = isInMultiWindowMode
        syncCover()
    }

    private fun onBack() {
        if (portrait) return finishPractice()
        when (screen) {
            Screen.PLAYING -> showHome(!homeOpen)
            Screen.INTRO -> finishIntro()
            Screen.REPORT -> show(Screen.HOME)
            Screen.HISTORY -> historyBack()
            Screen.HOME -> finishPractice()
        }
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean = event.escapeAsBack {
        val open = homeOpen
        onBack()
        // The box it opens starts on "Keep playing".
        if (homeOpen && !open) keys.on = true
    } || super.onKeyDown(keyCode, event)

    /** The HOME box is still closing until here: a second press neither opens it again nor leaves. */
    private var homeClosedAt = 0L

    /** The round stands still behind the box; its time may run out in the very instant it opens. */
    fun showHome(open: Boolean) {
        val r = round ?: return
        if (r.finished || open == homeOpen || (open && (portrait || SystemClock.uptimeMillis() < homeClosedAt))) return
        if (open) {
            if (!standStill()) return
            homeBox.visibility = View.VISIBLE
            homeShade.visibility = View.VISIBLE
        } else {
            homeClosedAt = SystemClock.uptimeMillis() + homeBoxMs(scene.reducedMotion)
        }
        homeOpen = open
        if (!open) goOn()
        updateHand()
    }

    /**
     * Stops the round's clock ([PracticeBattle.stop]) after what was due by this instant, and with it
     * everything that waits for it: no frame, wake or voice until [goOn]. False: the time was up.
     */
    private fun standStill(): Boolean {
        val r = round ?: return false
        battle.stop(SharedRemoteClock.monoNowNs())
        r.pump(elapsedNow())
        if (r.finished) return false
        voice.stop()
        demo?.hold(true)
        stopLoops()
        stopFrames()
        timerBox.hud.cueView?.rest()
        return true
    }

    /** The round goes on from the instant it stood still at. */
    private fun goOn() {
        battle.go(SharedRemoteClock.monoNowNs())
        timerBox.hud.cueView?.move()
        demo?.hold(false)
        startLoops()
        requestFrames()
    }

    private var cuesShown = true

    /** Hidden only while the HOME box is up: else their words would show through behind its own. [updateHand] decides. */
    private fun showCues(shown: Boolean) {
        if (shown == cuesShown) return
        cuesShown = shown
        cues.animate().alpha(if (shown) 1f else 0f).setDuration(homeBoxMs(scene.reducedMotion).toLong()).setInterpolator(HINT_EASE).start()
    }

    /** The window's size on every layout: a turn stops the round, or lets it go on unless the box is up. A square is landscape. */
    internal fun stageResized(width: Int, height: Int) {
        val next = height > width
        if (next == portrait) return
        portrait = next
        if (round?.finished != false) return
        if (!homeOpen) if (next) standStill() else goOn()
        updateHand()
    }

    private fun updateHand() {
        val running = round?.finished == false && !portrait
        val playing = running && !homeOpen
        // A round that is left takes them along as they are; the next one starts with them shown.
        if (round != null) showCues(!homeOpen)
        stage.importantForAccessibility = if (running) {
            View.IMPORTANT_FOR_ACCESSIBILITY_AUTO
        } else {
            View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        if (!running) {
            stage.clearFocus()
            timerBox.cancelDrag()
            pad.endPress()
            timerBox.commitNudge()
        }
        if (!playing) judgeLive.text = null
        stage.descendantFocusability = if (running) ViewGroup.FOCUS_AFTER_DESCENDANTS else ViewGroup.FOCUS_BLOCK_DESCENDANTS
        // Under the box the cards and HOME are out of reach. The timer stays in reach beside it.
        for (v in arrayOf(row, home)) {
            v.importantForAccessibility = if (playing) View.IMPORTANT_FOR_ACCESSIBILITY_YES else View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            v.isFocusable = playing
        }
        home.isEnabled = playing
        stage.asking = running && homeOpen
        row.enabledForInput = playing
        updateCall()
    }

    private fun updateCall() {
        callLive.text = if (row.enabledForInput && scene.callOpen) {
            getString(R.string.practice_call_a11y, scene.callLabel)
        } else {
            null
        }
    }

    fun finishPractice() {
        endRound(null)
        finish()
    }

    override fun finish() {
        super.finish()
        if (Build.VERSION.SDK_INT < 34) {
            @Suppress("DEPRECATION")
            overridePendingTransition(android.R.anim.fade_in, android.R.anim.fade_out)
        }
    }

    /** The in-app switch once set (either way), else the system's Remove animations: the same
     *  rule as the web and Apple, and what the switch shows. */
    fun reducedMotion(): Boolean = store.reducedMotion ?: systemReducedMotion(this)

    private fun updateMotion(systemReduced: Boolean) {
        if (round == null) return
        val reduced = store.reducedMotion ?: systemReduced
        if (reduced == scene.reducedMotion) return
        scene.reducedMotion = reduced
        timerBox.hud.cueView?.setPractice(battle, reduced)
        // The frame loop may be parked. Repaint everything once in its new state.
        row.invalidate()
        fx.invalidate()
        invalidateScene()
        applyFeedbackFrame(scene, word, geo, elapsedNow())
        requestFrames()
    }

    // ------------------------------------------------------------ round

    override fun startRound() {
        if (portrait) return
        endRound(null, again = true)
        roundMinutes = store.minutes
        roundEffects = store.effects
        val (startCs, endCs, _) = store.window()
        val seed = Random.nextInt()
        val r = PracticeRound(seed, roundMinutes.toLong(), store.cooldown, startCs.toLong(), endCs.toLong(), this)
        round = r
        syncCover()
        scene.reducedMotion = reducedMotion()
        val state = r.state()
        for (i in 0 until Practice.HAND_SIZE) {
            kindsScratch[i] = state[Practice.ST_HAND + i].toInt()
            ringsScratch[i] = state[Practice.ST_RINGS + i] == 1L
        }
        scene.reset(kindsScratch, ringsScratch, r.sessionMs)
        row.cardsChanged()
        fx.plan = Practice.distractionPlan(seed, roundEffects, r.sessionMs)
        fx.real = roundEffects == Practice.DISTRACTION_REAL
        hud.level = when (roundEffects) {
            Practice.DISTRACTION_OFF -> ""
            Practice.DISTRACTION_LOW -> getString(R.string.practice_effects_low)
            Practice.DISTRACTION_REAL -> getString(R.string.practice_effects_real)
            else -> getString(R.string.practice_effects_medium)
        }
        bar.lively = roundEffects != Practice.DISTRACTION_OFF
        applyFeedbackFrame(scene, word, geo, Long.MIN_VALUE)
        hitBar.windowMs = r.windowMs
        hitBar.clear()
        val mono = SharedRemoteClock.monoNowNs()
        val countdownNs = COUNTDOWN_MS * NS_PER_MS
        battle = PracticeBattle(SharedRemoteClock.authoritativeUtcNsAt(mono) + countdownNs, r.r0, mono + countdownNs)
        configureTimer()
        judgeLive.text = null
        report = null
        homeOpen = false
        cues.animate().cancel()
        cues.alpha = 1f
        cuesShown = true
        enteringWas = true
        invalidateScene()
        screen = Screen.PLAYING
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        showStage(true)
        syncPad()
        updateHand()
        voice.armStart(seed.toLong(), localeTag(), ::elapsedNow, ::startCallAllowed)
        if (config.overlayPosition(landscape = true) == null && !timerLocked) showHint()
        startLoops()
        requestFrames()
    }

    /** voiceRules callAllowed at the round's start: on screen, her voice on, not silenced, no real battle on a live surface. */
    internal fun startCallAllowed(): Boolean {
        if (homeOpen || portrait || round?.finished != false) return false
        val now = Math.floorDiv(SharedRemoteClock.authoritativeUtcNs(), NS_PER_MS)
        val real = runCatching { SessionTimeline(config.load().battleTime, java.time.ZoneId.systemDefault()).snapshot(now).phase }.getOrNull()
        val phase = when (real) {
            Phase.PREP -> com.allbtimer.overlay.mascot.RealPhase.PREP
            Phase.BATTLE -> com.allbtimer.overlay.mascot.RealPhase.BATTLE
            Phase.FINISHED -> com.allbtimer.overlay.mascot.RealPhase.DONE
            else -> com.allbtimer.overlay.mascot.RealPhase.WAITING
        }
        return com.allbtimer.overlay.mascot.callAllowed(
            foreground = lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED) && screen == Screen.PLAYING,
            voice = config.mascotVoice,
            silenced = com.allbtimer.overlay.mascot.PracticeVoice.silenced(this),
            realSurface = OverlayActiveBus.active.value,
            realPhase = phase,
        )
    }

    private fun localeTag(): String = drawnLocaleTag(config)

    private fun configureTimer() {
        val c = config.load()
        offsetsMs = if (c.advancedModeEnabled) c.offsetsMs else emptyList()
        showMs = config.showMs
        timerBox.hud.applyScale(config.overlayScale)
        timerBox.hud.applyLook(
            LiveLook.resolve(
                config.overlayLook,
                Customization.SURFACE_OVERLAY,
                Customization.OVERLAY_HOST_LOOK,
                ContextCompat.getColor(this, R.color.overlay_offset_text),
            ),
        )
        val n = offsetsMs.size
        val tags = if (NanahoCore.offsetTagsVisible(config.offsetTags.toLong(), n.toLong(), Customization.SURFACE_OVERLAY)) {
            offsetsMs.map(LiveLook::offsetTag)
        } else {
            null
        }
        timerBox.hud.configureOffsets(n, config.offsetLayout == Customization.OFFSET_LAYOUT_SIDES, tags)
        timerBox.hud.setRhythm(config.rhythm)
        timerBox.hud.cueView?.clock = RoundClock(battle)
        timerBox.hud.cueView?.setPractice(battle, scene.reducedMotion)
        lastOffsetTexts.fill(null)
        renderTimer(SharedRemoteClock.currentNowFrame())
        timerLocked = config.overlayLocked
        padHidden = if (timerLocked) false else config.overlayPadHidden
        timerBox.locked = timerLocked
        timerBox.place(config.overlayPosition(landscape = true))
        syncPad()
    }

    /** Ms since the round started on its own pinned clock (negative during the countdown). */
    private fun elapsedNow(): Long = battle.elapsedMs(SharedRemoteClock.monoNowNs())

    /** The cue layer's display clock during a round: the round's line plus the calibration. */
    private class RoundClock(private val battle: PracticeBattle) : CueView.Clock {
        private fun at(monoNs: Long): Double = battle.utcNsAt(monoNs) / 1e6 + SharedRemoteClock.currentCalibrationMs()

        // Choreographer stamps on uptime, the round runs on elapsedRealtime (CueView.SharedClock).
        override fun displayMsAtFrame(frameTimeNanos: Long): Double =
            at(frameTimeNanos + (SharedRemoteClock.monoNowNs() - System.nanoTime()))

        override fun displayMsNow(): Double = at(SharedRemoteClock.monoNowNs())
    }

    /** Milliseconds from now until round instant [at] (0 when passed). */
    internal fun msUntil(at: Long): Long = (at - elapsedNow()).coerceAtLeast(0L)

    private fun stopLoops() {
        loopJob?.cancel(); loopJob = null
        timerJob?.cancel(); timerJob = null
    }

    private fun startLoops() {
        stopLoops()
        loopJob = lifecycleScope.launch {
            // Poll at the core's wake instant (PracticeRound.pump); sleep to it or until a tap re-arms.
            while (true) {
                val r = round ?: break
                if (r.closed || r.finished) break
                val e = elapsedNow()
                val wake = r.pump(e)
                if (r.finished) break
                val wait = (wake - elapsedNow()).coerceIn(1L, MAX_SLEEP_MS)
                withTimeoutOrNull(wait) { rearm.receive() }
            }
        }
        timerJob = lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                // Remove animations is followed for the whole round, also when the timer has no aids.
                val stopWatching = SetupMotion.watch(this@PracticeActivity) { updateMotion(it == 0f) }
                try {
                    updateMotion(systemReducedMotion(this@PracticeActivity))
                    val cue = timerBox.hud.cueView
                    cue?.setLive(true)
                    launch {
                        SharedRemoteClock.anchors.collect {
                            voice.reanchor()
                            cue?.reanchor()
                            requestFrames()
                        }
                    }
                    // configureTimer drew the current frame. A parked flow
                    // replays an old one until its tick thread wakes.
                    // `nowFrame` carries one atomic clock snapshot (display
                    // UTC + raw UTC + its mono stamp + a revision bumped on
                    // every disciplined-model replacement). Practice maps
                    // the Frame onto the round's own line from the FRAME'S
                    // own raw + mono, never re-reading the shared model
                    // between the pair, so a step between publish and
                    // collection cannot push the rendered timer 40 s off.
                    // A frame whose model has been replaced since (stale
                    // revision) is skipped: the next tick will deliver the
                    // post-step reading momentarily.
                    SharedRemoteClock.nowFrame.drop(1).collect { frame -> renderTimer(frame) }
                } finally {
                    stopWatching()
                }
            }
        }
    }

    /** The practice timer for a shared-clock [frame] (calibrated clock, on the frame grid). */
    private fun renderTimer(frame: ClockFrame) {
        // Drop a frame whose disciplined model has been replaced since its
        // capture: the published display + raw pair is still internally
        // coherent, but one from the previous revision is by definition
        // out of date (another will arrive within one frame period). This
        // catches a long collector stall where the tick loop advanced past
        // the queued StateFlow value through one or more sync rounds.
        if (frame.revision != SharedRemoteClock.currentClockRevision()) return
        // All three inputs to `battle.displayMs` come from the SAME snapshot
        // the Frame was built from: the published display reading, the raw
        // disciplined-clock reading, and the monotonic instant that raw
        // reading was taken. No fresh `authoritativeUtcNsAt` call, so a
        // step between the publish and this collection cannot mix a pre-
        // step display reading with a post-step raw reading.
        val nowUtcMs = battle.displayMs(frame.displayUtcMs, frame.rawUtcNs, frame.readAtMonoNs)
        if (timeline.renderAt(nowUtcMs, battle.battleStartMs(nowUtcMs), showMs, offsetsMs)) {
            timerBox.hud.render(timeline.frameChars, timeline.frameTextLength)
        }
        for (i in 0 until timeline.frameOffsetCount) {
            val text = timeline.frameOffsetText(i)
            if (text !== lastOffsetTexts[i]) {
                lastOffsetTexts[i] = text
                timerBox.hud.renderOffsetValue(i, text)
            }
        }
    }

    /** False: the round did not run at the press (it may have been pressed before a pause and come after). */
    private fun onCardDown(slot: Int, eventUptimeNs: Long): Boolean {
        val r = round ?: return false
        if (r.closed || r.finished || screen != Screen.PLAYING) return false
        // The input event's own instant on the round's clock: uptime -> the elapsedRealtime
        // base (same tick while the device is awake).
        val monoEvent = SharedRemoteClock.monoNowNs() - (System.nanoTime() - eventUptimeNs)
        if (battle.stillAt(monoEvent)) return false
        tapAt(slot, battle.elapsedMs(monoEvent))
        return true
    }

    /** A tap at elapsed [e] (also the debug demo's entry). */
    internal fun tapAt(slot: Int, e: Long) {
        val r = round ?: return
        r.tap(slot, e)
        rearm.trySend(Unit)
        requestFrames()
    }

    // PracticeRound.Listener (main thread, inside pump / tap).

    override fun onCall(index: Int, label: Int, centreElapsed: Long, issuedElapsed: Long) {
        scene.call(label, maxOf(issuedElapsed, elapsedNow()))
        updateCall()
        invalidateScene()
        requestFrames()
        demo?.onCall(centreElapsed)
    }

    override fun onExpired(index: Int, label: Int, rowResting: Boolean) {
        val at = elapsedNow()
        scene.closeCall(label, if (rowResting) 4 else 3)
        updateCall()
        syncTotals(at)
        // No tapped card, so no burst: the word only.
        judge(
            2, -1,
            getString(if (rowResting) R.string.practice_judge_row_resting else R.string.practice_judge_miss),
            null, if (rowResting) PracticeArt.TONE_RESTING else PracticeArt.TONE_MISS, at,
        )
        row.invalidate()
        invalidateHud()
        requestFrames()
    }

    override fun onJudged(slot: Int, index: Int, label: Int, offsetMs: Long, judgement: Int, points: Int, hit: Boolean, unlock: Long, drawn: Int) {
        val at = elapsedNow()
        val element = usedElement(slot)
        use(slot, drawn, unlock, at)
        scene.closeCall(label, judgement)
        updateCall()
        syncTotals(at)
        val title = getString(
            when (judgement) {
                0 -> R.string.practice_judge_perfect
                1 -> R.string.practice_judge_great
                2 -> R.string.practice_judge_good
                else -> R.string.practice_judge_miss
            },
        )
        judge(slot, element, title, offsetText(offsetMs), judgement.coerceIn(0, 3), at)
        hitBar.drawAt = at
        hitBar.add(offsetMs, PracticeArt.TONE[judgement.coerceIn(0, 3)], at)
        invalidateHud()
    }

    override fun onStray(slot: Int, unlock: Long, drawn: Int) {
        val at = elapsedNow()
        val element = usedElement(slot)
        use(slot, drawn, unlock, at)
        judge(slot, element, getString(R.string.practice_judge_no_call), null, PracticeArt.TONE_NEUTRAL, at)
    }

    /** One judgement on stage (word, burst) and in the status region (no word is drawn at Time). */
    private fun judge(slot: Int, element: Int, title: String, detail: String?, tone: Int, at: Long) {
        scene.judge(slot, element, title, detail, tone, at)
        if (row.enabledForInput && scene.finishedAt == Long.MIN_VALUE) judgeLive.text = if (detail != null) "$title, $detail" else title
    }

    /** The element of the card in [slot] before it is used (the burst colour), -1 when none. */
    private fun usedElement(slot: Int): Int {
        val kind = scene.cardAt(slot)?.kind ?: return -1
        return Practice.cardElement(kind).coerceIn(0, 2)
    }

    override fun onFinished() {
        voice.stop()
        scene.finishedAt = elapsedNow()
        homeOpen = false
        // Behind the box a tap from before it can still close the last call.
        if (battle.still) goOn()
        updateHand()
        saveReport(round ?: return)
        invalidateScene()
        requestFrames()
        val show = Runnable { endRound(Screen.REPORT) }
        reportPending = show
        handler.postDelayed(show, PracticeScene.BANNER_MS)
    }

    private fun use(slot: Int, drawn: Int, unlock: Long, at: Long) {
        val r = round ?: return
        val state = r.state()
        for (i in 0 until Practice.HAND_SIZE) ringsScratch[i] = state[Practice.ST_RINGS + i] == 1L
        // A queued touch may already be partway through its flash at the first draw.
        scene.use(slot, r.lastUseAtMs, drawn, ringsScratch, unlock)
        row.drawAt = at
        row.invalidate()
        row.cardsChanged()
    }

    private fun invalidateHud() {
        hud.drawAt = elapsedNow()
        hud.invalidate()
    }

    /** Every part once, at the instant it is now: a call, a new round, Time, another motion setting. */
    private fun invalidateScene() {
        val e = if (round == null) 0L else elapsedNow()
        hud.drawAt = e
        chat.drawAt = e
        bar.drawAt = e
        centre.drawAt = e
        for (v in arrayOf(hud, chat, bar, centre, home, hitBar)) v.invalidate()
        drawClock(e)
        enter(e)
    }

    private fun drawClock(e: Long) {
        val left = round?.remainingMs(e) ?: return
        clock.seconds = (left / 1000L).toInt()
        clockRed.seconds = clock.seconds
        clockRed.alpha = scene.red(left)
    }

    /** The top row and what stands beside the hand come up in place under the countdown. */
    private fun enter(e: Long) {
        val a = scene.enter(e, 0L)
        hud.alpha = a
        bar.alpha = a
        home.alpha = a
    }

    private fun syncTotals(at: Long) {
        val r = round ?: return
        scene.setTotals(r.score, r.par, at)
        scene.streak = r.streak
        scene.hits = r.hits
        scene.closed = r.callsClosed
    }

    private fun offsetText(ms: Long): String = when {
        ms == 0L -> getString(R.string.practice_offset_centre)
        ms > 0 -> getString(R.string.practice_offset_late, ms.toInt())
        else -> getString(R.string.practice_offset_early, (-ms).toInt())
    }

    /** The HOME box: end at the instant the round stands still, with a report of what was judged so far. */
    fun endWithReport() {
        val r = round ?: return
        if (!r.finished) saveReport(r)
        endRound(Screen.REPORT)
    }

    /** The HOME box: quit without saving. */
    fun quitRound() {
        // Time is up: the round is saved and its report is on its way.
        if (round?.finished != true) endRound(Screen.HOME)
    }

    private var cover: Job? = null
    private var coverWhile: Lifecycle.State? = null

    /**
     * A round's timer is the only one on the screen: a running floating timer hides while this
     * holds its place, and is back as soon as the round or its screen goes. In front of
     * everything the Activity's pause is the end of that; beside another app the round plays on unfocused.
     */
    private fun syncCover() {
        val next = if (round == null) null else if (multiWindow) Lifecycle.State.STARTED else Lifecycle.State.RESUMED
        if (next == coverWhile) return
        coverWhile = next
        cover?.cancel()
        cover = next?.let { lifecycleScope.launch { repeatOnLifecycle(it) { PracticeCover.hold() } } }
    }

    private fun endRound(toScreen: Screen?, again: Boolean = false) {
        reportPending?.let(handler::removeCallbacks)
        reportPending = null
        val r = round ?: return
        round = null
        homeOpen = false
        if (!again) syncCover()
        updateHand()
        stopLoops()
        timerBox.hud.cueView?.run { setLive(false); move() }
        demo?.cancel()
        voice.stop()
        stopFrames()
        hideHint()
        pad.endPress()
        timerBox.commitNudge()
        pad.visibility = View.GONE
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        r.close()
        showStage(false)
        if (toScreen != null) show(toScreen)
    }

    /** Completion is durable at the core event. The Time banner delays only navigation. */
    private fun saveReport(r: PracticeRound) {
        val (slots, hist) = r.report()
        val entry = PracticeStore.Round(
            atMs = System.currentTimeMillis(),
            minutes = roundMinutes,
            effects = roundEffects,
            cooldown = r.cooldown,
            windowStartCs = r.windowStartCs.toInt(),
            windowEndCs = r.windowEndCs.toInt(),
            calibrationMs = SharedRemoteClock.currentCalibrationMs(),
            report = slots,
        )
        val newBest = store.admit(entry)
        report = PracticeReportData(
            round = entry,
            histogram = hist,
            recommendations = entry.recommendations(config.rhythm),
            newBest = newBest,
            windowStartCs = entry.windowStartCs,
            windowMs = r.windowMs.toInt(),
        )
    }

    // ------------------------------------------------------------ one-tap suggestions

    override fun active(data: PracticeReportData) = report === data && screen == Screen.REPORT && !portrait

    override fun calibration(data: PracticeReportData) = config.calibrationMs

    override fun applyCalibration(ms: Long) {
        val clean = SessionTimeline.sanitizeCalibrationMs(ms)
        config.calibrationMs = clean
        SharedRemoteClock.setCalibrationMs(clean)
        settingsGeneration++
    }

    override fun applyHighway(approachMs: Int) {
        store.setHighway(approachMs)
        settingsGeneration++
    }

    override fun applyWindowWidth(widthMs: Int) {
        val (start, _, _) = store.window()
        store.setWindow(start, Math.floorMod(start - widthMs / 10, 100))
        settingsGeneration++
    }

    override fun applyEffects(level: Int) {
        store.effects = level
        settingsGeneration++
    }

    // ------------------------------------------------------------ the timer's lock and pad

    /**
     * The battle overlay's lock, stored and on the bus (a running overlay and the setup card
     * follow). Locked, touches pass through to the cards and the pad is gone; unlocked, the
     * timer drags and the in-game pad shows under it, its padlock locks again.
     */
    fun lockTimer(value: Boolean) {
        if (!value) timerBox.commitNudge()
        timerLocked = value
        padHidden = false
        timerBox.locked = value
        if (value) timerBox.commitNudge()
        config.overlayLocked = value
        config.overlayPadHidden = false
        OverlayPositionBus.setPadHidden(false)
        OverlayPositionBus.setLocked(value)
        if (value) hideHint()
        syncPad()
    }

    private fun togglePad() {
        if (timerLocked || screen != Screen.PLAYING) return
        padHidden = !padHidden
        config.overlayPadHidden = padHidden
        OverlayPositionBus.setPadHidden(padHidden)
        if (padHidden) hideHint()
        syncPad()
    }

    private fun resetTimerPosition() {
        if (timerLocked || screen != Screen.PLAYING) return
        config.resetOverlayPosition(landscape = true)
        OverlayPositionBus.positionChanged()
        timerBox.place(null)
    }

    /** The pad while unlocked in a round, under the box (over it when there is no room), centred, inside the stage. */
    private fun syncPad() {
        if (timerLocked || screen != Screen.PLAYING || padHidden) {
            if (hintShown) hideHint()
            pad.endPress()
            pad.visibility = View.GONE
            return
        }
        val (xs, ys) = timerBox.travel()
        pad.show(
            timerBox.x.toInt(),
            timerBox.y.toInt(),
            xs,
            ys,
            centred = timerBox.isCentred(),
            atDefault = timerBox.isAtDefault(),
            scale = timerBox.hud.scalePercent,
        )
        val placed = pad.measureAndPlace(
            Origin(timerBox.x.toInt(), timerBox.y.toInt()),
            timerBox.width,
            timerBox.height,
            geo.dp(6f).toInt(),
            Edges(0, 0, geo.w.toInt(), geo.h.toInt()),
        )
        val lp = pad.layoutParams
        if (lp.width != placed.width || lp.height != placed.height) {
            lp.width = placed.width
            lp.height = placed.height
            pad.layoutParams = lp
        }
        pad.x = placed.x.toFloat()
        pad.y = placed.y.toFloat()
        pad.visibility = View.VISIBLE
        if (hintShown) positionHint()
    }

    // ------------------------------------------------------------ stage + frames

    private fun showStage(visible: Boolean) {
        stage.animate().cancel()
        if (visible) {
            stage.visibility = View.VISIBLE
            stage.animate().alpha(1f).setDuration(STAGE_FADE_MS).setUpdateListener { field.dark = stage.alpha }
                .withEndAction { field.dark = 1f }.start()
        } else {
            stage.animate().alpha(0f).setDuration(STAGE_FADE_MS).setUpdateListener { field.dark = stage.alpha }.withEndAction {
                field.dark = 0f
                stage.visibility = View.INVISIBLE
            }.start()
            field.translationX = 0f
            field.translationY = 0f
        }
    }

    /** The drag hint, for the countdown only: [onFrame] fades it at Go. */
    private fun showHint() {
        hintShown = true
        hint.visibility = View.VISIBLE
        positionHint()
        hint.animate().alpha(1f).setDuration(200).start()
    }

    private fun positionHint() {
        if (geo.w == 0f || timerBox.width == 0) return
        val width = (geo.r - geo.l).toInt().coerceAtLeast(1)
        if (hint.maxWidth != width) hint.maxWidth = width
        hint.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.AT_MOST), View.MeasureSpec.UNSPECIFIED)
        val gap = geo.dp(8f)
        val above = minOf(timerBox.y, pad.y) - gap - hint.measuredHeight
        val below = maxOf(timerBox.y + timerBox.height, pad.y + pad.measuredHeight) + gap
        hint.x = (timerBox.x + (timerBox.width - hint.measuredWidth) / 2f)
            .coerceIn(geo.l, maxOf(geo.l, geo.r - hint.measuredWidth))
        hint.y = when {
            below + hint.measuredHeight <= geo.b -> below
            above >= geo.t -> above
            else -> {
                hint.visibility = View.INVISIBLE
                return
            }
        }
        hint.visibility = View.VISIBLE
    }

    /** Fades the hint out (240 ms ease-out) and removes it; it does not come back in this round. */
    private fun hideHint() {
        if (!hintShown) return
        hintShown = false
        hint.animate().cancel()
        hint.animate().alpha(0f).setDuration(HINT_FADE_MS).setInterpolator(HINT_EASE)
            .withEndAction { if (!hintShown) hint.visibility = View.GONE }.start()
    }

    /** An input or clock change takes priority over a sleeping sweep or an idle HUD. */
    private fun requestFrames() {
        handler.removeCallbacks(wakeFrames)
        if (round == null || battle.still || (framesPosted && !delayedFrame)) return
        val choreographer = Choreographer.getInstance()
        if (delayedFrame) choreographer.removeFrameCallback(frameCallback)
        delayedFrame = false
        framesPosted = true
        choreographer.postFrameCallback(frameCallback)
    }

    private fun stopFrames() {
        handler.removeCallbacks(wakeFrames)
        if (framesPosted) Choreographer.getInstance().removeFrameCallback(frameCallback)
        framesPosted = false
        delayedFrame = false
        lastFrameNs = 0L
        rowPace.reset()
        redPace.reset()
    }

    /**
     * One display frame while something moves: each part in its own view, only when it changes,
     * at the 60 fps motion cap; the cooldown sweep and the clock's red beat alone at 30 fps.
     * When nothing moves, no frame is requested: a handler wakes the pacing at the next
     * scheduled change (a second, an effect, a fading mark), so an idle round presents nothing.
     */
    private fun onFrame(frameNs: Long) {
        framesPosted = false
        delayedFrame = false
        val r = round ?: return
        val e = elapsedNow()
        if (hintShown && e >= 0L) hideHint()
        scene.settle(e)
        val moving = scene.rowAnimating(e)
        val resting = scene.resting(e)
        val left = r.remainingMs(e)
        val redRest = scene.redRest(left)
        val fxLive = fx.active(e)
        val shakeX = fx.shakeX(e, geo.dp(1f))
        val shakeY = fx.shakeY(e, geo.dp(1f))
        val shaking = shakeX != 0f || shakeY != 0f
        val centreLive = scene.banner(e) != 0 || scene.nextCallChange(e) == e || scene.callAlpha(e) != scene.callAlpha(centre.drawAt)
        val barLive = scene.nextBarChange(e) == e
        val chatLive = scene.said(e) < 1f
        val fast = moving || fxLive || shaking || centreLive || barLive || chatLive
        if (rowPace.draw(frameNs, moving, resting)) {
            row.drawAt = e
            row.invalidate()
            applyFeedbackFrame(scene, word, geo, e)
        }
        // At rest too: a long frame may have jumped over the whole fade.
        if (redPace.draw(frameNs, false, redRest == 0L) || redRest > 0L) clockRed.alpha = scene.red(left)
        if (frameNs - lastFrameNs >= FAST_FRAME_NS - FRAME_SLACK_NS || !fast) {
            lastFrameNs = frameNs
            if (fxLive || fxWasLive) {
                fx.drawAt = e
                fx.invalidate()
            }
            fxWasLive = fxLive
            if (shaking || shakeWas) {
                field.translationX = shakeX
                field.translationY = shakeY
            }
            shakeWas = shaking
            // Each once more after its last moving frame, to rest in its place.
            if (centreLive || centreWas) {
                centre.drawAt = e
                centre.invalidate()
            }
            centreWas = centreLive
            if (barLive || barWas) {
                bar.drawAt = e
                bar.invalidate()
            }
            barWas = barLive
            if (chatLive || chatWas) {
                chat.drawAt = e
                chat.invalidate()
            }
            chatWas = chatLive
            if (enteringWas) {
                enter(e)
                enteringWas = scene.entering(e)
            }
            drawSeconds(r, e, left)
            if (e >= hitBar.nextChange(hitBar.drawAt)) {
                hitBar.drawAt = e
                hitBar.invalidate()
            }
        }
        if (fast || fxWasLive || shakeWas || centreWas || barWas || chatWas) {
            framesPosted = true
            Choreographer.getInstance().postFrameCallback(frameCallback)
            return
        }
        val next = minOf(minOf(nextHudChange(r, e), fx.nextStart(e), hitBar.nextChange(e)), scene.nextBarChange(e))
        val delay = (next - e).coerceIn(1L, minOf(MAX_SLEEP_MS, maxOf(redRest, 1L)))
        if (redRest == 0L || resting) {
            val untilUnlock = if (resting) scene.handMotion.cooldownEnd - e else Long.MAX_VALUE
            val pace = minOf(if (resting) rowPace.delayMs(frameNs) else Long.MAX_VALUE, if (redRest == 0L) redPace.delayMs(frameNs) else redRest)
            framesPosted = true
            delayedFrame = true
            Choreographer.getInstance().postFrameCallbackDelayed(frameCallback, minOf(if (redRest == 0L) (next - e).coerceIn(1L, MAX_SLEEP_MS) else delay, untilUnlock, pace))
        } else {
            handler.postDelayed(wakeFrames, delay)
        }
    }

    /** The pill's and the battle clock's figures, once per changed second. */
    private fun drawSeconds(r: PracticeRound, e: Long, left: Long) {
        clock.seconds = (left / 1000L).toInt()
        clockRed.seconds = clock.seconds
        val key = PracticeScene.roundClockSeconds(r.sessionMs, e, scene.finishedAt != Long.MIN_VALUE && e >= scene.finishedAt)
        if (key == lastHudKey) return
        lastHudKey = key
        hud.drawAt = e
        hud.invalidate()
    }

    /** Keep the hand on its own cadence even during a fast background effect. */
    internal class RowPace {
        private var lastNs = 0L
        private var fast = false
        private var resting = false

        fun reset() {
            lastNs = 0L
            fast = false
            resting = false
        }

        fun draw(frameNs: Long, moving: Boolean, sweep: Boolean): Boolean {
            val changed = moving != fast || sweep != resting
            fast = moving
            resting = sweep
            val step = if (moving) FAST_FRAME_NS else SLOW_FRAME_NS
            if (!changed && (!(moving || sweep) || frameNs - lastNs < step - FRAME_SLACK_NS)) return false
            lastNs = frameNs
            return true
        }

        fun delayMs(frameNs: Long): Long =
            ((lastNs + SLOW_FRAME_NS - frameNs - FRAME_SLACK_NS) / NS_PER_MS).coerceAtLeast(1L)
    }

    private fun nextHudChange(r: PracticeRound, e: Long): Long {
        val rem = r.remainingMs(e)
        val toClock = rem % 1000L + 1L
        val left = r.sessionMs - maxOf(0L, e)
        val toLeft = if (left <= 0L) Long.MAX_VALUE else (left - 1L) % 1000L + 1L
        return minOf(e + minOf(toClock, toLeft), scene.nextCallChange(e))
    }

    override fun onStop() {
        super.onStop()
        // Only unfinished rounds are discarded. Time may still be on screen.
        endRound(if (round?.finished == true) Screen.REPORT else Screen.HOME)
        stopFrames()
    }

    override fun onDestroy() {
        stopFrames()
        handler.removeCallbacksAndMessages(null)
        voice.stop()
        round?.close()
        round = null
        super.onDestroy()
    }

    companion object {
        const val COUNTDOWN_MS = 3_000L
        private const val MAX_SLEEP_MS = 1_000L
        private const val STAGE_FADE_MS = 220L
        private const val HINT_FADE_MS = 240L
        private val HINT_EASE = android.view.animation.PathInterpolator(0f, 0f, 0.58f, 1f)
        private const val FAST_FRAME_NS = 16_666_667L
        private const val SLOW_FRAME_NS = 33_333_333L
        private const val FRAME_SLACK_NS = 4_000_000L
        const val EXTRA_DEMO = "demo"

        fun systemReducedMotion(context: Context): Boolean =
            SetupMotion.systemScale(context) == 0f
    }
}

/** What the report screen shows for one finished round. */
data class PracticeReportData(
    val round: PracticeStore.Round,
    val histogram: IntArray,
    val recommendations: List<LongArray>,
    val newBest: StateFlow<Boolean>,
    val windowStartCs: Int,
    val windowMs: Int,
) {
    internal val edits = ReportEdits(round.calibrationMs)
}

/** Report-local actions survive History, while the saved round and its advice stay immutable. */
internal class ReportEdits(initial: Long) {
    private val applied = mutableStateListOf<Int>()
    private var calibrationIndex = -1
    var beforeMs by mutableStateOf(initial)
        private set
    private var afterMs = initial

    fun done(index: Int) = index in applied

    fun refresh(current: Long) {
        if (calibrationIndex >= 0 && afterMs == current) return
        applied.remove(calibrationIndex)
        calibrationIndex = -1
        beforeMs = current
    }

    fun apply(a: PracticeReportActions, data: PracticeReportData, index: Int, action: () -> Unit) {
        if (!a.active(data) || done(index)) return
        val rec = data.recommendations[index]
        if (rec[0] == Practice.RECO_CALIBRATION) {
            beforeMs = a.calibration(data)
            afterMs = SessionTimeline.sanitizeCalibrationMs(rec[1])
            calibrationIndex = index
        }
        applied.add(index)
        action()
    }

    fun undo(a: PracticeReportActions, data: PracticeReportData, index: Int) {
        if (!a.active(data) || calibrationIndex != index || !done(index)) return
        val current = a.calibration(data)
        applied.remove(index)
        calibrationIndex = -1
        if (current == afterMs) a.applyCalibration(beforeMs) else beforeMs = current
    }
}
