package com.allbtimer.overlay

import android.content.res.Configuration
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.core.updateTransition
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.indication
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ProvideTextStyle
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.Typography
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Paint
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.drawscope.ContentDrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextMeasurer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import java.text.SimpleDateFormat
import java.util.Date
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.roundToLong

/**
 * The practice pages over the persistent court. They wear the setup's own colours and controls,
 * light or dark; the round itself is drawn by views and has a look of its own. A light veil
 * keeps the court a backdrop and fades with the pages, so no change shows a bright or black frame.
 */
private const val FADE_MS = 220

/**
 * Hook for a guide (the native mascot) next to the introduction text.
 * Null draws the step's own picture; the text reads complete either way.
 */
typealias PracticeGuide = @Composable (step: Int) -> Unit

/** Report actions supplied by the activity. */
interface PracticeReportActions {
    fun show(next: PracticeActivity.Screen)
    fun startRound()
    fun active(data: PracticeReportData): Boolean = true
    fun calibration(data: PracticeReportData): Long = data.round.calibrationMs
    fun applyCalibration(ms: Long)
    fun applyHighway(approachMs: Int)
    fun applyWindowWidth(widthMs: Int)
    fun applyEffects(level: Int)
}

/** The setup's theme in the activity's language; light or dark as AppCompat resolved it. */
@Composable
internal fun PracticeTheme(keys: KeyNavigation = remember { KeyNavigation() }, content: @Composable () -> Unit) {
    val dark = LocalConfiguration.current.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
    SetupTheme(if (dark) SetupDark else SetupLight, localeTagHere(), keys = keys) {
        ProvideTextStyle(MaterialTheme.typography.bodyMedium) {
            CompositionLocalProvider(LocalContentColor provides LocalSetupColors.current.ink, content = content)
        }
    }
}

/** The tokens' `veil`: the theme's own light over the court. */
private val VEIL_LIGHT = arrayOf(0f to Color(0xA6EDF4FF), 0.6f to Color(0x80E4EEFF), 1f to Color(0xA6DFE9FF))
private val VEIL_DARK = arrayOf(0f to Color(0xC40A1530), 0.55f to Color(0x990C1A3A), 1f to Color(0xCC0A1530))
private const val HEADER_ALPHA = 0.92f

@Composable
fun PracticeScreens(activity: PracticeActivity, guide: PracticeGuide? = null) {
    PracticeTheme(activity.keys) {
        val screen = activity.screen
        val playing = screen == PracticeActivity.Screen.PLAYING
        // Read in the draw phase only: a composition read would recompose
        // every screen on each frame of the fade.
        // One veil for every state, so a change is one monotonic fade: two layers
        // fading against each other let the bright field flash through between them.
        val scrim = animateFloatAsState(if (playing) 0f else 1f, tween(FADE_MS), label = "scrim")
        val dark = LocalSetupColors.current.dark
        val veil = remember(dark) { Brush.verticalGradient(*if (dark) VEIL_DARK else VEIL_LIGHT) }
        // No pointer input here: this lies over the round, and any on it, even one that only
        // watches, takes every touch from the cards. The activity watches keys and touches itself.
        Box(Modifier.fillMaxSize()) {
            Box(Modifier.fillMaxSize().drawBehind { if (scrim.value > 0f) drawRect(veil, alpha = scrim.value) })
            if (activity.portrait) {
                LandscapeCover(activity.multiWindow, activity::finishPractice)
                return@Box
            }
            val barred = screen != PracticeActivity.Screen.INTRO && !playing
            Dissolve(if (barred) null else screen) { s ->
                Box(Modifier.fillMaxSize()) {
                    when (s) {
                        null -> BarredPages(activity)
                        PracticeActivity.Screen.INTRO -> PracticeIntro(activity.store.reducedMotion ?: LocalSetupMotion.current.reduced, guide, activity::finishIntro)
                        else -> Unit
                    }
                }
            }
        }
    }
}

/**
 * One page turns into another with no court between them. Two layers fading over each other
 * ([Crossfade]) cover less than either page halfway, and the bright court flashes through; here
 * their shares are added in one layer, so every pixel goes straight from the old page to the new.
 * Alpha only: a size transform re-measured every page on each frame.
 */
@Composable
private fun <T> Dissolve(target: T, page: @Composable (T) -> Unit) {
    val change = updateTransition(target, label = "page")
    val shown = remember { mutableStateListOf(change.currentState) }
    if (change.currentState == target && change.targetState == target && (shown.size != 1 || shown[0] != target)) {
        shown.clear()
        shown.add(target)
    }
    if (target !in shown) shown.add(target)
    val whole = remember { Paint() }
    Box(
        Modifier.fillMaxSize().drawWithContent {
            if (shown.size == 1) drawContent() else inLayer(whole)
        },
    ) {
        for (s in shown) key(s) {
            val share = change.animateFloat({ tween(FADE_MS) }, label = "share") { if (it == s) 1f else 0f }
            val part = remember { Paint().apply { blendMode = BlendMode.Plus } }
            Box(
                Modifier.fillMaxSize().drawWithContent {
                    // Read in the draw phase only; the page keeps its own recorded layer.
                    part.alpha = share.value
                    if (part.alpha >= 1f) drawContent() else if (part.alpha > 0f) inLayer(part)
                }.graphicsLayer {},
            ) { page(s) }
        }
    }
}

private fun ContentDrawScope.inLayer(paint: Paint) {
    val canvas = drawContext.canvas
    canvas.saveLayer(Rect(Offset.Zero, size), paint)
    drawContent()
    canvas.restore()
}

/**
 * The setup page, the history and the report under one top bar: only what is under it changes.
 */
@Composable
private fun BarredPages(a: PracticeActivity) {
    // On the way out it stays the page it was.
    val shown = remember { arrayOf(a.screen) }
    if (a.screen != PracticeActivity.Screen.INTRO && a.screen != PracticeActivity.Screen.PLAYING) shown[0] = a.screen
    val page = shown[0]
    Column(Modifier.fillMaxSize()) {
        when (page) {
            PracticeActivity.Screen.HISTORY -> HistoryBar(a)
            PracticeActivity.Screen.REPORT -> ReportBar(a)
            else -> HomeBar(a)
        }
        Dissolve(page) { p ->
            when (p) {
                PracticeActivity.Screen.HISTORY -> HistoryPage(a)
                PracticeActivity.Screen.REPORT -> ReportPage(a, a.report)
                else -> HomePage(a)
            }
        }
    }
}

/** What a page's content keeps clear of; its header's ground runs to the edges. */
private val PageInsets: WindowInsets
    @Composable get() = WindowInsets.displayCutout.union(WindowInsets.systemBars)

@Composable
internal fun LandscapeCover(multiWindow: Boolean, back: () -> Unit) {
    Box(Modifier.fillMaxSize().background(LocalSetupColors.current.bg), contentAlignment = Alignment.Center) {
        Box(Modifier.fillMaxSize().pointerInput(Unit) {
            awaitPointerEventScope { while (true) awaitPointerEvent().changes.forEach { it.consume() } }
        })
        Column(
            Modifier.windowInsetsPadding(PageInsets)
                .widthIn(max = 400.dp).verticalScroll(rememberScrollState()).padding(24.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            Text(
                stringResource(if (multiWindow) R.string.practice_landscape_widen else R.string.practice_landscape_rotate),
                style = MaterialTheme.typography.titleLarge, textAlign = TextAlign.Center,
                modifier = Modifier.semantics { heading() },
            )
            ActionButton(back, ButtonKind.SECONDARY) {
                ButtonIcon(Icons.AutoMirrored.Filled.ArrowBack)
                Text(stringResource(R.string.practice_back))
            }
        }
    }
}

/** A card's heading over a hairline. */
@Composable
private fun SectionHeader(title: String) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        CardTitle(title)
        HorizontalDivider()
    }
}

