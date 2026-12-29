package com.allbtimer.overlay

import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.indication
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.FirstBaseline
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.font.Typeface
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import androidx.core.content.ContextCompat
import com.allbtimer.overlay.databinding.ActivityFullscreenTimerBinding
import kotlinx.coroutines.flow.Flow
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt

/** Display name of a core timer face id (the CJK-named faces are localized). */
@Composable
fun faceName(id: String): String = when (id) {
    "flex" -> "Google Sans Flex"
    "chiron" -> stringResource(R.string.font_name_chiron)
    "atkinson" -> "Atkinson Mono"
    "b612" -> "B612 Mono"
    "overpass" -> "Overpass Mono"
    "jetbrains" -> "JetBrains Mono"
    "seg7" -> stringResource(R.string.font_name_seg7)
    else -> "Inter"
}

/** The resolved look a live surface would paint for this stored look. */
fun liveLookFor(context: android.content.Context, look: Customization.SurfaceLook, surface: Int): LiveLook =
    LiveLook.resolve(
        look,
        surface,
        if (surface == Customization.SURFACE_FULLSCREEN) Customization.FULLSCREEN_HOST_LOOK else Customization.OVERLAY_HOST_LOOK,
        ContextCompat.getColor(
            context,
            if (surface == Customization.SURFACE_FULLSCREEN) R.color.fullscreen_offset_text else R.color.overlay_offset_text,
        ),
    )

/** Summary under the Timer look disclosure: "Default look", or face + effective opacity. */
@Composable
fun lookSummary(look: Customization.SurfaceLook, surface: Int, locked: Boolean = false): String {
    if (look == Customization.SurfaceLook()) return stringResource(R.string.look_default)
    val host = if (surface == Customization.SURFACE_FULLSCREEN) Customization.FULLSCREEN_HOST_LOOK else Customization.OVERLAY_HOST_LOOK
    val r = Customization.resolveLook(look, surface, host)
    val limit = if (surface == Customization.SURFACE_OVERLAY && locked) OverlayOpacity.lockedLimitPct(LocalContext.current) else 100
    val pct = OverlayOpacity.effectivePct(r.opacityPct, locked && limit < 100, limit)
    return "${faceName(r.font)} · $pct%"
}

private const val DEMO_LEAD_MS = 150_000L
internal val DEMO_LOOP_MS: Long = DEMO_LEAD_MS + SessionTimeline.BATTLE_DURATION_MS

internal fun demoStart(nowMs: Long): Long = nowMs + DEMO_LEAD_MS

/** Repeating PREP lead-in (2:30) and battle (15:00), matching Apple PreviewDemo. */
internal fun demoStart(anchorMs: Long, nowMs: Long): Long {
    val elapsed = (nowMs - anchorMs).coerceAtLeast(0L)
    return anchorMs + (elapsed - elapsed % DEMO_LOOP_MS) + DEMO_LEAD_MS
}

/** Everything a preview face draws besides the time ([rhythm] compared by its contents). */
private class FaceInputs(
    val look: LiveLook,
    val offsets: Int,
    val sides: Boolean,
    val tags: List<String>?,
    val rhythm: IntArray?,
) {
    fun same(o: FaceInputs) =
        look == o.look && offsets == o.offsets && sides == o.sides && tags == o.tags &&
            rhythm.contentEquals(o.rhythm)
}

/** A live surface inside the preview: the floating timer's box or the full-screen face. */
private interface PreviewFace {
    val cue: CueView?
    fun apply(inputs: FaceInputs)
    fun render(chars: CharArray, length: Int)
    fun renderOffset(index: Int, text: String)
}

private class FloatingPreview(val hud: OverlayHudView) : PreviewFace {
    override val cue get() = hud.cueView
    override fun apply(inputs: FaceInputs) {
        // The pass-through alpha belongs only to the real WindowManager window.
        hud.applyLook(inputs.look)
        hud.configureOffsets(inputs.offsets, inputs.sides, inputs.tags)
        hud.setRhythm(inputs.rhythm)
    }
    override fun render(chars: CharArray, length: Int) = hud.render(chars, length)
    override fun renderOffset(index: Int, text: String) = hud.renderOffsetValue(index, text)
}

/** The full-screen timer's own layout at this screen's landscape size, shrunk as one picture:
 * its offsets and margins are fixed sizes, so laying it out in a thumbnail would misplace them.
 * The timer size setting does not reach it, as on the real surface. */
private class FullscreenPreview(context: android.content.Context) : android.widget.FrameLayout(context), PreviewFace {
    private val binding = ActivityFullscreenTimerBinding.inflate(android.view.LayoutInflater.from(context), this, true)
    private val face = FullscreenFace(binding)
    private var rhythm: IntArray? = null

    /** The fit needs the laid-out size and changes the digits' own layout. Compose does not repeat a
     * layout that a child asks for from inside it, which would leave the aids anchored to the old digits. */
    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        super.onLayout(changed, left, top, right, bottom)
        face.refit()
        if (!binding.root.isLayoutRequested) return
        binding.root.measure(
            MeasureSpec.makeMeasureSpec(right - left, MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(bottom - top, MeasureSpec.EXACTLY),
        )
        super.onLayout(changed, left, top, right, bottom)
    }

    fun setCutout(s: PlacementScreen) = face.setCutout(s.cutLeft, s.cutTop, s.cutRight, s.cutBottom)

