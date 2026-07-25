package com.allbtimer.overlay

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AppCompatDelegate
import androidx.appcompat.app.AppCompatActivity
import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.DarkMode
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Language
import androidx.compose.material.icons.filled.LightMode
import androidx.compose.material.icons.filled.SettingsBrightness
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExposedDropdownMenuBox
import androidx.compose.material3.ExposedDropdownMenuDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.core.os.LocaleListCompat
import androidx.core.view.WindowCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import java.time.Instant
import java.time.ZoneId
import kotlin.math.roundToInt

/**
 * Setup screen for Nanaho Timer on Android (Compose).
 *
 * Top-right header chrome:
 *  * Globe icon button -> drop-down for English / 繁體中文 / 简体中文 / 日本語.
 *    Uses [DropdownMenu] (not the legacy AutoCompleteTextView), so picking
 *    a CJK item never filters the option list.
 *  * Sun / moon icon button -> cycles light / dark / system. Persisted in
 *    [ConfigStore.themeMode] and applied via
 *    [AppCompatDelegate.setDefaultNightMode] so the entire activity tree
 *    (including overlay views) follows the choice.
 *
 * The overlay HUD and fullscreen timer remain text-only; only this screen
 * surfaces sync quality, language, theme, and battle-time controls.
 */
class MainActivity : AppCompatActivity() {
    private lateinit var configStore: ConfigStore
    private var pendingOverlayStart = false
    // One-shot flag: set when we send the user to the "Display over other
    // apps" settings screen so onResume can continue the launch the moment
    // they come back with the permission granted (without it the redirect
    // dead-ends and the user has to find Start again).
    private var awaitingOverlayPermission = false

    private val notificationPermissionLauncher =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) {
            if (pendingOverlayStart) {
                pendingOverlayStart = false
                launchOverlayTimer(configStore.load())
            }
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Edge-to-edge: the setup gradient runs behind the transparent
        // status/navigation bars (the Compose column keeps its own
        // statusBars/navigationBars padding). Without this the bars sat on
        // the solid window colour and cut a visible seam above the gradient.
        WindowCompat.setDecorFitsSystemWindows(window, false)
        window.statusBarColor = android.graphics.Color.TRANSPARENT
        window.navigationBarColor = android.graphics.Color.TRANSPARENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isNavigationBarContrastEnforced = false
        }
        configStore = ConfigStore(this)
        applyStoredLocaleIfNeeded()
        applyTheme(configStore.themeMode)
        SharedRemoteClock.configureWarmStart(
            seedCache = configStore.loadOffsetCache(),
            tzId = java.util.TimeZone.getDefault().id,
            syncRegion = configStore.syncRegion,
            persist = configStore::saveOffsetCache,
        )
        // Seed the manual-calibration lead before the first tick (default 0).
        SharedRemoteClock.setCalibrationMs(configStore.calibrationMs)
        // Seed the overlay frame-rate cap before the first tick (0 = smooth).
        SharedRemoteClock.setOverlayFps(configStore.overlayFps)
        SharedRemoteClock.ensureStarted()

        setContent {
            NanahoTimerScreen(
                configStore = configStore,
                onStartOverlay = ::startOverlayFlow,
                onOpenFullscreen = ::openFullscreenTimer,
                onStopOverlay = { stopService(Intent(this, OverlayService::class.java)) },
                onResync = { SharedRemoteClock.requestImmediateResync() },
                onLocaleSelected = { tag ->
                    configStore.locale = tag
                    AppCompatDelegate.setApplicationLocales(LocaleListCompat.forLanguageTags(tag))
                },
                onThemeSelected = { mode ->
                    configStore.themeMode = mode
                    applyTheme(mode)
                },
                onSyncRegionSelected = { region ->
                    configStore.syncRegion = region
                    SharedRemoteClock.setSyncRegion(region)
                },
            )
        }
    }

    private fun applyStoredLocaleIfNeeded() {
        val stored = configStore.locale
        if (stored.isBlank()) return
        val current = AppCompatDelegate.getApplicationLocales().toLanguageTags()
        if (current == stored) return
        AppCompatDelegate.setApplicationLocales(LocaleListCompat.forLanguageTags(stored))
    }

    private fun applyTheme(mode: String) {
        val nightMode = when (mode) {
            ConfigStore.THEME_LIGHT -> AppCompatDelegate.MODE_NIGHT_NO
            ConfigStore.THEME_DARK -> AppCompatDelegate.MODE_NIGHT_YES
            else -> AppCompatDelegate.MODE_NIGHT_FOLLOW_SYSTEM
        }
        AppCompatDelegate.setDefaultNightMode(nightMode)
    }

    override fun onResume() {
        super.onResume()
        // Returning from the overlay-permission settings screen: continue
        // the interrupted launch automatically if the permission is now
        // granted. One-shot — returning without granting just cancels.
        if (awaitingOverlayPermission) {
            awaitingOverlayPermission = false
            if (Settings.canDrawOverlays(this)) {
                startOverlayFlow(configStore.load())
            }
        }
    }

    private fun startOverlayFlow(config: TimerConfig) {
        configStore.save(config)
        if (!Settings.canDrawOverlays(this)) {
            // The composable has already shown the rationale dialog by the
            // time this runs (see NanahoTimerScreen's permission prompt).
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
        launchOverlayTimer(config)
    }

    private fun launchOverlayTimer(config: TimerConfig) {
        val effectiveOffsets = effectiveOffsets(config)
        val intent = Intent(this, OverlayService::class.java).apply {
            putExtra(OverlayService.EXTRA_BATTLE_TIME, config.battleTime)
            putExtra(OverlayService.EXTRA_TIME_ZONE, ZoneId.systemDefault().id)
            putExtra(OverlayService.EXTRA_OFFSETS_MS, effectiveOffsets.toLongArray())
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
    }

    private fun openFullscreenTimer(config: TimerConfig) {
        configStore.save(config)
        val effectiveOffsets = effectiveOffsets(config)
        startActivity(
            Intent(this, FullscreenTimerActivity::class.java).apply {
                putExtra(FullscreenTimerActivity.EXTRA_BATTLE_TIME, config.battleTime)
                putExtra(FullscreenTimerActivity.EXTRA_TIME_ZONE, ZoneId.systemDefault().id)
                putExtra(FullscreenTimerActivity.EXTRA_OFFSETS_MS, effectiveOffsets.toLongArray())
            },
        )
    }

    private fun effectiveOffsets(config: TimerConfig): List<Long> {
        if (!config.advancedModeEnabled) return emptyList()
        return SessionTimeline.sanitizeOffsets(config.offsetsMs.map { it as Long? })
    }
}

private data class LanguageOption(val tag: String, val displayName: String)

private val LANGUAGE_OPTIONS = listOf(
    LanguageOption("en", "English"),
    LanguageOption("zh-Hant", "繁體中文"),
    LanguageOption("zh-Hans", "简体中文"),
    LanguageOption("ja", "日本語"),
)

// Both schemes fill in the secondary / tertiary / error / surface-variant
// roles explicitly: with only primary defined, Material3 falls back to the
// stock baseline purple for Switch tracks, ripples, and error text, which
// clashes with the blue brand palette.
private val LightColors = lightColorScheme(
    primary = Color(0xFF2563EB),
    onPrimary = Color.White,
    primaryContainer = Color(0xFFDBE7FF),
    onPrimaryContainer = Color(0xFF0E2A75),
    secondary = Color(0xFF54627F),
    onSecondary = Color.White,
    secondaryContainer = Color(0xFFE2E9F6),
    onSecondaryContainer = Color(0xFF243350),
    tertiary = Color(0xFF7B5CD6),
    onTertiary = Color.White,
    tertiaryContainer = Color(0xFFEDE6FF),
    onTertiaryContainer = Color(0xFF31215F),
    error = Color(0xFFB42318),
    onError = Color.White,
    errorContainer = Color(0xFFFDE2E2),
    onErrorContainer = Color(0xFF8A1F1F),
    background = Color(0xFFF4F7FF),
    surface = Color(0xFFFFFFFF),
    onSurface = Color(0xFF182033),
    surfaceVariant = Color(0xFFE7EDF9),
    onSurfaceVariant = Color(0xFF54627F),
    outline = Color(0xFFD9E3F8),
    outlineVariant = Color(0xFFE5EDFB),
)

private val DarkColors = darkColorScheme(
    primary = Color(0xFF4F8CFF),
    onPrimary = Color(0xFF06122B),
    primaryContainer = Color(0xFF1E3A8A),
    onPrimaryContainer = Color(0xFFDBE7FF),
    secondary = Color(0xFFA9B5CD),
    onSecondary = Color(0xFF1C2537),
    secondaryContainer = Color(0xFF2B354A),
    onSecondaryContainer = Color(0xFFD8E1F3),
    tertiary = Color(0xFFC3B2F2),
    onTertiary = Color(0xFF2B1A5E),
    tertiaryContainer = Color(0xFF413173),
    onTertiaryContainer = Color(0xFFE9E1FF),
    error = Color(0xFFF0B6B6),
    onError = Color(0xFF3A1212),
    errorContainer = Color(0xFF4A1F1F),
    onErrorContainer = Color(0xFFF0B6B6),
    background = Color(0xFF0D111A),
    surface = Color(0xFF161B26),
    onSurface = Color(0xFFE4ECFB),
    surfaceVariant = Color(0xFF232B3D),
    onSurfaceVariant = Color(0xFFA9B5CD),
    outline = Color(0xFF2A3448),
    outlineVariant = Color(0xFF222B3E),
)

// `internal` (not private): the Roborazzi JVM screenshot tests render these
// stable card composables directly — same module, no public API surface.
@Composable
internal fun NanahoTimerTheme(useDark: Boolean, content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = if (useDark) DarkColors else LightColors,
        content = content,
    )
}

