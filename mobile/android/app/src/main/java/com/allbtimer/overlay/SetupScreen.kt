package com.allbtimer.overlay

import androidx.compose.animation.core.FiniteAnimationSpec
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.indication
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.windowInsetsTopHeight
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Fullscreen
import androidx.compose.material.icons.filled.GraphicEq
import androidx.compose.material.icons.filled.Language
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.LockOpen
import androidx.compose.material.icons.filled.Palette
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Public
import androidx.compose.material.icons.filled.QueryBuilder
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.SportsEsports
import androidx.compose.material.icons.filled.Stop
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusTarget
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.repeatOnLifecycle
import com.allbtimer.overlay.Customization.Rhythm as Rh
import com.allbtimer.overlay.mascot.MascotLayer
import com.allbtimer.overlay.mascot.MascotSpeech
import com.allbtimer.overlay.mascot.mascotTouches
import com.allbtimer.overlay.wizard.BindRune
import com.allbtimer.overlay.wizard.WORD_JOINER
import com.allbtimer.overlay.wizard.Wizard
import com.allbtimer.overlay.wizard.WizardActions
import com.allbtimer.overlay.wizard.WizardEnv
import java.time.Instant
import java.time.ZoneId
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.distinctUntilChangedBy
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

/** A language of the header picker: tag and endonym (drawn in its own face). */
data class LanguageOption(val tag: String, val displayName: String)

val LANGUAGE_OPTIONS = listOf(
    LanguageOption("en", "English"),
    LanguageOption("zh-Hant", "繁體中文"),
    LanguageOption("zh-Hans", "简体中文"),
    LanguageOption("ja", "日本語"),
)

/** What the setup screen asks its Activity to do. */
@Immutable
class SetupActions(
    val onStartOverlay: (TimerConfig) -> Unit = {},
    val onStopOverlay: () -> Unit = {},
    val onOpenFullscreen: (TimerConfig) -> Unit = {},
    val onOpenPractice: () -> Unit = {},
    val onLocale: (String) -> Unit = {},
    /** Applies a theme (night mode); the screen has already crossfaded. */
    val onTheme: (String) -> Unit = {},
    /** A snapshot of the window for the theme crossfade (null: switch at once). */
    val snapshot: ((ImageBitmap?) -> Unit) -> Unit = { it(null) },
)

/**
 * A fixed clock, sync status and overlay state keep snapshots deterministic.
 * The live screen supplies none of these overrides.
 */
@Immutable
class SetupEnv(
    val fixedNowMs: Long? = null,
    val status: ClockStatus? = null,
    val overlayActive: Boolean? = null,
    val canDrawOverlays: Boolean? = null,
    val zone: ZoneId? = null,
    val motionScale: Float? = null,
    /** Single-root captures lay out the requested editors inline. The app opens sheets. */
    val openLook: Boolean = false,
    /** Rhythm aids card: 0 closed, -1 open, an aid bit = open with that aid's controls. */
    val openRhythm: Int = 0,
    /** Optional version override for the header. */
    val version: String? = null,
    /** Whether to show Nanaho when her assets are bundled. */
    val mascot: Boolean = true,
    /** Supply a stage or let the app create one. */
    val mascotStage: com.allbtimer.overlay.mascot.MascotStageState? = null,
    /** Optional display override for the position card. */
    val positionScreen: PlacementScreen? = null,
    val openOffsets: Boolean = false,
    val openCalibration: Boolean = false,
)

/** The mounted mascot stage, for the slots inside the page (null: none). */
private val LocalMascotStage = androidx.compose.runtime.staticCompositionLocalOf<com.allbtimer.overlay.mascot.MascotStageState?> { null }

private enum class Editor(val title: Int, val hasPreview: Boolean = false) {
    LOOK(R.string.look_label, hasPreview = true),
    POSITION(R.string.position_title),
    RHYTHM(R.string.rhythm_title, hasPreview = true),
    OFFSETS(R.string.advanced_mode, hasPreview = true),
    REGION(R.string.region_label),
    CALIBRATION(R.string.calibration_label),
}

/**
 * One scroll for everyday settings. Detailed editors share the same state
 * and live buses with the page, wizard and floating timer.
 *
 * Every colour comes from one [SetupColors] value, so a theme switch
 * repaints every element in the same frame; the switch itself crossfades
 * from a window snapshot (220 ms, skipped with animations off). Live text
 * (the synced clock, offset readouts, the preview) runs in leaves on the
 * setup live rate ([setupClockSource]); nothing at this scope reads the clock.
 */
@Composable
fun SetupScreen(
    state: SetupState,
    localeTag: String,
    actions: SetupActions,
    env: SetupEnv = SetupEnv(),
    systemDark: Boolean = androidx.compose.foundation.isSystemInDarkTheme(),
) {
    val dark = when (state.themeMode) {
        ConfigStore.THEME_DARK -> true
        ConfigStore.THEME_LIGHT -> false
        else -> systemDark
    }
    val motion = env.motionScale?.let { remember(it) { SetupMotion(it) } } ?: rememberSystemMotion()

    // Theme crossfade: the old frame (a window snapshot) fades out over the
    // new one; the new colours are already in place underneath.
    var veil by remember { mutableStateOf<ImageBitmap?>(null) }
    val switchTheme: (String) -> Unit = switch@{ mode ->
        if (mode == state.themeMode) return@switch
        if (motion.reduced) {
            state.setTheme(mode)
            actions.onTheme(mode)
        } else {
            actions.snapshot { bmp ->
                veil = bmp
                state.setTheme(mode)
                actions.onTheme(mode)
            }
        }
    }

    val mascot = if (env.mascot) env.mascotStage ?: com.allbtimer.overlay.mascot.rememberMascotStage() else null
    if (mascot != null) {
        DisposableEffect(mascot, state) {
            state.onUse = { if (state.wizard == null) mascot.use(it) }
            mascot.settings = state::settings
            onDispose {
                state.onUse = {}
                mascot.settings = null
            }
        }
    }
    SetupTheme(if (dark) SetupDark else SetupLight, localeTag, motion) {
        val c = LocalSetupColors.current
        val editZones = remember { EditZones() }
        val cover = remember { PageCover() }
        val focusManager = androidx.compose.ui.platform.LocalFocusManager.current
        Box(
            Modifier
                .fillMaxSize()
                .watchKeys()
                .endEditingOnTapOutside(editZones, focusManager)
                .background(
                    Brush.verticalGradient(
                        0f to c.bgSky,
                        0.45f to c.bg,
                        1f to c.bgBlush,
                    ),
                ),
        ) {
            androidx.compose.runtime.CompositionLocalProvider(LocalMascotStage provides mascot, LocalEditZones provides editZones, LocalPageCover provides cover) {
                SetupBody(state, localeTag, actions, env, switchTheme)
            }
            veil?.let { bmp ->
                val veilAlpha = rememberThemeAlpha(bmp, motion) { veil = null }
                Image(
                    bmp,
                    contentDescription = null,
                    contentScale = ContentScale.FillBounds,
                    modifier = Modifier.fillMaxSize().graphicsLayer { alpha = veilAlpha.value },
                )
            }
        }
    }
}

/** The first draw can precede the effect. Each snapshot must start opaque,
 * including a second switch arriving during the previous fade. */
