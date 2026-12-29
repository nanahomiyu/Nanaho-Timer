package com.allbtimer.overlay

import android.content.Context
import android.content.res.AssetManager
import android.os.Build
import androidx.annotation.RequiresApi
import androidx.compose.ui.text.font.AndroidFont
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontLoadingStrategy
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontVariation
import androidx.compose.ui.text.font.FontWeight
import java.util.concurrent.ConcurrentHashMap
import android.graphics.Typeface as NativeTypeface
import android.graphics.fonts.Font as NativeFont
import android.graphics.fonts.FontFamily as NativeFontFamily
import android.graphics.fonts.FontStyle as NativeFontStyle

/**
 * The rounded UI faces (`NanahoUI-{Latin,TC,SC,JP}-{Regular,Bold}`,
 * copied from `assets/fonts/ttf` into the APK's `assets/fonts/ui` by the
 * `copyUiFonts` Gradle task) as one Compose [FontFamily] per locale stack, the
 * same stacks as the desktop `--font-body` (manifest `stacks`): the Latin face
 * first, then the locale's CJK face, then the system.
 *
 * Compose resolves one font file per weight and never falls back glyph by
 * glyph across the files of a family, so a stack is a platform fallback chain
 * (`Typeface.CustomFallbackBuilder`, API 29+), one per weight, handed to
 * Compose as two [AndroidFont]s (400 and 700) of one family: Compose's own
 * weight matching picks the chain, so bold text draws the real Bold file,
 * never a synthetic emboldening. Before
 * API 29 a CJK locale draws its CJK face alone (every CJK face carries
 * printable ASCII) and English draws the Latin face.
 *
 * Faces load on first use, once per process; English loads only the Latin
 * pair, and the language menu loads a CJK face only for its own endonym row.
 */
object UiFonts {
    enum class Script(val file: String) { LATIN("Latin"), TC("TC"), SC("SC"), JP("JP") }

    private const val DIR = "fonts/ui"
    private const val INTER_BOLD = "fonts/Inter-Bold.ttf"

    private val families = ConcurrentHashMap<String, FontFamily>()
    private val numberFamilies = ConcurrentHashMap<String, FontFamily>()
    private val numberTypefaces = ConcurrentHashMap<String, NativeTypeface>()
    private val nativeFamilies = ConcurrentHashMap<Script, Any>()
    @Volatile private var interNativeFamily: Any? = null

    /** The manifest `stacks` entry of a locale tag (English and unknown tags: Latin). */
    fun stackFor(localeTag: String): List<Script> {
        val tag = localeTag.lowercase()
        return when {
            tag.startsWith("zh-hant") || tag == "zh-tw" || tag == "zh-hk" || tag == "zh-mo" ->
                listOf(Script.LATIN, Script.TC)
            tag.startsWith("zh") -> listOf(Script.LATIN, Script.SC)
            tag.startsWith("ja") -> listOf(Script.LATIN, Script.JP)
            else -> listOf(Script.LATIN)
        }
    }

    /** The UI family for a locale tag, or [FontFamily.Default] when the faces cannot load. */
    fun family(context: Context, localeTag: String): FontFamily = family(context, stackFor(localeTag))

