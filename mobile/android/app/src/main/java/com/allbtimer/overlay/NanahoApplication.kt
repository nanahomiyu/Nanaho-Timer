package com.allbtimer.overlay

import android.app.Application
import android.app.LocaleManager
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.LocaleList
import android.os.Looper
import androidx.appcompat.app.AppCompatDelegate
import androidx.core.os.LocaleListCompat

/**
 * The stored theme and language belong to the process, not to a screen: after a process death
 * Android restores whichever activity was on top (practice, the fullscreen timer) or the overlay
 * service, and the setup screen may never run. So they are applied here, before any of them exists.
 */
class NanahoApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        val store = ConfigStore(this)
        applyTheme(store.themeMode)
        applyStoredLocale(this, store)
    }
}

/** The app's night mode for a stored theme; open activities switch in place. */
internal fun applyTheme(mode: String) = AppCompatDelegate.setDefaultNightMode(
    when (mode) {
        ConfigStore.THEME_LIGHT -> AppCompatDelegate.MODE_NIGHT_NO
        ConfigStore.THEME_DARK -> AppCompatDelegate.MODE_NIGHT_YES
        else -> AppCompatDelegate.MODE_NIGHT_FOLLOW_SYSTEM
    },
)

private fun applyStoredLocale(context: Context, store: ConfigStore) {
    val stored = store.locale
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        // The system's per-app language is the truth: the stored tag is offered to it
        // once, then a later choice in Settings ("System default" reads as empty) stands.
        if (store.localeMigratedApi33) return
        // The next message, not now: Android 14+ attaches the waiting activity only once onCreate
        // has returned, and the system tells a new language to attached activities alone (the first
        // screen stayed in the old one). In front: before that activity or a service is created.
        Handler(Looper.getMainLooper()).postAtFrontOfQueue {
            // The service itself: AppCompat reaches it only through a living activity.
            val system = context.getSystemService(LocaleManager::class.java)
            if (stored.isNotBlank() && system.applicationLocales.isEmpty) {
                system.applicationLocales = LocaleList.forLanguageTags(stored)
            }
            store.localeMigratedApi33 = true
        }
    } else if (stored.isNotBlank()) {
        AppCompatDelegate.setApplicationLocales(LocaleListCompat.forLanguageTags(stored))
    }
}
