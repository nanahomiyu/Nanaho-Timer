package com.allbtimer.overlay

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.allbtimer.overlay.Customization.Rhythm as Rh
import kotlin.math.roundToInt

/**
 * Rhythm aids v2 on the setup screen (docs/core-contracts.md section 13), the
 * desktop `RhythmCard` in the redesign style. Window Accent is on by default;
 * every other aid is opt-in with its own colour, opacity, size and timing.
 * The core sanitizes the packed config on every edit (`Rhythm.with`) and owns
 * every range (`fieldRange`) and the window geometry; the
 * card only lays the controls out. Edits persist through [SetupState.editRhythm]
 * (store + [OverlayRhythmBus], so a running overlay redraws at once); a drag shows on the
 * preview and the running overlay ([SetupState.previewRhythm]) and is stored when it ends.
 */

private fun SetupState.setRhythm(slot: Int, value: Int) = editRhythm(Rh.with(rhythm, mapOf(slot to value)))

private fun SetupState.dragRhythm(slot: Int, value: Int) = previewRhythm(Rh.with(rhythm, mapOf(slot to value)))

/** One aid on or off, the others as they are now. */
internal fun SetupState.setAid(bit: Int, on: Boolean) =
    setRhythm(Rh.CFG_AIDS, rhythm[Rh.CFG_AIDS].let { if (on) it or bit else it and bit.inv() })

@Immutable
internal class Aid(val bit: Int, val label: Int, val desc: Int)

internal val AIDS = listOf(
    Aid(Rh.AID_ACCENT, R.string.cue_accent, R.string.cue_accent_desc),
    Aid(Rh.AID_HIGHWAY, R.string.cue_highway, R.string.cue_highway_desc),
    Aid(Rh.AID_BRACKETS, R.string.cue_brackets, R.string.cue_brackets_desc),
    Aid(Rh.AID_BOUNCE, R.string.cue_bounce, R.string.cue_bounce_desc),
    Aid(Rh.AID_PULSE, R.string.cue_pulse, R.string.cue_pulse_desc),
)

/** Aid colour presets (desktop `AID_COLORS`): blue, ice, white, amber, coral, jade, violet, pink. */
private val AID_COLORS = listOf(
    0x5B8CFF to R.string.rhythm_c_blue,
    0x9DB9FF to R.string.rhythm_c_ice,
    0xF4F7FF to R.string.rhythm_c_white,
    0xFFC857 to R.string.rhythm_c_amber,
    0xFF8A65 to R.string.rhythm_c_coral,
    0x4CC38A to R.string.rhythm_c_jade,
    0xC084FC to R.string.rhythm_c_violet,
    0xF472B6 to R.string.rhythm_c_pink,
)

/** The aids that are on, or "Off" (the card's collapsed summary). */
@Composable
internal fun rhythmSummary(packed: IntArray): String {
    val on = AIDS.filter { packed[Rh.CFG_AIDS] and it.bit != 0 }.map { stringResource(it.label) }
    return if (on.isEmpty()) stringResource(R.string.rhythm_off) else on.joinToString(" · ")
}

/** Keep every switch together so enabling an aid never pushes the next choice away.
 * Its detailed settings follow the common window and motion controls. */
