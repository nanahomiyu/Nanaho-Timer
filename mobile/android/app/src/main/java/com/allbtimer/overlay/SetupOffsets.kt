package com.allbtimer.overlay

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.indication
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.error
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import java.time.ZoneId

/** `+1.5`, `-0.25`: the desktop's seconds column (3 decimals, trailing zeros dropped). */
fun offsetSecondsText(ms: Long): String {
    val s = "%.3f".format(java.util.Locale.ROOT, ms / 1000.0).trimEnd('0').trimEnd('.')
    return if (ms > 0) "+$s" else s
}

/** Whether a row's text is negative (a leading minus, spaces aside). */
fun offsetIsNegative(text: String): Boolean = text.trimStart().startsWith("-")

/**
 * A row's text with its sign flipped: `500` <-> `-500`, `+500` -> `-500`.
 * An empty row takes a lone `-` to type the digits after. Number pads that
 * lack a minus key reach negative offsets this way.
 */
fun toggleOffsetSign(text: String): String {
    val t = text.trimStart()
    return when {
        t.startsWith("-") -> t.substring(1)
        t.startsWith("+") -> "-" + t.substring(1)
        else -> "-$t"
    }
}

/** A lone sign: typing in progress, not yet an error while its field has focus. */
fun offsetIsPendingSign(text: String): Boolean = text.trim().let { it == "-" || it == "+" }

/**
 * The advanced-mode offsets editor (desktop `OffsetsEditor`): up to six rows
 * (index, millisecond field, seconds, the live two-digit readout the floating
 * timer will show, remove), an add row, the readout placement and the tags
 * switch. Every edit reaches a running overlay at once through
 * [SetupState] (an invalid row publishes nothing; it is flagged); a typed number is
 * stored when its field is left ([FieldEdit]).
 */
