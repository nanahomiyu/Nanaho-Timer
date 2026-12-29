package com.allbtimer.overlay

import android.content.Context
import android.hardware.display.DisplayManager
import android.os.Handler
import android.os.Looper
import android.view.Display
import android.view.WindowManager
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.SwapHoriz
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.error
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

internal const val POSITION_MAP_TAG = "position_map"

/**
 * Where the floating timer sits (Android only), one place per orientation:
 * the lock (on by default: taps pass through), which orientation to edit, a
 * map of that screen with the box to scale (tap or drag to place it), a
 * four-way pad (1 px per tap, faster while held), the box's top-left corner
 * as two fields, centre and reset. A tap, a centre or a reset is stored at once;
 * a hold or a map drag moves live and is stored on release; a typed coordinate
 * moves and is stored when its edit ends. A running overlay in the edited
 * orientation moves with it ([OverlayPositionBus]), and a drag or the in-game
 * pad comes back the same way.
 *
 * [screen] and [box] can override the device screen and the overlay's
 * measured box.
 */
@Composable
internal fun PositionCard(state: SetupState, screen: PlacementScreen? = null, box: Pair<Int, Int>? = null) {
    SetupCard {
        CardTitle(stringResource(R.string.position_title))
        Spacer(Modifier.height(4.dp))
        PositionEditor(state, screen, box)
    }
}

@Composable
private fun placementScreen(screen: PlacementScreen?): PlacementScreen {
    val context = LocalContext.current
    val configuration = LocalConfiguration.current
    return screen ?: displayRotation(context).let { rotation -> remember(configuration, rotation) { currentScreen(context) } }
}

@Composable
private fun measuredBox(state: SetupState): Pair<Int, Int> {
    val context = LocalContext.current
    val offsets = state.shownOffsets
    // Only the timer face affects the overlay box's geometry; color/opacity slider drags do not.
    return remember(state.overlayLook.font, state.scale.roundToInt(), offsets, state.offsetLayout, state.offsetTags, state.rhythm, state.showMs) {
        measureOverlayBox(context, state, offsets)
    }
}

/** Fit the unconstrained overlay measurement into [screen]'s safe travel area, matching [OverlayBox]. */
internal fun fittedOverlayBox(natural: Pair<Int, Int>, screen: PlacementScreen): Pair<Int, Int> {
    val fit = fitOverlayBox(natural.first, natural.second, screen.areaW, screen.areaH)
    return fit.width to fit.height
}

