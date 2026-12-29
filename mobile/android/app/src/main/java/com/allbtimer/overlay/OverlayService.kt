package com.allbtimer.overlay

import android.app.AppOpsManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.PixelFormat
import android.graphics.Point
import android.graphics.Rect
import android.graphics.Region
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.LocaleList
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import android.view.Display
import android.view.Gravity
import android.view.MotionEvent
import android.view.SurfaceControl
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewGroup
import android.view.ViewTreeObserver
import android.view.WindowInsets
import android.view.WindowManager
import android.window.SurfaceSyncGroup
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.core.view.AccessibilityDelegateCompat
import androidx.core.view.ViewCompat
import androidx.core.view.accessibility.AccessibilityNodeInfoCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.android.awaitFrame
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import java.io.FileDescriptor
import java.io.PrintWriter
import java.time.ZoneId
import java.util.concurrent.atomic.AtomicBoolean

class OverlayService : Service() {
    companion object {
        /** Notification "Stop" action — while the overlay floats over the
         * game, the shade is the natural control point to end it. */
        const val ACTION_STOP = "com.allbtimer.overlay.action.STOP"

        /** Notification "Unlock to move" / "Lock position" action. */
        const val ACTION_TOGGLE_LOCK = "com.allbtimer.overlay.action.TOGGLE_LOCK"

        /** Notification "Reset position" action: the current orientation back to its default. */
        const val ACTION_RESET_POSITION = "com.allbtimer.overlay.action.RESET_POSITION"

        /**
         * Lock / reset entry points for a running overlay (the notification
         * actions use them; the setup screen can call them too). A no-op
         * when no overlay runs: the service stops itself again at once.
         */
        fun controlIntent(context: Context, action: String): Intent =
            Intent(context, OverlayService::class.java).setAction(action)

        private const val NOTIFICATION_ID = 1001
    }

