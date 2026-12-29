package com.allbtimer.overlay

import android.view.KeyEvent

/**
 * The setup screen's start / stop keys on a hardware keyboard (ChromeOS, DeX, a tablet's
 * keyboard), matching `ui/src/lib/shortcuts.ts` and `MacSetupShortcuts`.
 *
 *  - Enter or numpad Enter starts the floating timer while it is stopped; Escape stops it
 *    while it runs. No modifier, no key repeat. Enter while it runs does nothing ([KEEP]: Compose
 *    would take it to move focus into the page's first field).
 *  - Only from the page itself: never while a control has focus (a focused field, button,
 *    switch or picker keeps its own Enter / Escape), and never while a menu or dialog is up
 *    (those are windows of their own: the setup window gets no key). The wizard has its own
 *    keys (Escape skips it): none of these while it is open.
 *
 * The keys come here before the window ([MainActivity.dispatchKeyEvent]): with nothing focused,
 * Compose would take a first Enter to put keyboard focus on the first control. A key that is
 * no shortcut goes on to the window as before; an Escape while stopped stays the system's (it
 * falls back to Back).
 */
enum class SetupShortcut { START, STOP, KEEP }

fun setupShortcut(keyCode: Int, metaState: Int, repeatCount: Int, overlayActive: Boolean, controlFocused: Boolean): SetupShortcut? {
    if (repeatCount > 0 || controlFocused) return null
    if (metaState and MODIFIERS != 0) return null
    return when (keyCode) {
        KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> if (overlayActive) SetupShortcut.KEEP else SetupShortcut.START
        KeyEvent.KEYCODE_ESCAPE -> if (overlayActive) SetupShortcut.STOP else null
        else -> null
    }
}

private const val MODIFIERS = KeyEvent.META_CTRL_ON or KeyEvent.META_ALT_ON or KeyEvent.META_SHIFT_ON or KeyEvent.META_META_ON