/** Like the map, show the service's real coordinates while it is running. */
@Composable
internal fun positionSummary(state: SetupState, screen: PlacementScreen?, holdMeasurement: Boolean = false): String {
    val live = OverlayPositionBus.live.collectAsStateWithLifecycle().value
    val current = placementScreen(screen)
    val origin = if (live != null) Origin(live.x, live.y) else {
        var cachedBox by remember { mutableStateOf<Pair<Int, Int>?>(null) }
        val natural = if (holdMeasurement && cachedBox != null) {
            cachedBox!!
        } else {
            measuredBox(state).also { cachedBox = it }
        }
        val (w, h) = fittedOverlayBox(natural, current)
        val top = OverlayPlacement.portraitTopPx(LocalContext.current.resources.displayMetrics.density)
        OverlayPlacement.origin(state.position(current.landscape), current, w, h, top)
    }
    val orientation = stringResource(if (live?.landscape ?: current.landscape) R.string.nudge_landscape else R.string.nudge_portrait)
    return "$orientation · ${stringResource(R.string.nudge_x)} ${origin.x}  ${stringResource(R.string.nudge_y)} ${origin.y}"
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun PositionEditor(state: SetupState, screen: PlacementScreen?, box: Pair<Int, Int>? = null) {
    val context = LocalContext.current
    val current = placementScreen(screen)
    // Starts on the device's orientation and follows it when it turns (not saved: a restored
    // choice would show the other orientation after a turn).
    var landscape by remember(current.landscape) { mutableStateOf(current.landscape) }
    val s = current.forOrientation(landscape)
    val live = OverlayPositionBus.live.collectAsStateWithLifecycle().value
    val (boxW, boxH) = when {
        live?.landscape == landscape -> live.boxW to live.boxH
        box != null -> fittedOverlayBox(box, s)
        else -> fittedOverlayBox(measuredBox(state), s)
    }
    val top = OverlayPlacement.portraitTopPx(context.resources.displayMetrics.density)
    // Read when an action runs, never kept from a composition: the tap that presses a button has
    // just saved the number being typed (endEditingOnTapOutside).
    fun placeNow() = OverlayPlacement.origin(state.position(landscape), s, boxW, boxH, top)
    // The numbers show where a running box really is (a drag in progress included).
    val stored = placeNow()
    val shownX = if (live?.landscape == landscape) live.x else stored.x
    val shownY = if (live?.landscape == landscape) live.y else stored.y
    val xRange = OverlayPlacement.xRange(s, boxW)
    val yRange = OverlayPlacement.yRange(s, boxH)
    // A held arrow or a map drag moves live (store = false) and is stored once on release.
    fun moveTo(x: Int, y: Int, store: Boolean = true) {
        val cx = OverlayPlacement.clampX(x, s, boxW)
        val cy = OverlayPlacement.clampY(y, s, boxH)
        val fractions = OverlayPlacement.fractions(cx, cy, s, boxW, boxH)
        // By the pixel: the default place has no fractions of its own to compare with.
        val back = OverlayPlacement.origin(state.storedPosition(landscape), s, boxW, boxH, top).let { it.x == cx && it.y == cy }
        if (store) state.setPosition(landscape, fractions, back) else state.movePosition(landscape, fractions, back)
    }
    val nudge: (Int, Int) -> Unit = { dx, dy -> placeNow().let { moveTo(it.x + dx, it.y + dy, store = false) } }
    // The screen stopping mid-hold (or the card leaving) still stores where the box got to.
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle, state) {
        val stop = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_STOP) state.commitPosition() }
        lifecycle.addObserver(stop)
        onDispose {
            lifecycle.removeObserver(stop)
            state.commitPosition()
        }
    }

    SwitchRow(
        label = stringResource(R.string.position_lock_label),
        hint = stringResource(R.string.position_lock_hint),
        checked = state.locked,
        onChange = state::setLockedPosition,
    )
    Spacer(Modifier.height(10.dp))
    RowLabel(stringResource(R.string.nudge_orientation))
    Spacer(Modifier.height(6.dp))
    Segmented(
        options = listOf(true to stringResource(R.string.nudge_landscape), false to stringResource(R.string.nudge_portrait)),
        selected = landscape,
        onSelect = { landscape = it },
    )
    Spacer(Modifier.height(12.dp))
    ScreenMap(s, boxW, boxH, shownX, shownY, onPlace = { x, y -> moveTo(x - boxW / 2, y - boxH / 2, store = false) }, onRelease = state::commitPosition, onCancel = state::dropPosition)
    Spacer(Modifier.height(6.dp))
    Hint(stringResource(R.string.nudge_map_hint))
    Spacer(Modifier.height(12.dp))
    FlowRow(
        Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        NudgeCross(
            left = shownX > xRange.first,
            right = shownX < xRange.last,
            up = shownY > yRange.first,
            down = shownY < yRange.last,
            onStep = nudge,
            onRelease = state::commitPosition,
        )
        val yFocus = remember { FocusRequester() }
        // Room for the selection handles that hang under a field.
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            CoordinateField(stringResource(R.string.nudge_x), shownX, xRange, next = yFocus) { moveTo(it, placeNow().y) }
            CoordinateField(stringResource(R.string.nudge_y), shownY, yRange, Modifier.focusRequester(yFocus)) { moveTo(placeNow().x, it) }
        }
    }
    Spacer(Modifier.height(6.dp))
    Hint(stringResource(R.string.nudge_coords_hint))
    Spacer(Modifier.height(12.dp))
    ActionButton(
        onClick = {
            val currentPos = state.position(landscape)
            val yNow = placeNow().y
            val fractions = OverlayPlacement.centredFractions(currentPos, yNow, s)
            val centered = OverlayPlacement.origin(fractions, s, boxW, boxH, top)
            val back = OverlayPlacement.origin(state.storedPosition(landscape), s, boxW, boxH, top).let {
                it.x == centered.x && it.y == centered.y
            }
            state.setPosition(landscape, fractions, back)
        },
        kind = ButtonKind.SECONDARY,
        enabled = stored.x != OverlayPlacement.centreX(s, boxW),
        modifier = Modifier.fillMaxWidth(),
    ) {
        ButtonIcon(Icons.Filled.SwapHoriz)
        Text(stringResource(R.string.nudge_centre), style = MaterialTheme.typography.labelLarge)
    }
    Spacer(Modifier.height(8.dp))
    ResetButton(stringResource(R.string.position_reset), enabled = state.position(landscape) != null) { state.resetPosition(landscape) }
}

/**
 * The default display's rotation, kept current. Turning between landscape and reverse
 * landscape (90 <-> 270) is no configuration change, but it moves the cutout and a side
 * navigation bar to the other edge (the overlay service follows the display the same way).
 */