@Composable
internal fun RhythmEditor(state: SetupState, snapshotAid: Int = 0) {
    val packed = state.rhythm
    val aids = packed[Rh.CFG_AIDS]
    Hint(stringResource(R.string.rhythm_hint))
    Spacer(Modifier.height(8.dp))
    AIDS.forEach { aid ->
        val on = aids and aid.bit != 0
        SwitchRow(
            label = stringResource(aid.label),
            hint = stringResource(aid.desc),
            checked = on,
            onChange = { next -> state.setAid(aid.bit, next) },
            leading = { RowIcon(on) { AidGlyph(aid.bit, LocalContentColor.current) } },
        )
    }
    Spacer(Modifier.height(16.dp))
    Column(verticalArrangement = Arrangement.spacedBy(20.dp)) {
        if (aids and Rh.AID_BOUNCE != 0 && aids and Rh.AID_PULSE != 0) {
            Note(stringResource(R.string.rhythm_both_note))
        }
        WindowSection(state)
        MotionSection(state)
        if (LocalSetupMotion.current.reduced) {
            Note(stringResource(R.string.rhythm_note_reduced))
            SlotSwitch(state, Rh.CFG_ALLOW_MOTION, stringResource(R.string.rhythm_allow_motion))
        }
        AIDS.forEach { aid ->
            if (aids and aid.bit != 0 && (snapshotAid == 0 || snapshotAid == aid.bit)) {
                RowDivider()
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    RowIcon { AidGlyph(aid.bit, LocalContentColor.current) }
                    CardTitle(stringResource(aid.label))
                }
                Column(verticalArrangement = Arrangement.spacedBy(14.dp)) { AidBody(aid.bit, state) }
            }
        }
        ResetButton(stringResource(R.string.rhythm_reset), enabled = !packed.contentEquals(Rh.DEFAULT)) { state.editRhythm(Rh.DEFAULT) }
    }
}

/** An on / off field of the config as a switch row. */
@Composable
private fun SlotSwitch(state: SetupState, slot: Int, label: String, hint: String? = null) {
    SwitchRow(label = label, hint = hint, checked = state.rhythm[slot] != 0, onChange = { state.setRhythm(slot, if (it) 1 else 0) })
}

/** Small drawn glyphs for the five aids (the desktop icons' shapes). */
@Composable
internal fun AidGlyph(bit: Int, color: Color) {
    Canvas(Modifier.size(22.dp)) {
        val w = size.width
        val s = Stroke(width = 2.dp.toPx())
        when (bit) {
            Rh.AID_ACCENT -> {
                digits(color, w)
                drawRoundRect(color, Offset(w * 0.52f, w * 0.78f), Size(w * 0.4f, w * 0.1f), CornerRadius(w * 0.05f))
            }
            Rh.AID_HIGHWAY -> {
                drawLine(color.copy(alpha = 0.5f), Offset(0f, w / 2f), Offset(w, w / 2f), 2.dp.toPx())
                drawRoundRect(color, Offset(w * 0.12f, w * 0.2f), Size(w * 0.08f, w * 0.6f), CornerRadius(w * 0.04f))
                drawRoundRect(color, Offset(w * 0.55f, w * 0.35f), Size(w * 0.14f, w * 0.3f), CornerRadius(w * 0.07f))
            }
            Rh.AID_BRACKETS -> {
                val l = Path().apply { moveTo(w * 0.32f, w * 0.15f); lineTo(w * 0.15f, w * 0.15f); lineTo(w * 0.15f, w * 0.85f); lineTo(w * 0.32f, w * 0.85f) }
                val r = Path().apply { moveTo(w * 0.68f, w * 0.15f); lineTo(w * 0.85f, w * 0.15f); lineTo(w * 0.85f, w * 0.85f); lineTo(w * 0.68f, w * 0.85f) }
                drawPath(l, color, style = s)
                drawPath(r, color, style = s)
                drawCircle(color, w * 0.08f, Offset(w / 2f, w / 2f))
            }
            Rh.AID_BOUNCE -> {
                drawLine(color, Offset(w * 0.15f, w * 0.88f), Offset(w * 0.85f, w * 0.88f), 2.dp.toPx())
                drawCircle(color, w * 0.14f, Offset(w / 2f, w * 0.3f))
                drawLine(color.copy(alpha = 0.4f), Offset(w / 2f, w * 0.5f), Offset(w / 2f, w * 0.75f), 1.5.dp.toPx())
            }
            Rh.AID_PULSE -> {
                drawCircle(color, w * 0.16f, Offset(w / 2f, w / 2f))
                drawCircle(color.copy(alpha = 0.6f), w * 0.36f, Offset(w / 2f, w / 2f), style = s)
            }
        }
    }
}

private fun DrawScope.digits(color: Color, w: Float) {
    drawRoundRect(color.copy(alpha = 0.45f), Offset(w * 0.08f, w * 0.18f), Size(w * 0.36f, w * 0.52f), CornerRadius(w * 0.06f))
    drawRoundRect(color, Offset(w * 0.52f, w * 0.18f), Size(w * 0.4f, w * 0.52f), CornerRadius(w * 0.06f))
}