@Composable
private fun NanahoTimerScreen(
    configStore: ConfigStore,
    onStartOverlay: (TimerConfig) -> Unit,
    onOpenFullscreen: (TimerConfig) -> Unit,
    onStopOverlay: () -> Unit,
    onResync: () -> Unit,
    onLocaleSelected: (String) -> Unit,
    onThemeSelected: (String) -> Unit,
    onSyncRegionSelected: (String) -> Unit,
) {
    val context = LocalContext.current
    val savedConfig = remember { configStore.load() }
    // ``splitBattleTime`` throws ``IllegalArgumentException`` on
    // malformed input. SharedPreferences corruption, a backup/restore
    // from an older format, or a future rename of the persisted shape
    // would otherwise crash the first composition before the user can
    // recover. Fall back to ``defaultBattleTime()`` (one-hour-out
    // round number) so the app always launches with a usable picker.
    val savedSplit = remember(savedConfig) {
        runCatching { SessionTimeline.splitBattleTime(savedConfig.battleTime) }
            .getOrElse { SessionTimeline.splitBattleTime(SessionTimeline.defaultBattleTime()) }
    }

    var hour by remember { mutableStateOf(savedSplit.first) }
    var minute by remember { mutableStateOf(savedSplit.second) }
    var meridiem by remember { mutableStateOf(savedSplit.third) }

    var advancedModeEnabled by remember { mutableStateOf(savedConfig.advancedModeEnabled) }
    val savedOffsets = remember(savedConfig) {
        savedConfig.offsetsMs.take(SessionTimeline.MAX_OFFSETS) +
            List((SessionTimeline.MAX_OFFSETS - savedConfig.offsetsMs.size).coerceAtLeast(0)) { null }
    }
    var offsetOne by remember {
        mutableStateOf(savedOffsets.getOrNull(0)?.toString() ?: "")
    }
    var offsetTwo by remember {
        mutableStateOf(savedOffsets.getOrNull(1)?.toString() ?: "")
    }
    var offsetsInvalid by remember { mutableStateOf(false) }

    fun parseOffsets(): List<Long>? {
        val parsed = mutableListOf<Long>()
        for (raw in listOf(offsetOne, offsetTwo)) {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) continue
            val ms = trimmed.toLongOrNull() ?: return null
            if (ms < -SessionTimeline.OFFSET_MS_LIMIT_MS || ms > SessionTimeline.OFFSET_MS_LIMIT_MS) {
                return null
            }
            parsed.add(ms)
        }
        return parsed
    }

    // Push the *effective* offsets to a running overlay so toggling advanced
    // mode or editing an offset updates the corner readouts live, matching
    // the show-ms toggle. Empty when advanced mode is off; while a field is
    // mid-edit and unparseable we skip publishing so the overlay keeps its
    // last good readout rather than flashing empty.
    fun publishOffsetsLive() {
        val effective = if (!advancedModeEnabled) {
            emptyList()
        } else {
            val parsed = parseOffsets() ?: return
            SessionTimeline.sanitizeOffsets(parsed.map { it as Long? })
        }
        OverlayOffsetsBus.publish(effective)
    }

    // Push the composed battle start to a running overlay so editing the
    // hour / minute / AM-PM picker re-interprets the live timer immediately,
    // matching the offsets and show-ms buses (battle time is per-battle
    // state, so the launch Intent stays the source of truth at start). A
    // picker mid-state that does not compose to a valid time is skipped (no
    // publish) so the overlay keeps its last good timeline.
    fun publishBattleTimeLive() {
        val composed = runCatching {
            SessionTimeline.composeBattleTime(hour, minute, meridiem)
        }.getOrNull() ?: return
        OverlayBattleTimeBus.publish(composed)
    }

    var syncRegion by remember { mutableStateOf(configStore.syncRegion) }
    // Overlay scale slider state (50-300 %, mirroring Windows). Dragging
    // publishes to [OverlayScaleBus] so a running overlay resizes live;
    // the preference persists on release, not per drag frame.
    var overlayScale by remember { mutableStateOf(configStore.overlayScale.toFloat()) }
    // Manual-calibration lead (ms), default 0. Dragging updates
    // `SharedRemoteClock` live; the pref persists on release (mirrors the
    // overlay-scale slider).
    var calibrationMs by remember { mutableStateOf(configStore.calibrationMs) }
    // Overlay frame-rate cap (0 = smooth). Picker selection applies to the
    // shared clock live and persists immediately (a discrete choice, not a
    // drag), mirroring the Windows setup picker.
    var overlayFps by remember { mutableStateOf(configStore.overlayFps) }
    // "Show ms" toggle (default true). Persists immediately and publishes
    // to the bus so a running overlay re-renders + re-centres live.
    var showMs by remember { mutableStateOf(configStore.showMs) }
    var themeMode by remember { mutableStateOf(configStore.themeMode) }
    val systemDark = isSystemInDarkTheme()
    val useDark = when (themeMode) {
        ConfigStore.THEME_DARK -> true
        ConfigStore.THEME_LIGHT -> false
        else -> systemDark
    }

    val currentLocaleTag = AppCompatDelegate.getApplicationLocales()
        .toLanguageTags()
        .ifBlank { configStore.locale }
        .ifBlank { LANGUAGE_OPTIONS.first().tag }

    val status by SharedRemoteClock.status.collectAsStateWithLifecycle(initialValue = SharedRemoteClock.currentStatus())
    // ``nowUtcMs`` is *not* collected at this scope -- collecting the
    // 100 Hz StateFlow here would drive a full-screen recomposition
    // on every centisecond tick (HeaderRow + SubtitleAndPill +
    // InfoCard + BattleTimeCard + StatusBlock + ActionButtons). The
    // clock readout collects locally in ``LiveClockText`` so only
    // that ~10-line ``Text`` invalidates per tick.

    var statusOverride by remember { mutableStateOf<Pair<String, Long>?>(null) }
    LaunchedEffect(statusOverride) {
        val pending = statusOverride ?: return@LaunchedEffect
        val remaining = pending.second - SystemClock.elapsedRealtime()
        if (remaining > 0) delay(remaining)
        statusOverride = null
    }

    var invalidTime by remember { mutableStateOf(false) }

    // Config held while the overlay-permission rationale dialog is up —
    // non-null means the dialog is showing for this pending start.
    var overlayPermissionPrompt by remember { mutableStateOf<TimerConfig?>(null) }

    val resyncStartedLabel = stringResource(R.string.status_resync_started)

    fun currentConfig(): TimerConfig? {
        val parsedOffsets = parseOffsets()
        if (advancedModeEnabled && parsedOffsets == null) {
            offsetsInvalid = true
            return null
        }
        offsetsInvalid = false
        return try {
            val battle = SessionTimeline.composeBattleTime(hour, minute, meridiem)
            invalidTime = false
            TimerConfig(
                battleTime = battle,
                advancedModeEnabled = advancedModeEnabled,
                offsetsMs = parsedOffsets ?: emptyList(),
            )
        } catch (_: IllegalArgumentException) {
            invalidTime = true
            null
        }
    }

    NanahoTimerTheme(useDark = useDark) {
        // Status/navigation-bar icon contrast must follow the in-app theme
        // choice, not just the system night mode -- the bars are transparent
        // (edge-to-edge) so the gradient behind them decides legibility.
        // Keyed to `useDark`: the screen recomposes on every sync-status
        // emission, and re-writing identical insets flags each time is
        // wasted work.
        val view = LocalView.current
        if (!view.isInEditMode) {
            LaunchedEffect(useDark) {
                val window = (view.context as android.app.Activity).window
                val insets = WindowCompat.getInsetsController(window, view)
                insets.isAppearanceLightStatusBars = !useDark
                insets.isAppearanceLightNavigationBars = !useDark
            }
        }
        // Layered gradient instead of a flat surface. Static brush,
        // so no per-frame cost.
        val backgroundBrush = if (useDark) {
            Brush.verticalGradient(
                listOf(Color(0xFF0A0E19), Color(0xFF130D1F)),
            )
        } else {
            Brush.verticalGradient(
                listOf(Color(0xFFEAF2FF), Color(0xFFF6EEFC)),
            )
        }
        // Overlay-permission rationale: explain the system-settings redirect
        // (and that the timer auto-starts on return) before sending a
        // first-run user out of the app cold.
        overlayPermissionPrompt?.let { cfg ->
            AlertDialog(
                onDismissRequest = { overlayPermissionPrompt = null },
                title = { Text(stringResource(R.string.overlay_permission_rationale_title)) },
                text = { Text(stringResource(R.string.overlay_permission_rationale_body)) },
                confirmButton = {
                    TextButton(onClick = {
                        overlayPermissionPrompt = null
                        onStartOverlay(cfg)
                    }) { Text(stringResource(R.string.overlay_permission_rationale_confirm)) }
                },
                dismissButton = {
                    TextButton(onClick = { overlayPermissionPrompt = null }) {
                        Text(stringResource(R.string.overlay_permission_rationale_cancel))
                    }
                },
            )
        }
        Box(modifier = Modifier.fillMaxSize().background(backgroundBrush)) {
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .statusBarsPadding()
                    .navigationBarsPadding()
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 18.dp, vertical = 12.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Column(
                    // Cap the content column so tablets read as a centred
                    // sheet of controls instead of edge-to-edge fields.
                    modifier = Modifier.widthIn(max = 640.dp).fillMaxWidth(),
                    // One spacing rhythm for the whole sheet instead of a
                    // hand-placed Spacer between every card.
                    verticalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                Column {
                    HeaderRow(
                        title = stringResource(R.string.app_title),
                        currentLocaleTag = currentLocaleTag,
                        themeMode = themeMode,
                        onLocaleSelected = onLocaleSelected,
                        onThemeSelected = { mode ->
                            themeMode = mode
                            onThemeSelected(mode)
                        },
                    )
                    Spacer(Modifier.height(8.dp))
                    SubtitleAndPill(
                        subtitle = stringResource(R.string.app_subtitle),
                        status = status,
                        useDark = useDark,
                    )
                }

                InfoCard(
                    title = stringResource(R.string.current_timezone_value, ZoneId.systemDefault().id),
                    body = { LiveClockText() },
                    permissionHint = if (Settings.canDrawOverlays(context))
                        stringResource(R.string.overlay_permission_ready)
                    else
                        stringResource(R.string.overlay_permission_missing),
                )

                BattleTimeCard(
                    hour = hour, onHourChange = { hour = it; publishBattleTimeLive() },
                    minute = minute, onMinuteChange = { minute = it; publishBattleTimeLive() },
                    meridiem = meridiem, onMeridiemChange = { meridiem = it; publishBattleTimeLive() },
                )

                DisplayCard(
                    scalePercent = overlayScale,
                    onScaleChange = { value ->
                        overlayScale = value
                        OverlayScaleBus.publish(value.roundToInt())
                    },
                    onScaleChangeFinished = {
                        configStore.overlayScale = overlayScale.roundToInt()
                    },
                    overlayFps = overlayFps,
                    onFpsSelected = { value ->
                        overlayFps = value
                        // Discrete choice: apply to the shared clock live and
                        // persist immediately (no drag-release deferral).
                        SharedRemoteClock.setOverlayFps(value)
                        configStore.overlayFps = value
                    },
                    showMs = showMs,
                    onShowMsChange = { value ->
                        showMs = value
                        configStore.showMs = value
                        // Live: a running overlay re-renders + re-centres.
                        OverlayShowMsBus.publish(value)
                    },
                )

                AdvancedModeCard(
                    enabled = advancedModeEnabled,
                    onEnabledChange = {
                        advancedModeEnabled = it
                        // Live: a running overlay shows/hides its corner
                        // readouts (and resizes the main timer) immediately.
                        publishOffsetsLive()
                    },
                    offsetOne = offsetOne,
                    onOffsetOneChange = {
                        offsetOne = it
                        offsetsInvalid = false
                        publishOffsetsLive()
                    },
                    offsetTwo = offsetTwo,
                    onOffsetTwoChange = {
                        offsetTwo = it
                        offsetsInvalid = false
                        publishOffsetsLive()
                    },
                    invalid = offsetsInvalid,
                    battleTime = runCatching {
                        SessionTimeline.composeBattleTime(hour, minute, meridiem)
                    }.getOrDefault(SessionTimeline.defaultBattleTime()),
                )

                SyncRegionCard(
                    region = syncRegion,
                    onRegionSelected = { region ->
                        syncRegion = region
                        onSyncRegionSelected(region)
                    },
                )

                StatusBlock(
                    status = status,
                    overrideText = statusOverride?.first,
                    invalidTime = invalidTime,
                )

                ActionButtons(
                    onStart = {
                        currentConfig()?.let { cfg ->
                            if (!Settings.canDrawOverlays(context)) {
                                // Explain the redirect before dumping the
                                // user into system settings cold.
                                overlayPermissionPrompt = cfg
                            } else {
                                onStartOverlay(cfg)
                            }
                        }
                    },
                    onFullscreen = { currentConfig()?.let { onOpenFullscreen(it) } },
                    onStop = onStopOverlay,
                    onResync = {
                        statusOverride = resyncStartedLabel to (SystemClock.elapsedRealtime() + 4_000L)
                        onResync()
                    },
                )

                CalibrationCard(
                    calibrationMs = calibrationMs,
                    onCalibrationChange = { value ->
                        calibrationMs = value
                        // Live: the single shared clock updates immediately,
                        // so a running overlay/fullscreen shifts in real time.
                        SharedRemoteClock.setCalibrationMs(value)
                    },
                    onCalibrationChangeFinished = { configStore.calibrationMs = calibrationMs },
                    onReset = {
                        calibrationMs = 0L
                        SharedRemoteClock.setCalibrationMs(0L)
                        configStore.calibrationMs = 0L
                    },
                )

                Text(
                    text = stringResource(
                        if (TimerTypefaces.bundledFontAvailable(context)) R.string.font_bundled
                        else R.string.font_fallback,
                    ),
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                }
            }
        }
    }
}