@Composable
private fun displayRotation(context: Context): Int {
    val displays = remember(context) { context.getSystemService(DisplayManager::class.java) }
    var rotation by remember { mutableIntStateOf(displays.getDisplay(Display.DEFAULT_DISPLAY)?.rotation ?: 0) }
    DisposableEffect(displays) {
        val watch = object : DisplayManager.DisplayListener {
            override fun onDisplayAdded(displayId: Int) = Unit
            override fun onDisplayRemoved(displayId: Int) = Unit
            override fun onDisplayChanged(displayId: Int) {
                if (displayId == Display.DEFAULT_DISPLAY) displays.getDisplay(displayId)?.let { rotation = it.rotation }
            }
        }
        displays.registerDisplayListener(watch, Handler(Looper.getMainLooper()))
        onDispose { displays.unregisterDisplayListener(watch) }
    }
    return rotation
}

/** The device's screen now (the overlay service reads the same display). */
@Suppress("DEPRECATION")
internal fun currentScreen(context: Context): PlacementScreen =
    PlacementScreen.of(context, context.getSystemService(WindowManager::class.java).defaultDisplay)

/**
 * The overlay box's size for the current settings, measured on the same view
 * the overlay draws ([OverlayHudView]) with a two-digit-minute readout.
 */
private fun measureOverlayBox(context: Context, state: SetupState, offsets: List<Long>): Pair<Int, Int> {
    val hud = OverlayHudView(context)
    hud.applyScale(state.scale.roundToInt())
    hud.applyLook(liveLookFor(context, state.overlayLook, Customization.SURFACE_OVERLAY))
    val n = offsets.size
    val tags = if (NanahoCore.offsetTagsVisible(state.offsetTags.toLong(), n.toLong(), Customization.SURFACE_OVERLAY)) {
        offsets.map(LiveLook::offsetTag)
    } else {
        null
    }
    hud.configureOffsets(n, state.offsetLayout == Customization.OFFSET_LAYOUT_SIDES, tags)
    hud.setRhythm(state.rhythm)
    hud.render(if (state.showMs) "00:00:00" else "00:00")
    for (i in 0 until n) hud.renderOffsetValue(i, "00")
    hud.measureNatural()
    return hud.measuredWidth to hud.measuredHeight
}

/**
 * The edited screen to scale (its real aspect ratio, the cutout shaded) with
 * the box at its place. A tap puts the box's centre under the finger, and a
 * drag that starts on the box carries it (coarse placement; the pad and the
 * fields are exact). Any other drag scrolls the page.
 */