@Composable
internal fun rememberThemeAlpha(frame: ImageBitmap, motion: SetupMotion, onEnd: () -> Unit): State<Float> {
    val opacity = remember(frame) { androidx.compose.animation.core.Animatable(1f) }
    LaunchedEffect(frame) {
        opacity.animateTo(0f, motion.spec(SetupMotion.THEME_MS, SetupMotion.EaseStd))
        onEnd()
    }
    return opacity.asState()
}

@Composable
private fun SetupBody(
    state: SetupState,
    localeTag: String,
    actions: SetupActions,
    env: SetupEnv,
    switchTheme: (String) -> Unit,
) {
    val c = LocalSetupColors.current
    val zone = env.zone ?: rememberSystemZone()
    val overlayActive = env.overlayActive ?: OverlayActiveBus.active.collectAsStateWithLifecycle().value
    val clock = setupClockFlow(env, overlayActive)
    // Read only by the chip and the status body (a lambda), so a sync round
    // recomposes those two leaves, not the whole screen.
    val statusState = if (env.status != null) rememberUpdatedState(env.status) else rememberChipStatus()
    val status = { statusState.value }
    val canDraw = env.canDrawOverlays ?: rememberCanDrawOverlays()

    // A change made on the overlay side (the notification's lock action, a drag).
    // Only edits made after the screen opened: the store already holds the
    // state at launch, and the bus keeps the last edit of the process.
    LaunchedEffect(state) {
        OverlayPositionBus.locked.drop(1).collect { if (it != null) state.adoptLocked(it) }
    }
    LaunchedEffect(state) {
        OverlayPositionBus.positionGeneration.drop(1).collect { state.reloadPositions() }
    }
    LaunchedEffect(state) {
        OverlayScaleBus.scalePercent.drop(1).collect { if (it != null) state.adoptScale(it) }
    }

    // The clock's own, so a rotation keeps the request and its answer.
    val resync = if (env.status != null) Resync.NONE else SharedRemoteClock.resync.collectAsStateWithLifecycle().value

    var editor by rememberSaveable { mutableStateOf<Editor?>(null) }
    // Only that it is asked: the config is read again on confirm, so a rotation or an edit
    // behind the prompt never starts a stale one.
    var permissionPrompt by rememberSaveable { mutableStateOf(false) }
    var invalidTime by remember { mutableStateOf(false) }

    val focusManager = androidx.compose.ui.platform.LocalFocusManager.current
    fun launch(start: (TimerConfig) -> Unit) {
        // Settle a partially typed battle time before reading the launch config.
        focusManager.clearFocus()
        if (!state.offsetsSettled()) {
            editor = Editor.OFFSETS
            return
        }
        val cfg = state.launchConfig()
        invalidTime = state.battleTime == null
        if (cfg != null) start(cfg)
    }

    val cover = LocalPageCover.current
    if (permissionPrompt) {
        CoversPage()
        AlertDialog(
            onDismissRequest = { permissionPrompt = false },
            modifier = Modifier.watchKeys(),
            containerColor = LocalSetupColors.current.surf,
            title = {
                WindowBars()
                Text(stringResource(R.string.overlay_permission_rationale_title))
            },
            text = { Text(stringResource(R.string.overlay_permission_rationale_body)) },
            confirmButton = {
                ActionButton({ permissionPrompt = false; launch(actions.onStartOverlay) }, ButtonKind.PRIMARY, minHeight = 48.dp) {
                    Text(stringResource(R.string.overlay_permission_rationale_confirm))
                }
            },
            dismissButton = {
                ActionButton({ permissionPrompt = false }, ButtonKind.TEXT, minHeight = 48.dp) { Text(stringResource(R.string.overlay_permission_rationale_cancel)) }
            },
        )
    }

    val startOverlay = { launch { cfg -> if (!canDraw) permissionPrompt = true else actions.onStartOverlay(cfg) } }
    // Kept across the wizard, so the screen comes back where it was left.
    val scroll = rememberScrollState()
    val wizard = state.wizard
    if (wizard != null) {
        Wizard(
            state, wizard, localeTag,
            WizardEnv(clock, zone, status, overlayActive, env.fixedNowMs, env.mascot),
            WizardActions(
                onLocale = actions.onLocale,
                onTheme = switchTheme,
                onStart = { state.closeWizard(); startOverlay() },
                onFullscreen = { state.closeWizard(); launch(actions.onOpenFullscreen) },
            ),
        )
        return
    }

    var surface by rememberSaveable { mutableIntStateOf(Customization.SURFACE_OVERLAY) }
    var dragging by remember { mutableStateOf(false) }
    val keep = rememberScrollKeep(scroll)
    val open: (Editor) -> Unit = { focusManager.clearFocus(); editor = it }
    val regions = regionNames(zone)
    // Only the foreground preview needs frames while a sheet is covering the page.
    val previewClock = if (editor?.hasPreview == true) remember { emptyFlow<Long>() } else clock
    // Enter starts, Escape stops (SetupShortcuts.kt), only with no control of the page focused.
    // The page is a focus target of its own: with a hardware keyboard Compose gives the window's
    // first focus to the first target, which is then the page (the web's body), not the first
    // control; Tab moves on into the controls.
    val controlFocused = remember { booleanArrayOf(false) }
    val shortcutActive by rememberUpdatedState(overlayActive)
    val shortcutStart by rememberUpdatedState(startOverlay)
    val shortcutStop by rememberUpdatedState(actions.onStopOverlay)
    DisposableEffect(state) {
        state.onShortcutKey = { e ->
            if (cover.open) false
            else when (setupShortcut(e.keyCode, e.metaState, e.repeatCount, shortcutActive, controlFocused[0])) {
                SetupShortcut.START -> { shortcutStart(); true }
                SetupShortcut.STOP -> { shortcutStop(); true }
                SetupShortcut.KEEP -> true
                null -> false
            }
        }
        onDispose { state.onShortcutKey = null }
    }
    val mascotStage = LocalMascotStage.current
    BoxWithConstraints(Modifier.fillMaxSize().onFocusChanged { controlFocused[0] = it.hasFocus && !it.isFocused }.focusTarget()) {
        val wide = maxWidth >= 600.dp
        val pagePad = if (wide) SetupColumns.PAD.dp else 16.dp
        val controlsWidth = Modifier.widthIn(max = SetupColumns.CONTROLS_MAX.dp).fillMaxWidth()
        // Two columns from 960 dp inside the bars and cutouts (no IME: it only changes the bottom).
        val bars = WindowInsets.systemBars.union(WindowInsets.displayCutout)
        val density = LocalDensity.current
        val dir = androidx.compose.ui.platform.LocalLayoutDirection.current
        val sides = with(density) { (bars.getLeft(this, dir) + bars.getRight(this, dir)).toDp() }
        val columns = SetupColumns.of((maxWidth - sides).value.toDouble())
        keep.layout(columns != null)
        // The dock grows with its text; one pixel is the rounding of its parts.
        var dockHeight by remember { mutableIntStateOf(0) }
        val dockRoom = with(density) { (dockHeight - 1).toDp() }.coerceAtLeast(DOCK_HEIGHT) + 24.dp
        // Only the scrolling page sees silhouette presses. Her speech controls and
        // the dock are siblings above it, outside the filter's initial pointer pass.
        val page = if (mascotStage != null) Modifier.mascotTouches(mascotStage) else Modifier
        PreviewScroll(
            scroll, wide,
            modifier = Modifier.fillMaxSize().then(page).imePadding(),
            padding = Modifier.windowInsetsPadding(WindowInsets.safeDrawing)
                .padding(horizontal = pagePad, vertical = 16.dp),
            keep = keep,
        ) {
            // Her TalkBack node: the page's lowest node (see MascotA11yNode).
            mascotStage?.let { com.allbtimer.overlay.mascot.MascotA11yNode(it, scroll) }
            SideColumns(
                columns, scroll,
                controls = {
                    SectionColumn(keep, 14.dp, controlsWidth) {
                        Header(localeTag, state.themeMode, wide, env.version ?: BuildConfig.VERSION_NAME, actions.onLocale, switchTheme, Modifier.onSizeChanged { mascotStage?.headerH = it.height })
                        ClockCard(zone, clock, status, resync, invalidTime, state::resync)
                        BattleCard(state)
                        DisplayCard(state, previewClock, env, surface, { surface = it }, dragging, { dragging = it }, columns == null, open)
                        PracticeCard(actions.onOpenPractice)
                        if (env.openOffsets) AdvancedCard(state, clock, zone, wide)
                        ToolsCard(state, env, regions, open)
                        if (!canDraw) Hint(stringResource(R.string.overlay_permission_missing), Modifier.padding(horizontal = 4.dp))
                        Hint(stringResource(R.string.subtitle), Modifier.padding(horizontal = 4.dp))
                        MascotSlot()
                        Spacer(Modifier.height(dockRoom))
                    }
                },
                // The one preview: here instead of in the display card, never both.
                side = { PreviewContent(state, previewClock, env.fixedNowMs, surface, dragging) },
            )
        }
        // Fade only the scrolling content, keeping her shoes clear in both stances.
        Box(
            Modifier.align(Alignment.BottomCenter).fillMaxWidth()
                .navigationBarsPadding().height(dockRoom + 12.dp)
                .background(Brush.verticalGradient(listOf(Color.Transparent, c.bg.copy(alpha = 0.88f)))),
        )
        if (mascotStage != null) MascotLayer(mascotStage, localeTag, overlayActive, state.battleTime, dockRoom, zone)
        // Use the page's exact column measurement, including pixel rounding. Leave
        // the side column empty and stay behind the IME to preserve scrolling room.
        Box(
            Modifier.align(Alignment.BottomCenter).fillMaxWidth()
                .windowInsetsPadding(bars.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom))
                .padding(horizontal = pagePad).padding(bottom = 12.dp),
            contentAlignment = Alignment.BottomCenter,
        ) {
            SideColumns(columns, scroll, controls = {
                StartDock(
                    overlayActive,
                    wide = wide,
                    onStartStop = { if (overlayActive) actions.onStopOverlay() else startOverlay() },
                    onFullscreen = { launch(actions.onOpenFullscreen) },
                    modifier = controlsWidth.onPlaced {
                        mascotStage?.dockBox = it.boundsInRoot()
                        dockHeight = it.size.height
                    },
                )
            }, side = {})
        }
        if (mascotStage != null) MascotSpeech(mascotStage)
        // Content scrolls under the transparent status bar (edge-to-edge): an
        // opaque scrim in the page's top colour keeps the clock and icons
        // readable; a see-through one let a scrolled title show under the clock.
        Box(
            Modifier
                .fillMaxWidth()
                .windowInsetsTopHeight(WindowInsets.statusBars)
                .background(c.bgSky),
        )
    }
    if (mascotStage != null) {
        // Told as a window opens or closes, and as either setting changes.
        DisposableEffect(cover, mascotStage, state.advanced, state.showMs) {
            cover.onChange = { mascotStage.setSheet(cover.open, state.advanced, state.showMs) }
            cover.onChange()
            onDispose { cover.onChange = {} }
        }
    }
    editor?.let { selected ->
        SetupEditorSheet(
            title = {
                Text(
                    stringResource(selected.title), style = MaterialTheme.typography.titleLarge,
                    modifier = Modifier.semantics { heading() },
                )
            },
            canClose = { selected != Editor.OFFSETS || state.offsetsSettled() },
            onClose = {
                if (selected == Editor.OFFSETS) state.finishOffsetEditing()
                editor = null
            },
            preview = if (selected.hasPreview) {
                {
                    // Read focus in the dialog window. The covered page has already lost focus.
                    PreviewContent(state, setupClockFlow(env, overlayActive), env.fixedNowMs, surface, false, compact = true)
                }
            } else null,
        ) {
            when (selected) {
                Editor.LOOK -> LookEditor(surface, { surface = it }, { state.look(surface) }, { next, commit ->
                    state.setLook(surface, next, commit)
                }, locked = state.locked)
                Editor.POSITION -> PositionEditor(state, env.positionScreen)
                Editor.RHYTHM -> RhythmEditor(state)
                Editor.OFFSETS -> {
                    val sheetWide = androidx.compose.ui.platform.LocalConfiguration.current.screenWidthDp >= 600
                    AdvancedToggle(state)
                    Spacer(Modifier.height(6.dp))
                    AdvancedEditor(state, setupClockFlow(env, overlayActive), zone, wide = sheetWide)
                }
                Editor.REGION -> RegionEditor(state, regions)
                Editor.CALIBRATION -> CalibrationEditor(state)
            }
        }
    }
}