@Composable
private fun HeaderRow(
    title: String,
    currentLocaleTag: String,
    themeMode: String,
    onLocaleSelected: (String) -> Unit,
    onThemeSelected: (String) -> Unit,
) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
        Row(modifier = Modifier.weight(1f)) {
            Text(
                text = title,
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.alignByBaseline(),
            )
            Spacer(Modifier.width(6.dp))
            Text(
                text = "v" + BuildConfig.VERSION_NAME,
                style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.alignByBaseline(),
            )
        }
        ThemeToggleButton(themeMode = themeMode, onThemeSelected = onThemeSelected)
        Spacer(Modifier.width(4.dp))
        LanguageMenuButton(currentTag = currentLocaleTag, onLocaleSelected = onLocaleSelected)
    }
}

@Composable
private fun ThemeToggleButton(themeMode: String, onThemeSelected: (String) -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        IconButton(onClick = { expanded = true }) {
            val icon = when (themeMode) {
                ConfigStore.THEME_LIGHT -> Icons.Filled.LightMode
                ConfigStore.THEME_DARK -> Icons.Filled.DarkMode
                else -> Icons.Filled.SettingsBrightness
            }
            Icon(
                imageVector = icon,
                contentDescription = stringResource(R.string.cd_theme),
                tint = MaterialTheme.colorScheme.onSurface,
            )
        }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            ThemeMenuItem(R.string.theme_light, ConfigStore.THEME_LIGHT, themeMode) { onThemeSelected(it); expanded = false }
            ThemeMenuItem(R.string.theme_dark, ConfigStore.THEME_DARK, themeMode) { onThemeSelected(it); expanded = false }
            ThemeMenuItem(R.string.theme_system, ConfigStore.THEME_SYSTEM, themeMode) { onThemeSelected(it); expanded = false }
        }
    }
}

