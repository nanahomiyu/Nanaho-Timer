package com.allbtimer.overlay.mascot

import com.allbtimer.overlay.keyRing
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.scale as drawScale
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import com.allbtimer.overlay.ConfigStore
import com.allbtimer.overlay.LocalSetupColors
import com.allbtimer.overlay.R
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/*
 * Her bubble (the slip beside her head) and its voice / close controls.
 */

/**
 * Her line on the setup screen (the desktop `.mascot-bubble`): a plain box beside her head on the
 * raised surface with a hairline, no tail and no name, as wide as its longest row ([slipLines]),
 * at most 264 dp, wider only where it would be taller than the screen. A tap on it closes the
 * line. Her two controls (voice, close) stand apart in a column beside her head ([MascotControls]), never in the text.
 */
@Composable
internal fun MascotBubble(stage: MascotStageState, text: String, voice: Boolean) {
    val c = LocalSetupColors.current
    val density = LocalDensity.current
    val measurer = rememberTextMeasurer()
    val style = slipStyle(stage.localeTag)
    val padH = with(density) { 12.dp.toPx() }
    val edge = with(density) { 8.dp.toPx() }
    // The slip's right edge at 20 % of her box, its bottom at 24 % of its height (her chin).
    val right = stage.boxLeft + stage.boxW * 0.2f
    val left = max(edge, stage.slipMinX)
    val top = max(edge, stage.slipMinY)
    val widest = right - left
    val tallest = stage.slipMaxY - top - with(density) { (8 + 9).dp.toPx() }
    val lines = remember(text, widest, tallest, style, density) {
        fun rows(width: Float) =
            slipLines(measurer, text, stage.localeTag, style, (width - 2 * padH - 2 * density.density).coerceAtLeast(1f).toInt())
        var maxW = min(with(density) { SLIP_MAX_DP.dp.toPx() }, widest)
        var rows = rows(maxW)
        while (rows.height > tallest && maxW < widest) {
            maxW = min(maxW * 1.1f, widest)
            rows = rows(maxW)
        }
        rows
    }
    val w = lines.width + 2 * padH + 3 * density.density
    val x = max(left, right - w)
    val anchor = stage.boxTop + stage.boxH * SLIP_ANCHOR
    val shape = RoundedCornerShape(6.dp)
    val close = stringResource(R.string.mascot_bubble_close)
    Box(
        Modifier
            // Bottom on the anchor in the same pass that measures it: a measured height carried
            // through state placed the slip's TOP there until a later frame (a slip-height low).
            .layout { measurable, constraints ->
                val p = measurable.measure(constraints)
                layout(p.width, p.height) { p.place(x.roundToInt(), slipTop(anchor, p.height, top).roundToInt()) }
            }
            .width(with(density) { w.toDp() })
            .keyRing(shape)
            .shadow(10.dp, shape, ambientColor = SLIP_SHADOW, spotColor = SLIP_SHADOW)
            .clip(shape)
            // Dark: one step above the cards it floats over, so it reads as her slip, not the page.
            .background(if (c.dark) c.surf2 else c.surf)
            .border(1.dp, c.line, shape)
            .clickable(onClickLabel = close) { stage.endSpeech() }
            .padding(start = 12.dp, end = 12.dp, top = 8.dp, bottom = 9.dp)
            .testTag(MASCOT_SLIP_TAG),
    ) {
        MascotTypedSlipText(stage, text, lines.text, style, c.ink)
    }
    MascotControls(stage, voice)
}

/** Leaf composable: only this text recomposes at ~40 Hz while a line types out. */
@Composable
private fun MascotTypedSlipText(
    stage: MascotStageState,
    line: String,
    rows: String,
    style: androidx.compose.ui.text.TextStyle,
    ink: androidx.compose.ui.graphics.Color,
) {
    Text(
        typedText(rows, stage.typed, androidx.compose.ui.graphics.Color.Transparent),
        style = style,
        color = ink,
        modifier = Modifier.semantics { contentDescription = line },
    )
}

@Composable
internal fun slipStyle(localeTag: String) = MaterialTheme.typography.bodyMedium.copy(
    fontSize = 13.5.sp,
    lineHeight = (13.5 * 1.55).sp,
    fontWeight = FontWeight.SemiBold,
    letterSpacing = if (com.allbtimer.overlay.wizard.isCjkLang(localeTag)) 0.04.em else 0.em,
    lineBreak = androidx.compose.ui.text.style.LineBreak.Simple,
)