@Composable
private fun ScreenMap(s: PlacementScreen, boxW: Int, boxH: Int, x: Int, y: Int, onPlace: (Int, Int) -> Unit, onRelease: () -> Unit, onCancel: () -> Unit) {
    val c = LocalSetupColors.current
    val place by rememberUpdatedState(onPlace)
    val release by rememberUpdatedState(onRelease)
    val cancel by rememberUpdatedState(onCancel)
    // The box is carried by the finger; cleared early when the drag is interrupted.
    val carried = remember { booleanArrayOf(false) }
    fun drop() {
        if (carried[0]) cancel()
        carried[0] = false
    }
    OnInterrupted(::drop)
    val boxX by rememberUpdatedState(x)
    val boxY by rememberUpdatedState(y)
    val label = stringResource(R.string.nudge_map)
    val aspect = s.width.toFloat() / s.height
    val frame = Modifier
        .then(if (s.landscape) Modifier.fillMaxWidth() else Modifier.height(240.dp))
        .aspectRatio(aspect)
    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
        Canvas(
            frame
                .testTag(POSITION_MAP_TAG)
                .semantics { contentDescription = label }
                .pointerInput(s, boxW, boxH) {
                    fun at(o: Offset) = place((o.x * s.width / size.width).roundToInt(), (o.y * s.height / size.height).roundToInt())
                    awaitEachGesture {
                        val down = awaitFirstDown()
                        val k = size.width.toFloat() / s.width
                        // The box with a finger's margin: tiny on the map, so grabbing it is generous.
                        val grab = 16.dp.toPx()
                        val onBox = down.position.x in (boxX * k - grab)..(boxX * k + maxOf(boxW * k, 3.dp.toPx()) + grab) &&
                            down.position.y in (boxY * k - grab)..(boxY * k + maxOf(boxH * k, 3.dp.toPx()) + grab)
                        var moved = false
                        try {
                            while (true) {
                                val event = awaitPointerEvent()
                                val change = event.changes.firstOrNull { it.id == down.id } ?: break
                                if (moved && !carried[0]) break
                                // A scroll of the page took it: nothing was placed.
                                if (change.isConsumed) break
                                if (!change.pressed) {
                                    if (!moved || onBox) {
                                        carried[0] = false
                                        at(change.position)
                                        release()
                                    }
                                    break
                                }
                                if (!moved && (change.position - down.position).getDistance() > viewConfiguration.touchSlop) {
                                    // Off the box a drag is the page's scroll.
                                    if (!onBox) break
                                    moved = true
                                    carried[0] = true
                                }
                                if (moved) {
                                    change.consume()
                                    at(change.position)
                                }
                            }
                        } finally {
                            // Cancelled or taken over: nothing is stored.
                            drop()
                        }
                    }
                }
                // Inside the gesture: a tap in the very corner still places the timer there.
                .clip(RoundedCornerShape(10.dp)),
        ) {
            val k = size.width / s.width
            val r = CornerRadius(10.dp.toPx())
            drawRoundRect(c.surf3, size = size, cornerRadius = r)
            // The cutout's safe insets: the box never goes there.
            val shade = c.ink4.copy(alpha = 0.35f)
            if (s.cutLeft > 0) drawRect(shade, Offset.Zero, Size(s.cutLeft * k, size.height))
            if (s.cutTop > 0) drawRect(shade, Offset.Zero, Size(size.width, s.cutTop * k))
            if (s.cutRight > 0) drawRect(shade, Offset(size.width - s.cutRight * k, 0f), Size(s.cutRight * k, size.height))
            if (s.cutBottom > 0) drawRect(shade, Offset(0f, size.height - s.cutBottom * k), Size(size.width, s.cutBottom * k))
            drawRoundRect(c.line2, size = size, cornerRadius = r, style = Stroke(1.dp.toPx()))
            val minSide = 3.dp.toPx()
            val bw = maxOf(boxW * k, minSide)
            val bh = maxOf(boxH * k, minSide)
            drawRect(c.accent, Offset(x * k, y * k), Size(bw, bh))
            drawRect(Color.White.copy(alpha = 0.7f), Offset(x * k, y * k), Size(bw, bh), style = Stroke(1.dp.toPx()))
        }
    }
}

/**
 * Up / left / right / down in a cross. A press moves 1 px; holding repeats faster
 * ([OverlayPlacement.holdStep]); [onRelease] ends the press (the place is stored then).
 */
@Composable
private fun NudgeCross(left: Boolean, right: Boolean, up: Boolean, down: Boolean, onStep: (Int, Int) -> Unit, onRelease: () -> Unit) {
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        NudgeButton(R.string.nudge_up, 0f, up, onRelease) { onStep(0, -it) }
        Row {
            NudgeButton(R.string.nudge_left, 270f, left, onRelease) { onStep(-it, 0) }
            Spacer(Modifier.size(48.dp))
            NudgeButton(R.string.nudge_right, 90f, right, onRelease) { onStep(it, 0) }
        }
        NudgeButton(R.string.nudge_down, 180f, down, onRelease) { onStep(0, it) }
    }
}