@Composable
private fun ThemeMenuItem(labelRes: Int, value: String, current: String, onPick: (String) -> Unit) {
    DropdownMenuItem(
        text = {
            Text(
                stringResource(labelRes),
                fontWeight = if (value == current) FontWeight.Bold else FontWeight.Normal,
            )
        },
        onClick = { onPick(value) },
    )
}

@Composable
private fun LanguageMenuButton(currentTag: String, onLocaleSelected: (String) -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        IconButton(onClick = { expanded = true }) {
            Icon(
                imageVector = Icons.Filled.Language,
                contentDescription = stringResource(R.string.cd_language),
                tint = MaterialTheme.colorScheme.onSurface,
            )
        }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            // The full LANGUAGE_OPTIONS list is rendered every time; nothing
            // filters by what's "typed". This avoids the AutoCompleteTextView
            // pitfall where picking 繁體中文 would collapse the menu to just
            // the typed Chinese.
            LANGUAGE_OPTIONS.forEach { option ->
                DropdownMenuItem(
                    text = {
                        Text(
                            option.displayName,
                            fontWeight = if (option.tag == currentTag) FontWeight.Bold else FontWeight.Normal,
                        )
                    },
                    onClick = {
                        onLocaleSelected(option.tag)
                        expanded = false
                    },
                )
            }
        }
    }
}

