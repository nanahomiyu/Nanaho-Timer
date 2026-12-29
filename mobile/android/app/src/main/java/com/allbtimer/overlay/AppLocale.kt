package com.allbtimer.overlay

import android.app.LocaleManager
import android.content.Context
import android.os.Build
import androidx.appcompat.app.AppCompatDelegate
import java.util.Locale

/**
 * The app's locale tag (one of [LANGUAGE_OPTIONS]) for a BCP-47 tag or a tag list
 * ("ja-JP,en"), the way Android picks the app's resources: Japanese -> `ja`; Chinese in
 * the traditional script, or Taiwan / Hong Kong / Macau without a script -> `zh-Hant`
 * (values-zh-rTW); any other Chinese -> `zh-Hans` (values-zh-rCN); anything else -> `en`
 * (the default values). For an in-app choice, which is one language; the system's list is
 * the resolver's to walk ([drawnLocaleTag]).
 */
fun appLocaleTag(tags: String): String {
    val first = tags.substringBefore(',').trim()
    if (first.isEmpty()) return "en"
    val loc = Locale.forLanguageTag(first)
    return when (loc.language) {
        "ja" -> "ja"
        "zh" -> if (loc.script == "Hant" || (loc.script.isEmpty() && loc.country in TRADITIONAL_REGIONS)) "zh-Hant" else "zh-Hans"
        else -> "en"
    }
}

private val TRADITIONAL_REGIONS = setOf("TW", "HK", "MO")

/**
 * The app's chosen language as BCP-47 tags, "" when the system's decides. Android 13+ owns
 * the choice (Settings can change it, or return it to "System default"), so the stored tag
 * counts only before that. Read from the system service itself: AppCompat's getter answers
 * only while an activity lives, and [OverlayService] outlives them.
 */
internal fun chosenLocaleTags(context: Context, store: ConfigStore): String =
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        context.getSystemService(LocaleManager::class.java).applicationLocales.toLanguageTags()
    } else {
        AppCompatDelegate.getApplicationLocales().toLanguageTags().ifBlank { store.locale }
    }

/**
 * The language this activity's texts are drawn in: the in-app choice, else what Android
 * resolved the system's whole list to (not always its first), told by the resources themselves.
 */
internal fun Context.drawnLocaleTag(store: ConfigStore): String {
    val chosen = chosenLocaleTags(this, store)
    return if (chosen.isBlank()) getString(R.string.app_locale_tag) else appLocaleTag(chosen)
}

/**
 * The in-app language switch (the setup screen's picker): stored, handed to AppCompat
 * (which switches the activities in place), and announced on [AppLocaleBus] for a running
 * [OverlayService], which AppCompat's switch does not reach before API 33.
 */
fun switchAppLocale(context: Context, tag: String) {
    ConfigStore(context).locale = tag
    AppCompatDelegate.setApplicationLocales(androidx.core.os.LocaleListCompat.forLanguageTags(tag))
    AppLocaleBus.changed()
}

/** In-process "the app's language changed" signal; the stored choice stays the source of truth. */
object AppLocaleBus {
    private val _generation = kotlinx.coroutines.flow.MutableStateFlow(0)
    val generation: kotlinx.coroutines.flow.StateFlow<Int> = _generation

    fun changed() {
        _generation.value = _generation.value + 1
    }
}
