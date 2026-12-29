package com.allbtimer.overlay.wizard

import android.os.SystemClock
import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.background
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.only
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.LineBreak
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import com.allbtimer.overlay.ActionButton
import com.allbtimer.overlay.AdaptiveRow
import com.allbtimer.overlay.ButtonKind
import com.allbtimer.overlay.LocalSetupColors
import com.allbtimer.overlay.LocalSetupMotion
import com.allbtimer.overlay.PreviewScroll
import com.allbtimer.overlay.SetupMotion
import com.allbtimer.overlay.mascot.SLIP_SHADOW
import com.allbtimer.overlay.mascot.Talk
import com.allbtimer.overlay.mascot.typedText
import kotlinx.coroutines.delay

/*
 * The guide: one page of a guided walk-through presented by Nanaho (the
 * desktop ui/src/guide/Guide.tsx + guide.css). Top bar (step label and neutral dots,
 * never Signal Blue; Skip), the page (title, her WHOLE figure with the bubble
 * beside her head, the body), and the nav bar (Back, Next / Done).
 *
 * One composition at every size: "side" (room for a 460 dp page column beside
 * her: tablets, landscape phones) puts the body under the bubble to her right;
 * "stack" (portrait phones) puts it below her feet at full width. The whole
 * page scrolls as one, her figure with it, so the bubble never leaves her.
 * Without her figure it is the same page with the bubble alone, without her
 * name. A press anywhere shows the rest of a typing line; system Back on the
 * first page skips, else goes back; a hardware Escape skips.
 */

/** A nav button. [quiet]: Next drawn secondary (the page holds its own main action). */
@Immutable
class GuideAction(val label: String, val onClick: () -> Unit, val enabled: Boolean = true, val quiet: Boolean = false)

/**
 * The page's line typing out (25 ms a character, [Talk]): its start on the uptime clock,
 * -inf once a press showed it whole, +inf while it waits for her figure. A new text starts it again.
 */
@Stable
class GuideTyping {
    var text: String = ""
        private set
    var at by mutableDoubleStateOf(Double.NEGATIVE_INFINITY)
        private set

    /** Called every composition with the page's line: a new text types from now, or once it is no longer [held]. */
    fun follow(line: String, held: Boolean = false) {
        if (line == text && (held || at != Double.POSITIVE_INFINITY)) return
        text = line
        at = if (held) Double.POSITIVE_INFINITY else SystemClock.uptimeMillis().toDouble()
    }

    fun skip() {
        at = Double.NEGATIVE_INFINITY
    }

    /** Still typing at the uptime instant [now]. */
    fun typing(now: Double): Boolean = now - at < Talk.endMs(Talk.length(text))
}

/** Her figure for the page: drawn into a box of [height]. */
@Immutable
class GuideFigureSlot(val content: @Composable (height: Dp) -> Unit)

