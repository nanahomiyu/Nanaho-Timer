package com.allbtimer.overlay

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.content.res.Resources
import android.graphics.Bitmap
import android.graphics.drawable.ColorDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.KeyEvent
import android.view.PixelCopy
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AppCompatActivity
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalConfiguration
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat

/**
 * The setup Activity delegates the UI to [SetupScreen] and its settings
 * to [SetupState]. This class keeps the platform
 * work: edge-to-edge, locale and night mode, the shared clock seed, the
 * overlay / notification permission flow and the launch Intents.
 *
 * Theme: `configChanges="uiMode"` in the manifest, so a light / dark switch
 * repaints in place (no recreation, no flash, scroll and open sections kept);
 * a locale switch still recreates, and the unsaved offset rows ride the
 * saved state.
 */
class MainActivity : AppCompatActivity() {
    private lateinit var configStore: ConfigStore
    private lateinit var setupState: SetupState
    internal var pendingOverlayStart = false

    // One-shot flag: set when we send the user to the "Display over other
    // apps" settings screen so onResume can continue the launch the moment
    // they come back with the permission granted (without it the redirect
    // dead-ends and the user has to find Start again).
    internal var awaitingOverlayPermission = false

    // The system's own night mode (not the app override): what "system" follows.
    private val systemDark = mutableStateOf(false)

    // The in-app language, applied in place (configChanges locale): a switch keeps the
    // screen, its scroll and Nanaho's line, which re-reads itself in the new language.
    private val localeTag = mutableStateOf("en")
    internal val localeTagForTest: String get() = localeTag.value