@Composable
fun OffsetsEditor(state: SetupState, clock: Flow<Long>, battleTime: String?, zone: ZoneId, wide: Boolean = true) {
    val focus = LocalFocusManager.current
    var focusKey by remember { mutableStateOf<Int?>(null) }
    // The row being typed in: its lone sign is not flagged until it loses focus.
    var editingKey by remember { mutableStateOf<Int?>(null) }
    fun shownInvalid(row: OffsetRow, parsed: OffsetParse): Boolean =
        parsed == OffsetParse.Invalid && !(row.key == editingKey && offsetIsPendingSign(row.text))
    // A number that stopped an exit or a launch: its row takes the focus and comes into view.
    val stop = state.offsetStop
    LaunchedEffect(stop) { if (stop != null) focusKey = stop }
    val timeline = remember(battleTime, zone) {
        battleTime?.let { runCatching { SessionTimeline(battleTime = it, zoneId = zone) }.getOrNull() }
    }
    Column(Modifier.padding(top = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        state.offsetRows.forEachIndexed { i, row ->
            // Keyed: removing a row never hands its focus, caret or effects to the next one.
            key(row.key) {
                val parsed = OffsetParse.of(row.text)
                OffsetRowView(
                    index = i,
                    row = row,
                    parsed = parsed,
                    showInvalid = shownInvalid(row, parsed),
                    timeline = timeline,
                    clock = clock,
                    requestFocus = focusKey == row.key,
                    onFocused = {
                        focusKey = null
                        state.offsetStopShown()
                    },
                    onFocusChange = { on ->
                        if (on) editingKey = row.key else if (editingKey == row.key) editingKey = null
                    },
                    onText = { state.setOffsetText(row.key, it) },
                    onType = { state.typeOffset(row.key, it) },
                    onStore = state::storeOffsets,
                    onRestore = { state.restoreOffset(row.key, it) },
                    onRemove = { state.removeOffset(row.key) },
                    last = i == state.offsetRows.lastIndex,
                    onNext = { focusKey = state.offsetRows.getOrNull(i + 1)?.key },
                    // An invalid number keeps its place, its error and the keyboard.
                    onDone = { if (state.offsetsSettled()) focus.clearFocus() },
                    wide = wide,
                )
            }
        }
        val full = !state.canAddOffset
        ActionButton({ focusKey = state.addOffset() }, ButtonKind.SECONDARY, Modifier.fillMaxWidth(), enabled = !full, minHeight = 48.dp) {
            ButtonIcon(Icons.Filled.Add)
            Text(
                if (full) stringResource(R.string.offset_limit, SessionTimeline.MAX_OFFSETS)
                else stringResource(R.string.offset_add, state.offsetRows.size, SessionTimeline.MAX_OFFSETS),
                textAlign = TextAlign.Center,
            )
        }
        Spacer(Modifier.height(6.dp))
        RowLabel(stringResource(R.string.place_label))
        Segmented(
            options = listOf(
                Customization.OFFSET_LAYOUT_AUTO to stringResource(R.string.place_auto),
                Customization.OFFSET_LAYOUT_BELOW to stringResource(R.string.place_below),
                Customization.OFFSET_LAYOUT_SIDES to stringResource(R.string.place_sides),
            ),
            selected = state.offsetLayout,
            onSelect = state::setLayout,
        )
        SwitchRow(
            label = stringResource(R.string.tags_label),
            hint = stringResource(R.string.tags_hint),
            checked = state.offsetTags == Customization.OFFSET_TAGS_ON,
            onChange = { state.setTags(if (it) Customization.OFFSET_TAGS_ON else Customization.OFFSET_TAGS_OFF) },
        )
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun OffsetRowView(
    index: Int,
    row: OffsetRow,
    parsed: OffsetParse,
    showInvalid: Boolean,
    timeline: SessionTimeline?,
    clock: Flow<Long>,
    requestFocus: Boolean,
    onFocused: () -> Unit,
    onFocusChange: (Boolean) -> Unit,
    onText: (String) -> Unit,
    onType: (String) -> Unit,
    onStore: () -> Unit,
    onRestore: (String) -> Unit,
    onRemove: () -> Unit,
    last: Boolean,
    onNext: () -> Unit,
    onDone: () -> Unit,
    wide: Boolean,
) {
    val scheme = MaterialTheme.colorScheme
    val invalid = showInvalid
    val focus = LocalFocusManager.current
    val interaction = remember { MutableInteractionSource() }
    var focused by remember { mutableStateOf(false) }
    // The field's own value (caret included); the row text stays the model.
    // A change from outside (a restored row) puts the caret at the end.
    var field by remember { mutableStateOf(TextFieldValue(row.text, TextRange(row.text.length))) }
    val value = if (field.text == row.text) field else TextFieldValue(row.text, TextRange(row.text.length))
    val edit = remember { FieldEdit<String>() }
    edit.Follow(save = onStore, restore = onRestore)
    // Typing replaces the number the field opens with; a sign just set waits for its digits.
    LaunchedEffect(focused) {
        if (focused && !offsetIsPendingSign(row.text)) field = TextFieldValue(row.text, TextRange(0, row.text.length))
    }
    val requester = remember { FocusRequester() }
    val view = remember { BringIntoViewRequester() }
    if (requestFocus) {
        LaunchedEffect(Unit) {
            runCatching { requester.requestFocus() }
            view.bringIntoView()
            onFocused()
        }
    }
    val rowLabel = stringResource(R.string.offset_row_label, index + 1)
    val invalidText = stringResource(R.string.offset_invalid)
    // The narrowest field that still shows a seven-character value (-999999:
    // past any real offset, so a 360 dp phone keeps one line) at this font
    // scale; below it the readout moves under the field.
    val measurer = rememberTextMeasurer()
    val density = LocalDensity.current
    val fieldStyle = numStyle(16f)
    val minFieldPx = remember(density.density, density.fontScale) {
        measurer.measure("-999999", fieldStyle).size.width + with(density) { 28.dp.roundToPx() }
    }
    // The whole row is the edit: its sign toggle and remove keep the keyboard up.
    Column(Modifier.bringIntoViewRequester(view).editZone().revealRefusal(invalid), verticalArrangement = Arrangement.spacedBy(4.dp)) {
    OffsetRowLayout(minFieldPx) {
        Box(Modifier.size(26.dp).background(scheme.surfaceContainerHighest, CircleShape), contentAlignment = Alignment.Center) {
            Text("${index + 1}", style = numStyle(12f), color = scheme.onSurfaceVariant)
        }
        val negative = offsetIsNegative(row.text)
        SignToggle(
            index = index,
            negative = negative,
            onToggle = {
                val next = toggleOffsetSign(value.text)
                // The caret keeps its place among the digits.
                val shift = next.length - value.text.length
                val sel = TextRange(
                    (value.selection.start + shift).coerceIn(0, next.length),
                    (value.selection.end + shift).coerceIn(0, next.length),
                )
                val empty = value.text.isBlank()
                field = TextFieldValue(next, if (empty) TextRange(next.length) else sel)
                // In a field being typed in, the sign is part of its edit; beside it, an edit of its own.
                if (focused || empty) {
                    edit.begin(row.text)
                    onType(next)
                } else onText(next)
                // An empty row: the digits come next, so the field takes focus.
                if (empty && !focused) runCatching { requester.requestFocus() }
            },
        )
        BasicTextField(
            value = value,
            onValueChange = {
                field = it
                if (it.text != row.text) {
                    edit.begin(row.text)
                    onType(it.text)
                }
            },
            singleLine = true,
            textStyle = numStyle(16f).copy(color = scheme.onSurface),
            cursorBrush = SolidColor(if (invalid) scheme.error else scheme.primary),
            interactionSource = interaction,
            // Digits only: the sign is the toggle beside the field, since
            // many number pads have no minus key (a typed or pasted sign
            // still parses).
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number, imeAction = if (last) ImeAction.Done else ImeAction.Next),
            keyboardActions = KeyboardActions(onNext = { onNext() }, onDone = { onDone() }),
            modifier = Modifier
                .fieldKeys(onEnter = { if (last) onDone() else onNext() }, onEscape = {
                    edit.restore()
                    focus.clearFocus()
                })
                .focusRequester(requester)
                .onFocusChanged {
                    if (focused && !it.isFocused) edit.save()
                    focused = it.isFocused
                    onFocusChange(it.isFocused)
                }
                .semantics {
                    contentDescription = rowLabel
                    if (invalid) error(invalidText)
                },
            decorationBox = { inner ->
                CompactField(
                    row.text, interaction, inner, isError = invalid,
                    placeholder = { Text(stringResource(R.string.offset_placeholder), style = MaterialTheme.typography.bodyMedium, maxLines = 1) },
                )
            },
        )
        Column(Modifier.widthIn(min = 44.dp), horizontalAlignment = Alignment.End) {
            if (parsed is OffsetParse.Value) {
                // The seconds equivalent: wide screens only (the desktop hides it on phones).
                if (wide) Text(
                    "${offsetSecondsText(parsed.ms)} ${stringResource(R.string.offset_seconds_unit)}",
                    style = numStyle(12f, androidx.compose.ui.text.font.FontWeight.Normal),
                    color = scheme.onSurfaceVariant,
                    maxLines = 1,
                )
                if (timeline != null) LiveOffsetReadout(timeline, parsed.ms, clock)
            }
        }
        val removeLabel = stringResource(R.string.offset_remove, index + 1)
        val removeInteraction = remember { MutableInteractionSource() }
        IconButton(
            onRemove,
            Modifier.keyRing(CircleShape).size(48.dp).clip(CircleShape).indication(removeInteraction, plainRipple(scheme.onSurfaceVariant)).semantics { contentDescription = removeLabel },
            interactionSource = removeInteraction,
        ) {
            Icon(Icons.Filled.Close, contentDescription = null, tint = scheme.onSurfaceVariant, modifier = Modifier.size(20.dp))
        }
    }
    if (invalid) {
        // Under its own field, past the index and the sign.
        Text(
            invalidText,
            style = MaterialTheme.typography.bodySmall,
            color = scheme.error,
            modifier = Modifier.padding(start = 82.dp),
        )
    }
    }
}

/**
 * One offset row: index, sign toggle, field, readout, remove, on one line
 * while the field keeps at least [minFieldPx]; otherwise the readout drops
 * under the field's end (narrow phones at large font scales), so a negative
 * value never scrolls its sign out of view.
 */
@Composable
private fun OffsetRowLayout(minFieldPx: Int, content: @Composable () -> Unit) {
    Layout(content, Modifier.fillMaxWidth()) { ms, constraints ->
        val w = constraints.maxWidth
        val g4 = 4.dp.roundToPx()
        val g8 = 8.dp.roundToPx()
        val loose = Constraints()
        val badge = ms[0].measure(loose)
        val toggle = ms[1].measure(loose)
        val readout = ms[3].measure(loose)
        val remove = ms[4].measure(loose)
        val fixed = badge.width + g4 + toggle.width + g4 + remove.width
        val oneLine = w - fixed - g8 - readout.width >= minFieldPx
        val fieldW = (if (oneLine) w - fixed - g8 - readout.width else w - fixed).coerceAtLeast(0)
        val field = ms[2].measure(Constraints.fixedWidth(fieldW))
        val lineH = maxOf(badge.height, toggle.height, field.height, remove.height, if (oneLine) readout.height else 0)
        val h = if (oneLine || readout.height == 0) lineH else lineH + g4 + readout.height
        layout(w, h) {
            var x = 0
            fun place(p: androidx.compose.ui.layout.Placeable, gap: Int) {
                p.place(x, (lineH - p.height) / 2)
                x += p.width + gap
            }
            place(badge, g4)
            place(toggle, g4)
            place(field, if (oneLine) g8 else 0)
            if (oneLine) place(readout, 0)
            place(remove, 0)
            if (!oneLine) readout.place(w - remove.width - readout.width, lineH + g4)
        }
    }
}

/**
 * The +/- sign toggle beside an offset field: a 48 dp target, read as
 * "Sign of offset N, Negative / Positive" (TalkBack). It lights up
 * while the offset is negative. Tapping it does not take focus
 * from the field, so the keyboard stays up.
 */
@Composable
private fun SignToggle(index: Int, negative: Boolean, onToggle: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    val label = stringResource(R.string.offset_sign_toggle, index + 1)
    val stateText = stringResource(if (negative) R.string.offset_sign_negative else R.string.offset_sign_positive)
    val interaction = remember { MutableInteractionSource() }
    val contentInk = if (negative) scheme.onPrimaryContainer else scheme.onSurfaceVariant
    Surface(
        onClick = onToggle,
        shape = MaterialTheme.shapes.medium,
        color = if (negative) scheme.primaryContainer else scheme.surfaceContainerHighest,
        contentColor = contentInk,
        interactionSource = interaction,
        modifier = Modifier.keyRing(MaterialTheme.shapes.medium).size(48.dp).indication(interaction, plainRipple(contentInk, shape = MaterialTheme.shapes.medium)).semantics {
            role = Role.Button
            contentDescription = label
            stateDescription = stateText
        },
    ) {
        // One glyph: it still fits the 48 dp target at a 2.0 font scale.
        Box(contentAlignment = Alignment.Center) { Text("\u00B1", style = numStyle(20f)) }
    }
}

/**
 * The live two-digit readout of one offset row. A leaf: it maps the setup
 * clock to the displayed text and recomposes only when the digits change
 * (about once a second), never the rest of the editor.
 */
@Composable
private fun LiveOffsetReadout(timeline: SessionTimeline, offsetMs: Long, clock: Flow<Long>) {
    val flow = remember(timeline, offsetMs, clock) {
        clock.map { timeline.formatOffsetSeconds(it, offsetMs) }.distinctUntilChanged()
    }
    val initial = remember(timeline, offsetMs) { timeline.formatOffsetSeconds(SharedRemoteClock.currentNowUtcMs(), offsetMs) }
    val text by flow.collectAsStateWithLifecycle(initial)
    val label = stringResource(R.string.offset_preview_label)
    Text(
        text,
        style = numStyle(17f),
        color = MaterialTheme.colorScheme.primary,
        modifier = Modifier.semantics { contentDescription = "$label $text" },
    )
}
