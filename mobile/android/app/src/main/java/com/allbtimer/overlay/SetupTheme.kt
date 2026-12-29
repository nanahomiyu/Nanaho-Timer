package com.allbtimer.overlay

import android.animation.ValueAnimator
import android.content.Context
import android.database.ContentObserver
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.Easing
import androidx.compose.animation.core.FiniteAnimationSpec
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.LocalRippleConfiguration
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.intl.LocaleList
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.font.Typeface
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.awaitCancellation

/**
 * Court sky follows `packages/shared/src/design/tokens.json`. Sky blue marks
 * selection. Reserve the crimson seal for stop and error.
 *
 * Every colour of the screen comes from ONE [SetupColors] value, so a theme switch changes
 * every element in the same frame.
 */
@Immutable
data class SetupColors(
    val dark: Boolean,
    val bg: Color,
    val bgSky: Color,
    val bgBlush: Color,
    val surf: Color,
    val surf2: Color,
    val surf3: Color,
    val line: Color,
    val line2: Color,
    val ink: Color,
    val ink2: Color,
    val ink3: Color,
    val ink4: Color,
    val primary: Color,
    val onPrimary: Color,
    val accent: Color,
    val onAccent: Color,
    val focus: Color,
    val seal: Color,
    val onSeal: Color,
    val ok: Color,
    val okBg: Color,
    val warn: Color,
    val warnBg: Color,
    val soft: Color,
    val softBg: Color,
    val idle: Color,
    val idleBg: Color,
    val well: Color,
    val pick: Color,
    val foe: Color,
    val scrim: Color,
)

val SetupLight = SetupColors(
    dark = false,
    bg = Color(0xFFEDF4FE),
    bgSky = Color(0xFFBBDEFE),
    bgBlush = Color(0xFFEEEFFD),
    surf = Color(0xFFFDFDFE),
    surf2 = Color(0xFFEDF2FB),
    surf3 = Color(0xFFD7E2F4),
    line = Color(0x21344C79),
    line2 = Color(0x3D344C79),
    ink = Color(0xFF14203C),
    ink2 = Color(0xFF333F59),
    ink3 = Color(0xFF4F5C75),
    ink4 = Color(0xFF758196),
    primary = Color(0xFF2869BF),
    onPrimary = Color(0xFFFDFDFE),
    accent = Color(0xFF2869BF),
    onAccent = Color(0xFFFDFDFE),
    focus = Color(0xFF054EB1),
    seal = Color(0xFFC01244),
    onSeal = Color(0xFFFEFBFB),
    ok = Color(0xFF036946),
    okBg = Color(0xFFD2F5E2),
    warn = Color(0xFF8A5601),
    warnBg = Color(0xFFFEEBC4),
    soft = Color(0xFFA24019),
    softBg = Color(0xFFFFE5DC),
    idle = Color(0xFF404D66),
    idleBg = Color(0xFFDDE5F2),
    well = Color(0xFFE0E9F7),
    pick = Color(0xFFD8E7FB),
    foe = Color(0xFFC2336F),
    scrim = Color(0x4D0B1633),
)

val SetupDark = SetupColors(
    dark = true,
    bg = Color(0xFF070E22),
    bgSky = Color(0xFF0D3467),
    bgBlush = Color(0xFF13122B),
    surf = Color(0xFF111C32),
    surf2 = Color(0xFF1B2942),
    surf3 = Color(0xFF293A59),
    line = Color(0x21BCD3F2),
    line2 = Color(0x42BCD3F2),
    ink = Color(0xFFF2F5FB),
    ink2 = Color(0xFFD3DBE7),
    ink3 = Color(0xFFABB9CC),
    ink4 = Color(0xFF78879F),
    primary = Color(0xFF96C9FF),
    onPrimary = Color(0xFF0B1936),
    accent = Color(0xFF8BC3FE),
    onAccent = Color(0xFF0B1936),
    focus = Color(0xFFBEDFFF),
    seal = Color(0xFFF77586),
    onSeal = Color(0xFF23060A),
    ok = Color(0xFF75DCAC),
    okBg = Color(0xFF0E3929),
    warn = Color(0xFFF2C777),
    warnBg = Color(0xFF403012),
    soft = Color(0xFFF5AE8E),
    softBg = Color(0xFF46271C),
    idle = Color(0xFFB5C2D5),
    idleBg = Color(0xFF283347),
    well = Color(0xFF22314C),
    pick = Color(0xFF2A4567),
    foe = Color(0xFFFF9AC4),
    scrim = Color(0x99030713),
)

val LocalSetupColors = staticCompositionLocalOf { SetupLight }

/**
 * Motion of the setup screen: the desktop durations and curves
 * (`--t-expand` 300 ms decelerating open, `--t-collapse` 220 ms close, popovers
 * 150 / 100 ms, state 240 ms), multiplied by the system animator duration
 * scale; scale 0 ("Remove animations" or animations off) snaps every one.
 */