@Composable
private fun LilyCrest() {
    val accent = LocalSetupColors.current.accent
    Canvas(Modifier.size(24.dp)) {
        val k = size.width / 24
        val petals = Path().apply {
            moveTo(12 * k, 2 * k); lineTo(8 * k, 9 * k); lineTo(12 * k, 19 * k); lineTo(16 * k, 9 * k); close()
            moveTo(12 * k, 19 * k); lineTo(5 * k, 16 * k); lineTo(k, 7 * k); lineTo(8 * k, 11 * k)
            moveTo(12 * k, 19 * k); lineTo(19 * k, 16 * k); lineTo(23 * k, 7 * k); lineTo(16 * k, 11 * k)
            moveTo(12 * k, 18 * k); lineTo(12 * k, 23 * k)
        }
        drawPath(petals, accent.copy(alpha = 0.12f))
        drawPath(petals, accent, style = Stroke(1.5f * k, join = StrokeJoin.Round))
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun TopBar(title: String, onBack: (() -> Unit)?, actions: @Composable () -> Unit = {}) {
    val row = @Composable { Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) { actions() } }
    Surface(color = LocalSetupColors.current.surf.copy(alpha = HEADER_ALPHA)) {
        BoxWithConstraints(
            Modifier.fillMaxWidth().windowInsetsPadding(PageInsets.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Top)),
            contentAlignment = Alignment.Center,
        ) {
            val stack = maxWidth < 480.dp * LocalDensity.current.fontScale
            Column(Modifier.widthIn(max = PAGE_WIDTH).fillMaxWidth()) {
                TopAppBar(
                    expandedHeight = 56.dp,
                    windowInsets = WindowInsets(0, 0, 0, 0),
                    colors = TopAppBarDefaults.topAppBarColors(containerColor = Color.Transparent),
                    navigationIcon = {
                        if (onBack != null) {
                            val backInteraction = remember { MutableInteractionSource() }
                            IconButton(
                                onClick = onBack,
                                modifier = Modifier.keyRing(CircleShape, inside = true).clip(CircleShape).indication(backInteraction, plainRipple()),
                                interactionSource = backInteraction,
                            ) {
                                Icon(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.practice_back))
                            }
                        }
                    },
                    title = {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            LilyCrest()
                            Text(title, style = MaterialTheme.typography.titleLarge, maxLines = 1,
                                overflow = TextOverflow.Ellipsis, modifier = Modifier.semantics { heading() })
                        }
                    },
                    actions = { if (!stack) Box(Modifier.padding(end = 8.dp)) { row() } },
                )
                if (stack) Box(Modifier.align(Alignment.End).padding(start = 12.dp, end = 12.dp, bottom = 8.dp)) { row() }
            }
        }
    }
}

/** A page button of the top bar. */
@Composable
private fun BarButton(label: String, onClick: () -> Unit) =
    ActionButton(onClick, ButtonKind.SECONDARY, minHeight = 48.dp, padding = PaddingValues(horizontal = 16.dp)) { Text(label, maxLines = 1) }

private val PAGE_WIDTH = 1080.dp

/**
 * The height a side-by-side panel may take (its column's height), or null
 * when the panels stack in one page scroll. A bounded panel keeps its whole
 * frame on screen and scrolls its content inside, with a fading edge where
 * more is hidden: the frame is never cut at the screen edge.
 */
private val LocalPanelHeight = compositionLocalOf<Dp?> { null }

private val PANEL_PAD = 16.dp
private val PANEL_FADE = 22.dp

/** A card whose [footer] stays in place under the scrolling content, at the bottom of a [fill]ed one. */
@Composable
private fun Panel(modifier: Modifier = Modifier, footer: (@Composable () -> Unit)? = null, fill: Boolean = false, content: @Composable () -> Unit) {
    val bound = LocalPanelHeight.current
    SetupCard(if (bound != null) modifier.heightIn(max = bound) else modifier, PaddingValues(0.dp)) {
        val inside = Modifier.fillMaxWidth()
        val scroll = rememberScrollState()
        val layerPaint = remember { Paint() }
        Column(
            (if (bound != null) inside.weight(1f, fill = fill).fadingEdges(scroll, layerPaint).verticalScroll(scroll) else inside)
                .padding(PANEL_PAD),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) { content() }
        if (bound != null && footer != null) {
            Box(Modifier.fillMaxWidth().padding(start = PANEL_PAD, end = PANEL_PAD, bottom = PANEL_PAD)) { footer() }
        }
    }
}

/** Fades the content into the panel at an edge with more content beyond it (draw phase only). */
private fun Modifier.fadingEdges(scroll: ScrollState, layerPaint: Paint): Modifier =
    drawWithContent {
        val needsBottom = scroll.value < scroll.maxValue
        val needsTop = scroll.value > 0
        if (!needsBottom && !needsTop) {
            drawContent()
            return@drawWithContent
        }
        drawIntoCanvas { canvas ->
            canvas.saveLayer(Rect(Offset.Zero, size), layerPaint)
            try {
                drawContent()
                val fade = PANEL_FADE.toPx().coerceAtMost(size.height / 2f)
                if (needsBottom) {
                    drawRect(
                        Brush.verticalGradient(0f to Color.Black, 1f to Color.Transparent, startY = size.height - fade, endY = size.height),
                        topLeft = Offset(0f, size.height - fade), size = Size(size.width, fade), blendMode = BlendMode.DstIn,
                    )
                }
                if (needsTop) {
                    drawRect(
                        Brush.verticalGradient(0f to Color.Transparent, 1f to Color.Black, startY = 0f, endY = fade),
                        size = Size(size.width, fade), blendMode = BlendMode.DstIn,
                    )
                }
            } finally {
                canvas.restore()
            }
        }
    }

@Composable
private fun Label(title: String, hint: String? = null, modifier: Modifier = Modifier) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(2.dp)) {
        RowLabel(title)
        if (hint != null) Hint(phrasedHere(hint))
    }
}

/** The tag of the language the texts are drawn in (for the phrase rule and the faces). */
@Composable
private fun localeTagHere(): String = stringResource(R.string.app_locale_tag)

/** [text] broken only between phrases in Japanese and Chinese (the setup guide's rule). */
@Composable
internal fun phrasedHere(text: String): String = com.allbtimer.overlay.wizard.phrased(text, localeTagHere())

/** Start and Play again, the page's main action. */
@Composable
internal fun PracticeStartButton(label: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    ActionButton(onClick, ButtonKind.PRIMARY, modifier.fillMaxWidth()) {
        ButtonIcon(Icons.Filled.PlayArrow)
        Text(label, style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
    }
}

@Composable
private fun FieldRow(title: String, hint: String?, content: @Composable () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Label(title, hint)
        content()
    }
}