    override val cue get() = face.cueView
    override fun apply(inputs: FaceInputs) {
        face.applyLook(inputs.look)
        // Setting the same config again would restart the aids on every recomposition.
        if (!inputs.rhythm.contentEquals(rhythm)) {
            rhythm = inputs.rhythm
            face.setRhythm(rhythm)
        }
        face.configureOffsets(inputs.offsets, inputs.sides, inputs.tags)
    }
    override fun render(chars: CharArray, length: Int) = face.render(chars, length)
    override fun renderOffset(index: Int, text: String) = face.renderOffset(index, text)
}

/**
 * A replayed clock frame can arrive between the AndroidView factory and its first update,
 * or before a new offset row has its label. Bind the face and its matching inputs together,
 * on the main thread, only after configureOffsets. The same collector survives every edit.
 */
private class PreviewFrames {
    private val timeline = SessionTimeline(battleTime = SessionTimeline.defaultBattleTime(), zoneId = java.time.ZoneOffset.UTC)
    private var face: PreviewFace? = null
    private var inputs: FaceInputs? = null
    private var fixed: Long? = null
    private var drawnMs = 0L

    /** The aids rest as one picture per drawn second (the clock runs at 1 Hz or not at all). */
    private var still = false
    private var anchor = 0L
    private var showMs = true
    private var offsets = emptyList<Long>()
    private val lastOffsets = arrayOfNulls<String>(OverlayHudView.MAX_READOUTS)

    fun bind(next: PreviewFace, inputs: FaceInputs, anchor: Long, showMs: Boolean, offsets: List<Long>, now: Long, fixedNowMs: Long?, cueLive: Boolean, cueStill: Boolean) {
        // Compose runs a view's update whenever the stage recomposes, so on every step of the size
        // slider. The size is a transform: only new content or a new look reaches the face, since
        // binding it lays its digits out again.
        val same = this.inputs?.same(inputs) == true && face === next && this.anchor == anchor &&
            this.showMs == showMs && this.offsets == offsets && fixed == fixedNowMs
        still = cueStill
        if (same) {
            next.cue?.let(::moveOrRest)
            next.cue?.setLive(cueLive)
            return
        }
        if (face !== next) release()
        face = next
        this.inputs = inputs
        fixed = fixedNowMs
        this.anchor = anchor
        this.showMs = showMs
        this.offsets = offsets
        next.apply(inputs)
        next.cue?.let { cue ->
            // Snapshots draw the aids on their fixed instant.
            if (fixedNowMs != null) {
                cue.clock = FixedCueClock(fixedNowMs.toDouble())
                cue.scheduler = StillScheduler
            }
        }
        lastOffsets.fill(null)
        draw(now, force = true)
        next.cue?.setLive(cueLive)
    }

    private fun moveOrRest(cue: CueView) = if (still) cue.rest(cue.windowMiddleMs(drawnMs)) else cue.move()

    /** The face left (a surface switch): its aids stop with it. */
    fun release() {
        face?.cue?.setLive(false)
        face = null
    }

    fun projectLane(scale: Float, x: Float, y: Float, zoom: Float = 1f) {
        face?.cue?.projectLane(scale, x, y, zoom)
    }

    fun widthWithMs(): Int = (face as? FloatingPreview)?.hud?.previewWidthWithMs() ?: 0

    fun draw(now: Long, force: Boolean = false) {
        val face = face ?: return
        val start = demoStart(anchor, now)
        if (timeline.renderAt(now, start, showMs, offsets) || force) face.render(timeline.frameChars, timeline.frameTextLength)
        drawnMs = now
        face.cue?.let {
            it.setBattleStart(start)
            moveOrRest(it)
        }
        for (i in 0 until timeline.frameOffsetCount) {
            val t = timeline.frameOffsetText(i)
            if (force || t !== lastOffsets[i]) {
                lastOffsets[i] = t
                face.renderOffset(i, t)
            }
        }
    }
}

/**
 * The setup screen's live preview: the real overlay surface ([OverlayHudView],
 * ink-boxed, the user's face, look, offsets and tags) over a stand-in for a
 * bright game scene, so colour and transparency can be judged. It runs a demo
 * battle (PREP, 2:30 left when it appears), never the real countdown, on the
 * setup live rate (`clock`; nothing when stopped). Frames go straight to the
 * view: no recomposition per frame.
 *
 * Size ([PreviewSize]): the box is laid out once at 100 % and again only when
 * its content or look changes; [scalePercent] is one transform read while
 * drawing, so a drag moves no layout. The map shows the timer's true share of
 * the screen. [dragging]: a finger holds the size slider (it is followed on the
 * same frame; any other jump over 10 % eases once). [fullscreen] draws the
 * full-screen timer's whole screen in a frame instead ([PreviewFrame]).
 */
