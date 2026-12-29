package com.allbtimer.overlay

import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.InputMode
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInputModeManager
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.LineBreak
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.coerceAtLeast
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.max
import androidx.compose.ui.unit.min
import androidx.compose.ui.unit.sp

private val OUT_QUAD = CubicBezierEasing(0.3333f, 0.6667f, 0.6667f, 1f)
private val INK = Color(0xFFF4F7FF)

/** How long the box unfolds, and folds up again. */
internal fun homeBoxMs(reduced: Boolean) = if (reduced) 120 else 250

/** Two texts under each other keep one line height across the seam. */
private val EVEN_LINES = LineHeightStyle(LineHeightStyle.Alignment.Center, LineHeightStyle.Trim.None)

/**
 * The game's own dialog with the app's words, asked by HOME, Escape and Back: it unfolds over the
 * darkened scene, so it is part of the stage and no window. The player's timer lies above the dark, which
 * is a view of its own ([shade] gives its level), and under the box: nothing covers an answer. The
 * round stands still behind it. Only its own answers and Back close it. [unit]: one canvas unit.
 */
@Composable
internal fun PracticeHomeBox(
    open: Boolean, unit: () -> Dp, reduced: Boolean, keep: () -> Unit, report: () -> Unit, quit: () -> Unit, gone: () -> Unit = {},
    shade: (Float) -> Unit = {},
) {
    val shown by animateFloatAsState(if (open) 1f else 0f, tween(homeBoxMs(reduced), easing = OUT_QUAD), label = "home")
    if (!open && shown == 0f) {
        SideEffect(gone)
        return
    }
    LaunchedEffect(Unit) { snapshotFlow { shown }.collect { shade(it) } }
    val colors = LocalSetupColors.current
    // Its ground is the scene's, dark in both themes: so is its keyboard ring.
    CompositionLocalProvider(LocalSetupColors provides remember(colors) { colors.copy(focus = Color.White) }) {
        BoxWithConstraints(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            val u = min(unit(), 1.1.dp)
            // The words' own scale: 1 at the default text size.
            val rem = with(LocalDensity.current) { 12.sp.toDp() / 12.dp }
            val size = max(u * 18, 12.dp) * rem
            val line = maxOf(u * 39, 17.dp, size * 1.35f)
            val glow = max(6.dp, u * 11)
            val spread = max(1.2.dp, u * 2.5f)
            Column(
                Modifier
                    // The box alone takes touches: one beside it is the timer's or the dark's.
                    .watchKeys()
                    .width(min(maxWidth - 24.dp, max(u * 660, min(300.dp * rem, 390.dp))))
                    .heightIn(min(u * 251, maxHeight - 16.dp), maxHeight - 16.dp)
                    .graphicsLayer {
                        alpha = shown
                        if (!reduced) scaleY = shown
                    }
                    .panel(max(10.dp, u * 21), max(1.dp, u * 2), glow, spread, max(2.dp, u * 4.5f), u)
                    .pointerInput(Unit) { awaitPointerEventScope { while (true) awaitPointerEvent().changes.forEach { it.consume() } } }
                    .clipToBounds()
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = max(u * 28, 10.dp)),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.SpaceBetween,
            ) {
                val title = stringResource(R.string.practice_end_title)
                val style = with(LocalDensity.current) {
                    LocalTextStyle.current.copy(
                        color = Color.White, fontSize = size.toSp(), lineHeight = line.toSp(), textAlign = TextAlign.Center,
                        lineBreak = LineBreak.Heading, lineHeightStyle = EVEN_LINES,
                    )
                }
                Column(
                    Modifier.padding(top = max(u * 44 - line / 2, 8.dp)).semantics { paneTitle = title },
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Text(phrasedHere(stringResource(R.string.practice_end_body)), style = style)
                    Text(phrasedHere(title), style = style)
                }
                Answers(open, u, size, this@BoxWithConstraints.maxWidth, keep, report, quit)
            }
        }
    }
}

