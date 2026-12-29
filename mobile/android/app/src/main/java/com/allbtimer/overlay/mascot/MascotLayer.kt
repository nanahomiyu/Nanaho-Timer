package com.allbtimer.overlay.mascot

import android.view.View
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.isImeVisible
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.layout.positionOnScreen
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.traversalIndex
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import com.allbtimer.overlay.LocalPageCover
import com.allbtimer.overlay.LocalSetupMotion
import com.allbtimer.overlay.OverlayActiveBus
import com.allbtimer.overlay.R
import com.allbtimer.overlay.SessionTimeline
import com.allbtimer.overlay.SharedRemoteClock
import java.time.ZoneId
import java.util.Calendar
import kotlin.math.roundToInt
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull

/*
 * Her layer on the setup screen: the touch filter, the room she keeps at the
 * end of the scroll, the presence lifecycle and the figure view itself.
 */

/** The stage receives touches in layer pixels. */
interface MascotTouchTarget {
    /** Whether her silhouette is at this point. */
    fun hits(x: Float, y: Float): Boolean
    /** A tap that began and ended on her silhouette. */
    fun tap(x: Float, y: Float)
    /** A press anywhere: the page being typed shows whole. */
    fun press()
    /** A finger at this point: she looks toward it. */
    fun pointer(x: Float, y: Float)
    /** The finger scrolls the page: she stops following it. */
    fun scrolled()
    /** A touch or a scroll: her idle line waits. */
    fun interacted()
}

/**
 * Take a silhouette press before any page control can start its ripple. Leave
 * movement to verticalScroll, which tracks drags even from a consumed down.
 * Read the final pass to cancel a tap on scroll, including a change of finger.
 */
fun Modifier.mascotTouches(stage: MascotTouchTarget): Modifier = pointerInput(stage) {
    val slop = minOf(viewConfiguration.touchSlop, MascotStageState.SCROLL_DP * density)
    awaitEachGesture {
        val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
        var tap = stage.hits(down.position.x, down.position.y)
        if (tap) down.consume()
        stage.press()
        // Once a scroll, the whole gesture is one: she must not turn after every move of a fling.
        var scroll = false
        while (true) {
            val event = awaitPointerEvent(PointerEventPass.Final)
            val change = event.changes.firstOrNull { it.id == down.id } ?: break
            val point = change.position
            val moved = point - down.position
            if (!scroll && kotlin.math.abs(moved.y) >= slop && kotlin.math.abs(moved.y) > kotlin.math.abs(moved.x)) {
                scroll = true
                stage.scrolled()
            }
            if (!scroll) stage.pointer(point.x, point.y)
            stage.interacted()
            if (event.changes.size > 1 || moved.getDistance() >= slop ||
                (change.previousPressed && change.isConsumed)
            ) tap = false
            if (!change.pressed) {
                if (tap && stage.hits(point.x, point.y)) stage.tap(point.x, point.y)
                break
            }
        }
    }
}

/**
 * Room at the end of the scroll so the last controls can be scrolled clear of her
 * ([MascotLayout.room], measured from her hit mask by her layer; 0 where she stands
 * beside the column). It keeps its size while she is absent, so nothing at the bottom jumps.
 */
@Composable
fun MascotRoom(stage: MascotStageState) {
    val shown = MascotPrefsState.shown()
    if (stage.assets == null || !shown) return
    Spacer(Modifier.height(stage.roomDp.dp).testTag(MASCOT_ROOM_TAG))
}

/**
 * Her node for TalkBack (her label; a click is a tap on her head) at her box on screen, while
 * she stands there. It is the FIRST child of the page's scroll content, taking no room: Compose
 * builds the accessibility tree from the top layer down and drops or clips every node that an
 * important node above it covers. Over the page (her layer) it hid the controls under her;
 * under the page's scroll container it was itself covered. As the scroll content's lowest
 * node it gets the space the page's nodes leave free without clipping them.
 * Read [scroll] during placement so she stays put as the page moves.
 */