/**
 * The chip's status: each published one, and while the screen is started a
 * re-read from the engine every [SYNC_REREAD_MS] (a round publishes once, but
 * its bound grows until the next: holdover, the drift bound). The re-read
 * stays here. Read through the returned state only (the chip and the status body), never in
 * the screen's composition.
 */
@Composable
private fun rememberChipStatus(): State<ClockStatus> {
    val shown = remember { mutableStateOf(SharedRemoteClock.currentStatus()) }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(lifecycle) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            launch { SharedRemoteClock.status.collect { shown.value = it } }
            while (true) {
                delay(SYNC_REREAD_MS)
                shown.value = SharedRemoteClock.readStatus()
            }
        }
    }
    return shown
}

private const val SYNC_REREAD_MS = 2_000L

/**
 * The clock the live leaves collect: the overlay rate while focused, 1 Hz
 * when visible but unfocused, nothing when unfocused with the overlay up
 * ([setupClockSource]). Hidden: the lifecycle-aware collectors stop.
 */
@Composable
fun setupClockFlow(env: SetupEnv, overlayActive: Boolean): Flow<Long> {
    env.fixedNowMs?.let { now -> return remember(now) { flowOf(now) } }
    val focused = LocalWindowInfo.current.isWindowFocused
    return when (setupClockSource(focused = focused, visible = true, overlayActive = overlayActive)) {
        SetupClockSource.OVERLAY_RATE -> SharedRemoteClock.nowUtcMs
        SetupClockSource.ONE_HZ -> SharedRemoteClock.setupNowUtcMs
        SetupClockSource.STOPPED -> remember { emptyFlow() }
    }
}

/**
 * Whether the app may draw over other apps, re-read on every resume (the
 * user grants or revokes it in Settings while the screen is stopped).
 */
