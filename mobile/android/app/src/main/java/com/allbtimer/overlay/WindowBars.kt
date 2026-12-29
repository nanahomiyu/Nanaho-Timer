package com.allbtimer.overlay

import android.view.View
import android.view.Window
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.WindowCompat

/** The window of the dialog or sheet [view] stands in, or null on a page or in a popup. */
internal fun dialogWindow(view: View): Window? =
    generateSequence(view.parent) { it.parent }.filterIsInstance<DialogWindowProvider>().firstOrNull()?.window

/**
 * The system's bar icons over a sheet or a dialog: dark on a light theme, light on a dark one, as
 * the page has them. Such a window sets its own, and Material's sheet reads them from a
 * configuration that an in-app theme switch never renews: white on a white sheet. Call it inside
 * the window's content.
 */
@Composable
internal fun WindowBars() {
    val view = LocalView.current
    val light = !LocalSetupColors.current.dark
    DisposableEffect(view, light) {
        dialogWindow(view)?.let { window ->
            WindowCompat.getInsetsController(window, window.decorView).apply {
                isAppearanceLightStatusBars = light
                isAppearanceLightNavigationBars = light
            }
        }
        onDispose {}
    }
}
