package com.allbtimer.overlay

import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.StartOffset
import androidx.compose.animation.core.StartOffsetType
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.flow.drop

/*
 * The introduction's moving pictures, built from the drill's
 * own parts: step 2 a call answered with a Perfect, on the synced display
 * clock; step 3 the row resting after a tap. Each loop is one infinite
 * transition read in the draw phase only (no recomposition per frame); it
 * pauses with the Activity (Compose's frame clock stops at ON_STOP) and
 * never creates a round. Reduced motion shows one still.
 */

private const val CALL_LOOP_MS = 3_000
private const val REST_LOOP_MS = 5_600
/** The tap's place in step 2's loop, at the centre of the player's own window in call 56 (02:56:85 for :90 to :80). */
private const val CALL_TAP_MS = 950L
private const val CALL_56_MS = 176_000L

/** Step 2's timer, remaining in BATTLE: at [phaseMs] of the loop, or held at the tap. */
internal fun callDemoRemainingMs(rhythm: IntArray, phaseMs: Long = CALL_TAP_MS): Long {
    val r = Customization.Rhythm
    val centre = r.windowGeometry(rhythm[r.CFG_WINDOW_START_CS], rhythm[r.CFG_WINDOW_END_CS]).centreMs
    return CALL_56_MS + centre + CALL_TAP_MS - phaseMs
}

/** Piecewise-linear keyframes: [times] fractions ascending, [values] at each; held before the first and after the last. */
internal fun keyframe(p: Float, times: FloatArray, values: FloatArray): Float {
    if (p <= times[0]) return values[0]
    for (i in 1 until times.size) {
        if (p <= times[i]) {
            val span = times[i] - times[i - 1]
            val k = if (span <= 0f) 1f else (p - times[i - 1]) / span
            return values[i - 1] + (values[i] - values[i - 1]) * k
        }
    }
    return values[values.size - 1]
}

// Step 2 keyframes, fractions of 3000 ms.
private val PRESS_T = floatArrayOf(0.3167f, 0.335f, 0.37f)
private val PRESS_V = floatArrayOf(1f, 0.9f, 1f)
private val GLINT_T = floatArrayOf(0.3167f, 0.3467f, 0.4033f)
private val GLINT_A = floatArrayOf(0f, 0.95f, 0f)
private val GLINT_S = floatArrayOf(0.5f, 1f, 1.5f)
private val WORD_T = floatArrayOf(0.3167f, 0.3467f, 0.3733f, 0.4833f, 0.55f)
private val WORD_A = floatArrayOf(0f, 1f, 1f, 1f, 0f)
private val WORD_S = floatArrayOf(0.92f, 1.06f, 1f, 1f, 1f)
private val WORD_Y = floatArrayOf(10f, 0f, 0f, 0f, -8f)

// Step 3 keyframes, fractions of 5600 ms.
private val TAP_T = floatArrayOf(0f, 0.03f, 0.07f)
private val TAP_V = floatArrayOf(1f, 0.88f, 1f)
private val SHADE_T = floatArrayOf(0.071f, 0.0715f, 0.786f, 0.82f)
private val SHADE_V = floatArrayOf(0f, PracticeArt.REST_ALPHA, PracticeArt.REST_ALPHA, 0f)
private val SWEEP_T = floatArrayOf(0.0714f, 0.7857f)
private val SWEEP_V = floatArrayOf(0f, 1f)
private val PULSE_T = floatArrayOf(0.786f, 0.82f, 0.86f)
private val PULSE_V = floatArrayOf(1f, 1.07f, 1f)

/** One burst ring of step 2 at loop fraction [p]: alpha and scale, from [start] for [len] (fractions). */
private fun ring(p: Float, start: Float, len: Float, a0: Float, s0: Float, s1: Float, scale: Boolean): Float {
    if (p < start || p >= start + len) return if (scale) s0 else 0f
    val k = PracticeScene.burstCurve((p - start) / len)
    return if (scale) s0 + (s1 - s0) * k else a0 * (1f - k)
}

/**
 * Re-keys a clock-aligned loop when it should start over from the clock:
 * on every start of the Activity (the loop paused while stopped) and on
 * every clock re-anchor (a sync round moved the display clock).
 */
@Composable
private fun alignmentGeneration(): Int {
    var generation by remember { mutableIntStateOf(0) }
    val owner = LocalLifecycleOwner.current
    DisposableEffect(owner) {
        val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_START) generation++ }
        owner.lifecycle.addObserver(observer)
        onDispose { owner.lifecycle.removeObserver(observer) }
    }
    val anchors by SharedRemoteClock.anchors.collectAsStateWithLifecycle()
    return generation * 1_000 + anchors
}

/** The display clock now (calibrated, unsnapped): the loop's phase source. */
private fun displayNowMs(): Long = displayUtcMs(SharedRemoteClock.authoritativeUtcNs(), SharedRemoteClock.currentCalibrationMs())