    fun family(context: Context, stack: List<Script>): FontFamily {
        val key = stack.joinToString(",")
        families[key]?.let { return it }
        val assets = context.applicationContext?.assets ?: context.assets
        val built = runCatching {
            val (regular, bold) = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                chain(assets, stack, 400) to chain(assets, stack, 700)
            } else {
                // One face per stack: the locale's CJK face (it has ASCII) or Latin.
                val primary = stack.last()
                NativeTypeface.createFromAsset(assets, path(primary, bold = false)) to
                    NativeTypeface.createFromAsset(assets, path(primary, bold = true))
            }
            FontFamily(ChainFont(FontWeight.Normal, regular), ChainFont(FontWeight.Bold, bold))
        }.getOrElse { FontFamily.Default }
        families[key] = built
        return built
    }

    private val typefaces = ConcurrentHashMap<String, NativeTypeface>()

    /**
     * The same stack as a platform [NativeTypeface] for `View` / `Canvas` text (the
     * battle practice HUD, drawn like the web's `--font-body`), for the language
     * [context]'s texts resolve to. Built once per stack and weight,
     * so a frame never loads a face; the system face if the files cannot load.
     */
    fun typeface(context: Context, bold: Boolean): NativeTypeface {
        return typeface(context, stackFor(context.getString(R.string.app_locale_tag)), bold)
    }

    /** One [stack] whatever the language: the practice scene's fixed Japanese names. */
    fun typeface(context: Context, stack: List<Script>, bold: Boolean): NativeTypeface {
        val key = stack.joinToString(",") + if (bold) ":700" else ":400"
        typefaces[key]?.let { return it }
        val assets = context.applicationContext?.assets ?: context.assets
        val built = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                chain(assets, stack, if (bold) 700 else 400)
            } else {
                NativeTypeface.createFromAsset(assets, path(stack.last(), bold))
            }
        }.getOrElse { if (bold) NativeTypeface.DEFAULT_BOLD else NativeTypeface.DEFAULT }
        typefaces[key] = built
        return built
    }

    /**
     * Inter Bold for digits and ASCII, backed by the locale's UI face stack for CJK/localized
     * units (e.g. "700 毫秒", "0 毫秒") so Han characters never fall back to the system font.
     */
    fun numberFamily(context: Context, localeTag: String): FontFamily = numberFamily(context, stackFor(localeTag))

    fun numberFamily(context: Context, stack: List<Script>): FontFamily {
        val key = stack.joinToString(",")
        numberFamilies[key]?.let { return it }
        val assets = context.applicationContext?.assets ?: context.assets
        val built = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val regular = numberChain(assets, stack, 400)
                val bold = numberChain(assets, stack, 700)
                FontFamily(ChainFont(FontWeight.Normal, regular), ChainFont(FontWeight.Bold, bold))
            } else if (stack.size > 1) {
                // API 26-28 lack CustomFallbackBuilder; use the locale's CJK UI face (which carries
                // digits and CJK units) so Han/kana units never fall back to the system font.
                family(context, stack)
            } else {
                FontFamily(androidx.compose.ui.text.font.Typeface(TimerTypefaces.timerTypeface(context)))
            }
        }.getOrElse { FontFamily(androidx.compose.ui.text.font.Typeface(TimerTypefaces.timerTypeface(context))) }
        numberFamilies[key] = built
        return built
    }

    /** Platform [NativeTypeface] equivalent of [numberFamily] for View/Canvas UI numbers with units. */
    fun numberTypeface(context: Context, localeTag: String = context.getString(R.string.app_locale_tag), bold: Boolean = true): NativeTypeface {
        val stack = stackFor(localeTag)
        val key = stack.joinToString(",") + if (bold) ":700" else ":400"
        numberTypefaces[key]?.let { return it }
        val assets = context.applicationContext?.assets ?: context.assets
        val built = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                numberChain(assets, stack, if (bold) 700 else 400)
            } else if (stack.size > 1) {
                typeface(context, stack, bold)
            } else {
                TimerTypefaces.timerTypeface(context)
            }
        }.getOrElse { TimerTypefaces.timerTypeface(context) }
        numberTypefaces[key] = built
        return built
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun interFamily(assets: AssetManager): NativeFontFamily {
        interNativeFamily?.let { return it as NativeFontFamily }
        val built = NativeFontFamily.Builder(
            NativeFont.Builder(assets, INTER_BOLD).setWeight(700).build(),
        ).build()
        interNativeFamily = built
        return built
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun numberChain(assets: AssetManager, stack: List<Script>, weight: Int): NativeTypeface {
        val builder = NativeTypeface.CustomFallbackBuilder(interFamily(assets))
        stack.forEach { builder.addCustomFallback(nativeFamily(assets, it)) }
        return builder
            .setSystemFallback("sans-serif")
            .setStyle(NativeFontStyle(weight, NativeFontStyle.FONT_SLANT_UPRIGHT))
            .build()
    }

    private fun path(script: Script, bold: Boolean): String =
        "$DIR/NanahoUI-${script.file}-${if (bold) "Bold" else "Regular"}.ttf"

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun nativeFamily(assets: AssetManager, script: Script): NativeFontFamily =
        nativeFamilies.getOrPut(script) {
            NativeFontFamily.Builder(NativeFont.Builder(assets, path(script, false)).setWeight(400).build())
                .addFont(NativeFont.Builder(assets, path(script, true)).setWeight(700).build())
                .build()
        } as NativeFontFamily

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun chain(assets: AssetManager, stack: List<Script>, weight: Int): NativeTypeface {
        val builder = NativeTypeface.CustomFallbackBuilder(nativeFamily(assets, stack.first()))
        stack.drop(1).forEach { builder.addCustomFallback(nativeFamily(assets, it)) }
        return builder
            .setSystemFallback("sans-serif")
            .setStyle(NativeFontStyle(weight, NativeFontStyle.FONT_SLANT_UPRIGHT))
            .build()
    }

    /** One weight of a stack: an already built platform typeface (loaded blocking, no I/O). */
    private class ChainFont(
        override val weight: FontWeight,
        val typeface: NativeTypeface,
    ) : AndroidFont(FontLoadingStrategy.Blocking, ChainLoader, FontVariation.Settings()) {
        override val style: FontStyle get() = FontStyle.Normal
    }

    private object ChainLoader : AndroidFont.TypefaceLoader {
        override fun loadBlocking(context: Context, font: AndroidFont): NativeTypeface = (font as ChainFont).typeface
        override suspend fun awaitLoad(context: Context, font: AndroidFont): NativeTypeface = (font as ChainFont).typeface
    }
}
