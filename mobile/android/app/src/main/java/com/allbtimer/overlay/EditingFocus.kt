package com.allbtimer.overlay

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusManager
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner

/*
 * A tap outside the text being edited ends the edit (the field loses focus and
 * the keyboard closes). Compose keeps a text field focused wherever the finger
 * lands, so the setup screen's root watches every tap (never consuming it) and
 * clears the focus unless the tap is inside an edit zone: the row being edited
 * (an offset row with its sign toggle, a time or window segment, the
 * target field with its Add), so a control that belongs to the edit keeps the
 * keyboard up. A drag (a scroll) is not a tap and keeps it too.
 */

/** Every edit zone on the screen (their layout coordinates, by owner). */
class EditZones {
    private val zones = LinkedHashMap<Any, LayoutCoordinates>()

    internal fun put(owner: Any, at: LayoutCoordinates) {
        zones[owner] = at
    }

    internal fun remove(owner: Any) {
        zones.remove(owner)
    }

    /** Whether a window position is inside any zone. */
    fun contains(windowPos: Offset): Boolean =
        zones.values.any { it.isAttached && it.boundsInWindow().contains(windowPos) }
}

val LocalEditZones = staticCompositionLocalOf<EditZones?> { null }

/** Marks this element as part of an edit: a tap on it never ends editing. */
@Composable
fun Modifier.editZone(): Modifier {
    val zones = LocalEditZones.current ?: return this
    val owner = remember { Any() }
    DisposableEffect(zones, owner) { onDispose { zones.remove(owner) } }
    return this.onGloballyPositioned { zones.put(owner, it) }
}

/**
 * The root's watcher: a tap (down and up within the touch slop) outside every
 * edit zone clears the focus. It runs before the children (they still get
 * the tap: a field tapped next takes the focus after this clears it).
 */
fun Modifier.endEditingOnTapOutside(zones: EditZones, focus: FocusManager): Modifier {
    var root: LayoutCoordinates? = null
    return this
        .onGloballyPositioned { root = it }
        .pointerInput(zones, focus) {
            awaitEachGesture {
                val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                val at = root?.takeIf { it.isAttached }?.localToWindow(down.position) ?: return@awaitEachGesture
                if (zones.contains(at)) return@awaitEachGesture
                val slop = viewConfiguration.touchSlop
                while (true) {
                    val ev = awaitPointerEvent(PointerEventPass.Initial)
                    val ch = ev.changes.firstOrNull { it.id == down.id } ?: break
                    if ((ch.position - down.position).getDistance() > slop) break
                    if (!ch.pressed) {
                        focus.clearFocus()
                        break
                    }
                }
            }
        }
}

/**
 * One field's edit, from its first change until it is left. The same rule for every number and
 * code field: Enter, losing the focus, the field going away (a closed sheet, a rotation) and the
 * screen stopping each save it, once; Escape puts back what was there and saves nothing. A field
 * nobody typed in has nothing to save, so leaving it can never bring an older value back.
 *
 * In the battle time and the target window a completed number (two digits, a paste), a step and a
 * preset are stored at once and end the edit: Escape there only drops digits still to be completed.
 */
internal class FieldEdit<T> {
    private class Open<T>(val was: T)

    private var open: Open<T>? = null
    private var onSave: () -> Unit = {}
    private var onRestore: (T) -> Unit = {}

    /** The text is about to change; [was] is what Escape puts back (only the first change counts). */
    fun begin(was: T) {
        if (open == null) open = Open(was)
    }

    fun save() {
        if (open == null) return
        open = null
        onSave()
    }

    fun restore() {
        val was = open ?: return
        open = null
        onRestore(was.was)
    }

    /** The value changed from outside (a held arrow, a preset): what was typed is void. */
    fun drop() {
        open = null
    }

    /**
     * Remembers what saving and restoring do now. Plain assignments on every composition, on
     * purpose: rememberUpdatedState compares, and two references to one local function are equal
     * whatever they captured, so it kept the first and leaving the field stored a stale value.
     */
    @Composable
    fun Follow(save: () -> Unit, restore: (T) -> Unit) {
        SideEffect {
            onSave = save
            onRestore = restore
        }
        val lifecycle = LocalLifecycleOwner.current.lifecycle
        DisposableEffect(lifecycle) {
            val stop = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_STOP) this@FieldEdit.save() }
            lifecycle.addObserver(stop)
            onDispose {
                lifecycle.removeObserver(stop)
                this@FieldEdit.save()
            }
        }
    }
}

/**
 * A keyboard's keys in a text field. A single-line field turns Enter into its IME action but
 * ignores the number pad's Enter, and Escape would travel on (the guide's root skips the guide).
 */
internal fun Modifier.fieldKeys(onEnter: () -> Unit, onEscape: () -> Unit): Modifier = editsText().onPreviewKeyEvent { e ->
    val action = when (e.key) {
        Key.NumPadEnter -> onEnter
        Key.Escape -> onEscape
        else -> null
    }
    if (action == null || e.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
    action()
    true
}

/** The edit with only what [clean] keeps of its text, the caret behind the same character. */
internal fun TextFieldValue.cleaned(clean: (String) -> String): TextFieldValue {
    val kept = clean(text)
    if (kept.length == text.length) return copy(text = kept)
    return TextFieldValue(kept, TextRange(minOf(clean(text.take(selection.end)).length, kept.length)))
}

/** The field scrolls itself into view. Include its AM/PM choice or the window error too. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun Modifier.revealEditor(): Modifier {
    var editing by remember { mutableStateOf(false) }
    val editor = remember { BringIntoViewRequester() }
    if (editing) {
        val bottom = WindowInsets.ime.getBottom(LocalDensity.current)
        LaunchedEffect(bottom) { if (bottom > 0) editor.bringIntoView() }
    }
    return bringIntoViewRequester(editor).onFocusChanged { editing = it.hasFocus }.focusGroup()
}

/**
 * On a field and the message under it: both come into view when the typed text is [refused] (the
 * field alone is what Compose keeps above the keyboard), and again as the keyboard rises.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun Modifier.revealRefusal(refused: Boolean): Modifier {
    var editing by remember { mutableStateOf(false) }
    val both = remember { BringIntoViewRequester() }
    if (editing && refused) {
        val bottom = WindowInsets.ime.getBottom(LocalDensity.current)
        LaunchedEffect(bottom) {
            // The message is laid out at the end of this frame.
            withFrameNanos {}
            both.bringIntoView()
        }
    }
    return bringIntoViewRequester(both).onFocusChanged { editing = it.hasFocus }
}