@Composable
private fun SubtitleAndPill(subtitle: String, status: ClockStatus, useDark: Boolean) {
    Row(verticalAlignment = Alignment.Top) {
        Text(
            text = subtitle,
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.weight(1f),
        )
        Spacer(Modifier.width(10.dp))
        SyncPill(status = status, useDark = useDark)
    }
}

@Composable
internal fun SyncPill(status: ClockStatus, useDark: Boolean) {
    val (label, bg, fg) = pillFor(status, useDark)
    val animBg by animateColorAsState(targetValue = bg, label = "pill_bg")
    Box(
        modifier = Modifier
            .background(color = animBg, shape = RoundedCornerShape(10.dp))
            .padding(horizontal = 12.dp, vertical = 6.dp),
    ) {
        Text(label, color = fg, style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.Bold)
    }
}

@Composable
private fun pillFor(status: ClockStatus, useDark: Boolean): Triple<String, Color, Color> {
    val grey = if (useDark) Color(0xFF2D3447) to Color(0xFFC2CCDF) else Color(0xFFEAEEF5) to Color(0xFF3F4B66)
    val green = if (useDark) Color(0xFF1F4A33) to Color(0xFFB7EBC9) else Color(0xFFDFF6E8) to Color(0xFF126B3A)
    val yellow = if (useDark) Color(0xFF4A3A14) to Color(0xFFF5DAA0) else Color(0xFFFFF3D6) to Color(0xFF7A4F12)
    val red = if (useDark) Color(0xFF4A1F1F) to Color(0xFFF0B6B6) else Color(0xFFFDE2E2) to Color(0xFF8A1F1F)
    return when (status.state) {
        "UNSYNCED" -> Triple(stringResource(R.string.status_searching), grey.first, grey.second)
        "HOLDOVER" -> Triple(stringResource(R.string.status_holdover), yellow.first, yellow.second)
        "GREEN" -> Triple(stringResource(R.string.status_locked, status.uncertaintyMs), green.first, green.second)
        "YELLOW" -> Triple(stringResource(R.string.status_syncing_chip, status.uncertaintyMs), yellow.first, yellow.second)
        else -> Triple(stringResource(R.string.status_degraded_chip, status.uncertaintyMs), red.first, red.second)
    }
}

/**
 * Shared chrome for every setup card: softer 18 dp
 * corners, a slightly translucent surface so the background gradient
 * glows through, and the hairline outline kept for structure. One
 * composable so the five cards can never drift apart visually.
 */
@Composable
private fun SetupCard(content: @Composable ColumnScope.() -> Unit) {
    Card(
        colors = CardDefaults.cardColors(
            containerColor = MaterialTheme.colorScheme.surface.copy(alpha = 0.88f),
            // ``contentColor`` MUST be set explicitly. Material3's
            // ``contentColorFor`` only resolves the matching "on" colour
            // when the container is *exactly* a scheme colour; the
            // ``.copy(alpha = 0.88f)`` above breaks that equality, so it
            // falls back to ``LocalContentColor.current`` -- which defaults
            // to ``Color.Black`` because this screen is a Box+gradient, not
            // a Material ``Surface`` that would seed it. Without an
            // explicit ``contentColor`` every card label would render
            // black and vanish in dark mode.
            contentColor = MaterialTheme.colorScheme.onSurface,
        ),
        shape = RoundedCornerShape(18.dp),
        elevation = CardDefaults.cardElevation(defaultElevation = 0.dp),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(modifier = Modifier.padding(16.dp), content = content)
    }
}

/**
 * Shared section-title style for the setup cards. One composable so the
 * card headers (battle time, display, advanced mode, sync region) can
 * never drift apart in size, weight, or colour. ``titleMedium`` reads
 * as a proper section title above the muted ``onSurfaceVariant`` body
 * copy, giving each card a clear three-tier hierarchy (title -> value /
 * accent -> body). Subsections inside a grouped card pass
 * ``MaterialTheme.typography.titleSmall`` -- one tier down, same voice.
 */
@Composable
private fun SectionTitle(
    text: String,
    modifier: Modifier = Modifier,
    style: TextStyle = MaterialTheme.typography.titleMedium,
) {
    Text(
        text = text,
        style = style,
        fontWeight = FontWeight.Bold,
        color = MaterialTheme.colorScheme.onSurface,
        modifier = modifier,
    )
}