@Composable
fun PreviewStage(
    look: LiveLook,
    offsetsMs: List<Long>,
    sides: Boolean,
    tagsOn: Boolean,
    showMs: Boolean,
    scalePercent: Float,
    caption: String,
    meter: String,
    clock: Flow<Long>,
    dragging: Boolean,
    modifier: Modifier = Modifier,
    fixedNowMs: Long? = null,
    fullscreen: Boolean = false,
    /** The rhythm aids drawn on the demo battle (null: none). */
    rhythm: IntArray? = null,
    /** Starts the demo battle again when it changes. Never a value still being dragged. */
    demoKey: Any? = rhythm?.contentHashCode(),
    compact: Boolean = false,
) {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    fun nowMs() = fixedNowMs ?: SharedRemoteClock.currentNowUtcMs()
    val anchor = remember(demoKey, fixedNowMs) { nowMs() }
    // The aids are drawn while the preview is on screen and the screen started. They move only
    // while its window has the focus too (beside the game in split screen the overlay is the
    // timer), else they rest; a fixed-clock snapshot draws them on its instant.
    val focused = androidx.compose.ui.platform.LocalWindowInfo.current.isWindowFocused
    var onScreen by remember { mutableStateOf(true) }
    var started by remember { mutableStateOf(lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) }
    DisposableEffect(lifecycle) {
        val obs = androidx.lifecycle.LifecycleEventObserver { _, _ -> started = lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED) }
        lifecycle.addObserver(obs)
        onDispose { lifecycle.removeObserver(obs) }
    }
    val cueLive = rhythm != null && started && onScreen
    val cueStill = !focused && fixedNowMs == null
    val hostView = androidx.compose.ui.platform.LocalView.current
    val frames = remember { PreviewFrames() }
    val slot = remember(fullscreen) { PreviewHeight() }
    val zoom = remember { PreviewZoom(scalePercent) }
    zoom.Follow(scalePercent, dragging)
    // Written while measuring, read while drawing: a new layout and its map share a frame.
    var size by remember { mutableStateOf<PreviewSize?>(null) }
    var picture by remember { mutableStateOf<PreviewFrame?>(null) }
    val screen = landscapeScreen()
    DisposableEffect(frames) { onDispose { frames.release() } }

    if (fixedNowMs == null) {
        // Only while the screen is started: a stopped setup screen (home,
        // fullscreen on top) must not keep the shared tick loop awake.
        LaunchedEffect(clock, lifecycle) {
            lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
                clock.collect { now -> frames.draw(now) }
            }
        }
    }

    val stageShape = MaterialTheme.shapes.large
    val pinned = compact || previewPinned()
    Box(
        modifier
            .fillMaxWidth()
            .then(if (compact) Modifier.height(100.dp) else Modifier)
            .clip(stageShape)
            .drawWithCache {
                val area = this.size
                val sky = Brush.linearGradient(*SCENE)
                val scrim = Brush.verticalGradient(0.5f to SCENE_FADE.copy(alpha = 0f), 1f to SCENE_FADE)
                val glows = SCENE_GLOWS.map { Brush.radialGradient(0f to it.color, 0.7f to it.color.copy(alpha = 0f), center = Offset.Zero, radius = 1f) }
                onDrawBehind {
                    drawRect(sky)
                    SCENE_GLOWS.forEachIndexed { i, g ->
                        withTransform({
                            translate(area.width * g.x, area.height * g.y)
                            scale(area.width * g.w, area.height * g.h, Offset.Zero)
                        }) { drawCircle(glows[i], 1f, Offset.Zero) }
                    }
                    drawRect(scrim)
                    if (fullscreen) picture?.let { drawFrame(it) } else size?.let { drawMap(it, zoom.p.toDouble()) }
                }
            }
            .onGloballyPositioned {
                // On screen at all (a cheap check per layout pass; the state flips only at the edges).
                val b = it.boundsInWindow()
                val seen = b.height > 0f && b.bottom > 0f && b.top < hostView.height
                if (seen != onScreen) onScreen = seen
            }
            .testTag(PREVIEW_STAGE_TAG)
            .semantics { contentDescription = caption },
    ) {
        Layout(
            content = {
                val inputs = FaceInputs(
                    look, offsetsMs.size, sides,
                    if (tagsOn && offsetsMs.isNotEmpty()) offsetsMs.map(LiveLook::offsetTag) else null, rhythm,
                )
                fun bind(face: PreviewFace) = frames.bind(face, inputs, anchor, showMs, offsetsMs, nowMs(), fixedNowMs, cueLive, cueStill)
                val tag = Modifier.testTag(PREVIEW_HUD_TAG)
                if (fullscreen) {
                    AndroidView(factory = ::FullscreenPreview, modifier = tag, update = { it.setCutout(screen); bind(it) })
                } else {
                    val holder = remember { arrayOfNulls<FloatingPreview>(1) }
                    AndroidView(
                        factory = { ctx -> OverlayHudView(ctx).also { holder[0] = FloatingPreview(it) } },
                        modifier = tag, update = { bind(holder[0]!!) },
                    )
                }
                PreviewText(meter, if (pinned) 11 else 14, Modifier, lines = if (pinned) 2 else 1)
                if (!pinned) PreviewText(caption, 11, Modifier)
            },
            modifier = Modifier.fillMaxWidth(),
        ) { measurables, constraints ->
            val w = constraints.maxWidth
            fun dp(v: Double) = (v * density).toFloat()
            fun px(v: Double) = (v * density).roundToInt()
            val screenW = screen.width / density.toDouble()
            val screenH = screen.height / density.toDouble()
            val child = measurables[0].measure(if (fullscreen) Constraints.fixed(screen.width, screen.height) else Constraints())
            val stageW = w / density.toDouble()
            val forced = if (pinned) constraints.maxHeight / density.toDouble() else null
            /** The page's height, kept while the strip is up ([PreviewHeight]). */
            fun held(natural: Double) = slot.measure(px(natural), if (pinned) constraints.maxHeight else null)
            if (fullscreen) {
                val meterText = measurables[1].measure(Constraints(maxWidth = w - px(24.0)))
                val free = PreviewFrame(stageW, forced, screenW, screenH)
                val h = held(free.height)
                val f = if (pinned || h == px(free.height)) free else PreviewFrame(stageW, h / density.toDouble(), screenW, screenH)
                picture = f
                val label = measurables.getOrNull(2)?.measure(Constraints(maxWidth = px(stageW - 24)))
                return@Layout layout(w, h) {
                    child.placeWithLayer(0, 0) {
                        val k = dp(f.frameW) / child.width
                        transformOrigin = TransformOrigin(0f, 0f)
                        scaleX = k
                        scaleY = k
                        translationX = dp(f.x)
                        translationY = dp(f.y)
                        frames.projectLane(k, translationX, translationY)
                        clip = true
                        shape = RoundedCornerShape(FRAME_RADIUS_DP.dp.toPx() / k)
                    }
                    if (f.strip) meterText.place((w - meterText.width) / 2, (h - px(6.0) - meterText.height).coerceAtLeast(h - px(23.0)))
                    else {
                        meterText.place(px(12.0), h - px(26.0) - meterText.height)
                        label?.place(px(12.0), h - px(10.0) - label.height)
                    }
                }
            }
            // The size is that of MM:SS:CC in both formats: dropping the suffix narrows the
            // box (and its bar on the map) and never enlarges its digits.
            val faceW = max(child.width, frames.widthWithMs()) / density.toDouble()
            val shownW = child.width / density.toDouble()
            val faceH = child.height / density.toDouble()
            var free = PreviewSize(stageW, forced, faceW, faceH, screenW, screenH, shownW)
            // Under the strip's map, as wide as the timer at its largest leaves it; a longer reading wraps.
            val meterLeft = if (free.strip) px(free.centreX + faceW * free.scale(3.0) / 2 + 4) else 0
            val meterText = measurables[1].measure(if (free.strip) Constraints(maxWidth = (w - px(4.0) - meterLeft).coerceAtLeast(0)) else Constraints())
            if (free.strip) free = PreviewSize(stageW, forced, faceW, faceH, screenW, screenH, shownW, max(PreviewSize.METER_H, meterText.height / density.toDouble()))
            val h = held(free.height)
            val plan = if (pinned || h == px(free.height)) free else PreviewSize(stageW, h / density.toDouble(), faceW, faceH, screenW, screenH, shownW)
            size = plan
            val label = measurables.getOrNull(2)?.measure(Constraints(maxWidth = px(plan.mapX - 24).coerceAtLeast(0)))
            layout(w, h) {
                child.placeWithLayer(0, 0) {
                    val k = plan.scale(zoom.p.toDouble()).toFloat()
                    transformOrigin = TransformOrigin(0f, 0f)
                    scaleX = k
                    scaleY = k
                    translationX = dp(plan.centreX) - child.width * k / 2
                    translationY = dp(plan.centreY) - child.height * k / 2
                    frames.projectLane(k, translationX, translationY, zoom.p)
                }
                if (plan.strip) meterText.place(
                    (px(plan.mapX + plan.mapW / 2) - meterText.width / 2).coerceAtMost(w - px(4.0) - meterText.width).coerceAtLeast(meterLeft),
                    px(plan.mapY + plan.mapH + 4),
                )
                else {
                    // The meter over the label, bottom left.
                    val fit = px(plan.mapX - 20).toFloat() / meterText.width
                    val top = h - px(26.0) - meterText.height
                    if (fit >= 1) meterText.place(px(12.0), top)
                    // Large type on a small phone: the whole text smaller, never under the map.
                    else meterText.placeWithLayer(px(12.0), top) {
                        transformOrigin = TransformOrigin(0f, 1f)
                        scaleX = fit
                        scaleY = fit
                    }
                    label?.place(px(12.0), h - px(10.0) - label.height)
                }
            }
        }
    }
}