@Immutable
data class SetupMotion(val scale: Float) {
    val reduced: Boolean get() = scale <= 0f

    fun <T> spec(ms: Int, easing: Easing = EaseStd): FiniteAnimationSpec<T> =
        if (reduced) snap() else tween((ms * scale).toInt().coerceAtLeast(1), easing = easing)

    /** A pressed button's corners, the chosen segment's slab, and a control's colour. */
    fun <T> press(): FiniteAnimationSpec<T> = if (reduced) snap() else spring(PRESS_DAMPING, PRESS_STIFFNESS)
    fun <T> slab(): FiniteAnimationSpec<T> = if (reduced) snap() else spring(SLAB_DAMPING, SLAB_STIFFNESS)
    fun <T> colour(): FiniteAnimationSpec<T> = if (reduced) snap() else spring(stiffness = COLOUR_STIFFNESS)

    companion object {
        val EaseOut = CubicBezierEasing(0.165f, 0.84f, 0.44f, 1f)
        val EaseStd = CubicBezierEasing(0.2f, 0f, 0f, 1f)
        val EaseExpand = CubicBezierEasing(0.25f, 1f, 0.5f, 1f)
        val EaseCollapse = CubicBezierEasing(0.45f, 0f, 0.3f, 1f)
        const val EXPAND_MS = 300
        const val COLLAPSE_MS = 220
        const val STATE_MS = 240
        const val THEME_MS = 220
        const val MICRO_MS = 120

        /** Springs, `motion.android` of the tokens. */
        private const val PRESS_DAMPING = 0.6f
        private const val PRESS_STIFFNESS = 800f
        private const val SLAB_DAMPING = 0.8f
        private const val SLAB_STIFFNESS = 380f
        private const val COLOUR_STIFFNESS = 1600f

        /** The system animator duration scale (0 = animations off). */
        fun systemScale(context: Context): Float = if (ValueAnimator.areAnimatorsEnabled()) stored(context) else 0f

        private fun stored(context: Context): Float = runCatching {
            Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f)
        }.getOrDefault(1f)

        /** Tell each change of [systemScale] on the main thread, until the returned call. */
        fun watch(context: Context, changed: (Float) -> Unit): () -> Unit {
            val handler = Handler(Looper.getMainLooper())
            if (Build.VERSION.SDK_INT >= 33) {
                val listener = ValueAnimator.DurationScaleChangeListener { handler.post { changed(systemScale(context)) } }
                ValueAnimator.registerDurationScaleChangeListener(listener)
                return { ValueAnimator.unregisterDurationScaleChangeListener(listener) }
            }
            // The setting is told before the process's own animators have it: read the setting alone.
            val observer = object : ContentObserver(handler) {
                override fun onChange(selfChange: Boolean) = changed(stored(context))
            }
            context.contentResolver.registerContentObserver(Settings.Global.getUriFor(Settings.Global.ANIMATOR_DURATION_SCALE), false, observer)
            return { context.contentResolver.unregisterContentObserver(observer) }
        }
    }
}

/** The system's motion as it is now: it can change in Android's settings while a page waits. */
@Composable
internal fun rememberSystemMotion(): SetupMotion {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var scale by remember { mutableFloatStateOf(SetupMotion.systemScale(context)) }
    LaunchedEffect(context, lifecycle) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            val stop = SetupMotion.watch(context) { scale = it }
            try {
                scale = SetupMotion.systemScale(context)
                awaitCancellation()
            } finally {
                stop()
            }
        }
    }
    return remember(scale) { SetupMotion(scale) }
}

val LocalSetupMotion = staticCompositionLocalOf { SetupMotion(1f) }

/** The digits face for numbers in the UI (tabular Inter, like the desktop `.num`). */
val LocalNumFamily = staticCompositionLocalOf<FontFamily> { FontFamily.Monospace }

/** The in-app language for text shaping (null outside the setup theme: the platform's). */
val LocalUiLocales = staticCompositionLocalOf<LocaleList?> { null }

/** All 15 roles in the in-app UI face: a role left out would fall back to the phone's own font. */
private fun typography(ui: FontFamily, locales: LocaleList): Typography {
    fun style(size: Float, line: Float, weight: FontWeight = FontWeight.Normal) =
        TextStyle(fontFamily = ui, fontSize = size.sp, lineHeight = line.sp, fontWeight = weight, localeList = locales)
    return Typography(
        displayLarge = style(57f, 64f, FontWeight.Bold),
        displayMedium = style(45f, 52f, FontWeight.Bold),
        displaySmall = style(36f, 44f, FontWeight.Bold),
        headlineLarge = style(32f, 40f, FontWeight.Bold),
        headlineMedium = style(28f, 36f, FontWeight.Bold),
        headlineSmall = style(26f, 31f, FontWeight.Bold),
        titleLarge = style(20f, 26f, FontWeight.Bold),
        titleMedium = style(16f, 22f, FontWeight.Bold),
        titleSmall = style(14.5f, 20f, FontWeight.Bold),
        bodyLarge = style(15f, 24f),
        bodyMedium = style(14f, 21f),
        bodySmall = style(12.5f, 18f),
        labelLarge = style(14.5f, 20f, FontWeight.Bold),
        labelMedium = style(13f, 18f, FontWeight.Bold),
        labelSmall = style(12f, 16f, FontWeight.Bold),
    )
}