@Composable
internal fun AidBody(bit: Int, state: SetupState) {
    val opacity = stringResource(R.string.rhythm_opacity)
    val size = stringResource(R.string.rhythm_size)
    val approach = stringResource(R.string.rhythm_approach)
    when (bit) {
        Rh.AID_ACCENT -> {
            ColorRow(stringResource(R.string.rhythm_color), state, Rh.CFG_ACCENT_RGB, bit)
            FieldRange(opacity, state, Rh.CFG_ACCENT_OPACITY)
            SegField(
                stringResource(R.string.rhythm_style), state, Rh.CFG_ACCENT_STYLE,
                listOf(
                    Rh.ACCENT_UNDERLINE to stringResource(R.string.rhythm_style_underline),
                    Rh.ACCENT_BOX to stringResource(R.string.rhythm_style_box),
                    Rh.ACCENT_DIGITS to stringResource(R.string.rhythm_style_digits),
                ),
            )
            // Tinted digits have no size.
            if (state.rhythm[Rh.CFG_ACCENT_STYLE] != Rh.ACCENT_DIGITS) FieldRange(size, state, Rh.CFG_ACCENT_SIZE)
            FieldRange(stringResource(R.string.rhythm_ready), state, Rh.CFG_ACCENT_READY_MS, ms = true)
            Hint(stringResource(R.string.rhythm_ready_hint))
            SlotSwitch(state, Rh.CFG_ACCENT_LIGHT_BAR, stringResource(R.string.rhythm_light_bar))
        }
        Rh.AID_HIGHWAY -> {
            ColorRow(stringResource(R.string.rhythm_color), state, Rh.CFG_HIGHWAY_RGB, bit)
            FieldRange(opacity, state, Rh.CFG_HIGHWAY_OPACITY)
            ShapePicker(state)
            SegField(
                stringResource(R.string.rhythm_bar_side), state, Rh.CFG_HIGHWAY_SIDE,
                listOf(0 to stringResource(R.string.rhythm_side_left), 1 to stringResource(R.string.rhythm_side_right)),
            )
            SegField(
                stringResource(R.string.rhythm_lane), state, Rh.CFG_HIGHWAY_LANE,
                listOf(0 to stringResource(R.string.rhythm_lane_below), 1 to stringResource(R.string.rhythm_lane_above)),
            )
            FieldRange(approach, state, Rh.CFG_HIGHWAY_APPROACH_MS, ms = true)
            FieldRange(size, state, Rh.CFG_HIGHWAY_SIZE)
            SlotSwitch(state, Rh.CFG_HIGHWAY_ZONE, stringResource(R.string.rhythm_zone))
        }
        Rh.AID_BRACKETS -> {
            ColorRow(stringResource(R.string.rhythm_color), state, Rh.CFG_BRACKETS_RGB, bit)
            FieldRange(opacity, state, Rh.CFG_BRACKETS_OPACITY)
            FieldRange(approach, state, Rh.CFG_BRACKETS_APPROACH_MS, ms = true)
            FieldRange(stringResource(R.string.rhythm_travel), state, Rh.CFG_BRACKETS_TRAVEL)
            FieldRange(size, state, Rh.CFG_BRACKETS_SIZE)
        }
        Rh.AID_BOUNCE -> {
            ColorRow(stringResource(R.string.rhythm_color), state, Rh.CFG_BOUNCE_RGB, bit)
            FieldRange(opacity, state, Rh.CFG_BOUNCE_OPACITY)
            FieldRange(stringResource(R.string.rhythm_fall), state, Rh.CFG_BOUNCE_FALL_MS, ms = true)
            FieldRange(size, state, Rh.CFG_BOUNCE_SIZE)
        }
        Rh.AID_PULSE -> {
            ColorRow(stringResource(R.string.rhythm_color), state, Rh.CFG_PULSE_RGB, bit)
            FieldRange(opacity, state, Rh.CFG_PULSE_OPACITY)
            FieldRange(stringResource(R.string.rhythm_hold), state, Rh.CFG_PULSE_HOLD_MS, ms = true)
            FieldRange(stringResource(R.string.rhythm_fade), state, Rh.CFG_PULSE_FADE_MS, ms = true)
            FieldRange(size, state, Rh.CFG_PULSE_SIZE)
            SlotSwitch(state, Rh.CFG_RING, stringResource(R.string.rhythm_ring), stringResource(R.string.rhythm_ring_desc))
            if (state.rhythm[Rh.CFG_RING] != 0) {
                Column(Modifier.padding(start = 12.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    ColorRow(stringResource(R.string.rhythm_color), state, Rh.CFG_RING_RGB, bit)
                    FieldRange(approach, state, Rh.CFG_RING_APPROACH_MS, ms = true)
                    FieldRange(stringResource(R.string.rhythm_ring_start), state, Rh.CFG_RING_START)
                    FieldRange(stringResource(R.string.rhythm_ring_width), state, Rh.CFG_RING_WIDTH)
                    FieldRange(opacity, state, Rh.CFG_RING_OPACITY)
                }
            }
        }
    }
}

/** A slider over a core field (range and step from the core's specs): the preview follows the
 * thumb and the release stores it. */
@Composable
internal fun FieldRange(label: String, state: SetupState, slot: Int, ms: Boolean = false) {
    val r = Rh.fieldRange(slot) ?: return
    val min = r[0]
    val max = r[1]
    val step = r[2].coerceAtLeast(1)
    val stored = state.rhythm[slot]
    var drag by remember(stored) { mutableFloatStateOf(stored.toFloat()) }
    // Read where it is used, never captured: a tap on the track and a TalkBack step move the
    // thumb and finish in one event, before any recomposition.
    fun snapped() = (min + ((drag - min) / step).roundToInt() * step).coerceIn(min, max)
    val shown = snapped()
    val text = if (ms) stringResource(R.string.rhythm_ms, shown) else "$shown%"
    Column {
        Row(verticalAlignment = Alignment.CenterVertically) {
            FieldLabel(label, Modifier.weight(1f))
            Text(
                text,
                style = numStyle(14f),
                color = MaterialTheme.colorScheme.onSurface,
                textAlign = TextAlign.End,
                modifier = Modifier.widthIn(min = 48.dp),
            )
        }
        SetupSlider(
            value = drag,
            onValueChange = {
                drag = it
                state.dragRhythm(slot, snapped())
            },
            onValueChangeFinished = { state.setRhythm(slot, snapped()) },
            onCancel = {
                drag = state.rhythm[slot].toFloat()
                state.previewRhythm(null)
            },
            valueRange = min.toFloat()..max.toFloat(),
            steps = ((max - min) / step - 1).coerceIn(0, 200),
            label = label,
            valueText = text,
            keyStep = step.toFloat(),
        )
    }
}

@Composable
private fun SegField(label: String, state: SetupState, slot: Int, options: List<Pair<Int, String>>) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        FieldLabel(label)
        Segmented(options = options, selected = state.rhythm[slot], onSelect = { state.setRhythm(slot, it) })
    }
}