/**
 * Two panels side by side in landscape (centred and capped at 1080 dp on spacious tablets, each
 * scrolling in itself on phones), stacked in one scroll over [footer] when narrow. [match]:
 * both take one height, the taller one's on a tablet and the page's on a phone.
 */
@Composable
private fun TwoPanels(
    match: Boolean = false,
    footer: (@Composable () -> Unit)? = null,
    left: @Composable (Modifier) -> Unit,
    right: @Composable (Modifier) -> Unit,
) {
    BoxWithConstraints(Modifier.fillMaxSize().windowInsetsPadding(PageInsets.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom))) {
        val wide = maxWidth >= maxOf(600.dp, 450.dp * LocalDensity.current.fontScale)
        val spacious = wide && maxHeight >= 540.dp
        val pad = if (spacious) 16.dp else 12.dp
        if (wide) {
            Box(Modifier.fillMaxSize().padding(pad), contentAlignment = if (spacious) Alignment.Center else Alignment.TopCenter) {
                Row(
                    Modifier.widthIn(max = PAGE_WIDTH).fillMaxWidth().then(
                        when {
                            !match -> Modifier
                            spacious -> Modifier.height(IntrinsicSize.Max)
                            else -> Modifier.fillMaxHeight()
                        },
                    ),
                    horizontalArrangement = Arrangement.spacedBy(pad),
                ) {
                    val plate = if (match) Modifier.fillMaxHeight() else Modifier
                    CompositionLocalProvider(LocalPanelHeight provides (this@BoxWithConstraints.maxHeight - pad * 2).coerceAtLeast(0.dp)) {
                        Box(Modifier.weight(1.06f)) { left(plate) }
                        Box(Modifier.weight(1f)) { right(plate) }
                    }
                }
            }
        } else {
            val scroll = rememberScrollState()
            Column(Modifier.fillMaxSize()) {
                Column(
                    Modifier.weight(1f).fillMaxWidth().fadingEdges(scroll, remember { Paint() })
                        .verticalScroll(scroll).padding(pad),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    left(Modifier)
                    right(Modifier)
                }
                if (footer != null) Box(Modifier.fillMaxWidth().padding(pad)) { footer() }
            }
        }
    }
}

private fun signed(v: Long): String = if (v > 0) "+$v" else v.toString()
private fun pad2(v: Int): String = if (v < 10) "0$v" else v.toString()

@Composable
private fun effectsName(level: Int): String = stringResource(
    when (level) {
        Practice.DISTRACTION_OFF -> R.string.practice_effects_off
        Practice.DISTRACTION_LOW -> R.string.practice_effects_low
        3 -> R.string.practice_effects_real
        else -> R.string.practice_effects_medium
    },
)

// ------------------------------------------------------------ home

@Composable
private fun HomeBar(a: PracticeActivity) {
    TopBar(stringResource(R.string.practice_title), onBack = a::finishPractice) {
        BarButton(stringResource(R.string.practice_how)) { a.show(PracticeActivity.Screen.INTRO) }
        BarButton(stringResource(R.string.practice_history)) { a.show(PracticeActivity.Screen.HISTORY) }
    }
}