@Composable
private fun rememberCanDrawOverlays(): Boolean {
    val context = LocalContext.current
    val owner = LocalLifecycleOwner.current
    var can by remember { mutableStateOf(android.provider.Settings.canDrawOverlays(context)) }
    DisposableEffect(owner, context) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) can = android.provider.Settings.canDrawOverlays(context)
        }
        owner.lifecycle.addObserver(observer)
        onDispose { owner.lifecycle.removeObserver(observer) }
    }
    return can
}

/** The device zone, refreshed on a time zone change (travel, settings, DST rule). */
@Composable
private fun rememberSystemZone(): ZoneId {
    val context = LocalContext.current
    var zone by remember { mutableStateOf(ZoneId.systemDefault()) }
    DisposableEffect(context) {
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                zone = ZoneId.systemDefault()
            }
        }
        androidx.core.content.ContextCompat.registerReceiver(
            context,
            receiver,
            IntentFilter(Intent.ACTION_TIMEZONE_CHANGED),
            androidx.core.content.ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        onDispose { context.unregisterReceiver(receiver) }
    }
    return zone
}

// ------------------------------------------------------------------ header

@Composable
private fun Header(
    localeTag: String,
    themeMode: String,
    wide: Boolean,
    version: String,
    onLocale: (String) -> Unit,
    onTheme: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val name = stringResource(R.string.app_title)
    val style = MaterialTheme.typography.headlineSmall
    val measurer = rememberTextMeasurer()
    // On a phone the name gives way a little before the controls take a line of their own.
    val nameSizes = if (wide) listOf(26) else listOf(22, 21, 20, 19, 18)
    val names = remember(name, style, wide) {
        nameSizes.map { measurer.measure(name, style.copy(fontSize = it.sp), softWrap = false).size.width }
    }
    var size by remember(names) { mutableIntStateOf(nameSizes.first()) }
    Layout(
        modifier = modifier.fillMaxWidth(),
        content = {
            Text(
                name,
                style = style.copy(fontSize = size.sp),
                color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.semantics { heading() },
            )
            Text("v$version", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                MascotButtonSlot()
                ThemeSwitch(themeMode, onTheme)
                LanguageButton(localeTag, wide, onLocale)
            }
        },
    ) { children, bounds ->
        // Give the whole group its own line before squeezing any button or splitting the name.
        val w = bounds.maxWidth
        val gap = 8.dp.roundToPx()
        val buttons = children[2].measure(Constraints(maxWidth = w))
        size = nameSizes[names.indexOfFirst { it + gap + buttons.width <= w }.coerceAtLeast(0)]
        val (title, tag) = children.take(2).map { it.measure(Constraints(maxWidth = w)) }
        val above = title.width + gap + buttons.width > w
        val inline = title.width + gap + tag.width <= if (above) w else w - gap - buttons.width
        val brandH = if (inline) title.height else title.height + tag.height
        val h = if (above) brandH + buttons.height else maxOf(brandH, buttons.height)
        layout(w, h) {
            val top = if (above) 0 else (h - brandH) / 2
            title.place(0, top)
            if (inline) {
                val baseline = androidx.compose.ui.layout.FirstBaseline
                tag.place(title.width + gap, top + title[baseline] - tag[baseline])
            } else tag.place(0, top + title.height)
            buttons.place(w - buttons.width, if (above) brandH else (h - buttons.height) / 2)
        }
    }
}

