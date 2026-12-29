package com.allbtimer.overlay

import android.annotation.SuppressLint
import android.view.KeyEvent
import android.view.KeyboardShortcutGroup
import android.view.Menu
import android.view.MotionEvent
import android.view.View
import android.view.Window
import androidx.activity.findViewTreeOnBackPressedDispatcherOwner
import androidx.compose.material.ripple.RippleAlpha
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.RippleConfiguration
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusEventModifierNode
import androidx.compose.ui.focus.FocusState
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.drawscope.ContentDrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.node.CompositionLocalConsumerModifierNode
import androidx.compose.ui.node.DrawModifierNode
import androidx.compose.ui.node.ModifierNodeElement
import androidx.compose.ui.node.currentValueOf
import androidx.compose.ui.node.invalidateDraw
import androidx.compose.ui.platform.AbstractComposeView
import androidx.compose.ui.platform.InspectorInfo
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.core.view.ViewCompat

/*
 * A ring means keyboard focus and nothing else. Android lets a mouse click or a window's first
 * focus put a control in focus too, so focus alone says nothing: the ring also asks whether the
 * person last moved with keys ([KeyNavigation]).
 */

/** Whether the last input was a key that moves the focus; any touch, click or wheel ends it. */
class KeyNavigation {
    var on by mutableStateOf(false)
        internal set

    /** A text field is being edited: arrows, Home and End move its caret, not the focus. */
    internal var editing = false

    internal fun key(key: Key) {
        when (key) {
            Key.Tab, Key.PageUp, Key.PageDown -> on = true
            Key.DirectionUp, Key.DirectionDown, Key.DirectionLeft, Key.DirectionRight,
            Key.MoveHome, Key.MoveEnd,
            -> if (!editing) on = true
        }
    }
}

val LocalKeyNavigation = staticCompositionLocalOf { KeyNavigation() }

/**
 * Escape is Back in every window over the setup page, on the full-screen timer and in practice: Android
 * sends no Back after it on every version and keyboard, and Compose's dialogs take it for nothing. For a
 * key nothing in the window took (a text field being edited has its own Escape). True when it was one;
 * [back] runs once for a held key.
 */
internal fun KeyEvent.escapeAsBack(back: () -> Unit): Boolean {
    if (keyCode != KeyEvent.KEYCODE_ESCAPE || action != KeyEvent.ACTION_DOWN) return false
    if (repeatCount == 0) back()
    return true
}

/**
 * Watches a window's keys and pointers, taking none but a dialog's or menu's Escape ([escapeAsBack]). Both ends of a key count: the press that
 * gives a window its first focus reaches no control, its release does. In a dialog, a sheet or a
 * menu a touch beside what this stands on (the scrim) counts too: [watchWindow]. Never over
 * native views: a ComposeView with any pointer input under the finger keeps the touch from them.
 */
@Composable
internal fun Modifier.watchKeys(): Modifier {
    val nav = LocalKeyNavigation.current
    return then(WindowTouches).onPreviewKeyEvent { nav.key(it.key); false }.pointerInput(nav) {
        awaitPointerEventScope {
            while (true) {
                val type = awaitPointerEvent(PointerEventPass.Initial).type
                if (type == PointerEventType.Press || type == PointerEventType.Scroll) nav.on = false
            }
        }
    }
}

/** A node, for the window it stands in: a menu's or a dialog's modifier is composed in the page's. */
private object WindowTouches : ModifierNodeElement<WindowTouchesNode>() {
    override fun create() = WindowTouchesNode()
    override fun update(node: WindowTouchesNode) = Unit
    override fun hashCode() = 1
    override fun equals(other: Any?) = other === this
    override fun InspectorInfo.inspectableProperties() {
        name = "windowTouches"
    }
}

private class WindowTouchesNode : Modifier.Node(), CompositionLocalConsumerModifierNode {
    private var stop = {}

    override fun onAttach() {
        stop = watchWindow(currentValueOf(LocalView), currentValueOf(LocalKeyNavigation))
    }

    override fun onDetach() = stop()
}

/**
 * Every touch of the dialog's or popup's own window ends the keyboard mode, wherever it lands, and an
 * Escape nothing in it took is its Back, wherever the focus is.
 */
@SuppressLint("ClickableViewAccessibility")
private fun watchWindow(view: View, nav: KeyNavigation): () -> Unit {
    val window = dialogWindow(view)
    if (window != null) {
        val own = window.callback ?: return {}
        val watch = WindowWatch(window, own, nav) { view.findViewTreeOnBackPressedDispatcherOwner()?.onBackPressedDispatcher?.onBackPressed() }
        window.callback = watch
        return { if (window.callback === watch) window.callback = own }
    }
    // A popup has no window callback; its root hears a touch outside it.
    val popup = view.rootView as? AbstractComposeView ?: return {}
    popup.setOnTouchListener { _, event ->
        if (event.actionMasked == MotionEvent.ACTION_DOWN || event.actionMasked == MotionEvent.ACTION_OUTSIDE) nav.on = false
        false
    }
    // Before API 28 Android itself sends Back after an Escape nobody took.
    val escape = ViewCompat.OnUnhandledKeyEventListenerCompat { _, event ->
        event.escapeAsBack {
            for (action in intArrayOf(KeyEvent.ACTION_DOWN, KeyEvent.ACTION_UP)) popup.dispatchKeyEvent(KeyEvent(action, KeyEvent.KEYCODE_BACK))
        }
    }
    ViewCompat.addOnUnhandledKeyEventListener(popup, escape)
    return {
        popup.setOnTouchListener(null)
        ViewCompat.removeOnUnhandledKeyEventListener(popup, escape)
    }
}