/** Step 2, "A second gets called.": [CALL 56] [your timer] [a wind card] [Perfect], one tap per 3 s loop. */
@Composable
internal fun IntroCallDemo(reduced: Boolean) {
    Box(contentAlignment = Alignment.Center) {
        val vw = LocalConfiguration.current.screenWidthDp
        val wordSize = (vw * 0.03f).coerceIn(20f, 28f)
        if (reduced) {
            CallDemoParts(wordSize, null)
        } else {
            // Only the loop restarts on a re-alignment; the parts (the timer view included) stay.
            val generation = alignmentGeneration()
            val loop = rememberInfiniteTransition(label = "call")
            val p = key(generation) {
                val phase0 = remember { Math.floorMod(displayNowMs(), CALL_LOOP_MS.toLong()).toInt() }
                loop.animateFloat(
                    0f, 1f,
                    infiniteRepeatable(tween(CALL_LOOP_MS, easing = LinearEasing), RepeatMode.Restart, StartOffset(phase0, StartOffsetType.FastForward)),
                    label = "p",
                )
            }
            CallDemoParts(wordSize, p)
        }
    }
}

@Composable
private fun CallDemoParts(wordSize: Float, p: State<Float>?) {
    val cardD = pictureCardD()
    val art = rememberCardArt(cardD)
    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            Column(
                Modifier.background(Color(0xDB0D1526), RoundedCornerShape(12.dp)).border(1.dp, Color(0x29DBE6FF), RoundedCornerShape(12.dp))
                    .padding(horizontal = 18.dp, vertical = 6.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(stringResource(R.string.practice_hud_call), color = Color(0xFF98A7C4), fontSize = 11.sp, fontWeight = FontWeight.Bold)
                Text("56", color = Color(0xFFF4F7FF), style = numStyle(32f))
            }
            CallDemoTimer(p != null)
        }
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
            // Centered above the card so the card stays dead-center on the rings across the full loop.
            Box(
                Modifier.graphicsLayer {
                    val f = p?.value ?: -1f
                    if (f < 0f) return@graphicsLayer
                    alpha = keyframe(f, WORD_T, WORD_A)
                    val s = keyframe(f, WORD_T, WORD_S)
                    scaleX = s; scaleY = s
                    translationY = keyframe(f, WORD_T, WORD_Y) * density
                },
            ) {
                Text(
                    stringResource(R.string.practice_judge_perfect),
                    color = Color(PracticeArt.JUDGE_TONE[0]), fontSize = wordSize.sp, fontWeight = FontWeight.Bold, maxLines = 1,
                    modifier = Modifier
                        .shadow(8.dp, RoundedCornerShape((wordSize * 0.45f).dp), ambientColor = Color(0x4D091227), spotColor = Color(0x4D091227))
                        .background(Color(PracticeArt.WORD_PLATE), RoundedCornerShape((wordSize * 0.45f).dp))
                        .padding(start = (wordSize * 0.6f).dp, end = (wordSize * 0.6f).dp, top = (wordSize * 0.22f).dp, bottom = (wordSize * 0.3f).dp),
                )
            }
            val wind = remember { (0 until 20).firstOrNull { Practice.cardElement(it) == Practice.ELEMENT_WIND } ?: 0 }
            Canvas(Modifier.size(cardD)) {
                val f = p?.value ?: -1f
                val press = if (f < 0f) 1f else keyframe(f, PRESS_T, PRESS_V)
                if (f >= 0f) {
                    val ga = keyframe(f, GLINT_T, GLINT_A)
                    if (ga > 0f) {
                        val r = size.minDimension / 2f * keyframe(f, GLINT_T, GLINT_S)
                        drawCircle(
                            Brush.radialGradient(0f to Color.White, 0.3f to Color.White, 0.55f to Color(0xB0FFFBE8), 1f to Color.Transparent, center = center, radius = r),
                            r, alpha = ga,
                        )
                    }
                }
                scale(press) { drawCard(art, wind) }
                if (f >= 0f) {
                    val c = Color(PracticeArt.BURST[Practice.cardElement(wind).coerceIn(0, 2)])
                    val r = size.minDimension / 2f - 1.5.dp.toPx()
                    val a1 = ring(f, 0.3167f, 0.14f, 0.95f, 0.9f, 1.9f, false)
                    if (a1 > 0f) {
                        val s1 = ring(f, 0.3167f, 0.14f, 0.95f, 0.9f, 1.9f, true)
                        drawCircle(c, r * s1, alpha = a1, style = Stroke(3.dp.toPx() * s1))
                    }
                    val a2 = ring(f, 0.34f, 0.16f, 0.8f, 1f, 2.4f, false)
                    if (a2 > 0f) {
                        val s2 = ring(f, 0.34f, 0.16f, 0.8f, 1f, 2.4f, true)
                        drawCircle(c, r * s2, alpha = a2, style = Stroke(2.dp.toPx() * s2))
                    }
                }
            }
        }
    }
}