@Composable
private fun NudgeButton(label: Int, turn: Float, enabled: Boolean, onRelease: () -> Unit, onStep: (Int) -> Unit) {
    val scheme = MaterialTheme.colorScheme
    val step by rememberUpdatedState(onStep)
    val release by rememberUpdatedState(onRelease)
    val text = stringResource(label)
    Box(
        Modifier
            .size(48.dp)
            .semantics {
                role = Role.Button
                contentDescription = text
                if (!enabled) disabled()
                onClick { step(1); release(); true }
            }
            .pointerInput(enabled) {
                if (!enabled) return@pointerInput
                coroutineScope {
                    val scope = this
                    awaitEachGesture {
                        // A tap steps 1 px on release and a hold repeats; a press that
                        // turns into the page's scroll moves nothing (a scroll that started
                        // on an arrow used to nudge the timer).
                        val down = awaitFirstDown()
                        var held = false
                        val repeat = scope.launch {
                            // Held time on the frame clock, counted from the first frame after the press.
                            var first = -1L
                            while (isActive) {
                                val ms = withFrameMillis { t ->
                                    if (first < 0) first = t
                                    t - first
                                }
                                val n = OverlayPlacement.holdStep(ms)
                                if (n > 0) {
                                    held = true
                                    step(n)
                                }
                            }
                        }
                        var tap = false
                        try {
                            while (true) {
                                val change = awaitPointerEvent().changes.firstOrNull { it.id == down.id } ?: break
                                if (change.isConsumed) break
                                if (!change.pressed) {
                                    tap = !held
                                    break
                                }
                                if (held) change.consume()
                                else if ((change.position - down.position).getDistance() > viewConfiguration.touchSlop) break
                            }
                        } finally {
                            // Released, cancelled, scrolled, or the arrow disabled at its edge:
                            // the place is stored once, here, if anything moved.
                            repeat.cancel()
                            if (tap) step(1)
                            if (tap || held) release()
                        }
                    }
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier.size(44.dp).background(scheme.secondaryContainer.copy(alpha = if (enabled) 1f else DISABLED), CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                Icons.Filled.KeyboardArrowUp,
                contentDescription = null,
                tint = if (enabled) scheme.onSecondaryContainer else scheme.onSurface.copy(alpha = DISABLED),
                modifier = Modifier.size(26.dp).rotate(turn),
            )
        }
    }
}

/**
 * One coordinate: digits only, its range above it. The edit ends on Done or when focus leaves the
 * field ([FieldEdit]): a valid value inside [range] then moves and stores the box (once: typing
 * 120 no longer hops the overlay to 1 and 12 and stores each), an empty or
 * out-of-range one goes back to the box's value. While typing, an invalid value
 * shows the field error.
 */
@Composable
private fun CoordinateField(
    label: String,
    value: Int,
    range: IntRange,
    modifier: Modifier = Modifier,
    next: FocusRequester? = null,
    onValue: (Int) -> Unit,
) {
    val scheme = MaterialTheme.colorScheme
    val focus = LocalFocusManager.current
    val interaction = remember { MutableInteractionSource() }
    val edit = remember { FieldEdit<Unit>() }
    // Only what is being typed lives here; otherwise the field shows the box's place, which also
    // wins when the box moves from elsewhere (a held arrow).
    var draft by remember(value) {
        edit.drop()
        mutableStateOf<String?>(null)
    }
    val text = draft ?: value.toString()
    var caret by remember { mutableStateOf(TextFieldValue(text)) }
    val field = if (caret.text == text) caret else TextFieldValue(text, TextRange(text.length))
    var focused by remember { mutableStateOf(false) }
    // Typing replaces the number the field opens with.
    LaunchedEffect(focused) { if (focused) caret = TextFieldValue(text, TextRange(0, text.length)) }
    val leave = { if (next != null) next.requestFocus() else focus.clearFocus() }
    val invalid = OverlayPlacement.parseCoordinate(text, range) == null
    val message = stringResource(R.string.nudge_invalid, range.first, range.last)
    edit.Follow(
        save = {
            val typed = draft?.let { OverlayPlacement.parseCoordinate(it, range) }
            draft = null
            if (typed != null) onValue(typed)
        },
        restore = { draft = null },
    )
    // The range above, not below: the selection handles hang under the field and hid it.
    Column(Modifier.editZone().revealRefusal(invalid), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(
            "${range.first}-${range.last}",
            style = numStyle(13f, androidx.compose.ui.text.font.FontWeight.Normal),
            color = scheme.onSurfaceVariant,
            softWrap = false,
            modifier = Modifier.padding(start = 24.dp + 12.dp),
        )
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(label, style = numStyle(16f), color = scheme.onSurface, modifier = Modifier.widthIn(min = 24.dp))
            BasicTextField(
                value = field,
                onValueChange = { typed ->
                    caret = typed.cleaned { raw -> raw.filter { it in '0'..'9' }.take(6) }
                    if (caret.text != text) {
                        edit.begin(Unit)
                        draft = caret.text
                    }
                },
                singleLine = true,
                textStyle = numStyle(16f).copy(color = scheme.onSurface),
                interactionSource = interaction,
                cursorBrush = SolidColor(if (invalid) scheme.error else scheme.primary),
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number, imeAction = if (next == null) ImeAction.Done else ImeAction.Next),
                keyboardActions = KeyboardActions(onNext = { leave() }, onDone = { leave() }),
                modifier = modifier
                    .fieldKeys(
                        onEnter = leave,
                        onEscape = {
                            edit.restore()
                            focus.clearFocus()
                        },
                    )
                    .widthIn(min = 104.dp, max = 120.dp)
                    .onFocusChanged {
                        if (!it.isFocused) edit.save()
                        focused = it.isFocused
                    }
                    .semantics {
                        contentDescription = label
                        if (invalid) error(message)
                    },
                decorationBox = { inner -> CompactField(text, interaction, inner, isError = invalid) },
            )
        }
        if (invalid) Text(message, style = MaterialTheme.typography.bodySmall, color = scheme.error, modifier = Modifier.padding(top = 10.dp).widthIn(max = 200.dp))
    }
}