    private fun WindowManager.LayoutParams.configureOverlayWindow() {
        gravity = Gravity.TOP or Gravity.LEFT
        windowAnimations = 0
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
        // A resize after a drag can animate from a previous frame, even with windowAnimations
        // zero. This also happens when the pad readout gains or loses a coordinate digit.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            setCanPlayMoveAnimation(false)
        } else {
            // No SDK setter before 34. Leave OEM defaults intact if either field is unavailable.
            runCatching {
                val params = WindowManager.LayoutParams::class.java
                val noMove = params.getField("PRIVATE_FLAG_NO_MOVE_ANIMATION").getInt(null)
                val flags = params.getField("privateFlags")
                flags.setInt(this, flags.getInt(this) or noMove)
            }
        }
    }

    private lateinit var windowManager: WindowManager
    private lateinit var overlayView: OverlayHudView

    private lateinit var windowBox: OverlayBox
    internal val boxForTest: View get() = windowBox

    internal val hudForTest: OverlayHudView get() = overlayView

    /** What the running overlay shows. */
    internal val battleTimeForTest: String get() = battleTime
    internal val offsetsForTest: List<Long> get() = offsetsMs
    internal val zoneForTest: ZoneId get() = timeline.zoneId
    internal val windowForTest: WindowManager.LayoutParams get() = layoutParams
    internal val activeWindowForTest: WindowManager.LayoutParams get() = if (stageMode) stageParams else layoutParams
    internal val padForTest: OverlayNudgePad? get() = pad
    internal val padWindowForTest: WindowManager.LayoutParams get() = padParams
    internal val stageModeForTest: Boolean get() = stageMode
    internal val stageWindowForTest: WindowManager.LayoutParams get() = stageParams
    internal val stageRootForTest: View? get() = stageRoot
    internal val tightRootForTest: View? get() = tightRoot
    internal val touchableRectForTest: Rect? get() = (if (stageMode) stageRoot else tightRoot)?.touchableRectForTest
    // Built up front: a lock edit can arrive before the first attach (it only
    // records the flags then; attaching applies them).
    private val layoutParams = WindowManager.LayoutParams(
        WindowManager.LayoutParams.WRAP_CONTENT,
        WindowManager.LayoutParams.WRAP_CONTENT,
        WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
        0,
        PixelFormat.TRANSLUCENT,
    ).apply {
        configureOverlayWindow()
    }
    private val stageParams = WindowManager.LayoutParams(
        WindowManager.LayoutParams.MATCH_PARENT,
        WindowManager.LayoutParams.MATCH_PARENT,
        WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
            WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
        PixelFormat.TRANSLUCENT,
    ).apply {
        title = "NanahoStage"
        configureOverlayWindow()
    }
    private val mainHandler = Handler(Looper.getMainLooper())
    private var stageMode = false
    private var stageRoot: OverlayCanvasView? = null
    private var tightRoot: OverlayCanvasView? = null
    private var incomingRoot: OverlayCanvasView? = null
    private var departingRoot: OverlayCanvasView? = null
    private var departingCleanup: Runnable? = null
    private var boxW = 0
    private var boxH = 0
    private var tightX = 0
    private var tightY = 0
    private var tightW = 0
    private var tightH = 0
    private var lastFontScale = 1f
    private var lastDensityDpi = 0
    // Updated when the system broadcasts ACTION_TIMEZONE_CHANGED so a
    // mid-session zone switch (user travelling, edits Android tz
    // settings, etc.) reinterprets battle wall-clock against the new
    // zone instead of staying anchored to the zone captured at launch.
    private var timeline: SessionTimeline = SessionTimeline(
        battleTime = SessionTimeline.defaultBattleTime(),
        zoneId = ZoneId.systemDefault(),
    )
    private var battleTime: String = SessionTimeline.defaultBattleTime()
    /** Sanitised advanced-mode offsets — empty list means "advanced off". */
    private var offsetsMs: List<Long> = emptyList()
    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var renderStarted = false
    // "Show ms" toggle. Seeded from the persisted pref in onCreate and
    // tracked live via [OverlayShowMsBus]. The render loop and the bus
    // collector both run on the main thread (serviceScope), so no
    // cross-thread visibility annotation is needed.
    private var showMs: Boolean = true
    // Last readouts actually pushed to the views: `TextView.setText`
    // re-measures/invalidates even when the value is unchanged, so only real
    // changes reach the views. The main readout's check is the timeline's own
    // (`render` returns true on a change); the offset "SS" readouts change
    // once per second, cutting ~9 of every 10 offset re-renders. Main-thread
    // only (set in the render loop and the bus collectors, all on
    // serviceScope's Main.immediate), so no synchronisation needed.
    // Up to six readouts. Each "SS" text is a static "00".."99"
    // table entry, so an identity compare finds real changes with no
    // allocation per frame (1.2.x built a List on every offset change).
    private val lastOffsetTexts = arrayOfNulls<String>(OverlayHudView.MAX_READOUTS)
    private var attached = false

    // Drag / lock / position (docs/core-contracts.md section 12).
    // Locked (the default) keeps FLAG_NOT_TOUCHABLE: every touch goes to the
    // game, exactly as in 1.2.x. Unlocked, only touches ON the box reach it
    // (FLAG_NOT_FOCUSABLE already makes the window not touch-modal).
    private var locked = Customization.OVERLAY_LOCKED_DEFAULT
    /** The current orientation's saved fractions of the free travel, or null for its default. */
    private var position: Pair<Int, Int>? = null
    // The in-game pad's place since the press began, not stored yet: (landscape, fractions).
    private var pendingNudge: Pair<Boolean, Pair<Int, Int>>? = null
    /** The box's top-left corner on screen, as last placed. */
    private var originX = 0
    private var originY = 0
    private var dragging = false
    private var tapCandidate = false
    private var padHidden = false
    private val drag = OverlayDrag()

    /**
     * Screen x of the overlay's layout origin, set by [area]. The window
     * manager lays a TOP|LEFT overlay out in the display minus a visible
     * navigation bar, so with the bar on the LEFT (a phone in reverse
     * landscape) layout x counts from the bar's edge. A left cutout has no
     * such effect. Subtract this origin to convert screen x to layout x.
     */
    private var layoutOriginX = 0
    // A visible navigation bar at the left or right edge narrows the layout frame (screen()).
    private var layoutSideBar = false
    // Visible bottom navigation bar inset (screen()): keeps a strip-sized stage inside WMS bounds.
    private var visibleNavBottom = 0
    // What the navigation bar takes of each edge while it shows, also when it is hidden now (screen()).
    private var navBar = Edges(0, 0, 0, 0)

    /**
     * The placement screen, read once and reused within a gesture: a drag MOVE or a
     * pad hold step (up to 60 a second over the game) never re-reads the display,
     * the cutout, the status bar or the window metrics. Dropped by [freshScreen] at
     * each cold entry (a gesture's start, an edit, a resize, a geometry change).
     */
    private var screenCache: PlacementScreen? = null

    /** The geometry the current [position] was read for ([followScreen] compares). */
    private var followed: Triple<PlacementScreen, Int, Boolean>? = null
    internal var screenReadsForTest = 0
        private set
    internal var screenFollowsForTest = 0
        private set

    // The in-game adjustment pad: a second, touchable window shown only while
    // unlocked (a locked overlay stays exactly as in 1.2.x).
    private var pad: OverlayNudgePad? = null
    private var systemLocales: LocaleList? = null
    private val padParams = WindowManager.LayoutParams(
        WindowManager.LayoutParams.WRAP_CONTENT,
        WindowManager.LayoutParams.WRAP_CONTENT,
        WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
        PixelFormat.TRANSLUCENT,
    ).apply {
        title = "NanahoPad"
        configureOverlayWindow()
    }

    // The display state: the digits and the cues render only while it is
    // on (a phone locked with music playing keeps the CPU awake, and the
    // hidden box would otherwise render at the frame-rate cap).
    private var screenOn = true
        set(value) {
            field = value
            drawing.value = value && !covered
        }

    /**
     * A practice round is on the screen in this timer's place ([PracticeCover]): both windows
     * are hidden and nothing renders, while the service, its notification, the sync and the
     * battle go on.
     */
    private var covered = false
        set(value) {
            field = value
            drawing.value = screenOn && !value
        }
    private val drawing = MutableStateFlow(true)
    internal val coveredForTest: Boolean get() = covered

    private val systemEvents = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                // Read the system zone directly because the broadcast may omit `time-zone`.
                Intent.ACTION_TIMEZONE_CHANGED -> timeline = SessionTimeline(
                    battleTime = battleTime,
                    zoneId = ZoneId.systemDefault(),
                )
                Intent.ACTION_SCREEN_ON -> screenOn = true
                Intent.ACTION_SCREEN_OFF -> screenOn = false
            }
        }
    }

    // Turning off "Display over other apps" hides the attached box without
    // telling the service: it stops itself instead of running on unseen. The
    // callback can arrive on a binder thread; the check runs on the main one
    // (it also fires on a grant, which keeps the overlay).
    private val overlayPermissionWatch = AppOpsManager.OnOpChangedListener { _, _ ->
        serviceScope.launch {
            if (!Settings.canDrawOverlays(this@OverlayService)) stopSelf()
        }
    }

    override fun onCreate() {
        super.onCreate()
        layoutParams.title = packageName
        lastFontScale = resources.configuration.fontScale
        lastDensityDpi = resources.configuration.densityDpi
        windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        overlayView = OverlayHudView(this)
        windowBox = OverlayBox(overlayView)
        // Seed the scale from the persisted preference (covers process
        // restarts, where the in-memory bus has reset to null), then
        // follow the bus for live slider drags from the setup screen,
        // refitting the box around its top-centre anchor on each change.
        overlayView.applyScale(
            OverlayScaleBus.scalePercent.value ?: ConfigStore(this).overlayScale,
        )
        // Seed the manual-calibration lead, the frame-rate cap and the warm
        // start from the persisted prefs (the same entry point as setup and
        // fullscreen). The shared clock is a process singleton, so when the
        // setup screen is alive it has already applied the user's values;
        // this covers a fresh service process (START_REDELIVER_INTENT) where
        // the singleton reset to its defaults.
        ClockSeed.seed(this)
        ClockSeed.users.acquire()
        // Seed the "show ms" toggle from the persisted pref (same
        // singleton/restart guard); the bus below tracks live toggles.
        val store = ConfigStore(this)
        showMs = store.showMs
        // Read lock BEFORE applying look so Android 12+ ground-alpha compensation matches it.
        locked = store.overlayLocked
        padHidden = if (locked) false else store.overlayPadHidden
        // Appearance, lock and position (prefs and OverlayLookBus for live edits).
        applyStoredLook(store)
        // Rhythm aids: a global pref (the bus holds a newer edit, if any).
        applyRhythm(store)
        position = store.overlayPosition(freshScreen().landscape)
        followed = Triple(screen(), layoutOriginX, layoutSideBar)
        windowBox.setOnTouchListener { _, event -> onOverlayTouch(event) }
        overlayView.onRoomChanged = { placeAndUpdate() }
        serviceScope.launch {
            PracticeCover.holders.map { it > 0 }.distinctUntilChanged().collect { if (it != covered) cover(it) }
        }
        serviceScope.launch {
            combine(OverlayEditHostBus.hosts, OverlayEditHostBus.imeOpen) { h, ime -> h > 0 && ime == 0 }
                .distinctUntilChanged()
                .collect { syncHostMode() }
        }
        // A look or an aid under the finger in the setup screen, at most once a frame: the frame
        // draws what is under the finger by then, or the stored one when the edit was taken back.
        serviceScope.launch {
            OverlayLookBus.draft.drop(1).collect {
                awaitFrame()
                applyStoredLook(store)
                placeAndUpdate()
            }
        }
        serviceScope.launch {
            OverlayRhythmBus.draft.drop(1).collect {
                awaitFrame()
                applyRhythm(store)
                placeAndUpdate()
            }
        }
        serviceScope.launch {
            OverlayScaleBus.scalePercent.collect { percent ->
                if (percent != null) {
                    overlayView.applyScale(percent)
                    placeAndUpdate()
                }
            }
        }
        serviceScope.launch {
            OverlayShowMsBus.showMs.collect { value ->
                if (value != null) {
                    showMs = value
                    renderTimerNow(SharedRemoteClock.currentNowUtcMs())
                    refitWindow()
                }
            }
        }
        serviceScope.launch {
            OverlayOffsetsBus.offsets.collect { value ->
                if (value != null) {
                    offsetsMs = value
                    configureOffsets()
                    renderOffsetsNow(SharedRemoteClock.currentNowUtcMs())
                    refitWindow()
                }
            }
        }
        serviceScope.launch {
            OverlayBattleTimeBus.battleTime.collect { value ->
                if (value != null) {
                    battleTime = value
                    timeline = SessionTimeline(
                        battleTime = battleTime,
                        zoneId = ZoneId.systemDefault(),
                    )
                    val nowUtcMs = SharedRemoteClock.currentNowUtcMs()
                    renderTimerNow(nowUtcMs)
                    renderOffsetsNow(nowUtcMs)
                    refitWindow()
                }
            }
        }
        // Setup can move or reset a position, practice can replace the
        // landscape one. Both persist first, so a new service already has the
        // current value.
        val positionSeen = OverlayPositionBus.positionGeneration.value
        serviceScope.launch {
            OverlayPositionBus.locked.collect { value ->
                if (value != null && value != locked) setLocked(value)
            }
        }
        serviceScope.launch {
            OverlayPositionBus.padHidden.collect { value ->
                if (value != null && !locked && value != padHidden) {
                    padHidden = value
                    syncPad()
                }
            }
        }
        serviceScope.launch {
            OverlayPositionBus.positionGeneration.collect { generation ->
                if (generation != positionSeen) adoptPosition(store.overlayPosition(freshScreen().landscape))
            }
        }
        // A setup-card hold or map drag, before it is stored (once, on release).
        serviceScope.launch {
            var held = false
            OverlayPositionBus.draft.collect { draft ->
                // A card hold or map drag reads the screen at its start, then reuses it.
                val s = if (draft != null && !held) freshScreen() else screen()
                held = draft != null
                if (draft != null && draft.landscape == s.landscape) adoptPosition(draft.fractions)
            }
        }
        serviceScope.launch {
            OverlayLookBus.generation.collect { generation ->
                if (generation == 0) return@collect
                // Live look / layout / tags edit (setup screen): re-read
                // the prefs, rebuild the readouts and re-anchor the box.
                applyStoredLook(ConfigStore(this@OverlayService))
                configureOffsets()
                renderOffsetsNow(SharedRemoteClock.currentNowUtcMs())
                refitWindow()
            }
        }
        serviceScope.launch {
            OverlayRhythmBus.rhythm.collect { value ->
                if (value != null) {
                    applyRhythm(store)
                    refitWindow()
                }
            }
        }
        serviceScope.launch {
            SharedRemoteClock.anchors.collect { overlayView.cueView?.reanchor() }
        }
        // ClockSeed.seed already started the clock loops.
        createNotificationChannel()
        startForeground(NOTIFICATION_ID, buildNotification())
        // A language switch in the setup screen; the system's comes as a configuration change.
        systemLocales = resources.configuration.locales
        val localeSeen = AppLocaleBus.generation.value
        serviceScope.launch {
            AppLocaleBus.generation.collect { generation ->
                if (generation != localeSeen) applyLanguage()
            }
        }
        screenOn = getSystemService(PowerManager::class.java).isInteractive
        registerReceiver(
            systemEvents,
            IntentFilter().apply {
                addAction(Intent.ACTION_TIMEZONE_CHANGED)
                addAction(Intent.ACTION_SCREEN_ON)
                addAction(Intent.ACTION_SCREEN_OFF)
            },
        )
        getSystemService(AppOpsManager::class.java)
            .startWatchingMode(AppOpsManager.OPSTR_SYSTEM_ALERT_WINDOW, packageName, overlayPermissionWatch)
        getSystemService(DisplayManager::class.java).registerDisplayListener(displayWatch, Handler(Looper.getMainLooper()))
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Notification "Stop" action: end the overlay and return START_NOT_STICKY so the stop Intent is
        // never re-delivered as a phantom session.
        if (intent?.action == ACTION_STOP) {
            stopSelf()
            return START_NOT_STICKY
        }
        // Lock / reset: act on the running overlay without touching the
        // battle (START_NOT_STICKY drops only this start; the battle Intent
        // stays queued for redelivery). Without an overlay (a stale action)
        // there is nothing to act on.
        if (intent?.action == ACTION_TOGGLE_LOCK || intent?.action == ACTION_RESET_POSITION) {
            if (!attached) {
                stopSelf()
                return START_NOT_STICKY
            }
            if (intent.action == ACTION_TOGGLE_LOCK) setLocked(!locked) else resetPosition()
            return START_NOT_STICKY
        }
        // Every start reads the saved battle time and offsets and the system
        // zone. The setup screen saves before it starts the overlay and on every
        // live edit (the buses carry the same values to a running overlay), so a
        // redelivered Intent after process death resumes on the user's latest
        // choice and current zone, never the ones of the original launch.
        val config = ConfigStore(this).load()
        battleTime = config.battleTime
        timeline = SessionTimeline(battleTime = battleTime, zoneId = ZoneId.systemDefault())
        offsetsMs = config.effectiveOffsets()
        // Apply offset visibility BEFORE the render loop emits its first
        // frame so the user never sees a one-tick flash of empty corner
        // labels followed by the formatted readout.
        configureOffsets()
        renderFrame(SharedRemoteClock.currentNowUtcMs())
        attachOverlay()
        startRenderLoop()
        return START_REDELIVER_INTENT
    }

    /** Current clock state into a (possibly new) cue layer. */
    private fun feedCue() {
        val cue = overlayView.cueView ?: return
        cue.setBattleStart(timeline.battleStartUtcMs(SharedRemoteClock.currentNowUtcMs()))
        cue.setLive(renderStarted && drawing.value)
    }

    /** The rhythm aids onto the HUD: the edit under the finger, else the last one stored. */
    private fun applyRhythm(store: ConfigStore) {
        overlayView.setRhythm(OverlayRhythmBus.draft.value ?: OverlayRhythmBus.rhythm.value ?: store.rhythm)
        feedCue()
    }

    /** The overlay look (core-resolved) onto the HUD: the edit under the finger, else the stored one. */
    private fun applyStoredLook(store: ConfigStore) {
        overlayView.applyLook(
            LiveLook.resolve(
                OverlayLookBus.draft.value ?: store.overlayLook,
                Customization.SURFACE_OVERLAY,
                Customization.OVERLAY_HOST_LOOK,
                ContextCompat.getColor(this, R.color.overlay_offset_text),
            ),
            windowAlpha = OverlayOpacity.windowAlpha(this, locked),
        )
    }

    /**
     * Readout slots for the current offsets, stored layout and tags (core
     * rules). The values show "00" until the next frame renders them, so
     * there is never a one-tick flash of empty slots.
     */
    private fun configureOffsets() {
        val store = ConfigStore(this)
        val n = offsetsMs.size
        val tagTexts = if (NanahoCore.offsetTagsVisible(store.offsetTags.toLong(), n.toLong(), Customization.SURFACE_OVERLAY)) {
            offsetsMs.map(LiveLook::offsetTag)
        } else {
            null
        }
        overlayView.configureOffsets(n, store.offsetLayout == Customization.OFFSET_LAYOUT_SIDES, tagTexts)
        lastOffsetTexts.fill(null)
    }

    /**
     * Render the main readout for [nowUtcMs] at once (a live show-ms or
     * battle-time edit), through the timeline the loop uses, so its change
     * check stays in step with what the label shows.
     */
    private fun renderTimerNow(nowUtcMs: Long) {
        timeline.render(nowUtcMs, showMs, offsetsMs)
        overlayView.render(timeline.frameChars, timeline.frameTextLength)
    }

    /** Render every readout for [nowUtcMs] at once (configuration changes). */
    private fun renderOffsetsNow(nowUtcMs: Long) {
        for (i in offsetsMs.indices) {
            val text = timeline.formatOffsetSeconds(nowUtcMs, offsetsMs[i])
            lastOffsetTexts[i] = text
            overlayView.renderOffsetValue(i, text)
        }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        val metricsChanged = newConfig.fontScale != lastFontScale || newConfig.densityDpi != lastDensityDpi
        if (metricsChanged) {
            lastFontScale = newConfig.fontScale
            lastDensityDpi = newConfig.densityDpi
            overlayView.refreshMetrics()
            if (pad != null) hidePad()
            refitWindow()
        }
        followScreen()
        if (newConfig.locales != systemLocales) {
            systemLocales = newConfig.locales
            applyLanguage()
        }
    }

    /**
     * Rotation / a size change: the current orientation's position (or its
     * default) on the new travel, once the new metrics apply. Also on a display
     * change: turning between landscape and reverse landscape is no
     * configuration change, but it moves the cutout and a side navigation bar
     * to the other edge.
     *
     * Only a real geometry change (size, rotation, cutout, status bar, a side
     * navigation bar) acts. A display change fires for any display info change:
     * a refresh-rate switch on an adaptive phone (a touch boost, a game changing
     * its frame rate) must neither end a drag mid-gesture nor snap the box back to
     * its stored place. A rotation sends both callbacks; the second finds the
     * geometry it already followed and does nothing. A navigation bar showing
     * or hiding at a side (the same screen, a new layout origin) leaves a drag
     * alone too: its next MOVE already uses the new origin. A real turn mid-drag
     * ends the drag unsaved (its finger coordinates belong to the old screen).
     */
    private fun followScreen() {
        windowBox.post {
            val now = Triple(freshScreen(), layoutOriginX, layoutSideBar)
            if (now == followed) return@post
            val sameScreen = now.first == followed?.first
            followed = now
            if (sameScreen && dragging) return@post
            screenFollowsForTest++
            drag.reset()
            dragging = false
            pad?.endPress()
            commitNudge()
            val landscape = now.first.landscape
            position = OverlayPositionBus.draft.value?.takeIf { it.landscape == landscape }?.fractions
                ?: ConfigStore(this).overlayPosition(landscape)
            placeAndUpdate()
        }
    }

    private val displayWatch = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) = Unit
        override fun onDisplayRemoved(displayId: Int) = Unit
        override fun onDisplayChanged(displayId: Int) {
            if (displayId == Display.DEFAULT_DISPLAY) followScreen()
        }
    }

    override fun dump(fd: FileDescriptor, writer: PrintWriter, args: Array<out String>?) {
        super.dump(fd, writer, args)
        if (attached && !covered) {
            writer.println(
                "nanaho.box=[$originX,$originY][${originX + boxW},${originY + boxH}] " +
                    "stage=$stageMode locked=$locked " +
                    "tight=[$tightX,$tightY][${tightX + tightW},${tightY + tightH}]",
            )
        }
    }

    override fun onDestroy() {
        attached = false
        serviceScope.cancel()
        runCatching { unregisterReceiver(systemEvents) }
        getSystemService(AppOpsManager::class.java).stopWatchingMode(overlayPermissionWatch)
        getSystemService(DisplayManager::class.java).unregisterDisplayListener(displayWatch)
        ClockSeed.users.release()
        commitNudge()
        abortIncomingHandoff()
        clearDeparting()
        stageRoot?.let { runCatching { windowManager.removeView(it) } }
        stageRoot = null
        tightRoot?.let { runCatching { windowManager.removeView(it) } }
        tightRoot = null
        hidePad()
        OverlayPositionBus.publishLive(null)
        OverlayActiveBus.set(false)
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun wantStageMode(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE && OverlayEditHostBus.active && !covered

    private fun attachOverlay() {
        applyLockToWindow()
        freshScreen()
        place()
        syncTightLayoutParams()
        val wantStage = wantStageMode()
        val result = runCatching {
            if (!attached) {
                stageMode = wantStage
                if (stageMode) {
                    attachStageWindow()
                } else {
                    attachTightWindow()
                }
            } else if (stageMode != wantStage) {
                syncHostMode()
            } else {
                placeAndUpdate(force = true)
            }
        }
        result.onSuccess {
            attached = true
            syncBoxAccessibility()
            publishPlace()
            syncPad()
            // The overlay is the timer now: an unfocused setup screen stops
            // its live text (split screen).
            OverlayActiveBus.set(true)
        }.onFailure { e ->
            // Overlay attach can fail with ``BadTokenException`` if the
            // user revoked SYSTEM_ALERT_WINDOW between MainActivity's
            // permission check and this addView call, or with
            // ``SecurityException`` on some OEM ROMs. Without explicit
            // handling the foreground service kept ticking with no
            // visible UI and no path back to the setup screen — the
            // user just saw a stuck notification. Stop the service so
            // Android removes the notification and the user can re-grant
            // and re-launch from the setup screen.
            Log.w("OverlayService", "Overlay attach failed; stopping service", e)
            stopSelf()
        }
    }

    private fun detachBoxFromParent() {
        (windowBox.parent as? ViewGroup)?.removeView(windowBox)
    }

    private fun stageMaxHeight(s: PlacementScreen): Int {
        val visibleBottom = maxOf(1, s.height - visibleNavBottom)
        // Tall enough for 300% digits + 6 offsets + Note highway without ever moving or resizing
        // during edits, while keeping the rest of the screen outside the stage frame.
        return minOf(visibleBottom, maxOf(boxH, dp(340)))
    }

    private fun syncStageBounds(force: Boolean = false): Boolean {
        val s = screen()
        val visibleBottom = maxOf(1, s.height - visibleNavBottom)
        val wantH = stageMaxHeight(s)
        val curY = stageParams.y
        val curH = stageParams.height
        val fitsCurrent = !force && curH >= boxH && curH <= visibleBottom &&
            curY >= 0 && curY + curH <= visibleBottom &&
            originY >= curY && originY + boxH <= curY + curH
        if (fitsCurrent) return false
        val newY = originY.coerceIn(0, maxOf(0, visibleBottom - wantH))
        val changed = stageParams.x != 0 || stageParams.y != newY ||
            stageParams.width != WindowManager.LayoutParams.MATCH_PARENT ||
            stageParams.height != wantH
        stageParams.x = 0
        stageParams.y = newY
        stageParams.width = WindowManager.LayoutParams.MATCH_PARENT
        stageParams.height = wantH
        return changed
    }

    private fun updateStageParams(forceBounds: Boolean = false): Boolean {
        val flags = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
            (if (locked) WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE else 0)
        val alpha = layoutParams.alpha
        val boundsChanged = syncStageBounds(forceBounds)
        val changed = boundsChanged || stageParams.flags != flags || stageParams.alpha != alpha
        stageParams.flags = flags
        stageParams.alpha = alpha
        return changed
    }

    private fun stageLocalX(): Int = originX - layoutOriginX

    private fun stageLocalY(): Int = originY - stageParams.y

    private fun stageBoxRect(): Rect {
        val lx = stageLocalX()
        val ly = stageLocalY()
        return Rect(lx, ly, lx + boxW, ly + boxH)
    }

    private fun attachStageWindow() {
        detachBoxFromParent()
        updateStageParams(forceBounds = true)
        val stage = OverlayCanvasView(this).apply {
            visibility = if (covered) View.GONE else View.VISIBLE
            addView(windowBox)
            placeBox(stageLocalX(), stageLocalY(), boxW, boxH)
            setBoxTouchableRegion(if (locked) null else stageBoxRect())
        }
        windowManager.addView(stage, stageParams)
        stageRoot = stage
        tightRoot = null
    }

    private fun attachTightWindow() {
        detachBoxFromParent()
        syncTightLayoutParams()
        val root = OverlayCanvasView(this).apply {
            visibility = if (covered) View.GONE else View.VISIBLE
            addView(windowBox)
            placeBox(0, 0, boxW, boxH)
            setBoxTouchableRegion(null)
        }
        windowManager.addView(root, layoutParams)
        tightRoot = root
        stageRoot = null
    }

    private fun clearDeparting() {
        departingCleanup?.let { mainHandler.removeCallbacks(it) }
        departingCleanup = null
        val old = departingRoot ?: return
        departingRoot = null
        runCatching { windowManager.removeViewImmediate(old) }
            .onFailure { runCatching { windowManager.removeView(old) } }
    }

    /**
     * Transition cleanly between the single API 34+ stage window (`NanahoStage`) and the tight
     * over-the-game window with zero double-draw, zero opacity flash, and zero blank frame:
     * attach the new window empty first, wait for its first transparent draw so its
     * [android.view.AttachedSurfaceControl] is ready, then flip "new draws digits" and
     * "old draws nothing" in one atomic [SurfaceSyncGroup] frame before removing the old window.
     */
    private fun syncHostMode() {
        val wantStage = wantStageMode()
        if (!attached) return
        abortIncomingHandoff()
        if (wantStage == stageMode) return
        clearDeparting()
        val oldRoot = (if (stageMode) stageRoot else tightRoot) ?: return
        freshScreen()
        place()
        if (wantStage) {
            updateStageParams()
        } else {
            syncTightLayoutParams()
        }
        val newRoot = OverlayCanvasView(this).apply {
            visibility = if (covered) View.GONE else View.VISIBLE
        }
        val newParams = if (wantStage) stageParams else layoutParams
        val added = runCatching { windowManager.addView(newRoot, newParams) }.isSuccess
        if (!added) return

        val isRobolectric = Build.FINGERPRINT.equals("robolectric", ignoreCase = true)
        if (isRobolectric || Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            completeHandoffImmediate(oldRoot, newRoot, wantStage)
            return
        }

        incomingRoot = newRoot
        val attachFallback = Runnable {
            if (incomingRoot === newRoot) {
                incomingRoot = null
                newRoot.cancelFirstFrameCommitted()
                commitSyncedHandoff(oldRoot, newRoot, wantStage)
            }
        }
        mainHandler.postDelayed(attachFallback, 200L)
        newRoot.onFirstFrameCommitted {
            mainHandler.removeCallbacks(attachFallback)
            if (incomingRoot !== newRoot) return@onFirstFrameCommitted
            incomingRoot = null
            commitSyncedHandoff(oldRoot, newRoot, wantStage)
        }
    }

    private fun abortIncomingHandoff() {
        val incoming = incomingRoot ?: return
        incomingRoot = null
        incoming.cancelFirstFrameCommitted()
        runCatching { windowManager.removeViewImmediate(incoming) }
            .onFailure { runCatching { windowManager.removeView(incoming) } }
    }

    private fun completeHandoffImmediate(
        oldRoot: OverlayCanvasView,
        newRoot: OverlayCanvasView,
        wantStage: Boolean,
    ) {
        if (!attached || wantStage != wantStageMode()) {
            runCatching { windowManager.removeViewImmediate(newRoot) }
                .onFailure { runCatching { windowManager.removeView(newRoot) } }
            return
        }
        freshScreen()
        place()
        if (wantStage) {
            updateStageParams()
        } else {
            syncTightLayoutParams()
            runCatching { windowManager.updateViewLayout(newRoot, layoutParams) }
        }
        detachBoxFromParent()
        newRoot.addView(windowBox)
        if (wantStage) {
            newRoot.placeBox(stageLocalX(), stageLocalY(), boxW, boxH)
            newRoot.setBoxTouchableRegion(if (locked) null else stageBoxRect())
            stageRoot = newRoot
            tightRoot = null
        } else {
            newRoot.placeBox(0, 0, boxW, boxH)
            newRoot.setBoxTouchableRegion(null)
            tightRoot = newRoot
            stageRoot = null
        }
        stageMode = wantStage
        runCatching { windowManager.removeViewImmediate(oldRoot) }
            .onFailure { runCatching { windowManager.removeView(oldRoot) } }
        syncBoxAccessibility()
        publishPlace()
        syncPad()
    }

    private fun commitSyncedHandoff(
        oldRoot: OverlayCanvasView,
        newRoot: OverlayCanvasView,
        wantStage: Boolean,
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            completeHandoffImmediate(oldRoot, newRoot, wantStage)
            return
        }
        if (!attached || wantStage != wantStageMode()) {
            runCatching { windowManager.removeViewImmediate(newRoot) }
                .onFailure { runCatching { windowManager.removeView(newRoot) } }
            return
        }
        val oldSc = oldRoot.rootSurfaceControl
        val newSc = newRoot.rootSurfaceControl
        if (oldSc == null || newSc == null) {
            completeHandoffImmediate(oldRoot, newRoot, wantStage)
            return
        }

        freshScreen()
        place()
        if (wantStage) {
            if (updateStageParams()) {
                runCatching { windowManager.updateViewLayout(newRoot, stageParams) }
            }
        } else {
            val prevX = layoutParams.x
            val prevY = layoutParams.y
            val prevW = layoutParams.width
            val prevH = layoutParams.height
            syncTightLayoutParams()
            if (prevX != layoutParams.x || prevY != layoutParams.y || prevW != layoutParams.width || prevH != layoutParams.height) {
                runCatching { windowManager.updateViewLayout(newRoot, layoutParams) }
            }
        }

        val lx = if (wantStage) stageLocalX() else 0
        val ly = if (wantStage) stageLocalY() else 0
        val w = boxW
        val h = boxH
        val region = if (wantStage && !locked) Rect(lx, ly, lx + w, ly + h) else null

        if (wantStage) {
            stageRoot = newRoot
            tightRoot = null
        } else {
            tightRoot = newRoot
            stageRoot = null
        }
        stageMode = wantStage

        val done = AtomicBoolean(false)
        val cleanup = Runnable {
            if (done.compareAndSet(false, true)) {
                departingCleanup?.let { mainHandler.removeCallbacks(it) }
                departingCleanup = null
                if (departingRoot === oldRoot) departingRoot = null
                runCatching { windowManager.removeViewImmediate(oldRoot) }
                    .onFailure { runCatching { windowManager.removeView(oldRoot) } }
            }
        }
        departingRoot = oldRoot
        departingCleanup = cleanup
        mainHandler.postDelayed(cleanup, 250L)

        val group = SurfaceSyncGroup("nanaho-handoff")
        val committedTx = SurfaceControl.Transaction().apply {
            addTransactionCommittedListener(mainExecutor) { mainHandler.post(cleanup) }
        }
        group.addTransaction(committedTx)
        val addedOld = group.add(oldSc) {
            if (windowBox.parent === oldRoot) oldRoot.removeView(windowBox)
            oldRoot.invalidate()
        }
        val addedNew = group.add(newSc) {
            detachBoxFromParent()
            newRoot.addView(windowBox)
            newRoot.placeBox(lx, ly, w, h)
            newRoot.setBoxTouchableRegion(region)
            newRoot.invalidate()
        }
        group.markSyncReady()
        if (!addedOld || !addedNew) {
            if (windowBox.parent !== newRoot) {
                detachBoxFromParent()
                newRoot.addView(windowBox)
                newRoot.placeBox(lx, ly, w, h)
                newRoot.setBoxTouchableRegion(region)
            }
            mainHandler.post(cleanup)
        }
        syncBoxAccessibility()
        publishPlace()
        syncPad()
    }

    private fun startRenderLoop() {
        if (renderStarted) return
        renderStarted = true
        feedCue()
        serviceScope.launch {
            drawing.collectLatest { on ->
                overlayView.cueView?.setLive(on)
                if (!on) return@collectLatest
                // Display on again (or a practice round over): the current
                // grid frame first, then the loop's frames. The flow first
                // replays the frame it held when the rendering stopped (with no
                // other collector the loop parked there), so that one is skipped.
                renderFrame(SharedRemoteClock.currentNowUtcMs())
                var replayed = true
                SharedRemoteClock.nowUtcMs.collect { nowUtcMs ->
                    if (replayed) replayed = false else renderFrame(nowUtcMs)
                }
            }
        }
    }

    /**
     * One frame. One native call (Rust core): phase, readout and offset
     * readouts together. The readout lands in the timeline's reused char
     * buffer and is copied into the label's own (setText only on a real
     * change); nothing is allocated per frame, changed or not.
     */
    private fun renderFrame(nowUtcMs: Long) {
        val tl = timeline
        if (tl.render(nowUtcMs, showMs, offsetsMs)) {
            val prevLen = overlayView.labelForTest.textLength
            overlayView.render(tl.frameChars, tl.frameTextLength)
            if (prevLen != tl.frameTextLength) placeAndUpdate(allowShrinkTight = false)
        }
        // The cue plan follows the battle start (a new day, a battle-time
        // edit, a zone change); a cached read.
        overlayView.cueView?.setBattleStart(tl.battleStartUtcMs(nowUtcMs))
        // The "SS" readouts change once per second; set only those.
        for (i in 0 until tl.frameOffsetCount) {
            val text = tl.frameOffsetText(i)
            if (text !== lastOffsetTexts[i]) {
                lastOffsetTexts[i] = text
                overlayView.renderOffsetValue(i, text)
            }
        }
    }

    // ------------------------------------------------ drag / lock / place

    /**
     * Locked: touches pass through to the game. Android 12 and 12L drop a touch
     * that passes through an untrusted overlay more opaque than the maximum
     * obscuring opacity (0.8); Android 13 clamps such a window's alpha itself
     * (b/218777508). Clamping here gives 12 and 12L the same pass-through and
     * the same look as 13+.
     */
    private fun applyLockToWindow() {
        layoutParams.flags = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
            (if (locked) WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE else 0)
        layoutParams.alpha = OverlayOpacity.windowAlpha(this, locked)
    }

    /**
     * The current screen (display size, cutout; [PlacementScreen]) and the
     * screen x of the layout origin. The window manager lays a TOP|LEFT
     * overlay out in the display minus a visible navigation bar, so with the
     * bar on the LEFT (reverse landscape) layout x counts from the bar's edge:
     * R+ reads the visible bar's inset, Android 8-10 rebuild it from the real
     * and the app display sizes ([legacyLayoutOriginX]). Also whether such a
     * bar stands at either side ([layoutSideBar]).
     */
    private fun screen(): PlacementScreen = screenCache ?: readScreen().also { screenCache = it }

    /** [screen], measured now (a cold entry: a gesture's start, an edit, a resize). */
    private fun freshScreen(): PlacementScreen {
        screenCache = null
        return screen()
    }

    @Suppress("DEPRECATION")
    private fun readScreen(): PlacementScreen {
        screenReadsForTest++
        val display = windowManager.defaultDisplay
        val s = PlacementScreen.of(this, display)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bars = windowManager.currentWindowMetrics.windowInsets.getInsets(WindowInsets.Type.navigationBars())
            layoutOriginX = bars.left
            layoutSideBar = bars.left > 0 || bars.right > 0
            visibleNavBottom = bars.bottom
            val kept = windowManager.currentWindowMetrics.windowInsets.getInsetsIgnoringVisibility(WindowInsets.Type.navigationBars())
            navBar = Edges(kept.left, 0, kept.right, kept.bottom)
        } else {
            val app = Point()
            display.getSize(app)
            layoutOriginX = legacyLayoutOriginX(s.width, s.height, app.x, app.y, display.rotation)
            layoutSideBar = legacySideBar(s.width, s.height, app.x, app.y)
            visibleNavBottom = if (layoutSideBar) 0 else maxOf(0, s.height - app.y)
            navBar = when {
                !layoutSideBar -> Edges(0, 0, 0, maxOf(0, s.height - app.y))
                layoutOriginX > 0 -> Edges(layoutOriginX, 0, 0, 0)
                else -> Edges(0, 0, s.width - app.x, 0)
            }
        }
        windowBox.constrain(s)
        return s
    }

    private fun refitWindow() {
        if (!attached) return
        freshScreen()
        placeAndUpdate()
    }

    private fun boxSize(): OverlayBox {
        windowBox.measureForPlacement()
        return windowBox
    }

    /**
     * Explicit pixel dimensions and origin from the saved top-centre anchor (usable area).
     * Always `TOP | LEFT` so display-cutout asymmetry and odd/even width changes never flip
     * gravity or disagree with the usable-area anchor.
     */
    private fun place() {
        val s = screen()
        val box = boxSize()
        boxW = box.measuredWidth
        boxH = box.measuredHeight
        val o = OverlayPlacement.origin(position, s, boxW, boxH, OverlayPlacement.portraitTopPx(resources.displayMetrics.density))
        originX = o.x
        originY = o.y
    }

    /** Set tight [layoutParams] to match the current box origin and size. */
    private fun syncTightLayoutParams() {
        tightX = originX
        tightY = originY
        tightW = boxW
        tightH = boxH
        layoutParams.gravity = Gravity.TOP or Gravity.LEFT
        layoutParams.x = tightX - layoutOriginX
        layoutParams.y = tightY
        layoutParams.width = tightW
        layoutParams.height = tightH
    }

    /** The window at screen origin ([x], [y]); call [screen] first (layout origin). */
    private fun moveTo(x: Int, y: Int) {
        originX = x
        originY = y
        if (!stageMode) syncTightLayoutParams()
    }

    private fun applyMovedPosition() {
        if (stageMode) {
            stageRoot?.let { stage ->
                if (updateStageParams()) {
                    runCatching { windowManager.updateViewLayout(stage, stageParams) }
                }
                stage.placeBox(stageLocalX(), stageLocalY(), boxW, boxH)
                stage.setBoxTouchableRegion(if (locked) null else stageBoxRect())
            }
        } else {
            syncTightLayoutParams()
            tightRoot?.let { tight ->
                tight.placeBox(0, 0, boxW, boxH)
                tight.setBoxTouchableRegion(null)
                runCatching { windowManager.updateViewLayout(tight, layoutParams) }
            }
        }
    }

    private fun placeAndUpdate(force: Boolean = false, allowShrinkTight: Boolean = true) {
        if (!attached) return
        val prevGravity = layoutParams.gravity
        val prevX = layoutParams.x
        val prevY = layoutParams.y
        val prevW = layoutParams.width
        val prevH = layoutParams.height
        if (dragging) {
            val s = screen()
            val box = boxSize()
            boxW = box.measuredWidth
            boxH = box.measuredHeight
            originX = OverlayPlacement.clampX(originX, s, boxW)
            originY = OverlayPlacement.clampY(originY, s, boxH)
        } else {
            place()
        }
        if (stageMode) {
            val stage = stageRoot
            if (stage != null) {
                if (updateStageParams() || force) {
                    runCatching { windowManager.updateViewLayout(stage, stageParams) }
                }
                stage.placeBox(stageLocalX(), stageLocalY(), boxW, boxH)
                stage.setBoxTouchableRegion(if (locked) null else stageBoxRect())
            }
        } else {
            val tight = tightRoot
            val keepWiderTight = !allowShrinkTight && !force && tight != null &&
                boxW <= tightW && boxH <= tightH &&
                originX >= tightX && originY >= tightY &&
                originX + boxW <= tightX + tightW && originY + boxH <= tightY + tightH
            if (keepWiderTight && tight != null) {
                // Natural narrower digit rollover over a game (e.g. 100 -> 99 min): draw the
                // narrower box centred inside the existing tight window with zero WM resize/swap.
                val lx = originX - tightX
                val ly = originY - tightY
                tight.placeBox(lx, ly, boxW, boxH)
                tight.setBoxTouchableRegion(if (locked) null else Rect(lx, ly, lx + boxW, ly + boxH))
            } else {
                syncTightLayoutParams()
                val changed = prevGravity != layoutParams.gravity || prevX != layoutParams.x ||
                    prevY != layoutParams.y || prevW != layoutParams.width || prevH != layoutParams.height
                if (tight != null) {
                    tight.placeBox(0, 0, boxW, boxH)
                    tight.setBoxTouchableRegion(null)
                    if (force || changed) {
                        runCatching { windowManager.updateViewLayout(tight, layoutParams) }
                    }
                }
            }
        }
        publishPlace()
        syncPad()
    }

    /** Where the box is, for the setup card. */
    private fun publishPlace() {
        val box = boxSize()
        OverlayPositionBus.publishLive(OverlayPlace(screen().landscape, originX, originY, box.measuredWidth, box.measuredHeight))
    }

    private fun setLocked(value: Boolean) {
        locked = value
        padHidden = false
        freshScreen()
        val store = ConfigStore(this)
        store.overlayLocked = value
        store.overlayPadHidden = false
        OverlayPositionBus.setPadHidden(false)
        OverlayPositionBus.setLocked(value)
        drag.reset()
        dragging = false
        tapCandidate = false
        abortIncomingHandoff()
        applyLockToWindow()
        syncBoxAccessibility()
        applyStoredLook(store)
        if (attached) {
            if (stageMode) {
                updateStageParams()
                stageRoot?.let { stage ->
                    stage.setBoxTouchableRegion(if (locked) null else stageBoxRect())
                    runCatching { windowManager.updateViewLayout(stage, stageParams) }
                }
            } else {
                tightRoot?.let { tight ->
                    val partial = !locked && (boxW < tightW || boxH < tightH)
                    tight.setBoxTouchableRegion(
                        if (partial) Rect(originX - tightX, originY - tightY, originX - tightX + boxW, originY - tightY + boxH) else null,
                    )
                    runCatching { windowManager.updateViewLayout(tight, layoutParams) }
                }
            }
            if (stageMode != wantStageMode()) syncHostMode()
        }
        syncPad()
        refreshNotification()
    }

    /** TalkBack click action on the unlocked timer toggles the toolbar; removed while locked. */
    private fun syncBoxAccessibility() {
        if (locked) {
            windowBox.isClickable = false
            ViewCompat.setAccessibilityDelegate(windowBox, null)
            return
        }
        val label = localized().getString(R.string.overlay_toggle_toolbar)
        windowBox.isClickable = true
        ViewCompat.setAccessibilityDelegate(
            windowBox,
            object : AccessibilityDelegateCompat() {
                override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfoCompat) {
                    super.onInitializeAccessibilityNodeInfo(host, info)
                    info.isClickable = true
                    info.addAction(
                        AccessibilityNodeInfoCompat.AccessibilityActionCompat(
                            AccessibilityNodeInfoCompat.ACTION_CLICK,
                            label,
                        ),
                    )
                }

                override fun performAccessibilityAction(host: View, action: Int, args: Bundle?): Boolean {
                    if (action == AccessibilityNodeInfoCompat.ACTION_CLICK) {
                        toggleToolbar()
                        return true
                    }
                    return super.performAccessibilityAction(host, action, args)
                }
            },
        )
    }

    /** While unlocked, tapping the timer hides or shows the toolbar without moving the box. */
    private fun toggleToolbar() {
        if (locked || !attached) return
        padHidden = !padHidden
        ConfigStore(this).overlayPadHidden = padHidden
        OverlayPositionBus.setPadHidden(padHidden)
        syncPad()
    }

    /** Centre horizontally on the usable area (sets X anchor to 5,000; Y stays exact). */
    private fun centreHorizontally() {
        if (locked || !attached) return
        pendingNudge = null
        val s = freshScreen()
        val saved = OverlayPlacement.centredFractions(position, originY, s)
        position = saved
        ConfigStore(this).setOverlayPosition(s.landscape, saved)
        OverlayPositionBus.positionChanged()
        placeAndUpdate()
    }

    /**
     * The current orientation back to its default (the other one keeps its place). During a
     * practice round, whose timer stands here, always practice's: landscape.
     */
    private fun resetPosition() {
        pendingNudge = null
        val store = ConfigStore(this)
        val landscape = freshScreen().landscape
        store.resetOverlayPosition(covered || landscape)
        OverlayPositionBus.positionChanged()
        adoptPosition(store.overlayPosition(landscape))
    }

    /** Gives the screen to a practice round's timer, or takes it back at the place it may have moved to. */
    private fun cover(value: Boolean) {
        covered = value
        abortIncomingHandoff()
        clearDeparting()
        val vis = if (value) View.GONE else View.VISIBLE
        windowBox.visibility = vis
        stageRoot?.visibility = vis
        tightRoot?.visibility = vis
        drag.reset()
        dragging = false
        syncPad()
        if (!value) {
            syncHostMode()
            refitWindow()
        }
    }

    private fun adoptPosition(value: Pair<Int, Int>?) {
        position = value
        drag.reset()
        dragging = false
        placeAndUpdate()
    }

    /** Stores the box's current screen origin for the current orientation. */
    private fun saveOrigin() {
        val s = screen()
        val box = boxSize()
        val saved = OverlayPlacement.fractions(originX, originY, s, box.measuredWidth, box.measuredHeight)
        position = saved
        ConfigStore(this).setOverlayPosition(s.landscape, saved)
        OverlayPositionBus.positionChanged()
    }

    /**
     * The in-game pad's arrows: [dx] / [dy] pixels, clamped. The box moves on every
     * step; the place is stored once per press ([commitNudge]: release, lock, a turn,
     * stop), not on each of a hold's up to 60 steps a second.
     */
    private fun nudge(dx: Int, dy: Int) {
        if (locked || !attached) return
        // A press's first step reads the screen; its hold steps reuse it.
        val s = if (pendingNudge == null) freshScreen() else screen()
        val box = boxSize()
        moveTo(
            OverlayPlacement.clampX(originX + dx, s, box.measuredWidth),
            OverlayPlacement.clampY(originY + dy, s, box.measuredHeight),
        )
        applyMovedPosition()
        val moved = OverlayPlacement.fractions(originX, originY, s, box.measuredWidth, box.measuredHeight)
        position = moved
        pendingNudge = s.landscape to moved
        publishPlace()
        syncPad()
    }

    /** Stores the pad's unstored place (its orientation's slot), if any. */
    private fun commitNudge() {
        val (landscape, saved) = pendingNudge ?: return
        pendingNudge = null
        ConfigStore(this).setOverlayPosition(landscape, saved)
        OverlayPositionBus.positionChanged()
    }

    /**
     * The pad while unlocked and attached, clear of the box ([OverlayPlacement.padOrigin]).
     * Over an app that shows the navigation bar the window manager moves both windows off it, and
     * nothing tells of a bar that comes or goes: the pad stands off the bar and off the box as the
     * bar would move it, which is clear of the box without a bar too. Hiding the pad commits any
     * in-progress nudge before removing its window.
     */
    private fun syncPad() {
        if (locked || !attached || covered || padHidden) {
            hidePad()
            return
        }
        val view = pad ?: OverlayNudgePad(
            localized(),
            ::nudge,
            onLock = { setLocked(true) },
            onRelease = ::commitNudge,
            onCentre = ::centreHorizontally,
            onReset = ::resetPosition,
        ).also { pad = it }
        val s = screen()
        val box = boxSize()
        val frame = Edges(
            maxOf(s.cutLeft, navBar.left), s.cutTop,
            s.width - maxOf(s.cutRight, navBar.right), s.height - maxOf(s.cutBottom, navBar.bottom),
        )
        view.show(
            originX,
            originY,
            OverlayPlacement.xRange(s, box.measuredWidth),
            OverlayPlacement.yRange(s, box.measuredHeight),
            centred = originX == OverlayPlacement.centreX(s, box.measuredWidth),
            atDefault = position == null,
            scale = overlayView.scalePercent,
        )
        val shown = Origin(
            originX.coerceIn(navBar.left, maxOf(navBar.left, s.width - navBar.right - box.measuredWidth)),
            minOf(originY, maxOf(0, s.height - navBar.bottom - box.measuredHeight)),
        )
        val placed = view.measureAndPlace(shown, box.measuredWidth, box.measuredHeight, dp(6), frame)
        val newX = placed.x - layoutOriginX
        val newY = placed.y
        val changed = padParams.x != newX || padParams.y != newY ||
            padParams.width != placed.width || padParams.height != placed.height
        padParams.x = newX
        padParams.y = newY
        padParams.width = placed.width
        padParams.height = placed.height
        runCatching {
            if (view.parent == null) {
                windowManager.addView(view, padParams)
            } else if (changed) {
                windowManager.updateViewLayout(view, padParams)
            }
        }
    }

    private fun hidePad() {
        commitNudge()
        val view = pad ?: return
        pad = null
        view.endPress()
        runCatching { windowManager.removeView(view) }
    }

    /**
     * Drag while unlocked (a locked window gets no touches at all). The box
     * follows the finger clamped to the travel (core `clamp_axis_px`); on a real lift
     * the cutout-safe origin is saved against the full display minus the
     * box for this orientation. A tap within touch slop saves nothing.
     */
    private fun onOverlayTouch(event: MotionEvent): Boolean {
        if (locked) return false
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                // Start from where the box really is on screen (a tall top
                // cutout can push a window below the y it asks for). A
                // LAYOUT_IN_SCREEN TOP|LEFT window is placed in screen pixels.
                freshScreen()
                val loc = IntArray(2)
                windowBox.getLocationOnScreen(loc)
                drag.begin(event, loc[0].toFloat(), loc[1].toFloat())
                dragging = false
                tapCandidate = true
                return true
            }
            MotionEvent.ACTION_POINTER_DOWN -> {
                tapCandidate = false
                return true
            }
            MotionEvent.ACTION_POINTER_UP -> {
                drag.lift(
                    event,
                    if (dragging) originX.toFloat() else drag.startX,
                    if (dragging) originY.toFloat() else drag.startY,
                )
                return true
            }
            MotionEvent.ACTION_MOVE -> {
                follow(event)
                return true
            }
            MotionEvent.ACTION_UP -> {
                // The lift has a place of its own, past the last move.
                follow(event)
                drag.reset()
                if (dragging) {
                    dragging = false
                    tapCandidate = false
                    saveOrigin()
                    placeAndUpdate()
                } else if (tapCandidate) {
                    tapCandidate = false
                    toggleToolbar()
                }
                return true
            }
            MotionEvent.ACTION_CANCEL -> {
                // Not a lift: back to the stored place.
                drag.reset()
                tapCandidate = false
                if (dragging) {
                    dragging = false
                    placeAndUpdate()
                }
                return true
            }
        }
        return false
    }

    private fun follow(event: MotionEvent) {
        if (!drag.move(event)) return
        val dx = drag.dx
        val dy = drag.dy
        if (!dragging) {
            val slop = ViewConfiguration.get(this).scaledTouchSlop
            if (dx * dx + dy * dy < slop * slop) return
            dragging = true
            tapCandidate = false
        }
        val s = screen()
        val box = boxSize()
        moveTo(
            OverlayPlacement.clampX(drag.startX.toInt() + dx.toInt(), s, box.measuredWidth),
            OverlayPlacement.clampY(drag.startY.toInt() + dy.toInt(), s, box.measuredHeight),
        )
        applyMovedPosition()
        publishPlace()
        syncPad()
    }

    /** The pad, the channel's name and the notification (reposted under the same id) in the language of now. */
    private fun applyLanguage() {
        pad?.relocalize(localized())
        syncBoxAccessibility()
        createNotificationChannel()
        refreshNotification()
    }

    private fun refreshNotification() {
        getSystemService(NotificationManager::class.java)?.notify(NOTIFICATION_ID, buildNotification())
    }

    /**
     * The service's words in the app's language: AppCompat's in-app switch reaches the
     * activities only before API 33, so the service reads the choice the way the setup
     * screen does ([chosenLocaleTags]; none: the system's).
     */
    private fun localized(): Context {
        val tags = chosenLocaleTags(this, ConfigStore(this))
        if (tags.isBlank()) return this
        return createConfigurationContext(Configuration(resources.configuration).apply { setLocales(LocaleList.forLanguageTags(tags)) })
    }

    private fun buildNotification(): Notification {
        val words = localized()
        // Tapping the notification returns to the setup screen; the Stop
        // action ends the overlay from the shade — without a contentIntent
        // or an action, there would be no path back to the app, and no way
        // to end the overlay, other than from within the game itself.
        val openApp = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val stopOverlay = PendingIntent.getService(
            this,
            1,
            Intent(this, OverlayService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        // Unlock to drag the box (and show the in-game pad), lock it again,
        // reset the current orientation to its default.
        val toggleLock = PendingIntent.getService(
            this,
            2,
            controlIntent(this, ACTION_TOGGLE_LOCK),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val resetPosition = PendingIntent.getService(
            this,
            3,
            controlIntent(this, ACTION_RESET_POSITION),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(this, "allb_timer")
            .setContentTitle(words.getString(R.string.app_name))
            .setContentText(words.getString(R.string.notification_overlay_running))
            .setSmallIcon(R.drawable.ic_stat_timer)
            .setContentIntent(openApp)
            .addAction(0, words.getString(R.string.stop_overlay), stopOverlay)
            .addAction(
                0,
                words.getString(if (locked) R.string.overlay_unlock_move else R.string.overlay_lock_position),
                toggleLock,
            )
            .addAction(0, words.getString(R.string.overlay_reset_position), resetPosition)
            .setOngoing(true)
            .build()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java)
        // Channel ID must stay "allb_timer" (existing installs); the visible
        // name follows the localized product name (creating it again under
        // the same id renames it).
        val channel = NotificationChannel(
            "allb_timer",
            localized().getString(R.string.app_name),
            NotificationManager.IMPORTANCE_LOW,
        )
        manager.createNotificationChannel(channel)
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()
}

/**
 * Single overlay window root hosted by [OverlayService] (both the API 34+ constant-bounds
 * editing stage `NanahoStage` and the tight over-the-game window). Positions [OverlayBox]
 * explicitly in surface-local pixels, restricts its touchable region on API 34+ via
 * [android.view.AttachedSurfaceControl.setTouchableRegion] when only the box inside a larger
 * window should take touches, and supports atomic [SurfaceSyncGroup] handoffs.
 */
private class OverlayCanvasView(context: Context) : ViewGroup(context) {
    private var boxX = 0
    private var boxY = 0
    private var boxW = 0
    private var boxH = 0
    private var touchableRect: Rect? = null
    private var pendingPreDraw: ViewTreeObserver.OnPreDrawListener? = null

    internal val touchableRectForTest: Rect? get() = touchableRect?.let { Rect(it) }

    init {
        layoutDirection = LAYOUT_DIRECTION_LTR
        clipChildren = false
        clipToPadding = false
        // Always participate in draw passes so clearing children during SurfaceSyncGroup emits
        // a real transparent frame.
        setWillNotDraw(false)
    }

    /**
     * Invoke [action] once this window's first empty frame has been committed to SurfaceFlinger
     * so WMS has transitioned the window to `HAS_DRAWN` before [SurfaceSyncGroup] runs.
     */
    fun onFirstFrameCommitted(action: () -> Unit) {
        cancelFirstFrameCommitted()
        var fired = false
        val listener = object : ViewTreeObserver.OnPreDrawListener {
            override fun onPreDraw(): Boolean {
                val vto = viewTreeObserver
                if (vto.isAlive) {
                    vto.removeOnPreDrawListener(this)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        vto.registerFrameCommitCallback {
                            if (!fired) {
                                fired = true
                                pendingPreDraw = null
                                post(action)
                            }
                        }
                    } else if (!fired) {
                        fired = true
                        pendingPreDraw = null
                        post(action)
                    }
                }
                return true
            }
        }
        pendingPreDraw = listener
        viewTreeObserver.addOnPreDrawListener(listener)
        invalidate()
    }

    fun cancelFirstFrameCommitted() {
        val listener = pendingPreDraw ?: return
        pendingPreDraw = null
        val vto = viewTreeObserver
        if (vto.isAlive) vto.removeOnPreDrawListener(listener)
    }

    private fun clampedX(w: Int): Int =
        if (width > 0 && w > 0) boxX.coerceIn(0, maxOf(0, width - w)) else boxX

    private fun clampedY(h: Int): Int =
        if (height > 0 && h > 0) boxY.coerceIn(0, maxOf(0, height - h)) else boxY

    fun placeBox(x: Int, y: Int, w: Int, h: Int) {
        boxX = x
        boxY = y
        boxW = w
        boxH = h
        if (childCount > 0 && w > 0 && h > 0) {
            val child = getChildAt(0)
            child.measure(
                MeasureSpec.makeMeasureSpec(w, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(h, MeasureSpec.EXACTLY),
            )
            val lx = clampedX(w)
            val ly = clampedY(h)
            child.layout(lx, ly, lx + w, ly + h)
        }
        invalidate()
    }

    fun setBoxTouchableRegion(rect: Rect?) {
        touchableRect = rect?.let { Rect(it) }
        applyTouchableRegion()
    }

    private fun applyTouchableRegion() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return
        val sc = rootSurfaceControl ?: return
        val r = touchableRect
        if (r == null) {
            sc.setTouchableRegion(null)
        } else {
            val lx = if (width > 0 && r.width() > 0) r.left.coerceIn(0, maxOf(0, width - r.width())) else r.left
            val ly = if (height > 0 && r.height() > 0) r.top.coerceIn(0, maxOf(0, height - r.height())) else r.top
            sc.setTouchableRegion(Region(lx, ly, lx + r.width(), ly + r.height()))
        }
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        applyTouchableRegion()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val w = MeasureSpec.getSize(widthMeasureSpec)
        val h = MeasureSpec.getSize(heightMeasureSpec)
        if (childCount > 0 && boxW > 0 && boxH > 0) {
            getChildAt(0).measure(
                MeasureSpec.makeMeasureSpec(boxW, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(boxH, MeasureSpec.EXACTLY),
            )
        }
        setMeasuredDimension(w, h)
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        if (childCount > 0 && boxW > 0 && boxH > 0) {
            val lx = clampedX(boxW)
            val ly = clampedY(boxH)
            getChildAt(0).layout(lx, ly, lx + boxW, ly + boxH)
        }
        applyTouchableRegion()
    }
}

/**
 * Screen x where an overlay's layout x = 0 lands before Android 11: the
 * window manager lays a TOP|LEFT overlay out in the display minus the
 * navigation bar, so with the bar on the LEFT (a phone in reverse landscape,
 * [rotation] 270) x counts from the bar's edge. With the bar on the right
 * or at the bottom, layout x is screen x. [realW] x [realH]
 * is the real display size, [appW] x [appH] `Display.getSize` (the real size
 * minus the navigation bar, so the bar sits where the two differ).
 */
internal fun legacyLayoutOriginX(realW: Int, realH: Int, appW: Int, appH: Int, rotation: Int): Int =
    if (legacySideBar(realW, realH, appW, appH) && rotation == ROTATION_270) realW - appW else 0

/** Android 8-10: a navigation bar at a side (the app area is narrower, not shorter, than the display). */
internal fun legacySideBar(realW: Int, realH: Int, appW: Int, appH: Int): Boolean =
    appH !in 1 until realH && appW in 1 until realW

/** `Surface.ROTATION_270`, independent of the android.jar stub. */
private const val ROTATION_270 = 3
