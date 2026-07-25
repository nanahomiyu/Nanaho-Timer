package com.allbtimer.overlay

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.PixelFormat
import android.os.Build
import android.os.IBinder
import android.util.Log
import android.view.Gravity
import android.view.WindowManager
import androidx.core.app.NotificationCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import java.time.ZoneId

class OverlayService : Service() {
    companion object {
        const val EXTRA_BATTLE_TIME = "battleTime"
        const val EXTRA_TIME_ZONE = "timeZone"
        const val EXTRA_OFFSETS_MS = "offsetsMs"

        /** Notification "Stop" action — while the overlay floats over the
         * game, the shade is the natural control point to end it. */
        const val ACTION_STOP = "com.allbtimer.overlay.action.STOP"
    }

    private lateinit var windowManager: WindowManager
    private lateinit var overlayView: OverlayHudView
    private lateinit var layoutParams: WindowManager.LayoutParams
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
    // Last strings actually pushed to the views. The clock publishes a fresh
    // `nowUtcMs` up to 100 Hz, but `TextView.setText` re-measures/invalidates
    // even when the value is unchanged, so we skip the call when the rendered
    // text is identical. The main timer changes every centisecond tick (so
    // this mainly spares redundant work in the static DONE phase), but the
    // offset "SS" readouts only change once per second, cutting ~9 of every
    // 10 offset re-renders plus the per-tick list allocation. Main-thread
    // only (set in the render loop and the show-ms/offsets bus collectors,
    // all on serviceScope's Main.immediate), so no synchronisation needed.
    private var lastTimerText: String? = null
    private var lastOffsetTexts: List<String>? = null