/** Remember the inline height separately from the fitted timer. An edit made in the strip
 * must not move the controls on the very first pixel of the return scroll. The next edit made
 * on the page settles it. Used only during measure. */
private class PreviewHeight {
    private var inline = 0
    private var lastNatural = 0

    fun measure(natural: Int, strip: Int?): Int {
        if (strip != null) {
            lastNatural = natural
            return strip
        }
        if (inline == 0 || natural != lastNatural) {
            inline = natural
            lastNatural = natural
        }
        return inline
    }
}

/** The size on show: the finger's own value at once, one short ease for a tap or a reset that jumps. */
private class PreviewZoom(percent: Float) {
    var p by mutableFloatStateOf(percent / 100f)
        private set
    private var target = p
    private var held = false

    @Composable
    fun Follow(percent: Float, dragging: Boolean) {
        val next = percent / 100f
        val still = LocalSetupMotion.current.reduced
        // [dragging] itself, not only the last frame's: a drag's first event can already be far along.
        val jump = remember(next) { !still && !held && !dragging && abs(next - target) > JUMP }
        SideEffect {
            if (!jump && target != next) p = next
            target = next
            held = dragging
        }
        LaunchedEffect(next) {
            if (jump) animate(p, next, animationSpec = tween(180, easing = CubicBezierEasing(0.2f, 0f, 0f, 1f))) { v, _ -> p = v }
        }
    }
}