/** Two equal buttons side by side, one above the other when the longer label needs it, and the quiet way out. */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
private fun Answers(open: Boolean, u: Dp, size: Dp, stage: Dp, keep: () -> Unit, report: () -> Unit, quit: () -> Unit) {
    val density = LocalDensity.current
    val style = with(density) { LocalTextStyle.current.copy(fontSize = size.toSp(), lineHeight = (size * 1.2f).toSp(), textAlign = TextAlign.Center) }
    val stay = stringResource(R.string.practice_end_keep)
    val end = stringResource(R.string.practice_end_report)
    val measurer = rememberTextMeasurer()
    val words = remember(stay, end, style, density) {
        with(density) { maxOf(measurer.measure(stay, style).size.width, measurer.measure(end, style).size.width).toDp() + 1.dp }
    }
    val button = maxOf(90.dp, u * 148, words + max(10.dp, u * 14) * 2)
    val tall = maxOf(u * 49, 32.dp, size * 1.6f)
    val area = max(48.dp, tall)
    val gap = max(18.dp, u * 52)
    val rem = with(density) { 12.sp.toDp() / 12.dp }
    val room = min(stage - 24.dp, max(u * 660, min(300.dp * rem, 390.dp))) - max(u * 28, 10.dp) * 2
    val stacked = button * 2 + gap > room
    val first = remember { FocusRequester() }
    val keys = LocalKeyNavigation.current
    val input = LocalInputModeManager.current
    LaunchedEffect(open) {
        if (!open || !keys.on) return@LaunchedEffect
        // Escape alone leaves the window in touch mode, where nothing takes the focus.
        input.requestInputMode(InputMode.Keyboard)
        first.requestFocus()
    }
    val edge = max(1.dp, u * 2)
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        val answers = @Composable {
            val at = if (stacked) Alignment.Center else Alignment.BottomCenter
            Answer(stay, style.copy(color = Color(0xFF3F3E4D)), min(button, room), area, tall, at, Modifier.focusRequester(first), open, keep) {
                val e = edge.toPx()
                drawRect(Color.White)
                drawRect(Color(0xFFC3CFE4), Offset(0f, this.size.height - e), Size(this.size.width, e))
                drawRect(Color(0xFFC3CFE4), Offset(this.size.width - e, 0f), Size(e, this.size.height))
            }
            Answer(end, style.copy(color = Color.White), min(button, room), area, tall, at, Modifier, open, report) {
                val e = edge.toPx()
                val dp = 1.dp.toPx()
                drawRect(Color(0xFF8C91CA), Offset(dp, dp), this.size)
                drawRect(
                    Brush.verticalGradient(
                        0f to Color(0xFF4A5284), 0.5f to Color(0xFF4A5284), 0.5f to Color(0xFF4C5488), 1f to Color(0xFF4C5488),
                        startY = 0f, endY = 4 * dp, tileMode = TileMode.Repeated,
                    ),
                )
                drawRect(Color(0xFF5049A4), Offset(e / 2, e / 2), Size(this.size.width - e, this.size.height - e), style = Stroke(e))
            }
        }
        if (stacked) {
            Column(Modifier.padding(top = 8.dp), Arrangement.spacedBy((10.dp - (area - tall)).coerceAtLeast(2.dp))) { answers() }
        } else {
            Row(Modifier.padding(top = 6.dp), Arrangement.spacedBy(gap)) { answers() }
        }
        val interaction = remember { MutableInteractionSource() }
        val pressed by interaction.collectIsPressedAsState()
        Box(
            Modifier.padding(top = 2.dp).keyRing(RectangleShape, inside = true)
                .clickable(interaction, null, open, role = Role.Button, onClick = quit)
                .background(if (pressed) Color(0x1AFFFFFF) else Color.Transparent)
                .heightIn(min = max(48.dp, u * 62)).padding(horizontal = 16.dp),
            contentAlignment = Alignment.Center,
        ) {
            val quiet = with(density) { (max(u * 17, 12.dp) * rem).toSp() }
            Text(
                stringResource(R.string.practice_end_quit),
                style = style.copy(color = INK, fontSize = quiet, textDecoration = TextDecoration.Underline),
            )
        }
    }
}

/** Drawn [tall] as in the game, pressable [area] high. */
@Composable
private fun Answer(
    label: String, style: TextStyle, width: Dp, area: Dp, tall: Dp, at: Alignment, modifier: Modifier, enabled: Boolean,
    onClick: () -> Unit, plate: DrawScope.() -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val focused by interaction.collectIsFocusedAsState()
    Box(
        modifier.width(width).heightIn(min = area).clickable(interaction, null, enabled, role = Role.Button, onClick = onClick),
        contentAlignment = at,
    ) {
        Box(
            Modifier.fillMaxWidth().heightIn(min = tall).keyRing(RectangleShape, focused = focused).drawBehind {
                plate()
                if (pressed) drawRect(Color.Black, alpha = 0.08f)
            }.padding(horizontal = 4.dp),
            contentAlignment = Alignment.Center,
        ) { Text(label, style = style) }
    }
}

private fun Modifier.panel(radius: Dp, edge: Dp, glow: Dp, spread: Dp, lip: Dp, u: Dp) = drawWithCache {
    val look = PanelLook(
        radius.toPx(), edge.toPx(), glow.toPx(), spread.toPx(), lip.toPx(), max(u, 0.47.dp).toPx(), (u * 2).toPx(),
        PracticeArt.HOME_GROUND, PracticeArt.HOME_GLOW, PracticeArt.HOME_LIP,
    )
    val image = look.render(size.width, size.height).asImageBitmap()
    onDrawBehind { drawImage(image, Offset(-look.margin, -look.margin)) }
}