/**
 * Step 2's timer: the player's own overlay surface (face, look, show-ms) at
 * the overlay fps while started ([callDemoRemainingMs]); held at the tap when
 * [live] is false (reduced motion).
 */
@Composable
private fun CallDemoTimer(live: Boolean) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val owner = LocalLifecycleOwner.current
    val timeline = remember { SessionTimeline(SessionTimeline.defaultBattleTime(), java.time.ZoneOffset.UTC) }
    val config = remember { ConfigStore(context) }
    val showMs = remember { config.showMs }
    val rhythm = remember { config.rhythm }
    fun render(hud: OverlayHudView, nowMs: Long) {
        val remaining = if (live) callDemoRemainingMs(rhythm, Math.floorMod(nowMs, CALL_LOOP_MS.toLong())) else callDemoRemainingMs(rhythm)
        if (timeline.renderAt(nowMs, nowMs - SessionTimeline.BATTLE_DURATION_MS + remaining, showMs, emptyList())) {
            hud.render(timeline.frameChars, timeline.frameTextLength)
        }
    }
    val hud = remember {
        OverlayHudView(context).apply {
            applyLook(
                LiveLook.resolve(
                    config.overlayLook,
                    Customization.SURFACE_OVERLAY,
                    Customization.OVERLAY_HOST_LOOK,
                    ContextCompat.getColor(context, R.color.overlay_offset_text),
                ),
            )
            configureOffsets(0, false, null)
            render(this, if (live) SharedRemoteClock.currentNowUtcMs() else 0L)
        }
    }
    AndroidView(factory = { hud })
    if (live) {
        LaunchedEffect(hud, owner) {
            owner.repeatOnLifecycle(Lifecycle.State.STARTED) {
                render(hud, SharedRemoteClock.currentNowUtcMs())
                SharedRemoteClock.nowUtcMs.drop(1).collect { render(hud, it) }
            }
        }
    }
}

/** Step 3, "Then the cards rest.": three cards, the first tapped, the row's rest sweep closing 4 s later, then the ready pulse. */
@Composable
internal fun IntroRestDemo(reduced: Boolean) {
    // Three distinct elements and sigils (Fire, Wind, Water), matching Apple.
    val kinds = remember { intArrayOf(9, 2, 19) }
    val cardD = pictureCardD()
    val art = rememberCardArt(cardD)
    if (reduced) {
        // The still: a static 60 % lit rest shadow on each card (`.pr-picture .pr-shadow` conic).
        Row(horizontalArrangement = Arrangement.spacedBy(pictureGap())) {
            for (k in kinds) Canvas(Modifier.size(cardD)) { drawCard(art, k, 0.6f, PracticeArt.REST_ALPHA) }
        }
        return
    }
    // Free running from one origin: the transition is remembered with the picture.
    val loop = rememberInfiniteTransition(label = "rest")
    val p = loop.animateFloat(0f, 1f, infiniteRepeatable(tween(REST_LOOP_MS, easing = LinearEasing), RepeatMode.Restart), label = "p")
    Row(horizontalArrangement = Arrangement.spacedBy(pictureGap())) {
        for ((i, k) in kinds.withIndex()) {
            Canvas(Modifier.size(cardD)) {
                val f = p.value
                val s = keyframe(f, PULSE_T, PULSE_V) * if (i == 0) keyframe(f, TAP_T, TAP_V) else 1f
                scale(s) { drawCard(art, k, keyframe(f, SWEEP_T, SWEEP_V), keyframe(f, SHADE_T, SHADE_V)) }
            }
        }
    }
}

/** The intro pictures' card diameter, the web's `.pr-picture` `--d: clamp(48px, 15vw, 80px)`. */
@Composable
private fun pictureCardD(): Dp = (LocalConfiguration.current.screenWidthDp * 0.15f).coerceIn(48f, 80f).dp

/** The pictures' gap, `clamp(12px, 3vw, 30px)`. */
@Composable
private fun pictureGap(): Dp = (LocalConfiguration.current.screenWidthDp * 0.03f).coerceIn(12f, 30f).dp

/** The hand's card art at diameter [d], built once per size. */
@Composable
private fun rememberCardArt(d: Dp): PracticeCardArt {
    val density = LocalDensity.current
    val px = with(density) { d.toPx() }
    return remember(px, density.density) { PracticeCardArt(density.density).also { it.resize(px) } }
}

/** Card [kind] as the hand draws it, filling the canvas, with the rest shadow [restLit] lit at group opacity [restAlpha]. */
internal fun DrawScope.drawCard(art: PracticeCardArt, kind: Int, restLit: Float = -1f, restAlpha: Float = 0f) {
    drawIntoCanvas { art.draw(it.nativeCanvas, kind, center.x, center.y, 1f, 1f, 0f, restLit, restAlpha) }
}