@Composable
fun MascotA11yNode(stage: MascotStageState, scroll: androidx.compose.foundation.ScrollState) {
    val box = stage.a11yBox ?: return
    val aria = stringResource(R.string.mascot_aria)
    androidx.compose.ui.layout.Layout(
        content = {
            Box(
                Modifier
                    .testTag(MASCOT_BOX_TAG)
                    .semantics {
                        contentDescription = aria
                        // After the page's controls, as when she was its top layer.
                        traversalIndex = 1f
                        onClick { stage.tap(box.left + box.width / 2, box.top + box.height * 0.1f); true }
                    },
            )
        },
    ) { measurables, _ ->
        val p = measurables[0].measure(androidx.compose.ui.unit.Constraints.fixed(box.width.roundToInt(), box.height.roundToInt()))
        layout(0, 0) {
            scroll.value
            val at = coordinates?.positionInRoot() ?: androidx.compose.ui.geometry.Offset.Zero
            p.place((box.left - at.x).roundToInt(), (box.top - at.y).roundToInt())
        }
    }
}

/** The setup column's bottom padding below its last control (SetupBody: vertical 16 dp). */
const val SETUP_PAGE_BOTTOM_DP = 16f
const val MASCOT_ROOM_TAG = "mascot-room"

@Composable
fun rememberMascotStage(): MascotStageState {
    val context = LocalContext.current
    return remember { MascotStageState(context.applicationContext) }
}

/**
 * Whether the screen is on screen (started: visible, also unfocused beside another app or
 * under the floating timer), and how many times it has gone out of sight. Leaving the screen
 * stops her and her voice immediately. A dark window may draw no frame to trigger
 * recomposition. The count keys her frame loop so a stop and restart between
 * frames still resumes it.
 */
@Composable
internal fun rememberScreenPauses(stage: MascotStageState): Pair<Boolean, Int> {
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    var visible by remember { mutableStateOf(lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) }
    var pauses by remember { mutableIntStateOf(0) }
    DisposableEffect(lifecycle) {
        val obs = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_START) stage.screenStarted()
            if (event == Lifecycle.Event.ON_STOP) {
                stage.screenStopped()
                pauses++
            }
            visible = lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)
        }
        // Mounted out of sight: no picture before the page is seen.
        if (!lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) stage.screenStopped()
        lifecycle.addObserver(obs)
        onDispose { lifecycle.removeObserver(obs) }
    }
    return visible to pauses
}