@Composable
private fun HomePage(a: PracticeActivity) {
    val gen = a.settingsGeneration
    val store = a.store
    val config = remember { ConfigStore(a) }
    var minutes by remember(gen) { mutableIntStateOf(store.minutes) }
    var effects by remember(gen) { mutableIntStateOf(store.effects) }
    var cooldown by remember(gen) { mutableStateOf(store.cooldown) }
    var ownMotion by remember(gen) { mutableStateOf(store.reducedMotion) }
    var window by remember(gen) { mutableStateOf(store.window()) }
    val calibration = remember(gen) { config.calibrationMs }
    val history by store.rounds.collectAsState()
    val start = @Composable { PracticeStartButton(stringResource(R.string.practice_start), a::startRound) }
    TwoPanels(
        match = true,
        footer = start,
        left = { m ->
            Panel(m, footer = start, fill = true) {
                val bound = LocalPanelHeight.current
                val type = MaterialTheme.typography
                Text(
                    phrasedHere(stringResource(R.string.practice_headline)),
                    style = if (bound == null || bound < DENSE_BELOW) type.titleLarge else type.headlineSmall,
                )
                Text(phrasedHere(stringResource(R.string.practice_lead)), color = LocalSetupColors.current.ink2)
                WindowScale(window, calibration)
                Hint(phrasedHere(stringResource(R.string.practice_timer_note)))
                PracticeStore.best(history, minutes).firstOrNull()?.let { b ->
                    Text(
                        phrasedHere(stringResource(R.string.practice_best_line, minutes, b.score.toInt())),
                        color = LocalSetupColors.current.warn, style = type.labelMedium,
                    )
                }
            }
        },
        right = { m ->
            Panel(m) {
                SectionHeader(stringResource(R.string.practice_this_round))
                FieldRow(stringResource(R.string.practice_length), null) {
                    Segmented(PracticeStore.LENGTHS.map { it to stringResource(R.string.practice_minutes_value, it) }, minutes, onSelect = {
                        minutes = it; store.minutes = it
                    })
                }
                FieldRow(stringResource(R.string.practice_effects), stringResource(R.string.practice_effects_hint)) {
                    Segmented((0..3).map { it to effectsName(it) }, effects, onSelect = { effects = it; store.effects = it })
                }
                SwitchRow(stringResource(R.string.practice_rest), cooldown, {
                    cooldown = it; store.cooldown = it
                }, hint = phrasedHere(stringResource(R.string.practice_rest_hint)))
                FieldRow(stringResource(R.string.practice_window), stringResource(R.string.practice_window_hint)) {
                    val current = window.first to window.second
                    val presets = PracticeStore.WINDOW_PRESETS.let { if (current in it) it else it + current }
                    Segmented(
                        presets.map { (start, end) ->
                            val widthMs = Customization.Rhythm.windowGeometry(start, end).widthMs
                            (start to end) to stringResource(R.string.practice_window_value, pad2(start), widthMs)
                        },
                        current,
                        onSelect = { (start, end) ->
                            store.setWindow(start, end)
                            window = store.window()
                        },
                    )
                }
                SwitchRow(stringResource(R.string.practice_reduce_motion), ownMotion ?: LocalSetupMotion.current.reduced, {
                    ownMotion = it; store.reducedMotion = it
                }, hint = phrasedHere(stringResource(R.string.practice_reduce_motion_hint)))
            }
        },
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun WindowScale(window: Triple<Int, Int, Int>, calibration: Long) {
    val (start, end, width) = window
    val c = LocalSetupColors.current
    Column(
        Modifier.fillMaxWidth().background(c.surf2, MaterialTheme.shapes.large).padding(horizontal = 14.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            val style = MaterialTheme.typography.labelLarge.copy(fontFeatureSettings = "tnum")
            Text(stringResource(R.string.practice_meta_window, pad2(start), pad2(end), width), color = c.accent, style = style)
            Text(stringResource(R.string.practice_summary_calibration, signed(calibration)), color = c.ink2, style = style.copy(fontSize = 12.sp))
        }
        Canvas(Modifier.fillMaxWidth().padding(horizontal = 9.dp).height(24.dp)) {
            // The countdown restarts at :00. A crossing window paints both ends.
            val unit = size.width / 100
            val x = (100 - start) % 100
            for (offset in listOf(x - 100, x)) {
                val lo = offset.coerceAtLeast(0) * unit
                val hi = (offset + width / 10).coerceAtMost(100) * unit
                if (hi <= lo) continue
                val box = Size(hi - lo, size.height)
                drawRoundRect(c.accent.copy(alpha = 0.34f), Offset(lo, 0f), box, CornerRadius(3.dp.toPx()))
                drawRoundRect(c.accent, Offset(lo, 0f), box, CornerRadius(3.dp.toPx()), Stroke(1.dp.toPx()))
            }
            for (i in 0..100) {
                val h = when { i % 25 == 0 -> 0.15f; i % 5 == 0 -> 0.46f; else -> 0.69f }
                drawLine(c.ink4, Offset(i * unit, h * size.height), Offset(i * unit, size.height * 0.88f), 1.dp.toPx())
            }
        }
        Row(Modifier.fillMaxWidth().clearAndSetSemantics {}, horizontalArrangement = Arrangement.SpaceBetween) {
            for (v in listOf(0, 75, 50, 25, 0)) Text(":" + pad2(v), style = numStyle(11f), color = c.ink3)
        }
    }
}

// ------------------------------------------------------------ introduction

private const val INTRO_STEPS = 4
private const val PICTURE_ASPECT = 1.4f

/** Keep navigation outside the scrolling text. Only the illustration scales to fit. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun PracticeIntro(reduced: Boolean, guide: PracticeGuide?, finish: () -> Unit) {
    var step by rememberSaveable { mutableIntStateOf(0) }
    val titles = intArrayOf(R.string.practice_intro_1_title, R.string.practice_intro_2_title, R.string.practice_intro_3_title, R.string.practice_intro_4_title)
    val bodies = intArrayOf(R.string.practice_intro_1_body, R.string.practice_intro_2_body, R.string.practice_intro_3_body, R.string.practice_intro_4_body)
    val title = stringResource(titles[step])
    val body = stringResource(bodies[step])
    BoxWithConstraints(Modifier.fillMaxSize().windowInsetsPadding(PageInsets), contentAlignment = Alignment.Center) {
        val compact = maxHeight < 420.dp || maxWidth < 680.dp
        val stack = maxWidth < 500.dp || maxWidth < 360.dp * LocalDensity.current.fontScale
        val gap = if (compact) 14.dp else 26.dp
        val outerPadH = if (compact) 12.dp else 24.dp
        val outerPadV = if (compact) 8.dp else 20.dp
        val innerPad = if (compact) 14.dp else 22.dp
        val picture = @Composable { modifier: Modifier ->
            Box(modifier, contentAlignment = Alignment.Center) {
                Crossfade(step, animationSpec = tween(if (reduced) 0 else FADE_MS), label = "introPic") { s ->
                    Box(Modifier.fillMaxWidth().aspectRatio(PICTURE_ASPECT), contentAlignment = Alignment.Center) {
                        if (guide != null) guide(s) else IntroPicture(s, reduced)
                    }
                }
            }
        }
        SetupCard(Modifier.widthIn(max = 1024.dp).padding(horizontal = outerPadH, vertical = outerPadV), PaddingValues(innerPad)) {
            Column(verticalArrangement = Arrangement.spacedBy(if (compact) 10.dp else 18.dp)) {
                Row(
                    Modifier.weight(1f, fill = false).fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(gap),
                ) {
                    key(step) {
                        BoxWithConstraints(Modifier.weight(1f)) {
                            val room = maxHeight
                            Column(
                                Modifier.verticalScroll(rememberScrollState()).padding(vertical = 2.dp),
                                verticalArrangement = Arrangement.spacedBy(if (compact) 8.dp else 14.dp),
                            ) {
                                Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
                                    Text(
                                        stringResource(R.string.practice_step, step + 1, INTRO_STEPS),
                                        color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.labelMedium,
                                    )
                                    LinearProgressIndicator(
                                        progress = { (step + 1f) / INTRO_STEPS },
                                        modifier = Modifier.fillMaxWidth().clearAndSetSemantics {}, drawStopIndicator = {},
                                    )
                                }
                                Text(
                                    phrasedHere(title),
                                    style = if (compact) MaterialTheme.typography.titleLarge else MaterialTheme.typography.headlineSmall,
                                    modifier = Modifier.semantics { heading() },
                                )
                                Text(
                                    phrasedHere(body),
                                    color = LocalSetupColors.current.ink2,
                                    style = MaterialTheme.typography.bodyLarge,
                                )
                                // Whole inside the room that scrolls: a taller picture never shows all of itself.
                                val widest = minOf(360.dp, (room - 4.dp).coerceAtLeast(0.dp) * PICTURE_ASPECT)
                                if (stack) picture(Modifier.widthIn(max = widest).fillMaxWidth().align(Alignment.CenterHorizontally))
                            }
                        }
                    }
                    if (!stack) picture(Modifier.weight(0.84f))
                }
                FlowRow(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.End),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    val last = step == INTRO_STEPS - 1
                    if (!last) ActionButton(finish, ButtonKind.TEXT, minHeight = 48.dp) { Text(stringResource(R.string.practice_skip)) }
                    if (step > 0) ActionButton({ step-- }, ButtonKind.SECONDARY, minHeight = 48.dp) {
                        ButtonIcon(Icons.AutoMirrored.Filled.ArrowBack)
                        Text(stringResource(R.string.practice_back))
                    }
                    ActionButton({ if (last) finish() else step++ }, ButtonKind.PRIMARY, Modifier.widthIn(min = 116.dp), minHeight = 48.dp) {
                        Text(stringResource(if (last) R.string.practice_got_it else R.string.practice_next))
                    }
                }
            }
        }
    }
}

/** The introduction's pictures show the battle, in one look for both themes. */
private val PICTURE_GROUND = Brush.linearGradient(listOf(Color(0xFF3A66AD), Color(0xFF213F78)))

/** The step's picture: abstract shapes only (no game art); steps 2 and 3 move. */
@Composable
internal fun IntroPicture(step: Int, reduced: Boolean) {
    Box(
        Modifier.fillMaxSize().clip(MaterialTheme.shapes.large).background(PICTURE_GROUND),
        contentAlignment = Alignment.Center,
    ) {
        if (step == 3) {
            MiniHistogram()
        } else {
            // Measure the real timer and gem art at their natural size first, so
            // the last card and the judgement can't be squeezed out of a row.
            Layout(
                modifier = Modifier.fillMaxSize().padding(12.dp),
                content = {
                    Box {
                        // The illustration has fixed art and text metrics at its natural size.
                        val style = LocalTextStyle.current
                        val demo = remember(style) {
                            Typography().bodyLarge.copy(fontFamily = style.fontFamily, localeList = style.localeList)
                        }
                        ProvideTextStyle(demo) {
                            when (step) {
                                0 -> IntroTimer("02:56:40", scalePercent = 150)
                                1 -> IntroCallDemo(reduced)
                                else -> IntroRestDemo(reduced)
                            }
                        }
                    }
                },
            ) { items, bounds ->
                val p = items.single().measure(Constraints())
                val fit = minOf(
                    1f,
                    bounds.maxWidth.toFloat() / p.width.coerceAtLeast(1),
                    bounds.maxHeight.toFloat() / p.height.coerceAtLeast(1),
                )
                layout(bounds.maxWidth, bounds.maxHeight) {
                    p.placeWithLayer((bounds.maxWidth - p.width) / 2, (bounds.maxHeight - p.height) / 2) {
                        scaleX = fit
                        scaleY = fit
                    }
                }
            }
        }
    }
}

/**
 * The practice timer as the round shows it: the production overlay surface
 * ([OverlayHudView], ink-boxed, in the user's face and look), never a
 * stand-in Text.
 */
@Composable
private fun IntroTimer(text: String, scalePercent: Int) {
    AndroidView(
        factory = { ctx ->
            val config = ConfigStore(ctx)
            OverlayHudView(ctx).apply {
                applyScale(scalePercent)
                applyLook(
                    LiveLook.resolve(
                        config.overlayLook,
                        Customization.SURFACE_OVERLAY,
                        Customization.OVERLAY_HOST_LOOK,
                        ContextCompat.getColor(ctx, R.color.overlay_offset_text),
                    ),
                )
                configureOffsets(0, false, null)
                render(text)
            }
        },
        update = { it.render(text) },
    )
}

@Composable
private fun MiniHistogram() {
    val bars = remember { floatArrayOf(0.1f, 0.2f, 0.45f, 0.8f, 1f, 0.7f, 0.4f, 0.25f, 0.1f) }
    Canvas(Modifier.fillMaxWidth(0.72f).height(110.dp)) {
        val w = size.width / bars.size
        drawRoundRect(Color.White.copy(alpha = 0.16f), Offset(w * 2.5f, 0f), Size(w * 4f, size.height), CornerRadius(8f))
        bars.forEachIndexed { i, v ->
            val h = size.height * 0.9f * v
            drawRoundRect(Color.White, Offset(i * w + 3f, size.height - h), Size(w - 6f, h), CornerRadius(4f))
        }
        drawLine(Color(PracticeArt.TONE[PracticeArt.TONE_PERFECT]), Offset(w * 4.6f, 0f), Offset(w * 4.6f, size.height), strokeWidth = 2.dp.toPx())
    }
}

// ------------------------------------------------------------ report

@Composable
internal fun ReportScreen(a: PracticeReportActions, data: PracticeReportData?) {
    Column(Modifier.fillMaxSize()) {
        ReportBar(a)
        ReportPage(a, data)
    }
}

@Composable
private fun ReportBar(a: PracticeReportActions) {
    TopBar(stringResource(R.string.practice_report_title), onBack = null) {
        BarButton(stringResource(R.string.practice_history)) { a.show(PracticeActivity.Screen.HISTORY) }
        BarButton(stringResource(R.string.practice_done)) { a.show(PracticeActivity.Screen.HOME) }
    }
}

@Composable
private fun ReportPage(a: PracticeReportActions, data: PracticeReportData?) {
    if (data == null) return
    val play = @Composable {
        PracticeStartButton(stringResource(R.string.practice_play_again), {
            if (a.active(data)) a.startRound()
        }, Modifier.testTag(ReportTags.PLAY_AGAIN))
    }
    TwoPanels(
        footer = play,
        left = { m -> Panel(m.testTag(ReportTags.SUMMARY)) { ReportSummary(data) } },
        right = { m -> Panel(m.testTag(ReportTags.ADVICE), footer = play) { ReportAdvice(a, data) } },
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ReportSummary(d: PracticeReportData) {
    val r = d.round.report
    val calls = r[Practice.RP_CALLS].toInt()
    val taps = d.round.taps.toInt()
    val grade = "SABCD"[r[Practice.RP_GRADE].toInt().coerceIn(0, 4)].toString()
    // A short side-by-side panel (a landscape phone) packs the score block a
    // little tighter; the histogram then takes what height is left.
    val bound = LocalPanelHeight.current
    val dense = bound != null && bound < DENSE_BELOW
    val density = LocalDensity.current
    val c = LocalSetupColors.current
    SummaryColumn(available = bound?.let { it - PANEL_PAD * 2 }, spacing = if (dense) 8.dp else 10.dp) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            val medallion = if (dense) 52.dp else 64.dp
            Box(
                Modifier.size(medallion).background(MEDAL, CircleShape).border(2.dp, MEDAL_RIM, CircleShape)
                    .semantics { contentDescription = grade },
                contentAlignment = Alignment.Center,
            ) {
                Text(grade, color = Color.White, style = numStyle(if (dense) 26f else 32f))
            }
            Column {
                FlowRow(verticalArrangement = Arrangement.Center) {
                    Text(r[Practice.RP_SCORE].toString(), color = c.ink, style = numStyle(if (dense) 28f else 34f), modifier = Modifier.align(Alignment.Bottom))
                    Text(" " + stringResource(R.string.practice_points), color = c.ink3, modifier = Modifier.align(Alignment.Bottom).padding(bottom = if (dense) 4.dp else 6.dp))
                }
                Text(stringResource(R.string.practice_report_calls, r[Practice.RP_HITS].toInt(), calls), color = c.ink2)
                if (d.newBest.collectAsState().value) Text(stringResource(R.string.practice_new_best), color = c.warn, style = MaterialTheme.typography.labelMedium)
            }
        }
        val meanX100 = r[Practice.RP_MEAN_X100]
        val mean = (meanX100 / 100.0).roundToLong()
        FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            val tile = Modifier.weight(1f).widthIn(min = 84.dp * density.fontScale)
            Kpi(
                if (taps > 0) "${signed(mean)} ms" else "-",
                stringResource(
                    when {
                        taps == 0 -> R.string.practice_average
                        abs(meanX100) < 1000 -> R.string.practice_on_target
                        mean > 0 -> R.string.practice_average_late
                        else -> R.string.practice_average_early
                    },
                ),
                tile, dense,
            )
            Kpi(if (taps > 1) "±${(r[Practice.RP_SD_X100] / 100.0).roundToInt()} ms" else "-", stringResource(R.string.practice_steadiness), tile, dense)
            Kpi("${(r[Practice.RP_HIT_RATE_PERMILLE] / 10.0).roundToInt()}%", stringResource(R.string.practice_in_window), tile, dense, c.accent)
        }
        FlowRow(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Count(stringResource(R.string.practice_count_perfect, r[RP_PERFECT].toInt()), PERFECT_DOT)
            Count(stringResource(R.string.practice_count_great, r[RP_GREAT].toInt()), c.accent)
            Count(stringResource(R.string.practice_count_good, r[RP_GOOD].toInt()), CLOSE_DOT)
            Count(stringResource(R.string.practice_count_miss, r[RP_MISS].toInt()), c.ink4)
            if (r[Practice.RP_ROW_RESTING] > 0) Count(stringResource(R.string.practice_count_resting, r[Practice.RP_ROW_RESTING].toInt()), c.ink4)
            if (r[Practice.RP_STRAYS] > 0) Count(stringResource(R.string.practice_count_strays, r[Practice.RP_STRAYS].toInt()), c.ink4)
            val far = d.round.farOff
            if (far > 0) Count(stringResource(R.string.practice_count_far, far.toInt()), c.accent, farOffHatch(c.accent, with(density) { 3.dp.toPx() }))
        }
        Histogram(d.histogram, d.windowMs, if (taps > 0) meanX100 / 100f else null)
        val meta = listOf(
            stringResource(R.string.practice_meta_window, pad2(d.round.windowStartCs), pad2(d.round.windowEndCs), d.windowMs),
            stringResource(R.string.practice_meta_effects, effectsName(d.round.effects)),
            stringResource(R.string.practice_summary_calibration, signed(d.round.calibrationMs)),
        ).joinToString("  ·  ")
        Hint(meta, Modifier.testTag(ReportTags.META))
    }
}

/** The grade's medal and the two tones the scheme has no colour for, the same in both themes. */
private val MEDAL = Brush.verticalGradient(listOf(Color(0xFF3A7BDC), Color(0xFF1D4FA8)))
private val MEDAL_RIM = Color(0xFFF0C465)
private val PERFECT_DOT = Color(0xFFB7791F)
private val CLOSE_DOT = Color(0xFF8A6FE0)

/** Layout tags on the report. */
internal object ReportTags {
    const val SUMMARY = "practice_report_summary"
    const val ADVICE = "practice_report_advice"
    const val META = "practice_report_meta"
    const val PLAY_AGAIN = "practice_report_play_again"
}

/** Below this panel height the summary packs tighter (landscape phones). */
private val DENSE_BELOW = 400.dp

/** The histogram block (labels, chart, axis) between its smallest legible and its natural height. */
private val HIST_MIN = 84.dp
private val HIST_MAX = 128.dp

/**
 * The summary's column: every child at its own height except the fourth
 * (the histogram), which takes the height left in [available] (the panel's
 * inner height), between [HIST_MIN] and [HIST_MAX]; [HIST_MAX] when the
 * panel is unbounded. When even [HIST_MIN] does not fit, the panel scrolls.
 */
@Composable
private fun SummaryColumn(available: Dp?, spacing: Dp, content: @Composable () -> Unit) {
    Layout(content) { measurables, c ->
        val gap = spacing.roundToPx()
        val loose = Constraints(minWidth = 0, maxWidth = c.maxWidth)
        val flex = 3
        val placeables = arrayOfNulls<androidx.compose.ui.layout.Placeable>(measurables.size)
        var fixed = gap * (measurables.size - 1).coerceAtLeast(0)
        for (i in measurables.indices) {
            if (i == flex) continue
            placeables[i] = measurables[i].measure(loose).also { fixed += it.height }
        }
        if (flex < measurables.size) {
            val min = maxOf(HIST_MIN.roundToPx(), 42.dp.roundToPx() + 32.sp.roundToPx())
            val max = maxOf(min, HIST_MAX.roundToPx())
            val h = if (available == null) max else (available.roundToPx() - fixed).coerceIn(min, max)
            placeables[flex] = measurables[flex].measure(Constraints.fixed(c.maxWidth, h))
            fixed += h
        }
        layout(c.maxWidth, fixed) {
            var y = 0
            for (p in placeables) {
                if (p == null) continue
                p.placeRelative(0, y)
                y += p.height + gap
            }
        }
    }
}

@Composable
private fun Kpi(value: String, caption: String, modifier: Modifier, dense: Boolean = false, ink: Color = LocalSetupColors.current.ink) {
    Surface(modifier, shape = MaterialTheme.shapes.large, color = LocalSetupColors.current.surf2) {
        Column(
            Modifier.padding(vertical = if (dense) 7.dp else 10.dp, horizontal = 8.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(value, color = ink, style = numStyle(if (dense) 17f else 19f), textAlign = TextAlign.Center)
            Text(caption, color = LocalSetupColors.current.ink3, style = MaterialTheme.typography.bodySmall, textAlign = TextAlign.Center)
        }
    }
}

@Composable
private fun Count(text: String, color: Color, hatch: Brush? = null) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(8.dp).then(if (hatch != null) Modifier.background(hatch, CircleShape) else Modifier.background(color, CircleShape)))
        Spacer(Modifier.width(5.dp))
        Text(text, color = LocalSetupColors.current.ink2, style = MaterialTheme.typography.bodySmall)
    }
}