@Composable
fun Guide(
    page: String,
    stepIndex: Int,
    stepCount: Int,
    stepLabel: String,
    title: String,
    line: String,
    speaker: String,
    figure: GuideFigureSlot?,
    typing: GuideTyping?,
    back: GuideAction?,
    next: GuideAction,
    skip: GuideAction?,
    localeTag: String,
    body: @Composable ColumnScope.(wide: Boolean) -> Unit,
) {
    val c = LocalSetupColors.current
    val motion = LocalSetupMotion.current
    val titleFocus = remember { FocusRequester() }
    // A navigation effect runs after composition. Give the incoming step a fresh
    // viewport and pin on its very first layout, even during an outgoing fling.
    val scroll = remember(page) { ScrollState(0) }

    // System Back belongs to the Wizard, which reads the page when Back comes. A handler here
    // registered later and won, with this composition's captured page: two quick Backs on the
    // second page left the wizard open on the first instead of skipping.
    // A new page: back to its top, its title focused (TalkBack reads it first), one short rise.
    val rise = remember { Animatable(1f) }
    LaunchedEffect(page) {
        scroll.scrollTo(0)
        runCatching { titleFocus.requestFocus() }
        if (!motion.reduced) {
            rise.snapTo(0f)
            rise.animateTo(1f, motion.spec(SetupMotion.STATE_MS, SetupMotion.EaseOut))
        }
    }

    BoxWithConstraints(
        Modifier
            .fillMaxSize()
            .background(c.bg)
            .background(Brush.verticalGradient(0f to c.bgSky, 0.45f to c.bg, 1f to c.bgBlush))
            .pointerInput(typing) {
                // A press anywhere shows the rest of her line (not consumed).
                awaitEachGesture {
                    awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                    val t = typing ?: return@awaitEachGesture
                    if (t.typing(SystemClock.uptimeMillis().toDouble())) t.skip()
                }
            }
            .onKeyEvent { e ->
                if (e.type == KeyEventType.KeyDown && e.key == Key.Escape && skip != null) {
                    skip.onClick()
                    true
                } else false
            }
            .testTag(GUIDE_TAG),
    ) {
        val density = LocalDensity.current
        val direction = androidx.compose.ui.platform.LocalLayoutDirection.current
        val safe = WindowInsets.safeDrawing
        val usableWidth = maxWidth - with(density) {
            (safe.getLeft(this, direction) + safe.getRight(this, direction)).toDp()
        }
        val w = usableWidth.value.toDouble()
        val h = maxHeight.value.toDouble()
        val layout = GuideLayout.of(w, h)
        val wide = usableWidth >= 600.dp
        val shortLandscape = h <= 500 && w > h
        // The keyboard covers the footer. Reserving its height as well as the
        // IME inset can leave no viewport for the focused field in landscape.
        val ime = WindowInsets.ime
        val keyboard by remember(ime, density) { derivedStateOf { ime.getBottom(density) > 0 } }
        val pad = GuideLayout.pad(w).dp
        val hasFigure = figure != null
        val col = 600.dp
        // On phones a small gap. Give the rest of the row to the text, keeping
        // the full-size figure and the user's type scale.
        val gap = if (layout.side) GuideLayout.SIDE_GAP.dp else 10.dp
        val bubbleWidth = minOf(col, usableWidth - pad * 2) - layout.figW.dp - gap
        val stackBubble = !layout.side && bubbleWidth < 24.dp + 150.dp * density.fontScale
        val pageMax = if (hasFigure && layout.side) layout.figW.dp + GuideLayout.SIDE_GAP.dp + col else col
        Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Top))) {
            // ---------------------------------------------------------------- top bar
            if (!keyboard || h >= 500) Row(
                Modifier.fillMaxWidth().padding(horizontal = pad).padding(
                    top = if (shortLandscape) 4.dp else 14.dp,
                    bottom = if (shortLandscape) 2.dp else 10.dp,
                ),
                horizontalArrangement = Arrangement.Center,
            ) {
                Layout(
                    modifier = Modifier.widthIn(max = pageMax).fillMaxWidth(),
                    content = {
                        Row(Modifier.heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
                            Text(stepLabel, style = MaterialTheme.typography.labelMedium, color = c.ink3)
                            if (wide) {
                                Spacer(Modifier.width(12.dp))
                                StepDots(stepIndex, stepCount)
                            }
                        }
                        Box(Modifier.heightIn(min = 48.dp), contentAlignment = Alignment.Center) {
                            if (skip != null) {
                                ActionButton(skip.onClick, ButtonKind.SECONDARY, minHeight = 48.dp) { Text(skip.label) }
                            }
                        }
                    },
                ) { items, bounds ->
                    // At large type (especially Japanese), give Skip a second line
                    // before the step label can squeeze it down to half a word.
                    val width = bounds.maxWidth
                    val (step, action) = items.map { it.measure(Constraints(maxWidth = width)) }
                    val stack = step.width + 8.dp.roundToPx() + action.width > width
                    val height = if (stack) step.height + action.height else maxOf(step.height, action.height)
                    layout(width, height) {
                        step.place(0, if (stack) 0 else (height - step.height + 1) / 2)
                        action.place(width - action.width, if (stack) step.height else (height - action.height + 1) / 2)
                    }
                }
            }
            // ---------------------------------------------------------------- the page
            Box(Modifier.weight(1f).fillMaxWidth().imePadding()) {
                PreviewScroll(
                    scroll, wide, page = page, modifier = Modifier.fillMaxSize(),
                    padding = Modifier.padding(horizontal = pad).padding(
                        top = if (shortLandscape) 0.dp else 4.dp,
                        bottom = if (shortLandscape) 16.dp else 28.dp,
                    ),
                ) {
                    Column(Modifier.widthIn(max = pageMax).fillMaxWidth()) {
                        val enter = Modifier.graphicsLayer {
                            alpha = rise.value
                            translationY = (1f - rise.value) * 6.dp.toPx()
                        }
                        val titleInline = shortLandscape && figure != null && !stackBubble && layout.side
                        val heading = @Composable {
                            Text(
                                phrased(title, localeTag),
                                style = MaterialTheme.typography.titleLarge.copy(
                                    fontSize = if (shortLandscape) 18.sp else 22.sp,
                                    lineHeight = if (shortLandscape) 24.sp else 30.sp,
                                    fontWeight = FontWeight.Bold,
                                ),
                                color = c.ink,
                                modifier = Modifier
                                    .padding(
                                        top = if (shortLandscape) 0.dp else 4.dp,
                                        bottom = if (shortLandscape) 6.dp else 14.dp,
                                    )
                                    .then(enter)
                                    .semantics { heading() }
                                    .focusRequester(titleFocus)
                                    .focusable(),
                            )
                        }
                        if (!titleInline) heading()
                        val bubble = @Composable { mod: Modifier ->
                            Bubble(
                                line = line,
                                speaker = if (hasFigure) speaker else null,
                                typing = typing,
                                narrow = hasFigure && !stackBubble && !layout.side,
                                localeTag = localeTag,
                                compact = shortLandscape,
                                rise = { rise.value },
                                modifier = mod,
                            )
                        }
                        val bodyCol = @Composable { mod: Modifier ->
                            Column(mod.then(enter), verticalArrangement = Arrangement.spacedBy(12.dp)) { body(wide) }
                        }
                        if (figure == null) {
                            bubble(Modifier.fillMaxWidth())
                            bodyCol(Modifier.fillMaxWidth().padding(top = if (shortLandscape) 10.dp else 18.dp))
                        } else if (stackBubble) {
                            Box(Modifier.align(Alignment.CenterHorizontally).size(layout.figW.dp, layout.figH.dp)) {
                                figure.content(layout.figH.dp)
                            }
                            bubble(Modifier.fillMaxWidth().padding(top = 8.dp))
                            bodyCol(Modifier.fillMaxWidth().padding(top = 16.dp))
                        } else if (layout.side) {
                            Row {
                                Box(Modifier.size(layout.figW.dp, layout.figH.dp)) { figure.content(layout.figH.dp) }
                                Spacer(Modifier.width(gap))
                                Column(Modifier.weight(1f).widthIn(max = col)) {
                                    if (titleInline) heading()
                                    bubble(Modifier.fillMaxWidth().padding(top = if (shortLandscape) 0.dp else (layout.figH * 0.02f).dp))
                                    bodyCol(Modifier.fillMaxWidth().padding(top = if (shortLandscape) 10.dp else 18.dp))
                                }
                            }
                        } else {
                            Row {
                                Box(Modifier.size(layout.figW.dp, layout.figH.dp)) { figure.content(layout.figH.dp) }
                                Spacer(Modifier.width(gap))
                                bubble(Modifier.weight(1f).padding(top = (layout.figH * 0.02f).dp))
                            }
                            bodyCol(Modifier.fillMaxWidth().padding(top = 16.dp))
                        }
                    }
                }
            }
            // ---------------------------------------------------------------- nav bar
            if (!keyboard) Box(
                Modifier
                    .fillMaxWidth()
                    .background(c.surf.copy(alpha = 0.72f))
                    .drawBehind { drawLine(c.line, Offset(0f, 0f), Offset(size.width, 0f), 1.dp.toPx()) }
                    .windowInsetsPadding(WindowInsets.navigationBars)
                    .padding(horizontal = pad, vertical = if (shortLandscape) 6.dp else 12.dp),
                contentAlignment = Alignment.Center,
            ) {
                val previous = @Composable {
                    if (back != null) {
                        ActionButton(onClick = back.onClick, kind = ButtonKind.SECONDARY, enabled = back.enabled, modifier = Modifier.widthIn(min = 120.dp)) {
                            Text(back.label, style = MaterialTheme.typography.labelLarge)
                        }
                    }
                }
                val forward = @Composable {
                    ActionButton(
                        onClick = next.onClick,
                        kind = if (next.quiet) ButtonKind.SECONDARY else ButtonKind.PRIMARY,
                        enabled = next.enabled,
                        modifier = Modifier.widthIn(min = 120.dp).testTag(GUIDE_NEXT_TAG),
                    ) { Text(next.label, style = MaterialTheme.typography.labelLarge) }
                }
                if (wide) {
                    Row(Modifier.widthIn(max = pageMax).fillMaxWidth()) {
                        previous()
                        Spacer(Modifier.weight(1f))
                        forward()
                    }
                } else {
                    AdaptiveRow(gap = 10.dp) {
                        previous()
                        forward()
                    }
                }
            }
        }
    }
}