/** Her layer: full window, above the page, no pointer input of its own (see [mascotTouches]). */
@Composable
fun MascotLayer(
    stage: MascotStageState,
    localeTag: String,
    overlayActive: Boolean,
    battleTime: String? = null,
    dockRoom: Dp = 0.dp,
    zone: ZoneId = ZoneId.systemDefault(),
) {
    val shown = mascotFigureWanted()
    // An explicit hide cancels requests. A short window only suspends delivery.
    if (!shown) androidx.compose.runtime.SideEffect { stage.clearIntros() }
    val (visible, pauses) = rememberScreenPauses(stage)
    val a = stage.assets
    if (a == null) {
        // Only this corner requests her setup assets. During the wizard it is unmounted. A load
        // that failed is tried again each time the page is shown, once.
        if (shown && visible) LaunchedEffect(stage, pauses) {
            val loaded = MascotAssets.load(stage.context)
            // Without her figure her lines still load: the battle's call is said all the same.
            if (loaded == null) stage.manifest = MascotAssets.loadManifest(stage.context)
            stage.assets = loaded
        }
    }
    val v = a?.manifest ?: stage.manifest ?: return
    val voice = MascotPrefsState.voice()
    // The window's size and safe insets (dp): below MascotLayout.MIN_WIDTH she is absent, as on
    // the desktop and Apple; she stands clear of a trailing cutout or navigation bar.
    val density = LocalDensity.current
    val dir = androidx.compose.ui.platform.LocalLayoutDirection.current
    val safe = WindowInsets.safeDrawing
    val safeLeftDp = with(density) { safe.getLeft(this, dir).toDp().value }.toDouble()
    val safeRightDp = with(density) { safe.getRight(this, dir).toDp().value }.toDouble()
    val safeTopDp = with(density) { safe.getTop(this).toDp().value }.toDouble()
    val nav = WindowInsets.navigationBars.getBottom(density).toFloat()
    val navDp = with(density) { nav.toDp().value }.toDouble()
    // The window's size (dp; in multi-window, the app's own window), as the setup body reads it.
    var origin by remember { mutableStateOf(androidx.compose.ui.geometry.Offset.Zero) }
    BoxWithConstraints(Modifier.fillMaxSize().onGloballyPositioned { origin = it.positionOnScreen() }) {
        val wPx = constraints.maxWidth.toFloat()
        val hPx = constraints.maxHeight.toFloat()
        val winW = with(density) { wPx.toDp().value }.toDouble()
        val winH = with(density) { hPx.toDp().value }.toDouble()
        val hDp = MascotLayout.height(winW, winH, safeLeftDp, safeRightDp, safeTopDp, navDp)
        val fits = hDp != null
        val presence = mascotPresence(available = true, shown = shown, fits = fits, visible = visible)
        stage.reducedMotion = LocalSetupMotion.current.reduced
        stage.voiceOn = voice
        stage.awake = presence == Presence.LIVE
        // Her intros in the screen's language (the same keys as the desktop's).
        val intros = MascotTopic.entries.map { stringResource(introRes(it)) }
        stage.introText = { intros[it.ordinal] }
        // A language switch mid-line: the bubble reads the new language at once.
        if (stage.localeTag != localeTag) androidx.compose.runtime.SideEffect { stage.relocale(localeTag) }
        // The keyboard up or the window without focus (a dialog, a picker's list, another app beside
        // it) counts as interaction: typing and touches there reach no touch of the page.
        @OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
        val ime = WindowInsets.isImeVisible
        val focused = androidx.compose.ui.platform.LocalWindowInfo.current.isWindowFocused
        LaunchedEffect(ime, focused) {
            stage.typing = ime || !focused
            stage.interacted()
        }
        if (presence == Presence.ABSENT || hDp == null) {
            DisposableEffect(Unit) {
                stage.detach()
                stage.present = false
                onDispose { }
            }
            return@BoxWithConstraints
        }
        if (a != null) stage.attach(a)
        val safeBottom = safe.getBottom(density).toFloat()
        val rows = remember(v) { MascotLayout.rowLeft(v.hitW, v.hitH, v.hitRects) }
        val boxH = with(density) { hDp.toFloat().dp.toPx() }
        // On a wide screen her slip stays in the side column, below the tallest preview.
        stage.slipMinX = with(density) { MascotLayout.slipLeft(winW, safeLeftDp, safeRightDp).toFloat().dp.toPx() }
        stage.slipMinY = with(density) { MascotLayout.slipTop(winW, safeLeftDp, safeRightDp, safeTopDp).toFloat().dp.toPx() }
            .coerceAtLeast(safe.getTop(density).toFloat())
        stage.slipMaxY = hPx - nav
        val boxW = boxH * (v.viewW / v.viewH).toFloat()
        val right = wPx - with(density) { (safeRightDp + MascotLayout.EDGE).toFloat().dp.toPx() }
        stage.boxW = boxW
        stage.boxH = boxH
        stage.boxLeft = right - boxW
        val dock = stage.dockBox
        val onDock = !dock.isEmpty && MascotLayout.shoesOverDock(rows, v.hitW, stage.boxLeft, boxW, dock.right)
        val ground = if (onDock) dock.top - with(density) { 4.dp.toPx() } else hPx - nav
        val colRight = with(density) { MascotLayout.columnRight(winW, safeLeftDp, safeRightDp).toFloat().dp.toPx() }
        stage.boxTop = MascotLayout.top(
            rows, v.hitW, stage.boxLeft, boxW, colRight, ground - boxH, safe.getTop(density).toFloat(),
            with(density) { MascotLayout.PAGE_TOP.toFloat().dp.toPx() } + stage.headerH,
        )
        val bottom = stage.boxTop + boxH
        // Room at the end of the scroll for this box (state: the page's MascotRoom follows it).
        val room = with(density) {
            MascotLayout.room(
                boxLeft = stage.boxLeft.toDp().value.toDouble(), boxW = boxW.toDp().value.toDouble(), boxH = hDp,
                rows = rows, hitW = v.hitW, colRight = MascotLayout.columnRight(winW, safeLeftDp, safeRightDp),
                boxBottomGap = (hPx - bottom).toDp().value.toDouble(),
                pageBottom = (safeBottom.toDp().value + SETUP_PAGE_BOTTOM_DP + dockRoom.value).toDouble(),
            ).toFloat()
        }
        androidx.compose.runtime.SideEffect { stage.roomDp = room }
        // The canvas reaches past her box (her hands).
        val cw = boxW * (1 + 2 * MascotLive.REACH_X).toFloat()
        val ch = boxH * (1 + MascotLive.REACH_TOP).toFloat()
        val cx = stage.boxLeft - boxW * MascotLive.REACH_X.toFloat()
        val cy = stage.boxTop - boxH * MascotLive.REACH_TOP.toFloat()
        stage.live?.let { it.boxW = with(density) { boxW.toDp().value }.toDouble(); it.boxH = with(density) { boxH.toDp().value }.toDouble() }
        val worldX = v.viewX - v.viewW * MascotLive.REACH_X
        val worldW = v.viewW * (1 + 2 * MascotLive.REACH_X)
        val worldH = v.viewH * (1 + MascotLive.REACH_TOP)
        var surface by remember { mutableStateOf<View?>(null) }
        // No semantics node for the canvas: an AndroidView adds a merging one of its own, and
        // Compose drops or clips every page node under a node drawn above it, so TalkBack lost
        // the controls under her reach. Her one node is [MascotA11yNode].
        if (a != null) Box(
            Modifier
                .offset { IntOffset(cx.roundToInt(), cy.roundToInt()) }
                .size(with(density) { cw.toDp() }, with(density) { ch.toDp() })
                .clearAndSetSemantics { },
        ) {
            val mesh = remember(a) { MascotMesh(a.figure.data) }
            AndroidView(
                factory = { ctx ->
                    // One Canvas drawVertices view (it composites under her
                    // bubble; a GL surface on top would draw over it, at about the same CPU).
                    // Her arrival is a fade only (staging: she fades in when first staged), once per
                    // mount; a pause and return keeps the view, so it never fades again.
                    val view = MascotCanvasView(ctx, mesh, a.texture).also { it.viewX = worldX; it.viewY = v.viewY; it.viewW = worldW; it.viewH = worldH; if (!stage.reducedMotion) it.alpha = 0f }
                    view.isClickable = false
                    view.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                    surface = view
                    stage.live?.invalidate()
                    view
                },
                modifier = Modifier.fillMaxSize(),
            )
        }
        val box = androidx.compose.ui.geometry.Rect(stage.boxLeft, stage.boxTop, stage.boxLeft + boxW, stage.boxTop + boxH)
        androidx.compose.runtime.SideEffect { stage.a11yBox = if (a != null) box else null }
        val show: (Skeleton) -> Unit = { sk ->
            when (val s = surface) {
                is MascotCanvasView -> {
                    s.show(sk)
                    if (s.alpha < 1f && s.tag == null) {
                        s.tag = "arrived"
                        s.animate().alpha(1f).setDuration(MascotStageState.ARRIVAL_FADE_MS).start()
                    }
                }
            }
        }
        // Live: her frame loop on the display's frames (or a timer for longer
        // waits). Paused: the loop stops, the picture stays; the return shifts
        // her clocks by the pause, so she carries on from the same picture.
        // A window over the page leaves her idling behind it, unless an editor's sheet hides all of her.
        val cover = LocalPageCover.current
        val seen = androidx.compose.ui.geometry.Rect(cx.coerceAtLeast(0f), cy, (cx + cw).coerceAtMost(wPx), hPx).translate(origin)
        val hidden by remember(cover, seen) { derivedStateOf { cover.hides(seen) } }
        val live = presence == Presence.LIVE && !hidden
        stage.present = true
        LaunchedEffect(live, surface, a, pauses, visible, stage.sheetOpen) {
            if (surface == null && a != null) return@LaunchedEffect
            if (!live) {
                // Nothing is stepped.
                if (presence == Presence.LIVE) stage.conceal(show) else stage.pause()
                return@LaunchedEffect
            }
            // Back from a pause: every clock moves on by it BEFORE any frame or line, so
            // the first picture is the one she paused on and a line mid-way carries on.
            stage.resume()
            // Her arrival greeting: the first time she is up in this process, floating timer up or not.
            stage.greet(Calendar.getInstance().get(Calendar.HOUR_OF_DAY))
            while (true) {
                val wait = stage.frame(show)
                when {
                    wait <= MascotStageState.FRAME_WAIT_MS && wait >= 0 -> withFrameNanos { }
                    else -> {
                        // A long wait (or none: reduced motion, nothing moving) ends early for a tap or a line.
                        val w = stage.wake.value
                        withTimeoutOrNull(if (wait < 0) Long.MAX_VALUE else wait) { stage.wake.first { it != w } }
                    }
                }
            }
        }
        DisposableEffect(Unit) {
            onDispose {
                stage.detach()
                stage.present = false
                stage.a11yBox = null
            }
        }
        LaunchedEffect(voice) { stage.setVoice(voice) }
        // The battle's start while she is live on the setup screen: the start call. A time zone
        // change moves that instant, so it re-arms.
        LaunchedEffect(live, battleTime, voice, overlayActive, zone) {
            if (!live || battleTime == null) return@LaunchedEffect
            val at = runCatching { SessionTimeline(battleTime, zone) }.getOrNull()?.battleStartUtcMs(SharedRemoteClock.currentNowUtcMs()) ?: return@LaunchedEffect
            // Re-aimed on every clock realign (a sync round, a calibration edit).
            val due = awaitCallMoment(at, MascotStageState.CALL_LATE_MS, SharedRemoteClock::currentNowUtcMs, SharedRemoteClock.anchors)
            if (!due) return@LaunchedEffect
            val today = java.time.LocalDate.now(zone)
            stage.callIfAllowed(localDayNumber(today.year, today.monthValue, today.dayOfMonth))
        }
    }
}