/** More than 10 % is a jump; a step of ten is not, whatever its float error. */
private const val JUMP = 0.1005f

/** This device's screen on its side, as the full-screen timer and the game have it. */
@Composable
private fun landscapeScreen(): PlacementScreen {
    val context = LocalContext.current
    val configuration = androidx.compose.ui.platform.LocalConfiguration.current
    return remember(context, configuration) { currentScreen(context).forOrientation(landscape = true) }
}

/** `scene` of the tokens: a bright game scene, the same in both themes. */
private val SCENE = arrayOf(0f to Color(0xFF7FB2EC), 0.55f to Color(0xFF6A93DE), 1f to Color(0xFFA9A7DC))
private val SCENE_FADE = Color(0x800A1830)

/** The scene's soft lights (sky, blush, sun), the web's: middle and radii in shares of the stage. */
private class SceneGlow(val color: Color, val x: Float, val y: Float, val w: Float, val h: Float)
private val SCENE_GLOWS = listOf(
    SceneGlow(Color(0xFFD6F0FF), 0.18f, 0.30f, 0.60f, 0.90f),
    SceneGlow(Color(0xB3F1C6E6), 0.82f, 0.78f, 0.40f, 0.70f),
    SceneGlow(Color(0xFFFFFAF0), 0.60f, 0.15f, 0.30f, 0.50f),
)

/** The ground of the preview's map. */
private val PREVIEW_NIGHT = Color(0xFF0A1826)
private const val FRAME_RADIUS_DP = 8

/** The screen at a small scale with the timer's true share of it. */
private fun DrawScope.drawMap(s: PreviewSize, p: Double) {
    fun dp(v: Double) = (v * density).toFloat()
    val at = Offset(dp(s.mapX), dp(s.mapY))
    val box = Size(dp(s.mapW), dp(s.mapH))
    val line = 1.dp.toPx()
    drawRoundRect(PREVIEW_NIGHT.copy(alpha = 0.72f), at, box, CornerRadius(5.dp.toPx()))
    drawRoundRect(
        Color.White.copy(alpha = 0.55f), at + Offset(line / 2, line / 2), Size(box.width - line, box.height - line),
        CornerRadius(4.5.dp.toPx()), Stroke(line),
    )
    drawRoundRect(Color(0xFF84C3ED), Offset(dp(s.barX(p)), dp(s.barY)), Size(dp(s.barW(p)), dp(s.barH(p))), CornerRadius(1.dp.toPx()))
}

/** The edge around the full-screen picture (the picture itself covers its middle). */
private fun DrawScope.drawFrame(f: PreviewFrame) {
    fun dp(v: Double) = (v * density).toFloat()
    val line = 1.dp.toPx()
    drawRoundRect(
        Color.White.copy(alpha = 0.55f), Offset(dp(f.x) - line, dp(f.y) - line),
        Size(dp(f.frameW) + 2 * line, dp(f.frameH) + 2 * line), CornerRadius(FRAME_RADIUS_DP.dp.toPx() + line),
    )
}

/** Caption lines, 14 dp high: with the system's type size up to 1.15 times. */
@Composable
private fun PreviewText(text: String, sizeDp: Int, modifier: Modifier, lines: Int = 1) {
    val density = androidx.compose.ui.platform.LocalDensity.current
    val grow = density.fontScale.coerceAtMost(1.15f)
    Text(
        text,
        style = numStyle(11f).copy(
            fontFamily = MaterialTheme.typography.labelSmall.fontFamily,
            fontSize = with(density) { (sizeDp * grow).dp.toSp() },
            lineHeight = with(density) { (14 * grow).dp.toSp() },
            fontWeight = FontWeight.Bold,
            color = Color.White,
            shadow = Shadow(Color(0xCC0A1826), Offset(0f, 2f), 4f),
            textAlign = if (lines > 1) TextAlign.Center else TextAlign.Unspecified,
        ),
        maxLines = lines,
        overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
        modifier = modifier,
    )
}

@Composable
internal fun SurfacePicker(surface: Int, onSurface: (Int) -> Unit) {
    Segmented(
        options = listOf(
            Customization.SURFACE_OVERLAY to stringResource(R.string.look_surface_overlay),
            Customization.SURFACE_FULLSCREEN to stringResource(R.string.look_surface_fullscreen),
        ),
        selected = surface,
        onSelect = onSurface,
    )
}

/**
 * The Timer look editor (desktop `LookEditor`): surface tabs, eight faces
 * (names only), digit and background swatches (a labelled default pill, the
 * core presets, a custom colour), background opacity with the outline rule
 * and contrast, and a reset. Every value is the core's ([Customization]).
 */