/** One colour row: the aid's default, the presets and a custom colour (the look editor's swatches). */
@Composable
internal fun ColorRow(label: String, state: SetupState, slot: Int, bit: Int) {
    val fallback = Rh.DEFAULT[slot]
    val value = state.rhythm[slot]
    // Drop any preset whose colour equals the aid's default, so the Default pill is never
    // duplicated as its own swatch (Signal blue for Window Accent, Cloud white for Ring, etc.).
    val presets = AID_COLORS.filter { (rgb, _) -> rgb != fallback }
    val names = presets.map { (_, res) -> stringResource(res) }
    fun rgba(rgb: Int): Long = ((rgb.toLong() and 0xFFFFFFL) shl 8) or 0xFFL
    fun rgb(rgba: Long): Int = if (rgba == Customization.UNSET) fallback else (rgba ushr 8).toInt()
    val ground = Customization.resolveLook(state.overlayLook, Customization.SURFACE_OVERLAY, Customization.OVERLAY_HOST_LOOK).groundRgba
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        FieldLabel(label)
        Swatches(
            label = label,
            defaultArgb = (0xFF000000.toInt()) or fallback,
            presets = presets.mapIndexed { i, (rgb, _) -> rgba(rgb) to names[i] },
            selected = if (value == fallback) Customization.UNSET else rgba(value),
            sample = ColorSample({ it to ground }) { AidGlyph(bit, it) },
            onPick = { state.setRhythm(slot, rgb(it)) },
            onCustom = { v, commit ->
                if (commit) state.setRhythm(slot, rgb(v)) else state.dragRhythm(slot, rgb(v))
            },
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ShapePicker(state: SetupState) {
    val packed = state.shownRhythm
    val names = listOf(
        stringResource(R.string.rhythm_shape_capsule), stringResource(R.string.rhythm_shape_bar), stringResource(R.string.rhythm_shape_disc),
        stringResource(R.string.rhythm_shape_ring), stringResource(R.string.rhythm_shape_diamond), stringResource(R.string.rhythm_shape_chevron),
        stringResource(R.string.rhythm_shape_star),
    )
    val ink = Color(0xFF000000.toInt() or packed[Rh.CFG_HIGHWAY_RGB])
    val label = stringResource(R.string.rhythm_shape)
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        FieldLabel(label)
        FlowRow(
            Modifier.selectableGroup().semantics { contentDescription = label },
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            for (i in 0 until Rh.SHAPE_COUNT) {
                val on = packed[Rh.CFG_HIGHWAY_SHAPE] == i
                Box(
                    Modifier
                        .size(48.dp)
                        .keyRing(MaterialTheme.shapes.medium)
                        .clip(MaterialTheme.shapes.medium)
                        .background(Color(0xFF0B0E15))
                        .selectable(on, role = Role.RadioButton) { state.setRhythm(Rh.CFG_HIGHWAY_SHAPE, i) }
                        .semantics { contentDescription = names[i] },
                    contentAlignment = Alignment.Center,
                ) {
                    Canvas(Modifier.size(22.dp)) { noteShape(i, ink) }
                    if (on) ChosenCheck(Modifier.align(Alignment.TopEnd).padding(3.dp))
                }
            }
        }
    }
}

/** A note shape in this draw area (the surface's own shapes). */
private fun DrawScope.noteShape(shape: Int, color: Color) {
    val w = size.width
    val h = size.height
    when (shape) {
        Rh.SHAPE_CAPSULE -> drawRoundRect(color, Offset(w * 0.3f, h * 0.05f), Size(w * 0.4f, h * 0.9f), CornerRadius(w * 0.2f))
        Rh.SHAPE_BAR -> drawRoundRect(color, Offset(w * 0.42f, h * 0.05f), Size(w * 0.16f, h * 0.9f), CornerRadius(2f))
        Rh.SHAPE_DISC -> drawCircle(color, w * 0.4f)
        Rh.SHAPE_RING -> drawCircle(color, w * 0.34f, style = Stroke(w * 0.14f))
        Rh.SHAPE_DIAMOND -> drawPath(poly(floatArrayOf(0.5f, 0.12f, 0.88f, 0.5f, 0.5f, 0.88f, 0.12f, 0.5f), w, h), color)
        Rh.SHAPE_CHEVRON -> drawPath(poly(floatArrayOf(0.1f, 0.1f, 0.5f, 0.1f, 0.9f, 0.5f, 0.5f, 0.9f, 0.1f, 0.9f, 0.5f, 0.5f), w, h), color)
        Rh.SHAPE_STAR -> drawPath(
            poly(floatArrayOf(0.5f, 0f, 0.61f, 0.35f, 0.98f, 0.35f, 0.68f, 0.57f, 0.79f, 0.91f, 0.5f, 0.7f, 0.21f, 0.91f, 0.32f, 0.57f, 0.02f, 0.35f, 0.39f, 0.35f), w, h),
            color,
        )
    }
}

private fun poly(pts: FloatArray, w: Float, h: Float): Path = Path().apply {
    var i = 0
    while (i < pts.size) {
        if (i == 0) moveTo(pts[i] * w, pts[i + 1] * h) else lineTo(pts[i] * w, pts[i + 1] * h)
        i += 2
    }
    close()
}

/** Invalid pairs fall back to :90-:80 in the core. Apply only pairs the core kept. */
private fun validWindow(from: String, to: String): Boolean {
    val a = from.toIntOrNull() ?: return false
    val b = to.toIntOrNull() ?: return false
    val window = Rh.windowGeometry(a, b)
    return window.startCs == a && window.endCs == b
}

/** The team's target window (Rhythm aids in Setup, the guide's rhythm page). */
@Composable
internal fun WindowSection(state: SetupState) {
    val start = state.rhythm[Rh.CFG_WINDOW_START_CS]
    val end = state.rhythm[Rh.CFG_WINDOW_END_CS]
    val scheme = MaterialTheme.colorScheme
    val toFocus = remember { FocusRequester() }
    var from by remember(start, end) { mutableStateOf(twoDigits(start)) }
    var to by remember(start, end) { mutableStateOf(twoDigits(end)) }
    var retyping by remember { mutableStateOf(false) }
    val valid = remember(from, to) { validWindow(from, to) }
    val invalid = !retyping && !valid
    val message = stringResource(R.string.rhythm_window_invalid)

    val edit = remember { FieldEdit<Unit>() }
    val show: (Int, Int) -> Unit = { a, b ->
        retyping = false
        from = twoDigits(a)
        to = twoDigits(b)
    }
    val apply: (Int, Int) -> Unit = { a, b ->
        edit.drop()
        // Re-selecting the current preset also clears an invalid draft.
        show(a, b)
        state.editRhythm(Rh.with(state.rhythm, mapOf(Rh.CFG_WINDOW_START_CS to a, Rh.CFG_WINDOW_END_CS to b)))
    }

    fun commit() {
        retyping = false
        // A pair the core refuses stays an open edit: Escape takes it back, on a later visit too.
        if (validWindow(from, to)) apply(from.toInt(), to.toInt()) else edit.begin(Unit)
    }
    edit.Follow(save = { commit() }, restore = { show(state.rhythm[Rh.CFG_WINDOW_START_CS], state.rhythm[Rh.CFG_WINDOW_END_CS]) })

    @Composable
    fun Field(first: Boolean, modifier: Modifier) {
        val label = stringResource(if (first) R.string.rhythm_window_from else R.string.rhythm_window_to)
        val text = if (first) from else to
        fun type(v: String) { if (first) from = v else to = v }
        Column(modifier, verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Hint(label)
            DigitField(
                label, text,
                modifier = if (first) Modifier else Modifier.focusRequester(toFocus),
                next = if (first) toFocus else null,
                edit = edit,
                onEdit = { raw, added ->
                    // A value copied as it is shown brings its colon.
                    val inserted = added.removePrefix(":")
                    val value = if (inserted == added) raw else raw.replaceFirst(added, inserted)
                    if (added != ":" && value.all(Char::isDigit)) {
                        edit.begin(Unit)
                        // A digit past the second starts the value again, as in the battle time.
                        val digits = if (value.length <= 2) value else inserted.chunked(2).last()
                        type(digits.map { it.digitToInt() }.joinToString(""))
                        retyping = from.length < 2 || to.length < 2
                        if (!retyping) commit()
                    }
                },
                onStep = { step ->
                    val current = if (first) from else to
                    type(twoDigits(Math.floorMod((current.toIntOrNull() ?: 0) + step, 100)))
                    commit()
                },
                onKey = { false },
                centiseconds = true,
                invalid = if (invalid) message else null,
            )
        }
    }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        RowLabel(stringResource(R.string.rhythm_window_label))
        Hint(stringResource(R.string.rhythm_window_hint))
        val presets = stringResource(R.string.rhythm_window_presets)
        Segmented(
            options = Rh.WINDOW_PRESETS.map { (a, b) -> (a to b) to "${twoDigits(a)}-${twoDigits(b)}" },
            selected = start to end,
            onSelect = { (a, b) -> apply(a, b) },
            modifier = Modifier.semantics { contentDescription = presets },
            spoken = { (a, b) -> ":${twoDigits(a)}-:${twoDigits(b)}" },
        )
        Column(
            Modifier.revealEditor(),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Row(Modifier.widthIn(max = 210.dp).fillMaxWidth(), verticalAlignment = Alignment.Bottom) {
                Field(true, Modifier.weight(1f))
                Icon(Icons.AutoMirrored.Filled.ArrowForward, null, Modifier.padding(horizontal = 10.dp).height(48.dp).width(18.dp), tint = scheme.onSurfaceVariant)
                Field(false, Modifier.weight(1f))
            }
            // Reserve the actual translated height, including any wraps at large text sizes.
            Text(
                message, style = MaterialTheme.typography.bodySmall, color = if (invalid) scheme.error else Color.Transparent,
                modifier = if (invalid) Modifier.semantics { liveRegion = LiveRegionMode.Polite } else Modifier.clearAndSetSemantics {},
            )
        }
        WindowView(start, end)
    }
}