private val SetupShapes = Shapes(
    extraSmall = RoundedCornerShape(4.dp),
    small = RoundedCornerShape(10.dp),
    medium = RoundedCornerShape(12.dp),
    large = RoundedCornerShape(14.dp),
    extraLarge = RoundedCornerShape(28.dp),
)

/**
 * The Material 3 roles of the tokens. Cards are `surfaceContainerLow`: lighter than the page
 * (`surface`) in both themes, with the wells and fields inside them one or two steps further.
 * Outlines are opaque, so two touching strokes never add up to a darker line.
 */
internal fun SetupColors.scheme(): ColorScheme {
    val roles = if (dark) {
        darkColorScheme(
            secondary = Color(0xFFB9C9DE), onSecondary = Color(0xFF19263F),
            surfaceVariant = Color(0xFF27354F),
            surfaceContainerLowest = Color(0xFF040919), surfaceContainer = Color(0xFF172239),
            surfaceBright = surf3, surfaceDim = bg, inverseSurface = ink,
            outline = Color(0xFF8493AB), outlineVariant = Color(0xFF384863),
            errorContainer = Color(0xFF6E1128), onErrorContainer = Color(0xFFFFDADF),
        )
    } else {
        lightColorScheme(
            secondary = Color(0xFF4A5B77), onSecondary = onAccent,
            surfaceVariant = Color(0xFFE0E8F6),
            surfaceContainerLowest = Color(0xFFFFFFFF), surfaceContainer = Color(0xFFF3F7FD),
            surfaceBright = surf, surfaceDim = Color(0xFFCED8E8), inverseSurface = ink2,
            outline = Color(0xFF6B7890), outlineVariant = Color(0xFFC4CEDF),
            errorContainer = Color(0xFFFFDADF), onErrorContainer = Color(0xFF40000F),
        )
    }
    return roles.copy(
        primary = accent, onPrimary = onAccent, primaryContainer = pick, onPrimaryContainer = ink,
        inversePrimary = (if (dark) SetupLight else SetupDark).accent,
        secondaryContainer = well, onSecondaryContainer = ink,
        tertiary = accent, onTertiary = onAccent, tertiaryContainer = pick, onTertiaryContainer = ink,
        background = bg, onBackground = ink, surface = bg, onSurface = ink, surfaceTint = accent,
        onSurfaceVariant = ink3, inverseOnSurface = surf,
        surfaceContainerLow = surf, surfaceContainerHigh = surf2, surfaceContainerHighest = well,
        error = seal, onError = onSeal, scrim = scrim.copy(alpha = 1f),
    )
}

/**
 * The setup theme: tokens, motion, the per-locale UI family for every word
 * and the Material 3 scheme, shapes and type every stock component reads.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SetupTheme(
    colors: SetupColors,
    localeTag: String,
    motion: SetupMotion? = null,
    keys: KeyNavigation = remember { KeyNavigation() },
    content: @Composable () -> Unit,
) {
    val context = LocalContext.current
    val ui = remember(localeTag) { UiFonts.family(context, localeTag) }
    // Every word is typeset in the in-app language, not the phone's: Han characters take the
    // app language's forms (a zh-Hant screen on a Japanese phone draws zh-Hant), and line
    // breaking follows it too.
    val locales = remember(localeTag) { LocaleList(localeTag) }
    val num = remember(localeTag) { UiFonts.numberFamily(context, localeTag) }
    val resolvedMotion = motion ?: rememberSystemMotion()
    val scheme = remember(colors) { colors.scheme() }
    val type = remember(ui, locales) { typography(ui, locales) }
    val indication = remember { plainRipple() }
    MaterialTheme(colorScheme = scheme, shapes = SetupShapes, typography = type) {
        CompositionLocalProvider(
            LocalUiLocales provides locales,
            LocalSetupColors provides colors,
            LocalSetupMotion provides resolvedMotion,
            LocalNumFamily provides num,
            LocalKeyNavigation provides keys,
            LocalRippleConfiguration provides null,
            LocalIndication provides indication,
            content = content,
        )
    }
}

/** Tabular digits in the Inter timer face, for numbers inside UI text. */
@Composable
fun numStyle(size: Float, weight: FontWeight = FontWeight.Bold): TextStyle =
    TextStyle(
        fontFamily = LocalNumFamily.current,
        fontSize = size.sp,
        fontWeight = weight,
        fontFeatureSettings = "tnum",
        letterSpacing = 0.01.em,
        localeList = LocalUiLocales.current,
    )
