package com.allbtimer.overlay

import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.gestures.ScrollScope
import androidx.compose.foundation.gestures.ScrollableDefaults
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.gestures.drag
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.SliderState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isAltPressed
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.input.pointer.util.addPointerInputChange
import androidx.compose.ui.input.pointer.AwaitPointerEventScope
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerId
import androidx.compose.ui.input.pointer.changedToUpIgnoreConsumed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.unit.LayoutDirection
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import kotlin.math.ceil
import kotlin.math.floor
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch

/*
 * The rule of every drag that shows its value live: only a real lift stores it, with the lift's own
 * place (it can lie past the last move). A cancelled touch, a lost window focus, the screen paused
 * or the control gone puts the stored value back, and the finger still down moves nothing more.
 */

/** Runs [act] when the screen is paused, its window loses the focus, or this leaves the composition. */
@Composable
internal fun OnInterrupted(act: () -> Unit) {
    val run by rememberUpdatedState(act)
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        val pause = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_PAUSE) run() }
        lifecycle.addObserver(pause)
        onDispose {
            lifecycle.removeObserver(pause)
            run()
        }
    }
    val focused = LocalWindowInfo.current.isWindowFocused
    LaunchedEffect(focused) { if (!focused) run() }
}

/** [drag] whose real lift moves to its own place too; false when the touch was cancelled or taken over. */
internal suspend fun AwaitPointerEventScope.dragToLift(id: PointerId, onMove: (Offset) -> Unit): Boolean {
    val lifted = drag(id) {
        it.consume()
        onMove(it.position)
    }
    if (lifted) currentEvent.changes.firstOrNull { it.changedToUpIgnoreConsumed() }?.let { onMove(it.position) }
    return lifted
}

/** Steps in one Page Up / Page Down. */
private const val PAGE = 10

/**
 * One slider's edit. Material finishes a slider the same way for a lift and for a cancelled touch,
 * and drops the lift's own place, so [watch] follows the finger beside it.
 */
@OptIn(ExperimentalMaterial3Api::class)
internal class SliderEdit {
    var onChange: (Float) -> Unit = {}
    var onFinish: () -> Unit = {}
    var onCancel: () -> Unit = {}

    /** Material's own state (seen by its track). */
    var slider: SliderState? = null

    private var finger = false
    private var moved = false

    /** The touch is void: whatever Material still reports of it is ignored. */
    private var void = false

    /** From the last move to the lift, in the slider's direction. */
    private var rest = 0f

    fun change(value: Float) {
        if (void) return
        moved = true
        // Material skips a value equal to the last one drawn: several moves in one frame that end
        // where they began would keep the one between.
        slider?.value = value
        onChange(value)
    }

    fun finish() {
        if (void) return
        // Finished with no lift: cancelled (Material hears of it before [watch] does).
        if (finger) return drop()
        if (rest != 0f) slider?.dispatchRawDelta(rest)
        rest = 0f
        moved = false
        onFinish()
    }

    /**
     * A key's step, stored at once like a step button's press: Right / Left one [step] (turned round
     * in right-to-left), Page Up / Page Down ten, Home / End the limits. Up and Down stay the focus's.
     */
    fun key(event: KeyEvent, range: ClosedFloatingPointRange<Float>, step: Float, direction: LayoutDirection): Boolean {
        if (event.type != KeyEventType.KeyDown || event.isAltPressed || event.isCtrlPressed || event.isMetaPressed) return false
        val now = slider?.value ?: return false
        val right = if (direction == LayoutDirection.Rtl) -1 else 1
        val by = when (event.key) {
            Key.DirectionRight -> right
            Key.DirectionLeft -> -right
            Key.PageUp -> PAGE
            Key.PageDown -> -PAGE
            Key.MoveHome, Key.MoveEnd -> 0
            else -> return false
        }
        // The finger has the slider: its own end stores.
        if (finger) return true
        val next = when (event.key) {
            Key.MoveHome -> range.start
            Key.MoveEnd -> range.endInclusive
            else -> {
                // From the step shown and stored: a drag leaves the slider between two, and halves round
                // away from zero as the core's calibration does.
                val at = (now - range.start) / step
                val from = if (now < 0) ceil(at - 0.5f) else floor(at + 0.5f)
                (range.start + (from + by) * step).coerceIn(range)
            }
        }
        if (next == now) return true
        void = false
        rest = 0f
        change(next)
        finish()
        return true
    }

    fun drop() {
        if (finger) void = true
        rest = 0f
        if (!moved) return
        moved = false
        onCancel()
    }

    fun watch(direction: LayoutDirection) = Modifier.pointerInput(direction) {
        coroutineScope {
            var settling: Job? = null
            awaitEachGesture {
                var last = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                settling?.cancel()
                finger = true
                void = false
                rest = 0f
                while (true) {
                    val changes = awaitPointerEvent(PointerEventPass.Initial).changes
                    if (changes.any { it.pressed }) {
                        // With several fingers Material follows one of those still down.
                        last = changes.firstOrNull { it.id == last.id && it.pressed } ?: changes.first { it.pressed }
                        continue
                    }
                    // Compose delivers a cancelled touch as an up already consumed.
                    if (changes.any { it.isConsumed }) {
                        drop()
                    } else {
                        val dx = (changes.firstOrNull { it.id == last.id }?.position?.x ?: last.position.x) - last.position.x
                        rest = if (direction == LayoutDirection.Rtl) -dx else dx
                    }
                    finger = false
                    break
                }
                // Material reports the end of a drag from a coroutine of its own, within the frame.
                settling = launch {
                    repeat(2) { withFrameNanos {} }
                    void = false
                    rest = 0f
                }
            }
        }
    }
}

