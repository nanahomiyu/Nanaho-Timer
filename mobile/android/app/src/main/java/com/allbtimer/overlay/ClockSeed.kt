package com.allbtimer.overlay

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.os.Handler
import android.os.Looper
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import java.util.TimeZone

/**
 * The one entry point every live surface (setup, overlay service, fullscreen)
 * calls before it reads the shared clock: the warm-start cache, the sync
 * region, the calibration lead and the frame rate from the saved prefs, then
 * the clock loops. Idempotent: the warm start applies only before the first
 * start, and the lead / rate equal what the setup screen persisted. Android
 * can restore any of the three surfaces first after killing the process (the
 * fullscreen Activity on top, the service by START_REDELIVER_INTENT), and the
 * process singleton starts at 10 fps and zero lead otherwise.
 *
 * It also counts the clock's [users], so NTP runs only while one exists:
 * every Activity that seeds is a user while started, the floating timer from
 * its creation to its destruction.
 */
object ClockSeed {
    /** Inject the loop starter so the clock can run without network probes. */
    internal var start: () -> Unit = { SharedRemoteClock.ensureStarted() }

    /** How long the sync keeps running after the last user left. */
    internal const val SYNC_GRACE_MS = 10_000L

    val users = ClockUsers(SYNC_GRACE_MS) { SharedRemoteClock.setInUse(it) }

    private val whileStarted = object : DefaultLifecycleObserver {
        // The very first onResume follows the cold round's start. Only a
        // return should invalidate a lookup already in progress.
        private var returning = false
        override fun onStart(owner: LifecycleOwner) = users.acquire()
        override fun onPause(owner: LifecycleOwner) { returning = true }
        override fun onResume(owner: LifecycleOwner) {
            if (returning) SharedRemoteClock.clearAddressCache()
            returning = false
        }
        override fun onStop(owner: LifecycleOwner) = users.release()
    }

    @Volatile private var receiverRegistered = false

    /**
     * Process-wide sync triggers on the application context (registered
     * once): a zone change refreshes the engine's cold-start pool, the
     * screen turning on re-polls it (and re-syncs a stale clock).
     */
    private val syncEvents = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                Intent.ACTION_TIMEZONE_CHANGED -> SharedRemoteClock.setTimeZone(TimeZone.getDefault().id)
                Intent.ACTION_AIRPLANE_MODE_CHANGED -> SharedRemoteClock.clearAddressCache()
                Intent.ACTION_SCREEN_ON -> SharedRemoteClock.onDeviceAwake()
            }
        }
    }

    private fun registerSyncEvents(app: Context) {
        synchronized(this) {
            if (receiverRegistered) return
            receiverRegistered = true
        }
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_TIMEZONE_CHANGED)
            addAction(Intent.ACTION_AIRPLANE_MODE_CHANGED)
            addAction(Intent.ACTION_SCREEN_ON)
        }
        // Protected system broadcasts: no export flag is needed for them.
        runCatching { app.registerReceiver(syncEvents, filter) }
        // The stock app requests no network-state permission. Keep the
        // lifecycle and airplane-mode hooks even when path events are unavailable.
        runCatching {
            if (app.checkSelfPermission(Manifest.permission.ACCESS_NETWORK_STATE) == PackageManager.PERMISSION_GRANTED) {
                app.getSystemService(ConnectivityManager::class.java)?.registerDefaultNetworkCallback(
                    object : ConnectivityManager.NetworkCallback() {
                        override fun onAvailable(network: Network) = SharedRemoteClock.clearAddressCache()
                        override fun onLost(network: Network) = SharedRemoteClock.clearAddressCache()
                    },
                )
            }
        }
    }

    fun seed(context: Context) {
        val store = ConfigStore(context.applicationContext)
        SharedRemoteClock.configureWarmStart(
            seedCache = store.loadOffsetCache(),
            tzId = TimeZone.getDefault().id,
            syncRegion = store.syncRegion,
            persist = store::saveOffsetCache,
        )
        SharedRemoteClock.setCalibrationMs(store.calibrationMs)
        SharedRemoteClock.setOverlayFps(store.overlayFps)
        start()
        registerSyncEvents(context.applicationContext)
        // An Activity uses the clock while started (called from its onCreate).
        if (context is LifecycleOwner) context.lifecycle.addObserver(whileStarted)
    }
}

/**
 * The users of the shared clock (main thread only: lifecycle callbacks and
 * the service's create / destroy). [inUse] turns on with the first user and
 * off [graceMs] after the last one left, so a rotation or a switch between
 * this app's screens never stops and restarts the sync.
 */
class ClockUsers(private val graceMs: Long, private val inUse: (Boolean) -> Unit) {
    var count = 0
        private set
    private var on = false
    private val main = Handler(Looper.getMainLooper())
    private val idle = Runnable {
        on = false
        inUse(false)
    }

    fun acquire() {
        count++
        main.removeCallbacks(idle)
        if (!on) {
            on = true
            inUse(true)
        }
    }

    fun release() {
        if (--count == 0) main.postDelayed(idle, graceMs)
    }
}