/** Neutral step dots: done ones a shade darker, the current one a wider pill (no Signal Blue). */
@Composable
private fun StepDots(index: Int, count: Int) {
    val c = LocalSetupColors.current
    Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
        for (i in 0 until count) {
            val on = i == index
            Box(
                Modifier
                    .size(if (on) 18.dp else 6.dp, 6.dp)
                    .background(
                        when {
                            on -> c.ink2
                            i < index -> c.ink4
                            else -> c.line2
                        },
                        RoundedCornerShape(50),
                    ),
            )
        }
    }
}

/**
 * Her bubble: a plain ink box in the flow, beside her from her hair line down, her name over
 * the words. [narrow]: beside her on a phone. [rise]: how far it has come in (0 to 1).
 */
@Composable
private fun Bubble(
    line: String,
    speaker: String?,
    typing: GuideTyping?,
    narrow: Boolean,
    localeTag: String,
    compact: Boolean = false,
    rise: () -> Float,
    modifier: Modifier,
) {
    val c = LocalSetupColors.current
    val inset = when {
        compact -> 14.dp
        narrow -> 12.dp
        else -> 18.dp
    }
    Column(
        modifier
            // One layer for the fade and the shadow: a shadow drawn inside it would be cut at its edge.
            .graphicsLayer {
                alpha = rise()
                translationY = (1f - rise()) * 6.dp.toPx()
                shadowElevation = 10.dp.toPx()
                shape = BUBBLE_SHAPE
                clip = true
                ambientShadowColor = SLIP_SHADOW
                spotShadowColor = SLIP_SHADOW
            }
            .background(c.ink)
            .padding(
                start = inset, end = inset,
                top = if (compact) 8.dp else 13.dp,
                bottom = if (compact) 9.dp else 14.dp,
            )
            .testTag(GUIDE_BUBBLE_TAG),
    ) {
        if (speaker != null) {
            Text(
                speaker,
                modifier = Modifier.padding(bottom = 4.dp),
                style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.Bold, letterSpacing = 0.08.em),
                color = c.surf.copy(alpha = 0.72f),
            )
        }
        val style = MaterialTheme.typography.bodyLarge.copy(
            fontSize = if (compact) 14.sp else 15.sp,
            lineHeight = if (compact) 20.sp else 25.5.sp,
            lineBreak = LineBreak.Paragraph.copy(strategy = LineBreak.Strategy.Simple),
        )
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            val measurer = rememberTextMeasurer()
            val width = constraints.maxWidth
            // The wide page fills its column. In a narrow bubble choose the cuts
            // once, before typing starts, using the actual locale face and scale.
            val text = remember(line, localeTag, style, width, measurer) {
                if (maxWidth >= 460.dp) phrased(line, localeTag, guide = true)
                else {
                    val layout = measurer.measure(line, style, softWrap = false)
                    balancedGuide(line, localeTag, width) { layout.getHorizontalPosition(it, true) }
                }
            }
            val words = Modifier.fillMaxWidth().semantics { contentDescription = line }
            if (typing == null) Text(text, style = style, color = c.surf, modifier = words)
            else TypedLine(text, typing, style, words)
        }
    }
}