/**
 * The setup screen's display group: overlay scale, frame-rate cap, and
 * show-ms in ONE card (mirrors the Windows setup's display card) instead
 * of three stacked single-control cards. Subsections separated by hairline
 * dividers; each control keeps its existing live-update semantics.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DisplayCard(
    scalePercent: Float,
    onScaleChange: (Float) -> Unit,
    onScaleChangeFinished: () -> Unit,
    overlayFps: Int,
    onFpsSelected: (Int) -> Unit,
    showMs: Boolean,
    onShowMsChange: (Boolean) -> Unit,
) {
    SetupCard {
        SectionTitle(text = stringResource(R.string.display_section_title))
        Spacer(Modifier.height(10.dp))

        // Overlay size: dragging resizes a running overlay live (via
        // [OverlayScaleBus]); the value persists when the drag ends.
        Row(verticalAlignment = Alignment.CenterVertically) {
            SectionTitle(
                text = stringResource(R.string.overlay_scale_label),
                modifier = Modifier.weight(1f),
                style = MaterialTheme.typography.titleSmall,
            )
            Text(
                stringResource(R.string.overlay_scale_value, scalePercent.roundToInt()),
                style = MaterialTheme.typography.labelLarge,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.primary,
            )
        }
        Spacer(Modifier.height(4.dp))
        Text(
            stringResource(R.string.overlay_scale_hint),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(6.dp))
        Slider(
            value = scalePercent,
            onValueChange = onScaleChange,
            onValueChangeFinished = onScaleChangeFinished,
            valueRange = OverlayHudView.SCALE_MIN_PERCENT.toFloat()..OverlayHudView.SCALE_MAX_PERCENT.toFloat(),
            // 5 % detents across the 50-300 range -- the same soft-snap
            // feel as the Windows slider without free-floating values.
            steps = (OverlayHudView.SCALE_MAX_PERCENT - OverlayHudView.SCALE_MIN_PERCENT) / 5 - 1,
        )

        Spacer(Modifier.height(10.dp))
        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
        Spacer(Modifier.height(10.dp))

        // Frame-rate cap: ``Smooth`` (0) keeps the 100 Hz tick; a preset
        // throttles the overlay redraw to save power. Applies to the single
        // shared clock immediately on selection.
        FrameRateSection(overlayFps = overlayFps, onFpsSelected = onFpsSelected)

        Spacer(Modifier.height(10.dp))
        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
        Spacer(Modifier.height(10.dp))

        // Show-ms: default ON renders the full MM:SS:CC; OFF drops the
        // centisecond field and the WRAP_CONTENT overlay box re-anchors.
        Row(verticalAlignment = Alignment.CenterVertically) {
            SectionTitle(
                text = stringResource(R.string.show_ms_label),
                modifier = Modifier.weight(1f),
                style = MaterialTheme.typography.titleSmall,
            )
            Switch(checked = showMs, onCheckedChange = onShowMsChange)
        }
        Spacer(Modifier.height(2.dp))
        Text(
            stringResource(R.string.show_ms_hint),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun FrameRateSection(
    overlayFps: Int,
    onFpsSelected: (Int) -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    val smoothLabel = stringResource(R.string.frame_rate_smooth)
    // The label map is locale-static; memoise it so the scale-slider drag
    // (which recomposes the whole DisplayCard per frame) doesn't rebuild
    // the map + format every fps string on each tick. `getString` (not
    // composable `stringResource`) so the build can live inside remember.
    val context = LocalContext.current
    val options = remember { listOf(SessionTimeline.OVERLAY_FPS_SMOOTH) + SessionTimeline.OVERLAY_FPS_PRESETS }
    val labels = remember(smoothLabel, context) {
        options.associateWith { fps ->
            if (fps <= 0) smoothLabel else context.getString(R.string.frame_rate_value, fps)
        }
    }
    SectionTitle(
        text = stringResource(R.string.frame_rate_label),
        style = MaterialTheme.typography.titleSmall,
    )
    Spacer(Modifier.height(4.dp))
    Text(
        stringResource(R.string.frame_rate_hint),
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
    Spacer(Modifier.height(8.dp))
    ExposedDropdownMenuBox(
        expanded = expanded,
        onExpandedChange = { expanded = !expanded },
        modifier = Modifier.fillMaxWidth(),
    ) {
        OutlinedTextField(
            value = labels[overlayFps] ?: smoothLabel,
            onValueChange = {},
            readOnly = true,
            trailingIcon = { ExposedDropdownMenuDefaults.TrailingIcon(expanded = expanded) },
            modifier = Modifier.menuAnchor().fillMaxWidth(),
        )
        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
            modifier = Modifier.heightIn(max = 360.dp),
        ) {
            options.forEach { option ->
                DropdownMenuItem(
                    text = {
                        Text(
                            labels[option] ?: smoothLabel,
                            fontWeight = if (option == overlayFps) FontWeight.Bold else FontWeight.Normal,
                        )
                    },
                    onClick = {
                        onFpsSelected(option)
                        expanded = false
                    },
                )
            }
        }
    }
}


/**
 * Manual-calibration card: a signed millisecond nudge to the *displayed*
 * time, collapsed by default and living near the bottom of the setup
 * screen. Default 0 ("no need to change this") with a one-line note;
 * dragging updates the single shared clock in real time and persists on
 * release. Mirrors the Windows collapsible calibration section.
 */
