package com.allbtimer.overlay

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.IndicationNodeFactory
import androidx.compose.foundation.interaction.DragInteraction
import androidx.compose.foundation.interaction.HoverInteraction
import androidx.compose.foundation.interaction.InteractionSource
import androidx.compose.foundation.interaction.PressInteraction
import androidx.compose.material3.LocalContentColor
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.addOutline
import androidx.compose.ui.graphics.drawscope.ContentDrawScope
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.node.CompositionLocalConsumerModifierNode
import androidx.compose.ui.node.DelegatableNode
import androidx.compose.ui.node.DrawModifierNode
import androidx.compose.ui.node.currentValueOf
import androidx.compose.ui.node.invalidateDraw
import kotlin.math.hypot
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/**
 * Tint for [PlainRippleIndication] when no explicit colour was passed.
 * [Color.Unspecified] falls back to [LocalContentColor].
 */
internal val LocalPlainRippleColor = staticCompositionLocalOf { Color.Unspecified }

/**
 * Plain Material 3 state layer + smooth radial ripple drawn in Compose without Android 12+'s
 * grainy [android.graphics.drawable.RippleDrawable] sparkle shader.
 *
 * Respects [LocalSetupMotion.current.reduced] (snaps to a uniform state layer with no expanding
 * wave) and omits focus tint (keyboard focus is drawn by [keyRing]).
 */
internal fun plainRipple(
    color: Color = Color.Unspecified,
    bounded: Boolean = true,
    shape: Shape? = null,
): IndicationNodeFactory = PlainRippleIndication(color, bounded, shape)

internal data class PlainRippleIndication(
    val color: Color = Color.Unspecified,
    val bounded: Boolean = true,
    val shape: Shape? = null,
) : IndicationNodeFactory {
    override fun create(interactionSource: InteractionSource): DelegatableNode =
        PlainRippleNode(interactionSource, color, bounded, shape)
}

private const val PRESSED_ALPHA = 0.12f
private const val HOVERED_ALPHA = 0.08f
private const val DRAGGED_ALPHA = 0.16f
private const val EXPAND_MS = 225
private const val FADE_OUT_MS = 150

private class PlainRippleNode(
    private val interactionSource: InteractionSource,
    private val explicitColor: Color,
    private val bounded: Boolean,
    private val shape: Shape?,
) : Modifier.Node(), DrawModifierNode, CompositionLocalConsumerModifierNode {

    private var pressed = false
    private var hovered = false
    private var dragged = false
    private var pressOrigin = Offset.Zero
    private val radiusFraction = Animatable(0f)
    private val pressAlpha = Animatable(0f)
    private var expandJob: Job? = null
    private var fadeJob: Job? = null

    override fun onAttach() {
        coroutineScope.launch {
            var pressCount = 0
            var hoverCount = 0
            var dragCount = 0
            interactionSource.interactions.collect { interaction ->
                when (interaction) {
                    is PressInteraction.Press -> {
                        pressCount++
                        pressed = true
                        pressOrigin = interaction.pressPosition
                        startPress()
                    }
                    is PressInteraction.Release, is PressInteraction.Cancel -> {
                        pressCount = (pressCount - 1).coerceAtLeast(0)
                        pressed = pressCount > 0
                        if (!pressed) endPress()
                    }
                    is HoverInteraction.Enter -> {
                        hoverCount++
                        hovered = true
                        invalidateDraw()
                    }
                    is HoverInteraction.Exit -> {
                        hoverCount = (hoverCount - 1).coerceAtLeast(0)
                        hovered = hoverCount > 0
                        invalidateDraw()
                    }
                    is DragInteraction.Start -> {
                        dragCount++
                        dragged = true
                        invalidateDraw()
                    }
                    is DragInteraction.Stop, is DragInteraction.Cancel -> {
                        dragCount = (dragCount - 1).coerceAtLeast(0)
                        dragged = dragCount > 0
                        invalidateDraw()
                    }
                }
            }
        }
    }

    private fun isReducedMotion(): Boolean =
        runCatching { currentValueOf(LocalSetupMotion).reduced }.getOrDefault(false)

    private fun startPress() {
        expandJob?.cancel()
        fadeJob?.cancel()
        val reduced = isReducedMotion()
        if (reduced) {
            expandJob = coroutineScope.launch {
                radiusFraction.snapTo(1f)
                pressAlpha.snapTo(PRESSED_ALPHA)
                invalidateDraw()
            }
        } else {
            expandJob = coroutineScope.launch {
                radiusFraction.snapTo(0f)
                pressAlpha.snapTo(PRESSED_ALPHA)
                invalidateDraw()
                radiusFraction.animateTo(1f, tween(EXPAND_MS, easing = FastOutSlowInEasing))
            }
        }
    }

    private fun endPress() {
        fadeJob?.cancel()
        val reduced = isReducedMotion()
        if (reduced) {
            expandJob?.cancel()
            fadeJob = coroutineScope.launch {
                pressAlpha.snapTo(0f)
                radiusFraction.snapTo(0f)
                invalidateDraw()
            }
        } else {
            fadeJob = coroutineScope.launch {
                pressAlpha.animateTo(0f, tween(FADE_OUT_MS, easing = LinearEasing))
                if (!pressed) radiusFraction.snapTo(0f)
                invalidateDraw()
            }
        }
    }

    private fun resolvedColor(): Color {
        if (explicitColor != Color.Unspecified) return explicitColor
        val local = currentValueOf(LocalPlainRippleColor)
        if (local != Color.Unspecified) return local
        return currentValueOf(LocalContentColor)
    }

    override fun ContentDrawScope.draw() {
        drawContent()
        val base = resolvedColor()
        if (base == Color.Unspecified || base.alpha == 0f) return
        val stateAlpha = when {
            dragged -> DRAGGED_ALPHA
            hovered -> HOVERED_ALPHA
            else -> 0f
        }
        val pAlpha = pressAlpha.value
        val rFrac = radiusFraction.value
        if (stateAlpha <= 0f && pAlpha <= 0f) return

        val drawOverlay: androidx.compose.ui.graphics.drawscope.DrawScope.() -> Unit = {
            if (stateAlpha > 0f) {
                drawRect(base.copy(alpha = stateAlpha))
            }
            if (pAlpha > 0f) {
                if (isReducedMotion() || rFrac >= 1f) {
                    drawRect(base.copy(alpha = pAlpha))
                } else {
                    val cx = pressOrigin.x.coerceIn(0f, size.width)
                    val cy = pressOrigin.y.coerceIn(0f, size.height)
                    val dx = maxOf(cx, size.width - cx)
                    val dy = maxOf(cy, size.height - cy)
                    val maxRadius = hypot(dx.toDouble(), dy.toDouble()).toFloat()
                    val r = maxRadius * rFrac.coerceIn(0f, 1f)
                    if (r > 0f) {
                        drawCircle(base.copy(alpha = pAlpha), radius = r, center = Offset(cx, cy))
                    }
                }
            }
        }
        if (!bounded) {
            drawOverlay()
        } else if (shape != null) {
            val outline = shape.createOutline(size, layoutDirection, this)
            if (outline is Outline.Rectangle) {
                clipRect { drawOverlay() }
            } else {
                val path = Path().apply { addOutline(outline) }
                clipPath(path) { drawOverlay() }
            }
        } else {
            clipRect { drawOverlay() }
        }
    }
}