/**
 * Her line and its controls, a layer of their own above the dock: the dock may cover her feet,
 * never her words. Drawn for her box as [MascotLayer] last placed it, her figure in it or not.
 */
@Composable
fun MascotSpeech(stage: MascotStageState) {
    if (!stage.present) return
    val text = stage.bubble ?: return
    Box(Modifier.fillMaxSize()) { MascotBubble(stage, text, MascotPrefsState.voice()) }
}

/** ON_STOP, a sheet and overlay changes can all reach us before the next composition. */
internal fun MascotStageState.callIfAllowed(day: Long) {
    val allowed = {
        callAllowed(
            foreground = callable, voice = voiceOn, silenced = silenced(),
            realSurface = OverlayActiveBus.active.value, realPhase = RealPhase.BATTLE,
        )
    }
    if (allowed()) call(day, allowed)
}

/** Each topic's intro (strings.xml, from packages/shared/locales). */
private fun introRes(t: MascotTopic): Int = when (t) {
    MascotTopic.BATTLE_TIME -> R.string.mascot_intro_battle_time
    MascotTopic.SIZE -> R.string.mascot_intro_size
    MascotTopic.FPS -> R.string.mascot_intro_fps
    MascotTopic.SHOW_MS -> R.string.mascot_intro_show_ms
    MascotTopic.LOOK -> R.string.mascot_intro_look
    MascotTopic.ADVANCED -> R.string.mascot_intro_advanced
    MascotTopic.RHYTHM -> R.string.mascot_intro_rhythm
    MascotTopic.REGION -> R.string.mascot_intro_region
    MascotTopic.CALIBRATION -> R.string.mascot_intro_calibration
    MascotTopic.RESYNC -> R.string.mascot_intro_resync
}

/**
 * Her line as it types out: the whole text laid out from the first frame, the
 * part not yet shown transparent (the bubble never grows, no word jumps lines);
 * TalkBack reads the whole line.
 */
fun typedText(text: String, count: Int, hidden: androidx.compose.ui.graphics.Color): androidx.compose.ui.text.AnnotatedString {
    val cut = Talk.cut(text, count)
    return androidx.compose.ui.text.buildAnnotatedString {
        append(text)
        if (cut < text.length) addStyle(androidx.compose.ui.text.SpanStyle(color = hidden), cut, text.length)
    }
}