@Composable
fun LookEditor(
    surface: Int,
    onSurface: ((Int) -> Unit)?,
    /** The look now: each edit changes the one it finds, not the one last drawn. */
    lookNow: () -> Customization.SurfaceLook,
    onChange: (Customization.SurfaceLook, Boolean) -> Unit,
    locked: Boolean = false,
) {
    val look = lookNow()
    val scheme = MaterialTheme.colorScheme
    val host = if (surface == Customization.SURFACE_FULLSCREEN) Customization.FULLSCREEN_HOST_LOOK else Customization.OVERLAY_HOST_LOOK
    val resolved = Customization.resolveLook(look, surface, host)
    val digits = if (look.digitRgba == Customization.UNSET) host.digitRgba else look.digitRgba
    val ground = if (look.groundRgba == Customization.UNSET) host.groundRgba else look.groundRgba
    val context = LocalContext.current
    val lockedLimit = if (surface == Customization.SURFACE_OVERLAY && locked) OverlayOpacity.lockedLimitPct(context) else 100
    val capped = lockedLimit < 100
    val effectivePct = OverlayOpacity.effectivePct(resolved.opacityPct, capped, lockedLimit)
    val family = remember(resolved.font) { FontFamily(Typeface(TimerTypefaces.timerTypeface(context, resolved.font))) }
    val mark = @Composable { color: Color ->
        Text("23:45", style = numStyle(17f).copy(fontFamily = family), color = color, maxLines = 1, softWrap = false)
    }
    Column(verticalArrangement = Arrangement.spacedBy(20.dp)) {
        if (onSurface != null) SurfacePicker(surface, onSurface)

        Column {
            LabelRow(stringResource(R.string.font_label), stringResource(R.string.font_note))
            Spacer(Modifier.height(8.dp))
            FaceGrid(Modifier.fillMaxWidth().selectableGroup()) {
                Customization.TIMER_FONT_IDS.forEach { id ->
                    FaceCard(id, selected = resolved.font == id, onPick = { onChange(lookNow().copy(font = id), true) })
                }
            }
        }

        val contrast = "%.1f".format(java.util.Locale.ROOT, resolved.contrastX100 / 100f)
        val low = resolved.contrastX100 < Customization.CONTRAST_LOW_X100
        val contrastSolid = buildString {
            append(stringResource(R.string.contrast_value, contrast))
            if (low) append(" · ").append(stringResource(R.string.contrast_low))
        }
        val contrastSheer = contrastSolid + " · " + stringResource(R.string.contrast_at_full)
        val sheer = effectivePct < 100
        Column {
            LabelRow(
                stringResource(R.string.digit_color),
                if (sheer) contrastSheer else contrastSolid,
                noteColor = if (low) scheme.error else scheme.onSurfaceVariant,
                orNote = if (sheer) contrastSolid else contrastSheer,
            )
            Spacer(Modifier.height(8.dp))
            val digitKeys = listOf("sky", "blush", "lilac", "lemon", "mint", "seal", "ink")
            Swatches(
                label = stringResource(R.string.digit_color),
                defaultArgb = LiveLook.argb(host.digitRgba),
                presets = Customization.DIGIT_PRESETS.mapIndexed { i, rgba -> rgba to colorName(digitKeys.getOrElse(i) { "" }) },
                selected = look.digitRgba,
                sample = ColorSample({ it to ground }, mark),
                onPick = { onChange(lookNow().copy(digitRgba = it), true) },
                onCustom = { rgba, commit -> onChange(lookNow().copy(digitRgba = rgba), commit) },
            )
        }
        Column {
            LabelRow(stringResource(R.string.ground_color), null)
            Spacer(Modifier.height(8.dp))
            val groundKeys = listOf("black", "navy", "slate", "plum", "forest", "crimson", "mist", "cloud")
            Swatches(
                label = stringResource(R.string.ground_color),
                defaultArgb = LiveLook.argb(host.groundRgba),
                presets = Customization.GROUND_PRESETS.mapIndexed { i, rgba -> rgba to colorName(groundKeys.getOrElse(i) { "" }) },
                selected = look.groundRgba,
                sample = ColorSample({ digits to it }, mark),
                onPick = { onChange(lookNow().copy(groundRgba = it), true) },
                onCustom = { rgba, commit -> onChange(lookNow().copy(groundRgba = rgba), commit) },
            )
        }
        Column {
            val outline = resolved.outline || effectivePct < Customization.OUTLINE_BELOW_OPACITY_PCT
            LabelRow(
                stringResource(R.string.alpha_label),
                stringResource(if (outline) R.string.outline_on else R.string.outline_hint),
                noteColor = if (outline) scheme.primary else scheme.onSurfaceVariant,
                orNote = stringResource(if (outline) R.string.outline_hint else R.string.outline_on),
            )
            // While the finger is down the slider follows the finger alone: each step comes back
            // through [look] rounded to a whole percent, and following that moved the thumb back.
            var held by remember(surface, lockedLimit) { mutableStateOf<Float?>(null) }
            var before by remember(surface, lockedLimit) { mutableStateOf<Long?>(null) }
            val drag = (held ?: effectivePct.toFloat()).coerceIn(0f, lockedLimit.toFloat())
            val label = stringResource(R.string.alpha_label)
            Row(verticalAlignment = Alignment.CenterVertically) {
                key(surface, lockedLimit) {
                    SetupSlider(
                        value = drag,
                        onValueChange = {
                            if (held == null) before = lookNow().opacityPct
                            held = it
                            val v = it.roundToInt()
                            val savedBefore = before
                            val keepAbove = capped && v >= lockedLimit &&
                                (savedBefore == Customization.UNSET || (savedBefore != null && savedBefore > lockedLimit))
                            onChange(lookNow().copy(opacityPct = if (keepAbove) savedBefore!! else v.toLong()), false)
                        },
                        // Commit on release: 100 % stores "unset" (the built-in opacity); a saved
                        // value above the locked limit is preserved when released at the cap.
                        onValueChangeFinished = {
                            val v = (held ?: drag).roundToInt()
                            val savedBefore = before
                            val keepAbove = capped && v >= lockedLimit &&
                                (savedBefore == Customization.UNSET || (savedBefore != null && savedBefore > lockedLimit))
                            val stored = when {
                                keepAbove -> savedBefore!!
                                v >= 100 -> Customization.UNSET
                                else -> v.toLong()
                            }
                            onChange(lookNow().copy(opacityPct = stored), true)
                            held = null
                            before = null
                        },
                        onCancel = {
                            before?.let { onChange(lookNow().copy(opacityPct = it), false) }
                            held = null
                            before = null
                        },
                        valueRange = 0f..lockedLimit.toFloat(),
                        label = label,
                        valueText = "${drag.roundToInt()}%",
                        modifier = Modifier.weight(1f),
                    )
                }
                Spacer(Modifier.width(12.dp))
                // As wide as "100%" from the start: the slider beside it keeps its length.
                Box(contentAlignment = Alignment.CenterEnd) {
                    Text("100%", Modifier.alpha(0f).clearAndSetSemantics {}, style = numStyle(15f))
                    Text(
                        "${drag.roundToInt()}%",
                        style = numStyle(15f),
                        color = scheme.onSurface,
                        textAlign = TextAlign.End,
                        modifier = Modifier.widthIn(min = 48.dp),
                    )
                }
            }
            if (capped) {
                Spacer(Modifier.height(4.dp))
                Hint(stringResource(R.string.alpha_locked_limit, lockedLimit))
            }
        }
        ResetButton(stringResource(R.string.look_reset), enabled = look != Customization.SurfaceLook()) {
            onChange(Customization.SurfaceLook(), true)
        }
    }
}