@Composable
internal fun CalibrationCard(
    calibrationMs: Long,
    onCalibrationChange: (Long) -> Unit,
    onCalibrationChangeFinished: () -> Unit,
    onReset: () -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    SetupCard {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth().clickable { expanded = !expanded },
        ) {
            SectionTitle(
                text = stringResource(R.string.calibration_label),
                modifier = Modifier.weight(1f),
            )
            Text(
                stringResource(
                    R.string.calibration_value,
                    if (calibrationMs > 0) "+$calibrationMs" else calibrationMs.toString(),
                ),
                style = MaterialTheme.typography.labelLarge.copy(fontFeatureSettings = "tnum"),
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.primary,
            )
            Spacer(Modifier.width(8.dp))
            Icon(
                imageVector = if (expanded) Icons.Filled.ExpandLess else Icons.Filled.ExpandMore,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        if (expanded) {
            Spacer(Modifier.height(6.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Slider(
                    value = calibrationMs.toFloat(),
                    onValueChange = { onCalibrationChange(it.roundToInt().toLong()) },
                    onValueChangeFinished = onCalibrationChangeFinished,
                    valueRange = -SessionTimeline.CALIBRATION_MS_LIMIT_MS.toFloat()..
                        SessionTimeline.CALIBRATION_MS_LIMIT_MS.toFloat(),
                    // 5 ms detents across the +/- 1 s range, matching the
                    // CALIBRATION_STEP_MS contract.
                    steps = (SessionTimeline.CALIBRATION_MS_LIMIT_MS * 2L /
                        SessionTimeline.CALIBRATION_STEP_MS).toInt() - 1,
                    modifier = Modifier.weight(1f),
                )
                Spacer(Modifier.width(8.dp))
                TextButton(onClick = onReset, enabled = calibrationMs != 0L) {
                    Text(stringResource(R.string.calibration_reset))
                }
            }
            Text(
                stringResource(R.string.calibration_hint),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Text(
                stringResource(R.string.calibration_sync_hint),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun InfoCard(title: String, body: @Composable () -> Unit, permissionHint: String) {
    SetupCard {
        // Kept at ``bodyMedium`` (not the larger ``SectionTitle`` the four
        // control cards use) on purpose: this is the status/info card and
        // its title is the dynamic timezone string, so a compact label
        // reads better and won't wrap on narrow screens. ``onSurface`` is
        // set explicitly so the colour is load-bearing here rather than
        // relying solely on ``SetupCard``'s ``contentColor``.
        Text(
            title,
            style = MaterialTheme.typography.bodyMedium,
            fontWeight = FontWeight.SemiBold,
            color = MaterialTheme.colorScheme.onSurface,
        )
        Spacer(Modifier.height(4.dp))
        body()
        Spacer(Modifier.height(8.dp))
        HorizontalDivider(color = MaterialTheme.colorScheme.outline)
        Spacer(Modifier.height(8.dp))
        Text(permissionHint, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/// Live UTC-derived local clock readout. Collects ``nowUtcMs`` at this
/// leaf scope so the 100 Hz StateFlow only invalidates this single
/// ``Text`` instead of the whole setup screen.
@Composable
private fun LiveClockText() {
    val nowUtcMs by SharedRemoteClock.nowUtcMs.collectAsStateWithLifecycle(
        initialValue = System.currentTimeMillis(),
    )
    Text(
        formatLocalClock(nowUtcMs),
        style = MaterialTheme.typography.bodyMedium.copy(fontFeatureSettings = "tnum"),
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
}

/// Live offset readout preview for the setup screen. Shows the two-digit
/// "SS" string that the overlay/fullscreen will display for this offset,
/// updating in real time. Mirrors the Windows ``OffsetFieldPreview``
/// component (``ui/src/app/SetupWindow.tsx``) but without the "Preview"
/// label -- on mobile the number alone sits next to the field label to
/// save horizontal space.
///
/// Leaf composable: collects ``SharedRemoteClock.nowUtcMs`` here so the
/// 100 Hz tick only invalidates this ``Text``, not the entire setup
/// screen. Same pattern as ``LiveClockText``.
@Composable
private fun OffsetPreviewText(offsetText: String, battleTime: String) {
    val offsetMs = offsetText.trim().toLongOrNull() ?: return
    val timeline = remember(battleTime) {
        runCatching { SessionTimeline(battleTime = battleTime, zoneId = ZoneId.systemDefault()) }
            .getOrNull()
    } ?: return
    // Unlike [LiveClockText] (a centisecond readout that genuinely changes
    // 100x/s), this preview shows only the two-digit "SS" field, which
    // changes once a second. Collecting the raw 100 Hz `nowUtcMs` here
    // would recompose this Text ~100x/s to redraw an identical string ~99
    // times. Map the flow to the *displayed* string and
    // `distinctUntilChanged` so the leaf only recomposes when "SS"
    // actually ticks over (~1x/s) -- the SS transition is offset-shifted
    // off the wall-clock second, so a plain now-truncation would misalign;
    // keying on the formatted value is exact. Matters because the
    // advanced-mode setup screen is foreground during the cold-start sync
    // bursts this work would otherwise compete with.
    val previewFlow = remember(battleTime, offsetMs) {
        SharedRemoteClock.nowUtcMs
            .map { timeline.formatOffsetSeconds(it, offsetMs) }
            .distinctUntilChanged()
    }
    val previewText by previewFlow.collectAsStateWithLifecycle(
        initialValue = timeline.formatOffsetSeconds(
            SharedRemoteClock.currentNowUtcMs(), offsetMs,
        ),
    )
    Text(
        previewText,
        style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
        color = MaterialTheme.colorScheme.primary,
    )
}

@Composable
internal fun BattleTimeCard(
    hour: String, onHourChange: (String) -> Unit,
    minute: String, onMinuteChange: (String) -> Unit,
    meridiem: String, onMeridiemChange: (String) -> Unit,
) {
    SetupCard {
        SectionTitle(text = stringResource(R.string.battle_time_label))
        Spacer(Modifier.height(4.dp))
        Text(
            stringResource(R.string.battle_time_hint),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(10.dp))
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            ValueDropdown(
                label = stringResource(R.string.battle_hour_label),
                value = hour, options = SessionTimeline.hourOptions(),
                onValueChange = onHourChange, modifier = Modifier.weight(1f),
            )
            ValueDropdown(
                label = stringResource(R.string.battle_minute_label),
                value = minute, options = SessionTimeline.minuteOptions(),
                onValueChange = onMinuteChange, modifier = Modifier.weight(1f),
            )
            ValueDropdown(
                label = stringResource(R.string.battle_meridiem_label),
                value = meridiem, options = SessionTimeline.meridiemOptions(),
                onValueChange = onMeridiemChange, modifier = Modifier.weight(1f),
            )
        }
    }
}

@Composable
private fun AdvancedModeCard(
    enabled: Boolean,
    onEnabledChange: (Boolean) -> Unit,
    offsetOne: String,
    onOffsetOneChange: (String) -> Unit,
    offsetTwo: String,
    onOffsetTwoChange: (String) -> Unit,
    invalid: Boolean,
    battleTime: String,
) {
    SetupCard {
        Row(verticalAlignment = Alignment.CenterVertically) {
            SectionTitle(
                text = stringResource(R.string.advanced_mode),
                modifier = Modifier.weight(1f),
            )
            Switch(checked = enabled, onCheckedChange = onEnabledChange)
        }
        Spacer(Modifier.height(6.dp))
        Text(
            stringResource(R.string.advanced_mode_hint),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        if (enabled) {
            Spacer(Modifier.height(10.dp))
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OffsetFieldWithPreview(
                    offsetText = offsetOne,
                    onOffsetTextChange = onOffsetOneChange,
                    label = stringResource(R.string.offset_one_label),
                    placeholder = stringResource(R.string.offset_placeholder),
                    battleTime = battleTime,
                    imeAction = ImeAction.Next,
                    modifier = Modifier.weight(1f),
                )
                OffsetFieldWithPreview(
                    offsetText = offsetTwo,
                    onOffsetTextChange = onOffsetTwoChange,
                    label = stringResource(R.string.offset_two_label),
                    placeholder = stringResource(R.string.offset_placeholder),
                    battleTime = battleTime,
                    imeAction = ImeAction.Done,
                    modifier = Modifier.weight(1f),
                )
            }
            if (invalid) {
                Spacer(Modifier.height(6.dp))
                Text(
                    stringResource(R.string.offset_invalid),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.error,
                )
            }
        }
    }
}

/// Offset input field with a live two-digit "SS" preview as the field
/// suffix. The preview is a leaf composable (``OffsetPreviewText``) so
/// the 100 Hz clock tick only invalidates the preview ``Text``, not the
/// ``OutlinedTextField`` or the rest of the setup screen. The suffix
/// slot keeps the preview at value size next to the number it previews
/// without crowding the floating label on narrow widths.
@Composable
private fun OffsetFieldWithPreview(
    offsetText: String,
    onOffsetTextChange: (String) -> Unit,
    label: String,
    placeholder: String,
    battleTime: String,
    imeAction: ImeAction = ImeAction.Done,
    modifier: Modifier = Modifier,
) {
    // Per-field validity, live while typing — Material's isError border ties
    // the red state to the field that caused it instead of only a shared
    // error line appearing far below on the Start attempt.
    val fieldInvalid = offsetText.trim().let { trimmed ->
        if (trimmed.isEmpty()) {
            false
        } else {
            val ms = trimmed.toLongOrNull()
            ms == null ||
                ms < -SessionTimeline.OFFSET_MS_LIMIT_MS ||
                ms > SessionTimeline.OFFSET_MS_LIMIT_MS
        }
    }
    val focusManager = LocalFocusManager.current
    OutlinedTextField(
        value = offsetText,
        onValueChange = onOffsetTextChange,
        label = { Text(label, style = MaterialTheme.typography.labelSmall) },
        suffix = { OffsetPreviewText(offsetText = offsetText, battleTime = battleTime) },
        placeholder = { Text(placeholder) },
        singleLine = true,
        isError = fieldInvalid,
        // Offsets are SIGNED (±1 h). Compose has no KeyboardType for
        // TYPE_NUMBER_FLAG_SIGNED and the plain Number pad hides the minus
        // key on some IMEs, which would make negative offsets untypeable --
        // keep the default keyboard, mirroring iOS's .numbersAndPunctuation.
        // Next hops to the sibling offset field; Done dismisses the IME.
        keyboardOptions = KeyboardOptions(imeAction = imeAction),
        keyboardActions = KeyboardActions(
            onNext = { focusManager.moveFocus(FocusDirection.Next) },
            onDone = { focusManager.clearFocus() },
        ),
        modifier = modifier,
    )
}

/**
 * Manual NTP sync-region override. Mirrors the Windows setup screen's
 * Region control and the Apple ``SyncRegionField``: ``Auto`` shows what
 * timezone detection chose (e.g. "Auto (Hong Kong)"); any other choice
 * forces the pool and fires an immediate re-sync. The override governs
 * the NTP pool only -- timer math keeps using the real OS timezone.
 */
@Composable
private fun SyncRegionCard(
    region: String,
    onRegionSelected: (String) -> Unit,
) {
    SetupCard {
        SectionTitle(text = stringResource(R.string.region_label))
        Spacer(Modifier.height(4.dp))
        Text(
            stringResource(R.string.region_hint),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(10.dp))
        RegionDropdown(value = region, onValueChange = onRegionSelected)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun RegionDropdown(value: String, onValueChange: (String) -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    ExposedDropdownMenuBox(
        expanded = expanded,
        onExpandedChange = { expanded = !expanded },
        modifier = Modifier.fillMaxWidth(),
    ) {
        // ``readOnly = true`` -- same no-filter contract as ValueDropdown.
        OutlinedTextField(
            value = regionDisplayName(value),
            onValueChange = {},
            readOnly = true,
            trailingIcon = { ExposedDropdownMenuDefaults.TrailingIcon(expanded = expanded) },
            modifier = Modifier.menuAnchor().fillMaxWidth(),
        )
        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
            modifier = Modifier.heightIn(max = 360.dp),
        ) {
            SyncRegion.VALUES.forEach { option ->
                DropdownMenuItem(
                    text = {
                        Text(
                            regionDisplayName(option),
                            fontWeight = if (option == value) FontWeight.Bold else FontWeight.Normal,
                        )
                    },
                    onClick = {
                        onValueChange(option)
                        expanded = false
                    },
                )
            }
        }
    }
}

@Composable
private fun regionDisplayName(region: String): String {
    if (region == SyncRegion.DETECT) {
        val detected = SyncRegion.detectedRegion(ZoneId.systemDefault().id)
        return if (detected != null) {
            stringResource(R.string.region_auto_detected, stringResource(regionNameRes(detected)))
        } else {
            stringResource(R.string.region_auto)
        }
    }
    return stringResource(regionNameRes(region))
}

private fun regionNameRes(region: String): Int = when (region) {
    "cn" -> R.string.region_cn
    "hk" -> R.string.region_hk
    "mo" -> R.string.region_mo
    "jp" -> R.string.region_jp
    "tw" -> R.string.region_tw
    "my" -> R.string.region_my
    "au" -> R.string.region_au
    "us" -> R.string.region_us
    SyncRegion.GLOBAL -> R.string.region_global
    else -> R.string.region_auto
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ValueDropdown(
    label: String,
    value: String,
    options: List<String>,
    onValueChange: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    var expanded by remember { mutableStateOf(false) }
    ExposedDropdownMenuBox(
        expanded = expanded,
        onExpandedChange = { expanded = !expanded },
        modifier = modifier,
    ) {
        // ``readOnly = true`` keeps the keyboard from appearing AND prevents
        // the AutoComplete adapter from filtering -- picking a CJK option no
        // longer collapses the list to a single match.
        OutlinedTextField(
            value = value,
            onValueChange = {},
            readOnly = true,
            label = { Text(label, style = MaterialTheme.typography.labelSmall) },
            trailingIcon = { ExposedDropdownMenuDefaults.TrailingIcon(expanded = expanded) },
            modifier = Modifier.menuAnchor().fillMaxWidth(),
        )
        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
            modifier = Modifier.heightIn(max = 360.dp),
        ) {
            options.forEach { option ->
                DropdownMenuItem(
                    text = { Text(option) },
                    onClick = {
                        onValueChange(option)
                        expanded = false
                    },
                )
            }
        }
    }
}

@Composable
private fun StatusBlock(status: ClockStatus, overrideText: String?, invalidTime: Boolean) {
    val text = when {
        invalidTime -> stringResource(R.string.status_invalid_time)
        overrideText != null -> overrideText
        status.state == "UNSYNCED" -> stringResource(R.string.status_sync_retry)
        // HOLDOVER means the last sync is older than the freshness
        // window (60s) -- uncertainty may still read low because it
        // reflects the *last* good measurement, but the wording must
        // match what the chip says ("HOLDOVER", not "Locked"). Without
        // this dedicated branch the body would fall through to
        // ``status_sync_locked`` whenever ``uncertaintyMs <= 10`` and
        // contradict the chip.
        status.state == "HOLDOVER" -> stringResource(R.string.status_holdover_body)
        status.uncertaintyMs <= 10.0 -> stringResource(R.string.status_sync_locked, status.uncertaintyMs)
        status.uncertaintyMs <= 25.0 -> stringResource(R.string.status_sync_ok, status.uncertaintyMs)
        else -> stringResource(R.string.status_sync_tightening, status.uncertaintyMs)
    }
    Text(
        text = text,
        style = MaterialTheme.typography.bodyMedium,
        // An invalid battle time is an error the user must act on --
        // rendered in the error role so it cannot be mistaken for the
        // routine muted sync copy.
        color = if (invalidTime) MaterialTheme.colorScheme.error
        else MaterialTheme.colorScheme.onSurfaceVariant,
    )
}

@Composable
internal fun ActionButtons(
    onStart: () -> Unit,
    onFullscreen: () -> Unit,
    onStop: () -> Unit,
    onResync: () -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
        Button(
            onClick = onStart,
            modifier = Modifier.fillMaxWidth().height(52.dp),
            shape = RoundedCornerShape(15.dp),
        ) {
            Text(stringResource(R.string.start_overlay), fontWeight = FontWeight.Bold)
        }
        OutlinedButton(
            onClick = onFullscreen,
            modifier = Modifier.fillMaxWidth().height(52.dp),
            shape = RoundedCornerShape(15.dp),
        ) {
            Text(stringResource(R.string.open_fullscreen_timer))
        }
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            // Stop ends the live overlay mid-battle -- tint it with the error
            // role so it no longer reads as interchangeable with Re-sync.
            TextButton(
                onClick = onStop,
                colors = ButtonDefaults.textButtonColors(
                    contentColor = MaterialTheme.colorScheme.error,
                ),
                modifier = Modifier.weight(1f),
            ) {
                Text(stringResource(R.string.stop_overlay))
            }
            TextButton(onClick = onResync, modifier = Modifier.weight(1f)) {
                Text(stringResource(R.string.resync_now))
            }
        }
    }
}

private fun formatLocalClock(nowUtcMs: Long): String {
    val localNow = Instant.ofEpochMilli(nowUtcMs).atZone(ZoneId.systemDefault())
    return "%04d-%02d-%02d %02d:%02d:%02d.%02d".format(
        localNow.year, localNow.monthValue, localNow.dayOfMonth,
        localNow.hour, localNow.minute, localNow.second,
        localNow.nano / 10_000_000,
    )
}