/** The line as it types out: only this leaf recomposes while it types (one wake per character). */
@Composable
private fun TypedLine(text: String, typing: GuideTyping, style: androidx.compose.ui.text.TextStyle, modifier: Modifier) {
    val c = LocalSetupColors.current
    val len = Talk.length(text) - text.count { it == WORD_JOINER }
    var now by androidx.compose.runtime.remember { mutableDoubleStateOf(SystemClock.uptimeMillis().toDouble()) }
    val at = typing.at
    val count = if (at == Double.NEGATIVE_INFINITY) len else Talk.revealCount(Talk.wholeMs(now - at), len)
    LaunchedEffect(at, len) {
        while (true) {
            now = SystemClock.uptimeMillis().toDouble()
            // Waiting for her figure: the start re-keys this effect.
            if (at.isInfinite() || Talk.revealCount(Talk.wholeMs(now - at), len) >= len) break
            delay(Talk.REVEAL_MS)
        }
    }
    // The whole line is laid out (and read by TalkBack) from the start; the rest is transparent.
    Text(
        typedText(text, count, Color.Transparent),
        style = style,
        color = c.surf,
        modifier = modifier,
    )
}

private val BUBBLE_SHAPE = RoundedCornerShape(14.dp)

const val GUIDE_TAG = "guide"
const val GUIDE_BUBBLE_TAG = "guide-bubble"
const val GUIDE_NEXT_TAG = "guide-next"