/** Offsets in 10 ms bins over -250..250 (core histogram), window shaded, mean in crimson. */
private fun plotFraction(ms: Float) = (ms.coerceIn(-250f, 250f) + 250f) / 500f
private val axisTicks = intArrayOf(-250, -100, 0, 100, 250)

@Composable
private fun Histogram(hist: IntArray, windowMs: Int, meanMs: Float?) {
    val early = stringResource(R.string.practice_hist_early)
    val late = stringResource(R.string.practice_hist_late)
    val desc = stringResource(R.string.practice_hist_a11y)
    val c = LocalSetupColors.current
    // Fills the height the summary gives it: the chart takes what the labels leave.
    Column(Modifier.fillMaxSize().semantics { contentDescription = desc }) {
        Row(Modifier.fillMaxWidth()) {
            Text(early, color = c.accent, fontSize = 11.sp, modifier = Modifier.weight(1f))
            Text(late, color = c.foe, fontSize = 11.sp)
        }
        Canvas(Modifier.fillMaxWidth().weight(1f)) {
            for (line in 1..4) {
                val y = size.height * line / 4
                drawLine(if (line == 4) c.line2 else c.line, Offset(0f, y), Offset(size.width, y), 1.dp.toPx())
            }
            val bins = 50
            val max = (0 until Practice.HIST_LEN).maxOf { hist.getOrElse(it) { 0 } }.coerceAtLeast(1)
            fun x(ms: Float): Float = plotFraction(ms) * size.width
            drawRoundRect(c.accent.copy(alpha = 0.18f), Offset(x(-windowMs / 2f), 0f), Size(x(windowMs / 2f) - x(-windowMs / 2f), size.height), CornerRadius(6f))
            val bw = size.width / bins
            for (i in 0 until bins) {
                val n = hist.getOrElse(i) { 0 }
                if (n == 0) continue
                val h = (size.height - 6f) * n / max
                drawRoundRect(c.accent, Offset(i * bw + 1f, size.height - h), Size(bw - 2f, h), CornerRadius(2f))
            }
            // Far-off taps (outside +-250 ms, not timed): a hatched bar at each edge,
            // like the dot of their count (spec 14.5).
            val hatch = farOffHatch(c.accent, 3.dp.toPx())
            for ((idx, ex) in listOf(bins to 0f, bins + 1 to size.width - bw * 0.5f)) {
                val n = hist.getOrElse(idx) { 0 }
                if (n > 0) {
                    val h = (size.height - 6f) * n / max
                    drawRect(hatch, Offset(ex, size.height - h), Size(bw * 0.5f, h))
                }
            }
            drawLine(c.ink4, Offset(x(0f), 0f), Offset(x(0f), size.height), strokeWidth = 1.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(6f, 6f)))
            if (meanMs != null) drawLine(c.foe, Offset(x(meanMs), 0f), Offset(x(meanMs), size.height), strokeWidth = 2.dp.toPx())
        }
        Layout(
            modifier = Modifier.fillMaxWidth().padding(top = 4.dp).testTag("practice_axis"),
            content = {
                for (v in axisTicks) Text(signed(v.toLong()), color = c.ink3, style = numStyle(10f),
                    modifier = Modifier.testTag("practice_tick_$v"))
            },
        ) { items, bounds ->
            val labels = items.map { it.measure(Constraints()) }
            val width = bounds.maxWidth
            val xs = labels.mapIndexed { i, p ->
                (width * plotFraction(axisTicks[i].toFloat()) - p.width / 2f).roundToInt()
                    .coerceIn(0, (width - p.width).coerceAtLeast(0))
            }
            val h = labels.maxOf { it.height }
            val stagger = (1 until labels.size).any { xs[it] < xs[it - 1] + labels[it - 1].width + 2.dp.roundToPx() }
            layout(width, if (stagger) h * 2 else h) {
                labels.forEachIndexed { i, p -> p.place(xs[i], if (stagger && i % 2 == 1) h else 0) }
            }
        }
    }
}