private val ResetSide = 12.dp

/** Puts one editor back to its defaults; off while there is nothing to put back. */
@Composable
internal fun ResetButton(text: String, enabled: Boolean, onClick: () -> Unit) {
    // Its icon stands on the card's own left edge.
    ActionButton(
        onClick, ButtonKind.TEXT, Modifier.offset(x = -ResetSide), enabled, 48.dp, PaddingValues(horizontal = ResetSide),
    ) {
        ButtonIcon(Icons.Filled.Refresh)
        Text(text)
    }
}

/**
 * A row label with a small note at the end, the note under the label when they do not fit.
 * [orNote] is the note a drag below can put in its place: the row takes the room of both from the
 * start, so the slider under the finger stays where it is.
 */
@Composable
private fun LabelRow(label: String, note: String?, noteColor: Color = MaterialTheme.colorScheme.onSurfaceVariant, orNote: String? = null) {
    Layout(
        content = {
            RowLabel(label)
            if (note != null) Text(note, style = MaterialTheme.typography.labelSmall, color = noteColor)
            // Measured, never placed: neither drawn nor read out.
            if (orNote != null) Text(orNote, Modifier.clearAndSetSemantics {}, style = MaterialTheme.typography.labelSmall)
        },
        modifier = Modifier.fillMaxWidth(),
    ) { ms, constraints ->
        val w = constraints.maxWidth
        val gap = 12.dp.roundToPx()
        val title = ms[0].measure(Constraints(maxWidth = w))
        val n = ms.getOrNull(1)
        if (n == null) return@Layout layout(w, title.height) { title.place(0, 0) }
        val or = ms.getOrNull(2)
        val noteW = maxOf(n.maxIntrinsicWidth(Constraints.Infinity), or?.maxIntrinsicWidth(Constraints.Infinity) ?: 0)
        val np = n.measure(Constraints(maxWidth = w))
        val noteH = maxOf(np.height, or?.measure(Constraints(maxWidth = w))?.height ?: 0)
        if (title.width + gap + noteW <= w) {
            val h = maxOf(title.height, noteH)
            layout(w, h) {
                title.place(0, h - title.height)
                np.place(w - np.width, h - np.height - 1)
            }
        } else {
            val vgap = 2.dp.roundToPx()
            layout(w, title.height + vgap + noteH) {
                title.place(0, 0)
                np.place(0, title.height + vgap)
            }
        }
    }
}

@Composable
private fun colorName(key: String): String = when (key) {
    "sky" -> stringResource(R.string.color_sky)
    "blush" -> stringResource(R.string.color_blush)
    "lilac" -> stringResource(R.string.color_lilac)
    "lemon" -> stringResource(R.string.color_lemon)
    "mint" -> stringResource(R.string.color_mint)
    "seal" -> stringResource(R.string.color_seal)
    "ink" -> stringResource(R.string.color_ink)
    "black" -> stringResource(R.string.color_black)
    "navy" -> stringResource(R.string.color_navy)
    "slate" -> stringResource(R.string.color_slate)
    "plum" -> stringResource(R.string.color_plum)
    "forest" -> stringResource(R.string.color_forest)
    "crimson" -> stringResource(R.string.color_crimson)
    "mist" -> stringResource(R.string.color_mist)
    "cloud" -> stringResource(R.string.color_cloud)
    else -> stringResource(R.string.color_custom)
}

