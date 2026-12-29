package com.allbtimer.overlay.mascot

import android.view.View
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.viewinterop.AndroidView
import com.allbtimer.overlay.LocalSetupMotion
import com.allbtimer.overlay.R
import kotlin.math.roundToInt
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull

/*
 * Nanaho as the setup wizard's figure (the desktop GuideFigure.tsx): her stage
 * in guide mode ([GuideStage]) in a box of her frames' aspect that the guide
 * page places, with the corner's presence rules: live while the screen is on
 * screen (the floating timer up too), paused in place otherwise (nothing
 * stepped, the last picture kept). When the guide closes
 * the composable leaves: the loop ends, the view goes, her cue is released, so
 * a closed guide costs nothing.
 */

/** Her voice switch (the bubble's toggle on the setup screen). */
@Composable
fun mascotVoiceOn(): Boolean = MascotPrefs.voice.collectAsState().value ?: true

/** A stage made for the guide (remembered by the wizard; its assets load once per process). */
@Composable
fun rememberGuideStage(): MascotStageState {
    val context = LocalContext.current
    val stage = remember { MascotStageState(context.applicationContext, guided = true) }
    val (visible, pauses) = rememberScreenPauses(stage)
    // A load that failed is tried again when the guide is shown again; the page does not wait twice.
    if (visible && stage.assets == null) LaunchedEffect(stage, pauses) {
        if (MascotAssets.available(context)) stage.assets = MascotAssets.load(context)
        stage.assetsLoadEnded = true
    }
    return stage
}

/**
 * Her whole figure in a box [height] tall (width = height x her aspect), the canvas
 * reaching past it for her hands. [step] / [lineKey] / [run]: the page she stages.
 */
@Composable
fun GuideFigure(stage: MascotStageState, height: Dp, run: Int, step: String, lineKey: String, voice: Boolean) {
    val a = stage.assets ?: return
    val g = stage.guide ?: return
    val (visible, pauses) = rememberScreenPauses(stage)
    val presence = mascotPresence(available = true, shown = true, fits = true, visible = visible)
    stage.reducedMotion = LocalSetupMotion.current.reduced
    stage.voiceOn = voice
    if (presence == Presence.ABSENT) {
        DisposableEffect(Unit) {
            stage.detach()
            stage.present = false
            onDispose { }
        }
        return
    }
    stage.attach(a)
    val v = a.manifest
    val w = height * (v.viewW / v.viewH).toFloat()
    stage.live?.let { it.boxW = w.value.toDouble(); it.boxH = height.value.toDouble() }
    val worldX = v.viewX - v.viewW * MascotLive.REACH_X
    val worldW = v.viewW * (1 + 2 * MascotLive.REACH_X)
    val worldH = v.viewH * (1 + MascotLive.REACH_TOP)
    val mesh = remember(a) { MascotMesh(a.figure.data) }
    var surface by remember { mutableStateOf<MascotCanvasView?>(null) }
    val aria = stringResource(R.string.mascot_aria)
    // Beside the guide she is a picture: no tap targets, one label.
    // Measure the overhanging canvas at its true (1 + 2 * REACH_X, 1 + REACH_TOP) pixel size
    // instead of Modifier.size inside the fixed box, which clamped the view to (w, height) and
    // compressed her horizontally to ~83% of her true aspect ratio.
    Box(Modifier.size(w, height).semantics { contentDescription = aria }.testTag(GUIDE_FIGURE_TAG)) {
        Layout(
            content = {
                AndroidView(
                    factory = { ctx ->
                        MascotCanvasView(ctx, mesh, a.texture).also {
                            it.viewX = worldX
                            it.viewY = v.viewY
                            it.viewW = worldW
                            it.viewH = worldH
                            it.isClickable = false
                            it.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                            surface = it
                            stage.live?.invalidate()
                        }
                    },
                    modifier = Modifier.fillMaxSize(),
                )
            },
        ) { measurables, _ ->
            val bw = w.roundToPx().coerceAtLeast(1)
            val bh = height.roundToPx().coerceAtLeast(1)
            val cw = (bw * (1 + 2 * MascotLive.REACH_X)).roundToInt().coerceAtLeast(1)
            val ch = (bh * (1 + MascotLive.REACH_TOP)).roundToInt().coerceAtLeast(1)
            val ox = -(bw * MascotLive.REACH_X).roundToInt()
            val oy = -(bh * MascotLive.REACH_TOP).roundToInt()
            val p = measurables[0].measure(Constraints.fixed(cw, ch))
            layout(bw, bh) { p.place(ox, oy) }
        }
    }
    val show: (Skeleton) -> Unit = { sk -> surface?.show(sk) }
    // A dialog over the guide (its colour picker) changes nothing: she is seen behind it.
    val live = presence == Presence.LIVE
    stage.present = true
    // Each page's step, staged once per run (after her body is attached), the first time
    // she is live on it: a cue never starts while the screen is not looked at.
    LaunchedEffect(run, step, lineKey, surface, live) {
        if (surface != null && live) g.show(run, step, lineKey)
    }
    LaunchedEffect(live, surface, pauses) {
        if (surface == null) return@LaunchedEffect
        if (!live) {
            stage.pause()
            return@LaunchedEffect
        }
        stage.resume()
        while (true) {
            val wait = stage.frame(show)
            when {
                wait <= MascotStageState.FRAME_WAIT_MS && wait >= 0 -> withFrameNanos { }
                else -> {
                    val wk = stage.wake.value
                    withTimeoutOrNull(if (wait < 0) Long.MAX_VALUE else wait) { stage.wake.first { it != wk } }
                }
            }
        }
    }
    LaunchedEffect(voice) { stage.setVoice(voice) }
    DisposableEffect(Unit) {
        onDispose {
            stage.detach()
            stage.present = false
        }
    }
}

const val GUIDE_FIGURE_TAG = "guide-figure"