/** The globe (with the current endonym when there is room) and its menu of endonyms. */
@Composable
internal fun LanguageButton(localeTag: String, wide: Boolean, onLocale: (String) -> Unit) {
    val context = LocalContext.current
    val current = LANGUAGE_OPTIONS.firstOrNull { it.tag == localeTag } ?: LANGUAGE_OPTIONS.first()
    var open by remember { mutableStateOf(false) }
    val languageLabel = stringResource(R.string.language_tooltip)
    val label = Modifier.semantics { contentDescription = languageLabel; stateDescription = current.displayName }
    Box {
        ActionButton(
            onClick = { open = !open }, kind = ButtonKind.SECONDARY, minHeight = 48.dp,
            padding = if (wide) PaddingValues(start = 14.dp, end = 18.dp) else PaddingValues(),
            modifier = (if (wide) Modifier else Modifier.size(48.dp)).then(label),
        ) {
            Icon(Icons.Filled.Language, null, Modifier.size(20.dp))
            if (wide) {
                Spacer(Modifier.width(8.dp))
                Text(current.displayName)
            }
        }
        if (open) CoversPage()
        DropdownMenu(
            expanded = open,
            onDismissRequest = { open = false },
            shape = MaterialTheme.shapes.large,
            containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
            tonalElevation = 0.dp,
            modifier = Modifier.watchKeys().selectableGroup(),
        ) {
            LANGUAGE_OPTIONS.forEach { option ->
                val on = option.tag == current.tag
                // Each endonym draws in its own face, loaded only when the menu opens.
                val family = remember(option.tag) { UiFonts.family(context, option.tag) }
                val itemInteraction = remember { MutableInteractionSource() }
                DropdownMenuItem(
                    text = {
                        Text(
                            option.displayName,
                            color = if (on) LocalSetupColors.current.accent else Color.Unspecified,
                            style = MaterialTheme.typography.bodyLarge.copy(fontFamily = family, fontWeight = if (on) FontWeight.Bold else FontWeight.Normal),
                        )
                    },
                    onClick = { open = false; if (option.tag != localeTag) onLocale(option.tag) },
                    trailingIcon = if (on) {
                        { Icon(Icons.Filled.Check, null, tint = MaterialTheme.colorScheme.primary) }
                    } else null,
                    interactionSource = itemInteraction,
                    modifier = Modifier.widthIn(min = 176.dp).padding(horizontal = 6.dp).keyRing(MaterialTheme.shapes.small, inside = true).clip(MaterialTheme.shapes.small).indication(itemInteraction, plainRipple(MaterialTheme.colorScheme.primary)).semantics { role = Role.RadioButton; this.selected = on },
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ClockCard(
    zone: ZoneId,
    clock: Flow<Long>,
    status: () -> ClockStatus,
    resync: Resync,
    invalidTime: Boolean,
    onResync: () -> Unit,
) {
    val resyncing = resync == Resync.ASKED
    SetupCard(Modifier.testTag("setup-clock-card")) {
        FieldLabel(stringResource(R.string.synced_local_time))
        SyncedClock(zone, clock)
        Spacer(Modifier.height(10.dp))
        FieldLabel(stringResource(R.string.current_timezone))
        RowLabel(liveZoneLabel(zone, clock))
        Spacer(Modifier.height(12.dp))
        FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Box(Modifier.heightIn(min = 48.dp), contentAlignment = Alignment.CenterStart) {
                SyncChip(status(), resyncing)
            }
            ActionButton(onResync, ButtonKind.SECONDARY, enabled = !resyncing, minHeight = 48.dp) {
                ButtonIcon(Icons.Filled.Refresh)
                Text(stringResource(if (resyncing) R.string.resync_in_flight else R.string.resync))
            }
        }
        Spacer(Modifier.height(4.dp))
        StatusBody(status, resync, invalidTime)
    }
}

/**
 * When the chip speaks up on its own: only as its state changes (a re-sync included), never for
 * the first one shown and never for a bound that drifts within a state.
 */
internal class ChipVoice(private var state: Any) {
    private var news: String? = null

    fun announces(state: Any, text: String): Boolean {
        if (state != this.state) {
            this.state = state
            news = text
        } else if (text != news) news = null
        return news != null
    }
}

/** The sync chip: state colour and text (the only place the sync state shows). */
@Composable
fun SyncChip(status: ClockStatus, resyncing: Boolean) {
    val c = LocalSetupColors.current
    val motion = LocalSetupMotion.current
    val (text, pair) = if (resyncing) {
        stringResource(R.string.status_resyncing) to (c.idleBg to c.idle)
    } else {
        when (status.state) {
            SyncState.UNSYNCED -> stringResource(R.string.status_searching) to (c.idleBg to c.idle)
            SyncState.HOLDOVER -> stringResource(R.string.status_holdover) to (c.idleBg to c.idle)
            SyncState.GREEN -> stringResource(R.string.status_locked, status.uncertaintyMs) to (c.okBg to c.ok)
            SyncState.YELLOW -> stringResource(R.string.status_syncing_chip, status.uncertaintyMs) to (c.warnBg to c.warn)
            SyncState.RED -> stringResource(R.string.status_degraded_chip, status.uncertaintyMs) to (c.softBg to c.soft)
        }
    }
    val bg = stateColor(pair.first, motion.spec(SetupMotion.STATE_MS), "chipBg")
    val fg = stateColor(pair.second, motion.spec(SetupMotion.STATE_MS), "chipFg")
    val kind: Any = if (resyncing) "resync" else status.state
    val voice = remember { ChipVoice(kind) }
    val news = voice.announces(kind, text)
    Chip(text, bg, fg, if (news) Modifier.semantics { liveRegion = LiveRegionMode.Polite } else Modifier)
}

/**
 * A colour that eases from one state to the next (the sync chip's, a segment's label), but flips
 * with the theme in the same frame as everything else: a theme switch starts a fresh animation at
 * its target, so no element trails the rest.
 */
@Composable
internal fun stateColor(target: Color, motion: FiniteAnimationSpec<Color>, label: String): Color {
    val dark = LocalSetupColors.current.dark
    return key(dark) {
        animateColorAsState(target, motion, label = label).value
    }
}

// ------------------------------------------------------------------- tiles

@Composable
internal fun Tiles(zone: ZoneId, clock: Flow<Long>, wide: Boolean) {
    val tz = @Composable {
        FieldLabel(stringResource(R.string.current_timezone))
        RowLabel(liveZoneLabel(zone, clock))
    }
    val time = @Composable {
        FieldLabel(stringResource(R.string.synced_local_time))
        SyncedClock(zone, clock)
    }
    if (wide) {
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.height(androidx.compose.foundation.layout.IntrinsicSize.Min)) {
            SetupCard(Modifier.weight(1f).fillMaxHeight()) { time() }
            SetupCard(Modifier.weight(1f).fillMaxHeight()) { tz() }
        }
    } else {
        SetupCard {
            time()
            Spacer(Modifier.height(12.dp))
            tz()
        }
    }
}

/** Show the UTC offset and system zone ID together, as on the desktop tile. */
fun zoneLabel(zone: ZoneId, nowMs: Long): String {
    val offset = zone.rules.getOffset(Instant.ofEpochMilli(nowMs))
    val secs = offset.totalSeconds
    val sign = if (secs < 0) "-" else "+"
    val a = abs(secs)
    return "UTC%s%02d:%02d · %s".format(java.util.Locale.ROOT, sign, a / 3600, (a % 3600) / 60, zone.id)
}

/**
 * [zoneLabel] at the synced [clock] without the calibration in it (the zone's offset
 * belongs to the true instant), looked up once a second of the frames it already
 * sends: no broadcast tells of a change to or from summer time.
 */
@Composable
internal fun liveZoneLabel(zone: ZoneId, clock: Flow<Long>): String {
    val labels = remember(zone, clock) {
        clock.map { it - SharedRemoteClock.currentCalibrationMs() }.distinctUntilChangedBy { Math.floorDiv(it, 1_000L) }.map { zoneLabel(zone, it) }.distinctUntilChanged()
    }
    val initial = remember(zone) { zoneLabel(zone, Math.floorDiv(SharedRemoteClock.authoritativeUtcNs(), 1_000_000L)) }
    return key(zone) { labels.collectAsStateWithLifecycle(initial).value }
}

/** `yyyy-MM-dd HH:mm:ss.cc` of the synced clock: a leaf, the only text that ticks here. */
@Composable
private fun SyncedClock(zone: ZoneId, clock: Flow<Long>) {
    // The initial value only matters once: not re-read on every tick.
    val initial = remember { SharedRemoteClock.currentNowUtcMs() }
    val now by clock.collectAsStateWithLifecycle(initial)
    // Wraps at the space (date / time) at large font scales instead of clipping.
    Text(formatLocalClock(now, zone), style = numStyle(20f), color = MaterialTheme.colorScheme.onSurface)
}

fun formatLocalClock(nowUtcMs: Long, zone: ZoneId): String {
    val t = Instant.ofEpochMilli(nowUtcMs).atZone(zone)
    return "%04d-%02d-%02d %02d:%02d:%02d.%02d".format(
        java.util.Locale.ROOT,
        t.year, t.monthValue, t.dayOfMonth, t.hour, t.minute, t.second, t.nano / 10_000_000,
    )
}

// ------------------------------------------------------------ battle start

@Composable
internal fun BattleCard(state: SetupState) {
    SetupCard {
        CardTitle(stringResource(R.string.battle_start))
        Spacer(Modifier.height(12.dp))
        BattleTimeInput(state)
    }
}

/**
 * Equal columns side by side when every child fits its natural width, else
 * one full-width child per line (narrow screens at large font scales).
 */
@Composable
fun AdaptiveRow(gap: androidx.compose.ui.unit.Dp = 10.dp, content: @Composable () -> Unit) {
    Layout(content, Modifier.fillMaxWidth()) { ms, constraints ->
        val w = constraints.maxWidth
        val g = gap.roundToPx()
        val n = ms.size.coerceAtLeast(1)
        val cell = (w - g * (n - 1)) / n
        val fits = ms.all { it.maxIntrinsicWidth(Constraints.Infinity) <= cell }
        if (fits) {
            val ps = ms.map { it.measure(Constraints.fixedWidth(cell)) }
            val h = ps.maxOf { it.height }
            layout(w, h) { ps.forEachIndexed { i, p -> p.place(i * (cell + g), 0) } }
        } else {
            val ps = ms.map { it.measure(Constraints.fixedWidth(w)) }
            layout(w, ps.sumOf { it.height } + g * (ps.size - 1)) {
                var y = 0
                ps.forEach { p -> p.place(0, y); y += p.height + g }
            }
        }
    }
}

// ----------------------------------------------------------------- display

@Composable
private fun DisplayCard(
    state: SetupState,
    clock: Flow<Long>,
    env: SetupEnv,
    surface: Int,
    onSurface: (Int) -> Unit,
    dragging: Boolean,
    onDragging: (Boolean) -> Unit,
    inline: Boolean,
    open: (Editor) -> Unit,
) {
    SetupCard(hasPreview = inline, contentPadding = PaddingValues(start = CardInset, end = CardInset, top = CardInset, bottom = 4.dp)) {
        CardTitle(stringResource(R.string.display_section_title))
        Spacer(Modifier.height(12.dp))
        SurfacePicker(surface, onSurface)
        Spacer(Modifier.height(12.dp))
        if (inline) {
            DisplayPreview(state, clock, env.fixedNowMs, surface, dragging)
            Spacer(Modifier.height(4.dp))
        }
        ShowMsRow(state)
        Spacer(Modifier.height(4.dp))
        FrameRateRow(state, stringResource(R.string.frame_rate_hint_short))
        val floating = surface == Customization.SURFACE_OVERLAY
        // Size and place are the floating timer's alone; the full-screen one fits its screen.
        if (floating) {
            Spacer(Modifier.height(16.dp))
            SizeControl(state, onDragging)
        }
        Spacer(Modifier.height(4.dp))
        val look = state.look(surface)
        val summary = if (look == Customization.SurfaceLook()) {
            "${faceName(look.font)} · ${stringResource(R.string.look_default)}"
        } else lookSummary(look, surface, state.locked)
        SummaryRow(stringResource(R.string.look_label), summary, Icons.Filled.Palette, { open(Editor.LOOK) })
        if (env.openLook) {
            LookEditor(surface, null, { state.look(surface) }, { next, commit -> state.setLook(surface, next, commit) }, locked = state.locked)
        }
        if (floating) {
            SummaryRow(
                stringResource(R.string.position_title), positionSummary(state, env.positionScreen, holdMeasurement = dragging),
                if (state.locked) Icons.Filled.Lock else Icons.Filled.LockOpen,
                onClick = { open(Editor.POSITION) },
            )
        }
    }
}

/** The live preview of [surface] in the user's look, offsets and size (the display card's, the wizard's). */
@Composable
internal fun DisplayPreview(
    state: SetupState,
    clock: Flow<Long>,
    fixedNowMs: Long?,
    surface: Int,
    dragging: Boolean,
) {
    Box(Modifier.fillMaxWidth().previewSlot()) {
        PreviewContent(state, clock, fixedNowMs, surface, dragging)
    }
}

@Composable
internal fun PreviewContent(
    state: SetupState, clock: Flow<Long>, fixedNowMs: Long?, surface: Int, dragging: Boolean, compact: Boolean = false,
) {
    val context = LocalContext.current
    val offsets = state.shownOffsets
    val look = state.look(surface)
    val live = remember(look, surface) { liveLookFor(context, look, surface) }
    val tagsOn = NanahoCore.offsetTagsVisible(state.offsetTags.toLong(), offsets.size.toLong(), surface)
    val fullscreen = surface == Customization.SURFACE_FULLSCREEN
    val scalePct = state.scale.roundToInt()
    val rate = stringResource(R.string.frame_rate_value, state.fps)
    PreviewStage(
        look = live,
        offsetsMs = offsets,
        sides = state.offsetLayout == Customization.OFFSET_LAYOUT_SIDES,
        tagsOn = tagsOn,
        showMs = state.showMs,
        scalePercent = state.scale,
        caption = stringResource(R.string.preview_caption),
        // The strip may wrap it, after the size: never inside the rate.
        meter = if (fullscreen) rate else "$scalePct% · " + if (compact) unbroken(rate) else rate,
        clock = clock,
        dragging = dragging,
        fixedNowMs = fixedNowMs,
        fullscreen = fullscreen,
        rhythm = state.shownRhythm,
        demoKey = state.rhythm.contentHashCode(),
        compact = compact,
    )
}

/** [text] on one line, its spaces their own width (a no-break space is not, in the UI face). */
internal fun unbroken(text: String): String = text.replace(BREAKS, WORD_JOINER.toString())

/** After a space, and between two characters a line may break at without one (Chinese, Japanese). */
private val BREAKS = Regex("(?<= )|(?<=[^\\x00-\\x7F])(?=[^\\x00-\\x7F])")

/** Timer size: live to a running overlay while dragging, stored on release. */
@Composable
internal fun SizeControl(state: SetupState, onDragging: (Boolean) -> Unit) {
    val scalePct = state.scale.roundToInt()
    DisposableEffect(state) { onDispose { onDragging(false) } }
    Row(verticalAlignment = Alignment.CenterVertically) {
        RowLabel(stringResource(R.string.timer_size), Modifier.weight(1f))
        Text(
            "$scalePct%",
            style = numStyle(15f),
            color = MaterialTheme.colorScheme.onSurface,
            textAlign = TextAlign.End,
            modifier = Modifier.widthIn(min = 48.dp),
        )
    }
    val sizeLabel = stringResource(R.string.timer_size)
    SetupSlider(
        value = state.scale,
        onValueChange = { onDragging(true); state.previewScale(it) },
        onValueChangeFinished = { onDragging(false); state.commitScale() },
        onCancel = { onDragging(false); state.dropScale() },
        valueRange = OverlayHudView.SCALE_MIN_PERCENT.toFloat()..OverlayHudView.SCALE_MAX_PERCENT.toFloat(),
        label = sizeLabel,
        valueText = "$scalePct%",
    )
}

/** The frame-rate presets, one tap each ([hint]: the setup screen's short hint, the wizard's own). */
@Composable
internal fun FrameRateRow(state: SetupState, hint: String) {
    val resources = LocalContext.current.resources
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        val label = stringResource(R.string.frame_rate_label)
        RowLabel(label)
        Segmented(
            options = SessionTimeline.OVERLAY_FPS_PRESETS.map { it to it.toString() },
            selected = state.fps,
            onSelect = state::setFrameRate,
            modifier = Modifier.semantics { contentDescription = label },
            spoken = { resources.getString(R.string.frame_rate_value, it.toString()) },
        )
        Hint(hint)
    }
}

@Composable
internal fun ShowMsRow(state: SetupState) {
    SwitchRow(
        label = stringResource(R.string.show_ms_label),
        hint = stringResource(R.string.show_ms_hint_short),
        checked = state.showMs,
        onChange = state::setShowMilliseconds,
    )
}

// ---------------------------------------------------------------- advanced

@Composable
internal fun AdvancedCard(
    state: SetupState, clock: Flow<Long>, zone: ZoneId, wide: Boolean,
    preview: (@Composable () -> Unit)? = null,
) {
    SetupCard(hasPreview = preview != null) {
        preview?.invoke()
        AdvancedToggle(state)
        AdvancedEditor(state, clock, zone, wide)
    }
}

@Composable
private fun AdvancedToggle(state: SetupState) {
    SwitchRow(
        label = stringResource(R.string.advanced_mode),
        checked = state.advanced,
        onChange = state::setAdvancedEnabled,
        titleStyle = { CardTitle(it) },
    )
}

@Composable
private fun AdvancedEditor(state: SetupState, clock: Flow<Long>, zone: ZoneId, wide: Boolean) {
    Hint(stringResource(R.string.advanced_mode_hint_six))
    Expand(open = state.advanced) {
        OffsetsEditor(state, clock, state.battleTime, zone, wide)
    }
}

// ------------------------------------------------------------------- tools

/** Rows of one list, each on its own surface a hair from the next; only the ends are round. */
@Composable
private fun RowGroup(rows: List<@Composable () -> Unit>) {
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        rows.forEachIndexed { i, row ->
            val top = if (i == 0) 20.dp else 6.dp
            val bottom = if (i == rows.lastIndex) 20.dp else 6.dp
            SetupCard(contentPadding = PaddingValues(horizontal = CardInset), shape = RoundedCornerShape(top, top, bottom, bottom)) { row() }
        }
    }
}

@Composable
private fun ToolsCard(state: SetupState, env: SetupEnv, regions: Map<String, String>, open: (Editor) -> Unit) {
    val rows = mutableListOf<@Composable () -> Unit>()
    rows += {
        if (env.openRhythm != 0) {
            var shown by rememberSaveable { mutableStateOf(true) }
            Disclosure(
                open = shown,
                onToggle = { shown = !shown },
                title = { RowLabel(stringResource(R.string.rhythm_title)) },
            ) { RhythmEditor(state, env.openRhythm) }
        } else {
            val config = state.rhythm
            val start = ":${twoDigits(config[Rh.CFG_WINDOW_START_CS])}"
            val end = ":${twoDigits(config[Rh.CFG_WINDOW_END_CS])}"
            SummaryRow(
                stringResource(R.string.rhythm_title), "${rhythmSummary(config)} · $start",
                Icons.Filled.GraphicEq, { open(Editor.RHYTHM) }, arrowTo = end,
            )
        }
    }
    if (!env.openOffsets) rows += {
        val summary = if (!state.advanced) stringResource(R.string.rhythm_off) else {
            val count = state.offsetRows.count { state.parse(it) is OffsetParse.Value }
            val placement = when (state.offsetLayout) {
                Customization.OFFSET_LAYOUT_BELOW -> R.string.place_below
                Customization.OFFSET_LAYOUT_SIDES -> R.string.place_sides
                else -> R.string.place_auto
            }
            "$count/${SessionTimeline.MAX_OFFSETS} · ${stringResource(placement)}"
        }
        SummaryRow(stringResource(R.string.advanced_mode), summary, Icons.Filled.QueryBuilder, { open(Editor.OFFSETS) })
    }
    rows += {
        SummaryRow(
            stringResource(R.string.region_label), regions.getValue(state.syncRegion),
            Icons.Filled.Public, { open(Editor.REGION) },
        )
    }
    rows += {
        SummaryRow(
            stringResource(R.string.calibration_label), calibrationValue(state.calibrationMs),
            Icons.Filled.Tune, { open(Editor.CALIBRATION) },
        )
        if (env.openCalibration) CalibrationEditor(state)
    }
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        RowGroup(rows)
        WizardSlot(state)
    }
}