private class WindowWatch(
    private val window: Window,
    private val own: Window.Callback,
    private val nav: KeyNavigation,
    private val back: () -> Unit,
) : Window.Callback by own {
    // The views first, then Back: the dialog itself would take the key and do nothing.
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.keyCode != KeyEvent.KEYCODE_ESCAPE) return own.dispatchKeyEvent(event)
        return window.superDispatchKeyEvent(event) || event.escapeAsBack(back)
    }

    override fun dispatchTouchEvent(event: MotionEvent?): Boolean {
        if (event?.actionMasked == MotionEvent.ACTION_DOWN) nav.on = false
        return own.dispatchTouchEvent(event)
    }

    override fun dispatchGenericMotionEvent(event: MotionEvent?): Boolean {
        if (event?.actionMasked == MotionEvent.ACTION_SCROLL) nav.on = false
        return own.dispatchGenericMotionEvent(event)
    }

    // Java defaults: delegation leaves them out.
    override fun onProvideKeyboardShortcuts(data: MutableList<KeyboardShortcutGroup>?, menu: Menu?, deviceId: Int) =
        own.onProvideKeyboardShortcuts(data, menu, deviceId)

    override fun onPointerCaptureChanged(hasCapture: Boolean) = own.onPointerCaptureChanged(hasCapture)
}

/**
 * The keyboard ring of the control this stands on (before its clickable): 2 dp wide along
 * [shape], 2 dp outside it, or 2 dp inside where the parent clips ([inside]: rows, segments,
 * menu items). [focused]: the control is a part of the focused one (a slider's handle). Read in
 * the draw phase only.
 */
internal fun Modifier.keyRing(shape: Shape, inside: Boolean = false, focused: Boolean = false): Modifier =
    this then KeyRing(shape, inside, focused)

private data class KeyRing(val shape: Shape, val inside: Boolean, val part: Boolean) : ModifierNodeElement<KeyRingNode>() {
    override fun create() = KeyRingNode(shape, inside, part)
    override fun update(node: KeyRingNode) {
        node.shape = shape
        node.inside = inside
        node.part = part
        node.invalidateDraw()
    }
    override fun InspectorInfo.inspectableProperties() {
        name = "keyRing"
    }
}

private class KeyRingNode(var shape: Shape, var inside: Boolean, var part: Boolean) :
    Modifier.Node(), DrawModifierNode, FocusEventModifierNode, CompositionLocalConsumerModifierNode {
    private var focused = false

    override fun onFocusEvent(focusState: FocusState) {
        if (focused == focusState.isFocused) return
        focused = focusState.isFocused
        invalidateDraw()
    }

    override fun ContentDrawScope.draw() {
        drawContent()
        if (!(focused || part) || !currentValueOf(LocalKeyNavigation).on) return
        // The stroke's middle: half its width past the 2 dp gap.
        val by = (if (inside) -RING_GAP - RING_WIDTH / 2 else RING_GAP + RING_WIDTH / 2).toPx()
        val ring = Path().apply { addRoundRect(shape.createOutline(size, layoutDirection, this@draw).grown(by, size)) }
        drawPath(ring, currentValueOf(LocalSetupColors).focus, style = Stroke(RING_WIDTH.toPx()))
    }
}

private val RING_WIDTH: Dp = 2.dp
private val RING_GAP: Dp = 2.dp

/** The outline [by] px further out on every side, its corners round about the same centres. */
private fun Outline.grown(by: Float, size: Size): RoundRect {
    val r = (this as? Outline.Rounded)?.roundRect ?: RoundRect(0f, 0f, size.width, size.height)
    fun CornerRadius.grown() = CornerRadius((x + by).coerceAtLeast(0f), (y + by).coerceAtLeast(0f))
    return RoundRect(
        r.left - by, r.top - by, r.right + by, r.bottom + by,
        r.topLeftCornerRadius.grown(), r.topRightCornerRadius.grown(),
        r.bottomRightCornerRadius.grown(), r.bottomLeftCornerRadius.grown(),
    )
}

/** Tells [KeyNavigation] while the text field this stands on is edited. */
internal fun Modifier.editsText(): Modifier = this then EditsText

private object EditsText : ModifierNodeElement<EditsTextNode>() {
    override fun create() = EditsTextNode()
    override fun update(node: EditsTextNode) = Unit
    override fun hashCode() = 0
    override fun equals(other: Any?) = other === this
    override fun InspectorInfo.inspectableProperties() {
        name = "editsText"
    }
}

private class EditsTextNode : Modifier.Node(), FocusEventModifierNode, CompositionLocalConsumerModifierNode {
    private var focused = false

    override fun onFocusEvent(focusState: FocusState) = set(focusState.isFocused)

    // A field that goes away while edited would keep the arrows to itself.
    override fun onDetach() = set(false)

    private fun set(now: Boolean) {
        if (focused == now) return
        focused = now
        currentValueOf(LocalKeyNavigation).editing = now
    }
}

/** Material tints a focused control through its ripple; the ring already says it. */
@OptIn(ExperimentalMaterial3Api::class)
internal val NoFocusTint = noFocusTint(Color.Unspecified)

@OptIn(ExperimentalMaterial3Api::class)
internal fun noFocusTint(color: Color) = RippleConfiguration(
    color, RippleAlpha(draggedAlpha = 0.16f, focusedAlpha = 0f, hoveredAlpha = 0.08f, pressedAlpha = 0.12f),
)