@Composable
private fun FaceCard(id: String, selected: Boolean, onPick: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    val context = LocalContext.current
    val typeface = remember(id) { TimerTypefaces.timerTypeface(context, id) }
    val family = remember(id) { FontFamily(Typeface(typeface)) }
    val lean = remember(id) { inkLean(typeface, "23:45") }
    val interaction = remember { MutableInteractionSource() }
    val contentInk = if (selected) scheme.onPrimaryContainer else scheme.onSurface
    Surface(
        selected = selected,
        onClick = onPick,
        shape = MaterialTheme.shapes.large,
        color = if (selected) scheme.primaryContainer else scheme.surfaceContainerHigh,
        contentColor = contentInk,
        interactionSource = interaction,
        modifier = Modifier.keyRing(MaterialTheme.shapes.large).indication(interaction, plainRipple(contentInk, shape = MaterialTheme.shapes.large)).semantics { role = Role.RadioButton },
    ) {
        Box {
            Column(
                Modifier.fillMaxSize().padding(horizontal = 10.dp, vertical = 12.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(
                    buildAnnotatedString {
                        append("23")
                        withStyle(SpanStyle(color = scheme.primary)) { append(":") }
                        append("45")
                    },
                    style = TextStyle(
                        fontFamily = family,
                        fontSize = 24.sp,
                        fontWeight = FontWeight.Bold,
                        fontFeatureSettings = if (id == "inter" || id == "flex") "tnum" else null,
                    ),
                    maxLines = 1,
                    softWrap = false,
                    modifier = Modifier.inkCentred(TimerInk.forFace(id), lean, 24.sp, 28.sp),
                )
                Spacer(Modifier.height(4.dp))
                // One or two lines, centred in the room the tallest tile leaves.
                Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                    Text(faceName(id), style = MaterialTheme.typography.labelMedium, textAlign = TextAlign.Center)
                }
            }
            if (selected) ChosenCheck(Modifier.align(Alignment.TopEnd).padding(5.dp))
        }
    }
}

/** The mark of the chosen tile. */
@Composable
internal fun ChosenCheck(modifier: Modifier) {
    val scheme = MaterialTheme.colorScheme
    Icon(Icons.Filled.Check, null, modifier.background(scheme.primary, CircleShape).padding(2.dp).size(12.dp), tint = scheme.onPrimary)
}

/** How far right of its advance's middle [text]'s ink sits (em): a seven-segment 1 is all right-hand side. */
private fun inkLean(typeface: android.graphics.Typeface, text: String): Float {
    val paint = android.graphics.Paint().apply { this.typeface = typeface; textSize = 1000f }
    // The outline, not getTextBounds: Robolectric's runtimes share glyph bounds, and one face got another's.
    val outline = android.graphics.Path().also { paint.getTextPath(text, 0, text.length, 0f, 0f, it) }
    val ink = android.graphics.RectF().also { outline.computeBounds(it, true) }
    return (ink.centerX() - paint.measureText(text) / 2) / 1000f
}

/** One line of digits in a [box] tall row, centred by its ink: the faces' line boxes sit differently. */
private fun Modifier.inkCentred(ink: TimerInk.Face, lean: Float, size: TextUnit, box: TextUnit): Modifier = layout { measurable, constraints ->
    val p = measurable.measure(constraints.copy(minHeight = 0, maxHeight = Constraints.Infinity))
    val h = box.roundToPx()
    val baseline = h / 2f + (ink.top - ink.bottom) / 2 * size.toPx()
    layout(p.width, h) { p.place((-lean * size.toPx()).roundToInt(), (baseline - p[FirstBaseline]).roundToInt()) }
}

/** Equal tiles in as many columns as fit (1 to 4): every one takes the tallest tile's height, across all rows. */
@Composable
private fun FaceGrid(modifier: Modifier, content: @Composable () -> Unit) {
    Layout(content, modifier) { tiles, constraints ->
        val gap = 8.dp.roundToPx()
        val least = (132.dp * fontScale.coerceAtLeast(1f)).roundToPx()
        val cols = ((constraints.maxWidth + gap) / (least + gap)).coerceIn(1, 4)
        val w = (constraints.maxWidth - gap * (cols - 1)) / cols
        val h = tiles.maxOf { it.minIntrinsicHeight(w) }
        val placed = tiles.map { it.measure(Constraints.fixed(w, h)) }
        val rows = (tiles.size + cols - 1) / cols
        layout(constraints.maxWidth, rows * (h + gap) - gap) {
            placed.forEachIndexed { i, p -> p.placeRelative(i % cols * (w + gap), i / cols * (h + gap)) }
        }
    }
}

/** No wakes: a snapshot's aids are sampled once, on their fixed instant. */
private object StillScheduler : CueView.Scheduler {
    override fun frame(view: CueView) {}
    override fun delayed(view: CueView, delayMs: Long) {}
    override fun cancel(view: CueView) {}
}

/** A cue clock that stands still (snapshots). */
private class FixedCueClock(private val ms: Double) : CueView.Clock {
    override fun displayMsAtFrame(frameTimeNanos: Long) = ms
    override fun displayMsNow() = ms
}

const val PREVIEW_STAGE_TAG = "preview-stage"
const val PREVIEW_HUD_TAG = "preview-hud"