@Composable
private fun ReportAdvice(a: PracticeReportActions, d: PracticeReportData) {
    SectionHeader(stringResource(R.string.practice_try_title))
    val r = d.round.report
    d.recommendations.forEachIndexed { i, rec ->
        val code = rec[0]
        val x = rec[1]
        val y = rec[2]
        var action: (() -> Unit)? = null
        var actionLabel = stringResource(R.string.practice_apply)
        val title: String
        val detail: String
        when (code) {
            Practice.RECO_MORE_TAPS -> {
                title = stringResource(R.string.practice_reco_more_title)
                detail = stringResource(R.string.practice_reco_more_detail, y.toInt(), x.toInt())
            }
            Practice.RECO_CALIBRATION -> {
                val meanMs = abs((r[Practice.RP_MEAN_X100] / 100.0).roundToInt())
                title = stringResource(if (y > 0) R.string.practice_reco_cal_late else R.string.practice_reco_cal_early, meanMs)
                val target = SessionTimeline.sanitizeCalibrationMs(x)
                val delta = target - d.edits.beforeMs
                detail = stringResource(
                    if (delta > 0 || (delta == 0L && y > 0)) R.string.practice_reco_cal_earlier else R.string.practice_reco_cal_later,
                    signed(target), abs(delta).toInt(),
                )
                action = { a.applyCalibration(target) }
            }
            Practice.RECO_HIGHWAY_ON, Practice.RECO_HIGHWAY_APPROACH -> {
                title = stringResource(R.string.practice_reco_spread, (r[Practice.RP_SD_X100] / 100.0).roundToInt())
                val approach = stringResource(R.string.rhythm_ms, x.toInt())
                detail = "${stringResource(R.string.cue_highway)} · ${stringResource(R.string.rhythm_approach)} $approach"
                action = { a.applyHighway(x.toInt()) }
            }
            Practice.RECO_WINDOW_WIDER -> {
                title = stringResource(R.string.practice_reco_wider, x.toInt())
                detail = stringResource(R.string.practice_reco_wider_detail, y.toInt())
                if (x <= MAX_WINDOW_MS) {
                    actionLabel = stringResource(R.string.practice_reco_wider_apply, x.toInt())
                    action = { a.applyWindowWidth(x.toInt()) }
                }
            }
            Practice.RECO_WINDOW_TIGHTER -> {
                title = stringResource(R.string.practice_reco_tighter)
                detail = stringResource(R.string.practice_reco_tighter_detail, (x / 100.0).roundToInt(), (y / 10.0).roundToInt())
            }
            Practice.RECO_NEXT_DISTRACTION -> {
                title = stringResource(R.string.practice_reco_next)
                detail = stringResource(R.string.practice_reco_next_detail, effectsName(x.toInt()))
                actionLabel = stringResource(R.string.practice_reco_next_apply)
                action = { a.applyEffects(x.toInt()) }
            }
            Practice.RECO_ROW_RESTING -> {
                title = stringResource(R.string.practice_reco_resting, x.toInt())
                detail = stringResource(R.string.practice_reco_resting_detail)
            }
            Practice.RECO_MISSED_CALLS -> {
                title = stringResource(R.string.practice_rec_missed_calls_title)
                detail = stringResource(R.string.practice_rec_missed_calls_detail)
            }
            Practice.RECO_CAL_LIMIT -> {
                title = stringResource(R.string.practice_rec_cal_limit_title)
                detail = stringResource(R.string.practice_rec_cal_limit_detail)
            }
            else -> {
                title = stringResource(R.string.practice_reco_none)
                detail = stringResource(R.string.practice_reco_none_detail)
            }
        }
        val calibration = code == Practice.RECO_CALIBRATION
        Advice(
            title, detail, actionLabel, d.edits.done(i),
            action = action?.let { act -> { d.edits.apply(a, d, i, act) } },
            undo = if (calibration) ({ d.edits.undo(a, d, i) }) else null,
        ) {
            if (calibration) CalibrationChange(d.edits.beforeMs, SessionTimeline.sanitizeCalibrationMs(x))
        }
    }
}