// ------------------------------------------------------------------ region

@Composable
private fun regionNames(zone: ZoneId): Map<String, String> {
    val detected = remember(zone) { SyncRegion.detectedRegion(zone.id) }
    val autoText = if (detected != null) {
        stringResource(R.string.region_auto_detected, stringResource(regionNameRes(detected)))
    } else {
        stringResource(R.string.region_auto)
    }
    return SyncRegion.VALUES.associateWith { if (it == SyncRegion.DETECT) autoText else stringResource(regionNameRes(it)) }
}

@Composable
private fun RegionEditor(state: SetupState, names: Map<String, String>) {
    Hint(stringResource(R.string.region_hint))
    Spacer(Modifier.height(8.dp))
    Column(Modifier.selectableGroup()) {
        names.forEach { (region, name) ->
            val selected = state.syncRegion == region
            SetupListItem(
                headline = { RowLabel(name) },
                gesture = Modifier.selectable(selected, role = Role.RadioButton) { if (!selected) state.setRegion(region) },
                leading = { RadioButton(selected, onClick = null) },
            )
        }
    }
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

// ------------------------------------------------------- status + actions

@Composable
internal fun StatusBody(statusOf: () -> ClockStatus, resync: Resync, invalidTime: Boolean) {
    val status = statusOf()
    val u = status.uncertaintyMs
    val text = when {
        invalidTime -> stringResource(R.string.status_invalid_time)
        resync == Resync.ASKED -> stringResource(R.string.resync_in_flight)
        status.state == SyncState.HOLDOVER -> stringResource(R.string.status_holdover_body)
        resync == Resync.FAILED || (resync == Resync.DONE && status.state == SyncState.UNSYNCED) -> stringResource(R.string.status_manual_fail)
        resync == Resync.DONE && u <= 10.0 -> stringResource(R.string.status_manual_locked_body, u)
        resync == Resync.DONE -> stringResource(R.string.status_manual_body, u)
        status.state == SyncState.UNSYNCED -> stringResource(R.string.status_searching_body)
        u <= 10.0 -> stringResource(R.string.status_locked_body, u)
        u <= 25.0 -> stringResource(R.string.status_syncing_body, u)
        else -> stringResource(R.string.status_degraded_body, u)
    }
    Text(
        text,
        style = MaterialTheme.typography.bodySmall.copy(fontSize = MaterialTheme.typography.bodyMedium.fontSize * 0.93f),
        color = if (invalidTime) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
    )
}

/** 48 dp buttons and two 6 dp insets: the dock at the normal text size. */
private val DOCK_HEIGHT = 60.dp

@Composable
private fun StartDock(
    active: Boolean,
    wide: Boolean,
    onStartStop: () -> Unit,
    onFullscreen: () -> Unit,
    modifier: Modifier,
) {
    val c = LocalSetupColors.current
    val label = stringResource(if (active) R.string.stop_floating_timer else R.string.start_floating_timer)
    val full = stringResource(R.string.open_fullscreen_timer)
    // Shield the page even in the gutter between buttons and the rounded corners.
    BoxWithConstraints(modifier.pointerInput(Unit) {}) {
        val style = MaterialTheme.typography.labelMedium
        val measurer = rememberTextMeasurer()
        val density = LocalDensity.current
        fun width(text: String) = with(density) { measurer.measure(text, style, softWrap = false, maxLines = 1).size.width.toDp() }
        // The main button's words come first: the second shows its own only where both stand
        // whole on one line, each beside its icon.
        val words = width(label)
        val fullWidth = width(full) + 28.dp + 24.dp
        val showFullLabel = wide && 18.dp + words + 24.dp + 24.dp + fullWidth <= maxWidth
        // The words always show, on as many lines as they need; the icon only beside a single line.
        val room = maxWidth - 18.dp - (if (showFullLabel) fullWidth else 48.dp) - 24.dp
        val showIcon = words + 24.dp <= room
        Surface(
            // One line's round ends; a taller dock keeps their corners, clear of its text.
            shape = RoundedCornerShape(DOCK_HEIGHT / 2),
            border = BorderStroke(1.dp, c.line2),
            color = c.surf,
            modifier = Modifier.testTag("setup-dock"),
        ) {
            Row(
                Modifier.padding(6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                ActionButton(
                    onClick = onStartStop,
                    kind = if (active) ButtonKind.STOP else ButtonKind.PRIMARY,
                    modifier = Modifier.weight(1f).testTag("setup-start-stop"),
                    minHeight = 48.dp,
                    padding = PaddingValues(horizontal = 12.dp, vertical = 6.dp),
                    corner = DOCK_HEIGHT / 2 - 6.dp,
                ) {
                    if (showIcon) {
                        Icon(if (active) Icons.Filled.Stop else Icons.Filled.PlayArrow, null, Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                    }
                    Text(if (words <= room) label else phrasedHere(label), style = style, textAlign = TextAlign.Center)
                }
                ActionButton(
                    onClick = onFullscreen,
                    kind = ButtonKind.SECONDARY,
                    modifier = Modifier.widthIn(min = 48.dp).testTag("setup-fullscreen"),
                    minHeight = 48.dp,
                    padding = PaddingValues(horizontal = if (showFullLabel) 12.dp else 0.dp),
                ) {
                    Icon(Icons.Filled.Fullscreen, if (showFullLabel) null else full, Modifier.size(22.dp), tint = c.accent)
                    if (showFullLabel) {
                        Spacer(Modifier.width(6.dp))
                        Text(full, style = style, maxLines = 1)
                    }
                }
            }
        }
    }
}

// ---------------------------------------------------------------- practice

@Composable
private fun PracticeCard(onOpen: () -> Unit) {
    val c = LocalSetupColors.current
    Box(
        Modifier.fillMaxWidth().background(c.surf, CardShape)
            .background(Brush.verticalGradient(0f to c.pick, 0.6f to c.pick.copy(alpha = 0f)), CardShape),
    ) {
        BoxWithConstraints(Modifier.padding(CardInset)) {
            val wide = maxWidth >= 480.dp * LocalDensity.current.fontScale
            @Composable
            fun Intro(modifier: Modifier = Modifier) {
                Column(modifier, verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Box(
                            Modifier.size(44.dp).background(c.accent, MaterialTheme.shapes.large),
                            contentAlignment = Alignment.Center,
                        ) { Icon(Icons.Filled.SportsEsports, null, Modifier.size(26.dp), tint = c.onAccent) }
                        Text(
                            stringResource(R.string.practice_entry_title),
                            style = MaterialTheme.typography.titleLarge, color = c.ink,
                            modifier = Modifier.semantics { heading() },
                        )
                    }
                    Text(stringResource(R.string.practice_entry_body), style = MaterialTheme.typography.bodyMedium, color = c.ink2)
                }
            }
            @Composable
            fun PracticeButton(modifier: Modifier = Modifier) {
                ActionButton(onOpen, ButtonKind.PRIMARY, modifier) {
                    Text(stringResource(R.string.practice_entry_button))
                    Spacer(Modifier.width(12.dp))
                    Icon(Icons.AutoMirrored.Filled.ArrowForward, null, Modifier.size(18.dp))
                }
            }
            if (wide) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                    Intro(Modifier.weight(1f))
                    PracticeButton()
                }
            } else {
                Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    Intro()
                    PracticeButton(Modifier.fillMaxWidth())
                }
            }
        }
    }
}