/** The window shown clearly: `:90 -> :80`, width and centre, one second of countdown with the window shaded. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun WindowView(start: Int, end: Int) {
    val scheme = MaterialTheme.colorScheme
    val w = Rh.windowGeometry(start, end)
    val centreCs = Math.floorMod((w.centreMs / 10f).roundToInt(), 100)
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            ArrowText(":${twoDigits(w.startCs)}", ":${twoDigits(w.endCs)}", numStyle(16f), scheme.onSurface)
            Hint(stringResource(R.string.rhythm_window_width, w.widthMs) + " · " + stringResource(R.string.rhythm_window_centre, twoDigits(centreCs)))
        }
        val shade = scheme.primary
        val track = scheme.surfaceContainerHighest
        Canvas(Modifier.fillMaxWidth().height(20.dp).clip(CircleShape)) {
            val width = size.width
            drawRect(track)
            // The left edge is the previous second's :00. Use the core's
            // centre and width so :00-:90 occupies the first tenth without a seam.
            val cx = (1000 - w.centreMs) % 1000 * width / 1000f
            val half = w.widthMs * width / 2000f
            fun band(left: Float, right: Float) {
                drawRect(shade.copy(alpha = 0.35f), Offset(left, 0f), Size(right - left, size.height))
            }
            band(maxOf(0f, cx - half), minOf(width, cx + half))
            if (cx < half) band(width + cx - half, width)
            if (cx + half > width) band(0f, cx + half - width)
            drawRect(shade, Offset(cx - 1.dp.toPx(), 0f), Size(2.dp.toPx(), size.height))
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            listOf(":00", ":75", ":50", ":25", ":00").forEach { Text(it, style = numStyle(11f, androidx.compose.ui.text.font.FontWeight.Normal), color = scheme.onSurfaceVariant) }
        }
        val fromSec = if (w.startCs == 0) 57 else 56
        val from = "00:$fromSec:${twoDigits(w.startCs)}"
        val to = "00:${if (w.crosses) "55" else "56"}:${twoDigits(w.endCs)}"
        Hint(
            buildString {
                if (w.crosses) append(stringResource(R.string.rhythm_window_crosses)).append(' ')
                append(stringResource(R.string.rhythm_window_example, "56", from, to))
                if (w.widthMs > 300) append(' ').append(stringResource(R.string.rhythm_window_wide))
            },
        )
    }
}

@Composable
private fun MotionSection(state: SetupState) {
    val display = stringResource(R.string.rhythm_motion_display)
    val options = Rh.CUE_FPS_PRESETS.map { n -> n to if (n == 0) display else stringResource(R.string.frame_rate_value, n) }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        RowLabel(stringResource(R.string.rhythm_motion_label))
        Segmented(options = options, selected = state.rhythm[Rh.CFG_CUE_FPS], onSelect = { state.setRhythm(Rh.CFG_CUE_FPS, it) })
        Hint(stringResource(R.string.rhythm_motion_hint))
    }
}

@Composable
private fun Note(text: String) {
    val c = LocalSetupColors.current
    Text(
        text,
        style = MaterialTheme.typography.bodySmall,
        color = c.warn,
        modifier = Modifier
            .fillMaxWidth()
            .background(c.warnBg, RoundedCornerShape(12.dp))
            .padding(horizontal = 12.dp, vertical = 8.dp),
    )
}