@Composable
private fun CalibrationChange(before: Long, after: Long) {
    val unit = stringResource(R.string.calibration_unit)
    val from = "${signed(before)} $unit"
    val to = "${signed(after)} $unit"
    val label = stringResource(R.string.practice_calibration_change, from, to)
    Row(
        Modifier.clearAndSetSemantics { contentDescription = label },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(from, style = MaterialTheme.typography.labelLarge, modifier = Modifier.weight(1f, fill = false))
        Icon(Icons.AutoMirrored.Filled.ArrowForward, contentDescription = null, modifier = Modifier.size(18.dp))
        Text(to, style = MaterialTheme.typography.labelLarge, color = LocalSetupColors.current.accent, modifier = Modifier.weight(1f, fill = false))
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Advice(
    title: String,
    detail: String,
    actionLabel: String,
    done: Boolean,
    action: (() -> Unit)?,
    undo: (() -> Unit)?,
    change: @Composable () -> Unit,
) {
    val c = LocalSetupColors.current
    Surface(Modifier.fillMaxWidth(), shape = MaterialTheme.shapes.large, color = c.surf2) {
        Column(Modifier.fillMaxWidth().padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            RowLabel(phrasedHere(title))
            Hint(phrasedHere(detail))
            if (action != null) FlowRow(
                Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
                verticalArrangement = Arrangement.Center,
            ) {
                Box(Modifier.weight(1f).widthIn(min = 120.dp * LocalDensity.current.fontScale).align(Alignment.CenterVertically)) { change() }
                if (done) {
                    Text(stringResource(R.string.practice_applied), style = MaterialTheme.typography.labelLarge,
                        color = c.ok, modifier = Modifier.heightIn(min = 48.dp).wrapContentHeight())
                    if (undo != null) ActionButton(undo, ButtonKind.TEXT, minHeight = 48.dp) { Text(stringResource(R.string.practice_undo)) }
                } else {
                    ActionButton(action, ButtonKind.DONE, minHeight = 48.dp) { Text(actionLabel, textAlign = TextAlign.Center) }
                }
            }
        }
    }
}

// ------------------------------------------------------------ history

@Composable
private fun HistoryBar(a: PracticeActivity) {
    val history by a.store.rounds.collectAsState()
    var confirm by remember { mutableStateOf(false) }
    if (confirm) {
        AlertDialog(
            onDismissRequest = { confirm = false },
            modifier = Modifier.watchKeys(),
            containerColor = LocalSetupColors.current.surf,
            text = {
                WindowBars()
                Text(stringResource(R.string.practice_clear_confirm), color = LocalSetupColors.current.ink)
            },
            confirmButton = {
                ActionButton({ a.store.clearHistory(); confirm = false }, ButtonKind.STOP, minHeight = 48.dp) { Text(stringResource(R.string.practice_clear)) }
            },
            dismissButton = {
                ActionButton({ confirm = false }, ButtonKind.SECONDARY, minHeight = 48.dp) { Text(stringResource(R.string.practice_cancel)) }
            },
        )
    }
    TopBar(stringResource(R.string.practice_history), onBack = a::historyBack) {
        if (history.isNotEmpty()) BarButton(stringResource(R.string.practice_clear)) { confirm = true }
    }
}

@Composable
private fun HistoryPage(a: PracticeActivity) {
    val history by a.store.rounds.collectAsState()
    TwoPanels(
        left = { m ->
            Panel(m) {
                SectionHeader(stringResource(R.string.practice_best_title))
                val rows = PracticeStore.LENGTHS.flatMap { len -> PracticeStore.best(history, len).mapIndexed { i, h -> Triple(len, i, h) } }
                if (rows.isEmpty()) {
                    Hint(stringResource(R.string.practice_history_empty))
                } else {
                    RoundsTable(
                        listOf(stringResource(R.string.practice_col_round), stringResource(R.string.practice_col_score), stringResource(R.string.practice_col_in_window), stringResource(R.string.practice_col_steady)),
                        rows.map { (len, i, h) -> listOf(stringResource(R.string.practice_best_row, len, i + 1), h.score.toString(), inWindow(h), steady(h)) },
                        highlight = LocalSetupColors.current.warn,
                    )
                }
            }
        },
        right = { m ->
            Panel(m) {
                SectionHeader(stringResource(R.string.practice_last_title))
                if (history.isEmpty()) {
                    Hint(stringResource(R.string.practice_history_empty))
                } else {
                    val pattern = remember { android.text.format.DateFormat.getBestDateTimePattern(java.util.Locale.getDefault(), "MMMdHHmm") }
                    val fmt = remember(pattern) { SimpleDateFormat(pattern, java.util.Locale.getDefault()) }
                    RoundsTable(
                        listOf(stringResource(R.string.practice_col_when), stringResource(R.string.practice_col_average), stringResource(R.string.practice_col_steady), stringResource(R.string.practice_col_in_window), stringResource(R.string.practice_col_effects)),
                        history.takeLast(12).asReversed().map { h ->
                            val mean = if (h.taps > 0) signed((h.report[Practice.RP_MEAN_X100] / 100.0).roundToLong()) else "-"
                            listOf(fmt.format(Date(h.atMs)), mean, steady(h), inWindow(h), effectsName(h.effects))
                        },
                    )
                }
            }
        },
    )
}

private fun inWindow(h: PracticeStore.Round): String = "${(h.report[Practice.RP_HIT_RATE_PERMILLE] / 10.0).roundToInt()}%"
private fun steady(h: PracticeStore.Round): String = if (h.taps > 1) "±${(h.report[Practice.RP_SD_X100] / 100.0).roundToInt()}" else "-"

/** A header and its rows in shared columns: no word and no number breaks inside ([tableColumns]). */
@Composable
private fun RoundsTable(header: List<String>, rows: List<List<String>>, highlight: Color = LocalSetupColors.current.ink) {
    val c = LocalSetupColors.current
    val base = LocalTextStyle.current
    val words = base.merge(TextStyle(fontSize = 13.sp, lineHeight = 18.sp, fontWeight = FontWeight.Normal))
    val number = numStyle(13f).copy(lineHeight = 18.sp)
    val styles = List(header.size) { if (it > 0 && (header.size == 4 || it < header.lastIndex)) number else words }
    val head = base.merge(TextStyle(fontSize = 11.5.sp, lineHeight = 15.sp, fontWeight = FontWeight.Bold))
    val measurer = rememberTextMeasurer(0)
    val density = LocalDensity.current
    BoxWithConstraints {
        val room = constraints.maxWidth - with(density) { (TABLE_SIDE * 2).roundToPx() }
        val gap = with(density) { TABLE_GAP.roundToPx() }
        val widths = remember(header, rows, styles, head, density, room) { tableColumns(measurer, header, rows, head, styles, room, gap) }
        Column {
            TableRow(header, widths, c.line2) { head to c.ink3 }
            for (row in rows) TableRow(row, widths, c.line) { styles[it] to if (it == 1) highlight else c.ink }
        }
    }
}

@Composable
private fun TableRow(cells: List<String>, widths: IntArray, line: Color, look: (Int) -> Pair<TextStyle, Color>) {
    val density = LocalDensity.current
    Row(
        Modifier.fillMaxWidth().drawBehind {
            drawLine(line, Offset(0f, size.height), Offset(size.width, size.height), 1.dp.toPx())
        }.padding(horizontal = TABLE_SIDE, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(TABLE_GAP),
    ) {
        for (i in widths.indices) {
            val (style, ink) = look(i)
            Text(
                cells[i], color = ink, style = style, textAlign = if (i == 0) TextAlign.Start else TextAlign.End,
                modifier = Modifier.width(with(density) { widths[i].toDp() }),
            )
        }
    }
}

/**
 * The columns' widths in px within [room]: the usual shares (the first column 1.65 of the others)
 * while every word and number fits its share, else each column its longest one plus a part of what
 * is left, and the last column dropped when even that does not fit.
 */
private fun tableColumns(
    measurer: TextMeasurer, header: List<String>, rows: List<List<String>>, head: TextStyle, styles: List<TextStyle>, room: Int, gap: Int,
): IntArray {
    fun width(text: String, style: TextStyle) = measurer.measure(text, style, maxLines = 1, softWrap = false).size.width + 1
    fun longest(text: String, style: TextStyle) = text.split(' ').maxOf { width(it, style) }
    val least = IntArray(header.size) { i -> maxOf(longest(header[i], head), rows.maxOf { longest(it[i], styles[i]) }) }
    val whole = IntArray(header.size) { i -> maxOf(width(header[i], head), rows.maxOf { width(it[i], styles[i]) }) }
    for (n in header.size downTo 2) {
        val free = room - gap * (n - 1)
        val share = free / (n + 0.65f)
        val usual = IntArray(n) { if (it == 0) free - share.toInt() * (n - 1) else share.toInt() }
        if ((0 until n).all { least[it] <= usual[it] }) return usual
        val left = free - (0 until n).sumOf { least[it] }
        if (left < 0 && n > 2) continue
        val wish = (0 until n).sumOf { whole[it] - least[it] }
        val part = if (wish == 0) 0f else (left.coerceAtLeast(0).toFloat() / wish).coerceAtMost(1f)
        val out = IntArray(n) { least[it] + ((whole[it] - least[it]) * part).toInt() }
        out[0] += (free - out.sum()).coerceAtLeast(0)
        return out
    }
    return intArrayOf(room)
}

private val TABLE_SIDE = 4.dp
private val TABLE_GAP = 6.dp

/** Diagonal stripes of the far-off taps' edge bins and their count dot. */
private fun farOffHatch(bar: Color, periodPx: Float): Brush = Brush.linearGradient(
    0f to bar, 0.5f to bar, 0.5f to bar.copy(alpha = 0.25f), 1f to bar.copy(alpha = 0.25f),
    start = Offset.Zero, end = Offset(periodPx, periodPx), tileMode = TileMode.Repeated,
)

// Report slots the Practice facade does not name (core report layout, spec 14.8).
private const val RP_PERFECT = 11
private const val RP_GREAT = 12
private const val RP_GOOD = 13
private const val RP_MISS = 14

/**
 * The widest team window the rhythm config keeps (core window sanitizer,
 * 30-990 ms): at 1000 ms the end would equal the start and the pair would
 * reset to `:90-:80`.
 */
private const val MAX_WINDOW_MS = 200L