// ------------------------------------------------------------- calibration

@Composable
private fun calibrationValue(value: Long) =
    (if (value > 0) "+$value" else "$value") + " " + stringResource(R.string.calibration_unit)

@Composable
internal fun CalibrationEditor(state: SetupState) {
    val value = state.calibrationMs
    val step = SessionTimeline.CALIBRATION_STEP_MS
    val limit = SessionTimeline.CALIBRATION_MS_LIMIT_MS
    @Composable
    fun Step(delta: Long) {
        ActionButton(
            kind = ButtonKind.SECONDARY, minHeight = 48.dp,
            padding = PaddingValues(horizontal = 16.dp),
            enabled = value + delta in -limit..limit,
            onClick = {
                state.previewCalibration((state.calibrationMs + delta).coerceIn(-limit, limit))
                state.commitCalibration()
            },
        ) { Text(calibrationValue(delta), maxLines = 1, softWrap = false) }
    }
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Hint(stringResource(R.string.calibration_hint))
        Hint(stringResource(R.string.calibration_sync_hint), color = MaterialTheme.colorScheme.onSurface)
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            val stacked = maxWidth < 264.dp * LocalDensity.current.fontScale
            @Composable
            fun Reading(modifier: Modifier) {
                Text(
                    calibrationValue(value), style = numStyle(24f), color = MaterialTheme.colorScheme.onSurface,
                    textAlign = TextAlign.Center, modifier = modifier,
                )
            }
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (stacked) Reading(Modifier.fillMaxWidth())
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Step(-step)
                    if (!stacked) Reading(Modifier.weight(1f))
                    Step(step)
                }
            }
        }
        SetupSlider(
            value = value.toFloat(),
            onValueChange = { raw -> state.previewCalibration(NanahoCore.sanitizeCalibrationMs(raw.toDouble())) },
            onValueChangeFinished = state::commitCalibration,
            onCancel = state::dropCalibration,
            valueRange = -limit.toFloat()..limit.toFloat(),
            label = stringResource(R.string.calibration_label),
            valueText = calibrationValue(value),
            keyStep = step.toFloat(),
        )
        ResetButton(stringResource(R.string.calibration_reset), enabled = value != 0L, onClick = state::resetCalibration)
    }
}