@Composable
internal fun rememberSliderEdit(onChange: (Float) -> Unit, onFinish: () -> Unit, onCancel: () -> Unit): SliderEdit {
    val edit = remember { SliderEdit() }
    val change by rememberUpdatedState(onChange)
    val finish by rememberUpdatedState(onFinish)
    val cancel by rememberUpdatedState(onCancel)
    remember(edit) {
        edit.onChange = { change(it) }
        edit.onFinish = { finish() }
        edit.onCancel = { cancel() }
    }
    OnInterrupted(edit::drop)
    return edit
}

/**
 * Foundation 1.7's verticalScroll ignores mouse drags (the sheet takes them), and grabs
 * the next down during a fling or edge stretch. Give the body first claim after slop,
 * behind its controls but inside verticalScroll, which still handles wheel, keys, focus
 * and accessibility. Run the usual decay separately so a down can stop it without
 * consuming the button press. A drag at either limit belongs here too.
 */
@Composable
internal fun Modifier.sheetDrag(scroll: ScrollState): Modifier {
    val scope = rememberCoroutineScope()
    val decay = ScrollableDefaults.flingBehavior()
    val motion = remember(scroll) {
        object : ScrollScope {
            var fling: Job? = null
            override fun scrollBy(pixels: Float) = scroll.dispatchRawDelta(pixels)
        }
    }
    return pointerInput(motion) {
        val tracker = VelocityTracker()
        val max = viewConfiguration.maximumFlingVelocity
        coroutineScope {
            launch(start = CoroutineStart.UNDISPATCHED) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                    motion.fling?.cancel()
                    tracker.resetTracking()
                    tracker.addPointerInputChange(down)
                    do {
                        val change = awaitPointerEvent(PointerEventPass.Initial).changes.firstOrNull { it.id == down.id } ?: break
                        tracker.addPointerInputChange(change)
                    } while (change.pressed)
                }
            }
            // Register the fling on the up itself. draggable's deferred onDragStopped
            // can otherwise start it *after* the next down has tried to cancel it.
            detectVerticalDragGestures(
                onVerticalDrag = { _, dy -> motion.scrollBy(-dy) },
                onDragEnd = {
                    val velocity = tracker.calculateVelocity(Velocity(max, max))
                    motion.fling = scope.launch { with(decay) { motion.performFling(-velocity.y) } }
                },
            )
        }
    }
}

/**
 * Blocks every leftover nested scroll and fling (touch, mouse drag, mouse wheel, keyboard) from
 * moving or dismissing a [androidx.compose.material3.ModalBottomSheet].
 */
internal fun Modifier.blockSheetScrollDismiss(): Modifier = nestedScroll(BlockSheetScroll)

private object BlockSheetScroll : NestedScrollConnection {
    override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset = available
    override suspend fun onPostFling(consumed: Velocity, available: Velocity): Velocity = available
}

/**
 * Tracks where a sheet pointer gesture began ([HEADER] vs [BODY]) and how far the sheet was
 * pulled so only a clear long pull starting on the drag handle or header can dismiss the sheet.
 * Scrolling inside the body never closes it; a short pull springs back; Done, Back and scrim taps
 * bypass this guard because no sheet gesture is active.
 */
internal class SheetDismissGuard {
    enum class Zone { NONE, HEADER, BODY }

    var zone: Zone = Zone.NONE
    var sheetHeightPx: Float = 0f
    var startOffsetPx: Float = Float.NaN

    fun allowDragDismiss(currentOffsetPx: Float?, minPullPx: Float): Boolean {
        if (zone == Zone.NONE) return true
        if (zone == Zone.BODY) return false
        val offset = currentOffsetPx ?: return false
        if (startOffsetPx.isNaN()) return false
        val pulled = (offset - startOffsetPx).coerceAtLeast(0f)
        val threshold = dismissThresholdPx(sheetHeightPx, minPullPx)
        return pulled >= threshold
    }

    companion object {
        /** Clear long pull: at least 35% of the sheet height (and at least [minPullPx]), capped at 50% so short landscape sheets stay dismissible. */
        fun dismissThresholdPx(sheetHeightPx: Float, minPullPx: Float): Float {
            if (sheetHeightPx <= 0f) return minPullPx
            return minOf(maxOf(sheetHeightPx * 0.35f, minPullPx), sheetHeightPx * 0.50f)
        }
    }
}

@Composable
internal fun Modifier.trackSheetZone(
    guard: SheetDismissGuard,
    zone: SheetDismissGuard.Zone,
    currentOffsetPx: () -> Float?,
): Modifier = pointerInput(guard, zone) {
    coroutineScope {
        var clearJob: Job? = null
        awaitEachGesture {
            awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
            clearJob?.cancel()
            guard.zone = zone
            guard.startOffsetPx = currentOffsetPx() ?: Float.NaN
            do {
                val pressed = awaitPointerEvent(PointerEventPass.Initial).changes.any { it.pressed }
            } while (pressed)
            val offset = currentOffsetPx()
            val base = guard.startOffsetPx
            if (offset == null || base.isNaN() || offset <= base + 1f) {
                if (guard.zone == zone) guard.zone = SheetDismissGuard.Zone.NONE
            } else {
                // Allow AnchoredDraggableState.settle() to read the zone on lift, then clear so
                // a subsequent scrim tap is never blocked.
                clearJob = launch {
                    repeat(2) { withFrameNanos {} }
                    if (guard.zone == zone) guard.zone = SheetDismissGuard.Zone.NONE
                }
            }
        }
    }
}