/** Her voice toggle and close: quiet 18 dp icons with a soft halo, 32 dp hit areas, in a column beside her head. */
@Composable
private fun MascotControls(stage: MascotStageState, voice: Boolean) {
    val c = LocalSetupColors.current
    val context = LocalContext.current
    val store = remember { ConfigStore(context) }
    val halo = c.surf.copy(alpha = 0.88f)
    val voiceLabel = stringResource(R.string.mascot_voice_label)
    val close = stringResource(R.string.mascot_bubble_close)
    Column(Modifier.offset { IntOffset((stage.boxLeft + stage.boxW * 0.7f).roundToInt(), (stage.boxTop + stage.boxH * 0.03f).roundToInt()) }) {
        CtlIcon(
            paths = if (voice) VOICE_ON else VOICE_OFF,
            ink = c.ink.copy(alpha = if (voice) 0.8f else 0.6f),
            halo = halo,
            modifier = Modifier
                .keyRing(CircleShape)
                .toggleable(value = voice, role = Role.Switch) { v ->
                    MascotPrefs.voice.value = v
                    store.mascotVoice = v
                }
                .semantics { contentDescription = voiceLabel }
                .testTag(MASCOT_VOICE_TAG),
        )
        CtlIcon(
            paths = CLOSE,
            ink = c.ink.copy(alpha = 0.8f),
            halo = halo,
            modifier = Modifier
                .keyRing(CircleShape)
                .clickable(role = Role.Button) { stage.endSpeech() }
                .semantics { contentDescription = close }
                .testTag(MASCOT_CLOSE_TAG),
        )
    }
}

/** One control: the web's 16-unit icon (filled speaker body + 1.6 strokes) drawn at 18 dp over its halo. */
@Composable
private fun CtlIcon(paths: CtlPaths, ink: androidx.compose.ui.graphics.Color, halo: androidx.compose.ui.graphics.Color, modifier: Modifier) {
    Box(modifier.size(32.dp).clip(CircleShape), contentAlignment = Alignment.Center) {
        Canvas(Modifier.size(18.dp)) {
            val k = size.minDimension / 16f
            drawScale(k, k, pivot = androidx.compose.ui.geometry.Offset.Zero) {
                fun stroke(w: Float) = androidx.compose.ui.graphics.drawscope.Stroke(w, cap = androidx.compose.ui.graphics.StrokeCap.Round, join = androidx.compose.ui.graphics.StrokeJoin.Round)
                // The halo: the screen's ground around the strokes (stacked 1-3 px glows on the web).
                for ((wd, a) in HALO_PASSES) {
                    paths.fill?.let { drawPath(it, halo, alpha = a, style = stroke(wd / k)) }
                    drawPath(paths.stroke, halo, alpha = a, style = stroke(1.6f + wd / k))
                }
                paths.fill?.let { drawPath(it, ink) }
                drawPath(paths.stroke, ink, style = stroke(1.6f))
            }
        }
    }
}

private class CtlPaths(val fill: Path?, val stroke: Path)

private fun svg(d: String): Path = androidx.compose.ui.graphics.vector.PathParser().parsePathString(d).toPath()

private val SPEAKER by lazy { svg("M2.5 6h2.6L8.6 3v10L5.1 10H2.5Z") }
private val VOICE_ON by lazy { CtlPaths(SPEAKER, svg("M10.9 5.7c.7.6 1.1 1.4 1.1 2.3s-.4 1.7-1.1 2.3M12.7 3.9c1.2 1.1 1.9 2.5 1.9 4.1s-.7 3-1.9 4.1")) }
private val VOICE_OFF by lazy { CtlPaths(SPEAKER, svg("m10.6 6 3.8 4M14.4 6l-3.8 4")) }
private val CLOSE by lazy { CtlPaths(null, svg("m4 4 8 8M12 4l-8 8")) }

/** Halo strokes (extra width in px at the icon's scale, alpha), widest first. */
private val HALO_PASSES = listOf(6f to 0.3f, 4f to 0.45f, 2f to 0.7f)

private const val SLIP_MAX_DP = 264
internal val SLIP_SHADOW = androidx.compose.ui.graphics.Color(0x73101828)

/** Her line in rows that end between phrases, the width of the longest (px, at most its limit) and their height. */
internal class SlipLines(val text: String, val width: Float, val height: Int)

/** Measured once per line, never per typed character (typing only hides the rest). */
internal fun slipLines(measurer: androidx.compose.ui.text.TextMeasurer, line: String, tag: String, style: androidx.compose.ui.text.TextStyle, maxPx: Int): SlipLines {
    val whole = measurer.measure(line, style, softWrap = false)
    val rows = com.allbtimer.overlay.wizard.balancedGuide(line, tag, maxPx) { whole.getHorizontalPosition(it, true) }
    val laid = measurer.measure(rows, style, softWrap = false)
    val widest = (0 until laid.lineCount).maxOf { laid.getLineRight(it) - laid.getLineLeft(it) }
    // A phrase wider than the slip (the narrowest side column): the platform's own wrap.
    if (widest <= maxPx) return SlipLines(rows, min(maxPx.toFloat(), kotlin.math.ceil(widest)), laid.size.height)
    val wrapped = measurer.measure(line, style, constraints = androidx.compose.ui.unit.Constraints(maxWidth = maxPx))
    return SlipLines(line, maxPx.toFloat(), wrapped.size.height)
}

const val MASCOT_SLIP_TAG = "mascot-slip"
const val MASCOT_BOX_TAG = "mascot-box"

/** Her slip's bottom edge, as a fraction of her box from its top (her chin; the web's 0.76 from her feet). */
const val SLIP_ANCHOR = 0.24f

/** The slip's top: its bottom on [anchor], never above [edge]. */
fun slipTop(anchor: Float, height: Int, edge: Float): Float = max(edge, anchor - height)
const val MASCOT_VOICE_TAG = "mascot-voice"
const val MASCOT_CLOSE_TAG = "mascot-close"
