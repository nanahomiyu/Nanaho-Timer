package com.allbtimer.overlay

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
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
        SharedRemoteClock.ensureStarted()
        createNotificationChannel()
        startForeground(1001, buildNotification())
        registerReceiver(
            timezoneChangedReceiver,
            IntentFilter(Intent.ACTION_TIMEZONE_CHANGED),
        )
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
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
                overlayView.render(timeline.formatRemaining(nowUtcMs))
                if (offsetsMs.isNotEmpty()) {
                    overlayView.renderOffsets(
                        offsetsMs.map { timeline.formatOffsetSeconds(nowUtcMs, it) },
                    )
                } else {
                    overlayView.renderOffsets(emptyList())
                }
            }
        }
    }

    private fun buildNotification(): Notification {
        return NotificationCompat.Builder(this, "allb_timer")
            .setContentTitle(getString(R.string.app_name))
            .setContentText(getString(R.string.notification_overlay_running))
            .setSmallIcon(android.R.drawable.ic_lock_idle_alarm)
            .build()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java)
        val channel = NotificationChannel("allb_timer", "AllB Timer", NotificationManager.IMPORTANCE_LOW)
        manager.createNotificationChannel(channel)
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()
}