// ------------------------------------------------------------------- slots

/**
 * MASCOT SLOT: Nanaho herself (figure and speech bubble, her voice toggle in
 * the bubble) belongs here, only in builds that carry her art; the room at
 * the end of the scroll keeps the last cards reachable past her. No settings
 * card: show / hide is the header button ([MascotButtonSlot]). Here: the
 * room at the end of the scroll (mascot/MascotStage.kt); she herself is a
 * layer over the page.
 */
@Composable
private fun MascotSlot() {
    LocalMascotStage.current?.let { com.allbtimer.overlay.mascot.MascotRoom(it) }
}

/**
 * MASCOT BUTTON SLOT: the header's show / hide button for Nanaho (the
 * desktop `MascotButton`: a round button with the app icon, pressed while
 * she is shown, labelled `mascot_show_label`), before the theme button.
 * Only in builds that carry her art (mascot/MascotStage.kt).
 */
@Composable
private fun MascotButtonSlot() {
    if (LocalMascotStage.current != null) com.allbtimer.overlay.mascot.MascotHeaderButton()
}

/**
 * WIZARD SLOT: the setup wizard's way back in (the Bind Rune and `wizard_reopen`), a centred
 * button of its own apart from the settings rows (no row arrow, matching iPad). Closing the
 * wizard brings focus back here.
 */
@Composable
private fun WizardSlot(state: SetupState) {
    val focus = remember { androidx.compose.ui.focus.FocusRequester() }
    val closed = state.wizardClosed
    LaunchedEffect(closed) { if (closed > 0) runCatching { focus.requestFocus() } }
    Box(Modifier.fillMaxWidth().padding(top = 4.dp), contentAlignment = Alignment.Center) {
        ActionButton(
            onClick = state::openWizard,
            kind = ButtonKind.SECONDARY,
            modifier = Modifier.focusRequester(focus).testTag(WIZARD_REOPEN_TAG),
            minHeight = 48.dp,
            padding = PaddingValues(horizontal = 20.dp, vertical = 10.dp),
        ) {
            BindRune(18.dp)
            Spacer(Modifier.width(8.dp))
            Text(stringResource(R.string.wizard_reopen), style = MaterialTheme.typography.labelLarge)
        }
    }
}

const val WIZARD_REOPEN_TAG = "wizard-reopen"