    private val notificationPermissionLauncher =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) {
            if (pendingOverlayStart) {
                pendingOverlayStart = false
                launchOverlayTimer()
            }
        }

    private val practiceLauncher =
        registerForActivityResult(ActivityResultContracts.StartActivityForResult()) {
            setupState.refreshAfterPractice()
        }

    private fun openPractice() {
        practiceLauncher.launch(Intent(this, PracticeActivity::class.java))
        if (Build.VERSION.SDK_INT < 34) {
            @Suppress("DEPRECATION")
            overridePendingTransition(android.R.anim.fade_in, android.R.anim.fade_out)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // A rotation or process death while a permission screen is up must not
        // drop the Start the user is granting it for.
        pendingOverlayStart = savedInstanceState?.getBoolean(STATE_PENDING_START) ?: false
        awaitingOverlayPermission = savedInstanceState?.getBoolean(STATE_AWAITING_OVERLAY) ?: false
        // In debug builds `--ez mascotShown true|false` sets her header toggle.
        if (BuildConfig.DEBUG) {
            if (intent?.hasExtra("mascotShown") == true) {
                val v = intent.getBooleanExtra("mascotShown", true)
                ConfigStore(this).mascotShown = v
                com.allbtimer.overlay.mascot.MascotPrefs.shown.value = v
            }
            // `--es mascotMemory "played=a,b;queue=c,d"` seeds her tap memory with clip IDs.
            intent?.getStringExtra("mascotMemory")?.let { com.allbtimer.overlay.mascot.MascotStageState.debugMemory = com.allbtimer.overlay.mascot.parseTapMemory(it) }
        }
        // Edge-to-edge: the setup background runs behind the transparent
        // system bars; the screen pads itself by the safe-drawing insets
        // (bars, display cutout, keyboard).
        WindowCompat.setDecorFitsSystemWindows(window, false)
        transparentBars()
        // Transparent bars; the system keeps its translucent scrim behind the
        // 3-button navigation (contrast enforced, the default), none behind
        // the gesture handle. The screen draws its own status-bar scrim.
        configStore = ConfigStore(this)
        // Warm start, calibration lead and frame rate before the first tick
        // (the same entry point the overlay service and fullscreen use).
        ClockSeed.seed(this)
        setupState = SetupState(configStore).also {
            it.restore(savedInstanceState)
            // First launch of this version: the wizard opens (a recreation keeps what it was).
            if (savedInstanceState == null) it.autoOpenWizard()
        }
        applyBarAppearance()

        val actions = SetupActions(
            onStartOverlay = ::startOverlayFlow,
            onStopOverlay = { stopService(Intent(this, OverlayService::class.java)) },
            onOpenFullscreen = ::openFullscreenTimer,
            onOpenPractice = ::openPractice,
            onLocale = { tag -> switchAppLocale(this, tag) },
            onTheme = { mode ->
                applyTheme(mode)
                applyBarAppearance()
            },
            snapshot = ::snapshotWindow,
        )
        localeTag.value = currentLocaleTag()
        setContent {
            // The activity's resources switch language in place; the configuration local
            // is renewed with the tag, so every string read follows at once (AppCompat's own
            // in-place switch before API 33 reaches no view).
            val tag = localeTag.value
            val base = LocalConfiguration.current
            val configuration = remember(tag, base) { Configuration(base).apply { setLocales(resources.configuration.locales) } }
            CompositionLocalProvider(LocalConfiguration provides configuration) {
                TrackImeForOverlay()
                SetupScreen(
                    state = setupState,
                    localeTag = tag,
                    actions = actions,
                    systemDark = systemDark.value,
                )
            }
        }
    }

    /**
     * Enter / Escape on a hardware keyboard with no control of the setup page focused: its
     * shortcuts ([setupShortcut]). Before the window: with nothing focused, Compose takes a
     * first Enter to show keyboard focus on the first control.
     */
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.action == KeyEvent.ACTION_DOWN && ::setupState.isInitialized && setupState.onShortcutKey?.invoke(event) == true) return true
        return super.dispatchKeyEvent(event)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(STATE_PENDING_START, pendingOverlayStart)
        outState.putBoolean(STATE_AWAITING_OVERLAY, awaitingOverlayPermission)
        if (::setupState.isInitialized) setupState.save(outState)
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        // The system night mode flipped or the language changed (both handled in place).
        applyBarAppearance()
        localeTag.value = currentLocaleTag()
    }

    private fun currentLocaleTag(): String = drawnLocaleTag(configStore)

    /**
     * The system night mode, the bar icons and the window colour for the
     * current theme. The activity is not recreated on a theme switch, so the
     * window background (seen behind the keyboard and during transitions)
     * is set here too, and the system mode is read from the system
     * resources (the app's own configuration carries the in-app override).
     */
    private fun applyBarAppearance() {
        val sys = (Resources.getSystem().configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES
        systemDark.value = sys
        val dark = when (configStore.themeMode) {
            ConfigStore.THEME_DARK -> true
            ConfigStore.THEME_LIGHT -> false
            else -> sys
        }
        window.setBackgroundDrawable(ColorDrawable(ContextCompat.getColor(this, if (dark) R.color.setup_bg_dark else R.color.setup_bg)))
        val insets = WindowCompat.getInsetsController(window, window.decorView)
        insets.isAppearanceLightStatusBars = !dark
        insets.isAppearanceLightNavigationBars = !dark
    }

    /**
     * The current window as a bitmap for the theme crossfade (one frame, freed
     * when the fade ends). Null when the copy fails: the switch is then instant.
     */
    private fun snapshotWindow(done: (ImageBitmap?) -> Unit) {
        val view = window.decorView
        if (view.width <= 0 || view.height <= 0) return done(null)
        val bitmap = runCatching { Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888) }
            .getOrNull() ?: return done(null)
        runCatching {
            PixelCopy.request(
                window,
                bitmap,
                { result -> done(if (result == PixelCopy.SUCCESS) bitmap.asImageBitmap() else null) },
                Handler(Looper.getMainLooper()),
            )
        }.onFailure { done(null) }
    }

    private var editHostHeld = false
    private var activityResumed = false
    private var topResumed = true

    private fun syncEditHost() {
        val want = activityResumed && topResumed && !isInMultiWindowMode && !isInPictureInPictureMode
        if (want == editHostHeld) return
        editHostHeld = want
        if (want) OverlayEditHostBus.enter() else OverlayEditHostBus.leave()
    }

    override fun onResume() {
        super.onResume()
        activityResumed = true
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) topResumed = true
        syncEditHost()
        applyBarAppearance()
        // Returning from the overlay-permission settings screen: continue
        // the interrupted launch automatically if the permission is now
        // granted. One-shot: returning without granting just cancels.
        if (awaitingOverlayPermission) {
            awaitingOverlayPermission = false
            if (Settings.canDrawOverlays(this)) {
                startOverlayFlow(configStore.load())
            }
        }
    }

    override fun onTopResumedActivityChanged(isTopResumedActivity: Boolean) {
        super.onTopResumedActivityChanged(isTopResumedActivity)
        topResumed = isTopResumedActivity
        syncEditHost()
    }

    override fun onPause() {
        activityResumed = false
        syncEditHost()
        super.onPause()
    }

    override fun onMultiWindowModeChanged(isInMultiWindowMode: Boolean, newConfig: Configuration) {
        super.onMultiWindowModeChanged(isInMultiWindowMode, newConfig)
        syncEditHost()
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        syncEditHost()
    }

    private fun startOverlayFlow(config: TimerConfig) {
        configStore.save(config)
        if (!Settings.canDrawOverlays(this)) {
            // The screen has already shown the rationale dialog by now.
            awaitingOverlayPermission = true
            startActivity(
                Intent(
                    Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                    Uri.parse("package:$packageName"),
                ),
            )
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            pendingOverlayStart = true
            notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
            return
        }
        launchOverlayTimer()
    }

    // The surfaces read the saved config and the system zone on every start, so
    // the launch carries nothing (a redelivered or restored Intent cannot bring
    // back an older battle time, offsets or zone).
    private fun launchOverlayTimer() {
        val intent = Intent(this, OverlayService::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
    }

    internal fun openFullscreenTimer(config: TimerConfig) {
        configStore.save(config)
        // Only one live timer surface at a time: stop any running floating
        // overlay so it never draws on top of the full-screen digits.
        stopService(Intent(this, OverlayService::class.java))
        startActivity(Intent(this, FullscreenTimerActivity::class.java))
    }

    private companion object {
        const val STATE_PENDING_START = "pendingOverlayStart"
        const val STATE_AWAITING_OVERLAY = "awaitingOverlayPermission"
    }

    /**
     * Transparent status and navigation bars. Deprecated on API 35, where an
     * edge-to-edge window is transparent already; 26-34 still need the call.
     */
    @Suppress("DEPRECATION")
    private fun transparentBars() {
        window.statusBarColor = android.graphics.Color.TRANSPARENT
        window.navigationBarColor = android.graphics.Color.TRANSPARENT
    }
}