    private val timezoneChangedReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != Intent.ACTION_TIMEZONE_CHANGED) return
            // Rebuild against the *current* system zone. Reading from the
            // intent extra `time-zone` would also work but is less
            // resilient on emulators that occasionally elide the extra.
            timeline = SessionTimeline(
                battleTime = battleTime,
                zoneId = ZoneId.systemDefault(),
            )
        }
    }

    override fun onCreate() {
        super.onCreate()
        windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        overlayView = OverlayHudView(this)
        // Seed the scale from the persisted preference (covers process
        // restarts, where the in-memory bus has reset to null), then
        // follow the bus for live slider drags from the setup screen.
        // The overlay window is WRAP_CONTENT in both axes, so the
        // requestLayout inside applyScale re-measures the box live —
        // mirroring the Windows overlay menu's live-resize slider.
        overlayView.applyScale(
            OverlayScaleBus.scalePercent.value ?: ConfigStore(this).overlayScale,
        )
        // Seed the manual-calibration lead from the persisted pref. The
        // shared clock is a process singleton, so when the setup screen is
        // alive it has already applied the user's value; this covers a
        // fresh service process (START_REDELIVER_INTENT) where the
        // singleton reset to its 0 default.
        SharedRemoteClock.setCalibrationMs(ConfigStore(this).calibrationMs)
        // Same singleton-reset guard for the overlay frame-rate cap: a fresh
        // service process must re-seed it from the persisted pref (0 = smooth).
        SharedRemoteClock.setOverlayFps(ConfigStore(this).overlayFps)
        // Seed the "show ms" toggle from the persisted pref (same
        // singleton/restart guard); the bus below tracks live toggles.
        showMs = ConfigStore(this).showMs
        serviceScope.launch {
            OverlayScaleBus.scalePercent.collect { percent ->
                if (percent != null) {
                    overlayView.applyScale(percent)
                    // Force a window re-layout pass so the resized box is
                    // re-anchored by its gravity (TOP | CENTER_HORIZONTAL)
                    // immediately. WRAP_CONTENT windows usually re-measure
                    // off requestLayout alone, but the explicit update
                    // guarantees the box stays centred at the top of the
                    // screen at every scale on every OEM compositor.
                    if (overlayView.parent != null) {
                        runCatching {
                            windowManager.updateViewLayout(overlayView, layoutParams)
                        }
                    }
                }
            }
        }
        serviceScope.launch {
            OverlayShowMsBus.showMs.collect { value ->
                if (value != null) {
                    showMs = value
                    // Re-render immediately so the box width changes this
                    // tick, and force a re-layout so the narrower/wider
                    // WRAP_CONTENT box re-anchors centred at the top. Seed
                    // lastTimerText so the render loop's change-check stays
                    // consistent with what is on screen.
                    val timerText = timeline.formatRemaining(SharedRemoteClock.currentNowUtcMs(), showMs)
                    lastTimerText = timerText
                    overlayView.render(timerText)
                    if (overlayView.parent != null) {
                        runCatching {
                            windowManager.updateViewLayout(overlayView, layoutParams)
                        }
                    }
                }
            }
        }
        serviceScope.launch {
            OverlayOffsetsBus.offsets.collect { value ->
                if (value != null) {
                    // Live advanced-mode edit: adopt the new effective offset
                    // list (empty = advanced off) and re-render the corner
                    // readouts this tick instead of waiting for the next
                    // "start overlay" Intent. Enabling/disabling the offset
                    // row changes both the box height and the main timer size
                    // (see OverlayHudView.applyTimerLayout), so re-anchor the
                    // WRAP_CONTENT box centred at the top - same reason as the
                    // show-ms and scale buses.
                    offsetsMs = value
                    val nowUtcMs = SharedRemoteClock.currentNowUtcMs()
                    val offsetTexts = offsetsMs.map { timeline.formatOffsetSeconds(nowUtcMs, it) }
                    // Seed lastOffsetTexts so the render loop's change-check
                    // stays consistent with what is on screen (and so toggling
                    // advanced off leaves an empty cache, matching the GONE row).
                    lastOffsetTexts = offsetTexts
                    overlayView.renderOffsets(offsetTexts)
                    if (overlayView.parent != null) {
                        runCatching {
                            windowManager.updateViewLayout(overlayView, layoutParams)
                        }
                    }
                }
            }
        }
        serviceScope.launch {
            OverlayBattleTimeBus.battleTime.collect { value ->
                if (value != null) {
                    // Live battle-time edit: adopt the new battle start and
                    // rebuild the timeline against the *current* system zone
                    // (same rebuild the timezone-change path does, and keeping
                    // `battleTime` in sync so a later zone change reuses it),
                    // then re-render the main timer AND the offset readouts
                    // this tick instead of waiting for the next "start overlay"
                    // Intent. A far-out WAITING phase grows minutes past two
                    // digits, so the box width changes - re-anchor the
                    // WRAP_CONTENT box centred at the top, same reason as the
                    // show-ms and offsets buses.
                    battleTime = value
                    timeline = SessionTimeline(
                        battleTime = battleTime,
                        zoneId = ZoneId.systemDefault(),
                    )
                    val nowUtcMs = SharedRemoteClock.currentNowUtcMs()
                    val timerText = timeline.formatRemaining(nowUtcMs, showMs)
                    lastTimerText = timerText
                    overlayView.render(timerText)
                    val offsetTexts = offsetsMs.map { timeline.formatOffsetSeconds(nowUtcMs, it) }
                    lastOffsetTexts = offsetTexts
                    overlayView.renderOffsets(offsetTexts)
                    if (overlayView.parent != null) {
                        runCatching {
                            windowManager.updateViewLayout(overlayView, layoutParams)
                        }
                    }
                }
            }
        }
        SharedRemoteClock.ensureStarted()
        createNotificationChannel()
        startForeground(1001, buildNotification())
        registerReceiver(
            timezoneChangedReceiver,
            IntentFilter(Intent.ACTION_TIMEZONE_CHANGED),
        )
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Notification "Stop" action: end the overlay without re-reading
        // battle extras, and return START_NOT_STICKY so the stop Intent is
        // never re-delivered as a phantom session.
        if (intent?.action == ACTION_STOP) {
            stopSelf()
            return START_NOT_STICKY
        }
        // ``START_REDELIVER_INTENT`` makes Android re-deliver the
        // original Intent (with its EXTRA_BATTLE_TIME / EXTRA_TIME_ZONE
        // extras) on restart, so the overlay always resumes on the
        // user's actual selection. ``START_STICKY`` would silently
        // switch the overlay onto a *different* battle time after
        // process death — wrong session, wrong wall clock, no warning.
        // The null-intent branch survives only so a hostile mid-startup
        // intent loss does not crash the process; it logs by virtue of
        // the same ``defaultBattleTime`` placeholder, which the
        // user-facing setup screen would never have picked.
        battleTime = intent?.getStringExtra(EXTRA_BATTLE_TIME) ?: SessionTimeline.defaultBattleTime()
        // ``ZoneId.of`` throws ``DateTimeException`` on a malformed or
        // unknown identifier. With ``START_REDELIVER_INTENT`` Android
        // re-delivers the original Intent on restart — if a hostile
        // launcher app, an ADB harness, or a stale install sent a bad
        // string, an unguarded ``ZoneId.of`` would crash ``onStartCommand``
        // before ``startForeground`` runs, producing an ANR loop. Fall
        // back to the system default zone instead.
        val rawZoneExtra = intent?.getStringExtra(EXTRA_TIME_ZONE)
        val zoneId = rawZoneExtra?.let { raw ->
            runCatching { ZoneId.of(raw) }.getOrElse { e ->
                Log.w("OverlayService", "Bad EXTRA_TIME_ZONE \"$raw\"; using system default", e)
                ZoneId.systemDefault()
            }
        } ?: ZoneId.systemDefault()
        timeline = SessionTimeline(battleTime = battleTime, zoneId = zoneId)
        offsetsMs = SessionTimeline.sanitizeOffsets(
            (intent?.getLongArrayExtra(EXTRA_OFFSETS_MS) ?: LongArray(0))
                .toList().map { it as Long? },
        )
        // Apply offset visibility BEFORE the render loop emits its first
        // frame so the user never sees a one-tick flash of empty corner
        // labels followed by the formatted readout.
        overlayView.renderOffsets(emptyOffsetTexts())
        attachOverlay()
        startRenderLoop()
        return START_REDELIVER_INTENT
    }

    /**
     * Placeholder strings the overlay can show before the first clock
     * tick lands. Hides bottom-left/right entries the user did not
     * configure; for configured entries, returns "00" so the corner
     * label flashes a sensible value rather than empty space.
     */
    private fun emptyOffsetTexts(): List<String> {
        return offsetsMs.take(SessionTimeline.MAX_OFFSETS).map { "00" }
    }

    override fun onDestroy() {
        serviceScope.cancel()
        runCatching { unregisterReceiver(timezoneChangedReceiver) }
        runCatching { windowManager.removeView(overlayView) }
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun attachOverlay() {
        layoutParams = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            y = dp(12)
        }
        runCatching {
            if (overlayView.parent == null) {
                windowManager.addView(overlayView, layoutParams)
            } else {
                windowManager.updateViewLayout(overlayView, layoutParams)
            }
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

    private fun startRenderLoop() {
        if (renderStarted) return
        renderStarted = true
        serviceScope.launch {
            SharedRemoteClock.nowUtcMs.collectLatest { nowUtcMs ->
                val timerText = timeline.formatRemaining(nowUtcMs, showMs)
                // Skip setText when the rendered string has not changed.
                // The show-ms bus collector (on serviceScope) writes to
                // showMs and seeds lastTimerText, so no cross-thread
                // synchronisation on these vars.
                if (timerText != lastTimerText) {
                    lastTimerText = timerText
                    overlayView.render(timerText)
                }
                // When advanced mode is off the offset row is already GONE,
                // so skip the per-tick list allocation + render entirely;
                // when on, the "SS" readouts change only once per second.
                if (offsetsMs.isNotEmpty()) {
                    val offsetTexts = offsetsMs.map { timeline.formatOffsetSeconds(nowUtcMs, it) }
                    if (offsetTexts != lastOffsetTexts) {
                        lastOffsetTexts = offsetTexts
                        overlayView.renderOffsets(offsetTexts)
                    }
                }
            }
        }
    }

    private fun buildNotification(): Notification {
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
        return NotificationCompat.Builder(this, "allb_timer")
            .setContentTitle(getString(R.string.app_name))
            .setContentText(getString(R.string.notification_overlay_running))
            .setSmallIcon(R.drawable.ic_stat_timer)
            .setContentIntent(openApp)
            .addAction(0, getString(R.string.stop_overlay), stopOverlay)
            .setOngoing(true)
            .build()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java)
        // Channel ID must stay "allb_timer" (existing installs); the visible
        // name follows the localized product name.
        val channel = NotificationChannel(
            "allb_timer",
            getString(R.string.app_name),
            NotificationManager.IMPORTANCE_LOW,
        )
        manager.createNotificationChannel(channel)
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()
}
