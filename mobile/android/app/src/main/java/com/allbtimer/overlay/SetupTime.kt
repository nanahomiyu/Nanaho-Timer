package com.allbtimer.overlay

import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isAltPressed
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.key.utf16CodePoint
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.isCtrlPressed
import androidx.compose.ui.input.pointer.isMetaPressed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.ClipboardManager
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.error
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

internal fun twoDigits(n: Int): String = if (n in 0..9) "0$n" else n.toString()

/** A single digit stays pending only if a second could complete it. Invalid pairs restart. */
internal fun timeDigits(hour: Boolean, pending: String, digit: Int): String {
    val pair = (pending + digit).toInt()
    val range = if (hour) 1..12 else 0..59
    if (pending.isNotEmpty() && pair in range) return twoDigits(pair)
    return if (digit * 10 <= range.last) digit.toString() else twoDigits(digit)
}

@Composable
internal fun BattleTimeInput(state: SetupState) {
    val hours = remember { FocusRequester() }
    val minutes = remember { FocusRequester() }
    val periodLabel = stringResource(R.string.picker_meridiem)
    val minWidth = with(LocalDensity.current) { maxOf(132.dp, 28.sp.toDp() * 4.5f) }
    // BasicTextField delivers a single pasted digit exactly like a typed key.
    // Let its paste action through only for whole times, without reading ahead.
    // Hour and minute pending digits live here, so one insertion can type ahead into minutes.
    val pending = remember { mutableStateListOf("", "") }
    // One edit for the pair, open only while a digit waits for its second.
    val edit = remember { FieldEdit<Unit>() }
    edit.Follow(
        save = {
            for (slot in 0..1) if (pending[slot].isNotEmpty()) {
                val typed = pending[slot].toInt()
                pending[slot] = ""
                // A lone 0 is no hour.
                if (slot == 1) state.setBattle(minute = twoDigits(typed)) else if (typed > 0) state.setBattle(hour = twoDigits(typed))
            }
        },
        restore = {
            pending[0] = ""
            pending[1] = ""
        },
    )
    val clipboard = LocalClipboardManager.current
    val timeClipboard = remember(clipboard) {
        object : ClipboardManager by clipboard {
            override fun getText() = clipboard.getText()?.takeIf { ':' in it.text }
        }
    }
    Box(Modifier.widthIn(max = 352.dp).revealEditor()) {
        AdaptiveRow {
            CompositionLocalProvider(LocalClipboardManager provides timeClipboard) {
                Row(Modifier.widthIn(min = minWidth), verticalAlignment = Alignment.CenterVertically) {
                    TimePart(state, true, hours, minutes, pending, edit, Modifier.weight(1f))
                    Text(
                        ":", style = numStyle(28f), color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 6.dp).clearAndSetSemantics {},
                    )
                    TimePart(state, false, minutes, hours, pending, edit, Modifier.weight(1f))
                }
            }
            Segmented(
                listOf("AM" to "AM", "PM" to "PM"), state.meridiem,
                { state.setBattle(meridiem = it) },
                Modifier.semantics { contentDescription = periodLabel },
                minHeight = 60.dp,
            )
        }
    }
}

@Composable
private fun TimePart(
    state: SetupState,
    hour: Boolean,
    focus: FocusRequester,
    other: FocusRequester,
    pendings: MutableList<String>,
    edit: FieldEdit<Unit>,
    modifier: Modifier,
) {
    val own = if (hour) 0 else 1
    fun saved() = if (hour) state.hour else state.minute
    fun settled() = pendings[own].toIntOrNull()?.takeUnless { hour && it == 0 } ?: saved().toInt()
    fun apply(n: Int) {
        pendings[own] = ""
        if (hour) state.setBattle(hour = twoDigits(n)) else state.setBattle(minute = twoDigits(n))
    }
    DigitField(
        label = stringResource(if (hour) R.string.picker_hour else R.string.picker_minute),
        text = pendings[own].ifEmpty { saved() },
        modifier = modifier.focusRequester(focus),
        next = if (hour) other else null,
        edit = edit,
        onEdit = { _, inserted ->
            when {
                inserted.isEmpty() -> pendings[own] = ""
                inserted.all(Char::isDigit) -> {
                    // A keyboard can deliver several digits in one insertion (Apple's
                    // BattleTimeField does the same): a completed hour types ahead into minutes.
                    var slot = own
                    for (ch in inserted) {
                        val result = timeDigits(slot == 0, pendings[slot], ch.digitToInt())
                        if (result.length == 1) {
                            edit.begin(Unit)
                            pendings[slot] = result
                            continue
                        }
                        pendings[slot] = ""
                        if (slot == 0) {
                            state.setBattle(hour = result)
                            other.requestFocus()
                            slot = 1
                        } else state.setBattle(minute = result)
                    }
                }
                else -> SessionTimeline.parseBattleInput(inserted)?.let { (h, m, period) ->
                    pendings[own] = ""
                    state.setBattle(h, m, period)
                }
            }
        },
        onStep = { delta ->
            val min = if (hour) 1 else 0
            val span = if (hour) 12 else 60
            apply(min + Math.floorMod(settled() - min + delta, span))
        },
        onKey = { key ->
            when {
                key == Key.A || key == Key.P -> state.setBattle(meridiem = if (key == Key.A) "AM" else "PM")
                key == (if (hour) Key.DirectionRight else Key.DirectionLeft) -> other.requestFocus()
                key == Key.Backspace || key == Key.Delete -> pendings[own] = ""
                else -> return@DigitField false
            }
            true
        },
    )
}

/** Only what the IME inserted, even with the caret inside a two-digit value. */
private fun TextFieldValue.insertion(after: String): String {
    val before = text.take(selection.min)
    val tail = text.drop(selection.max)
    return if (after.length >= before.length + tail.length && after.startsWith(before) && after.endsWith(tail)) {
        after.substring(before.length, after.length - tail.length)
    } else if (after.length < text.length) "" else after
}

/** Number-pad segment. Provisional IME text stays local until the composition ends. */
@Composable
internal fun DigitField(
    label: String,
    text: String,
    modifier: Modifier,
    next: FocusRequester?,
    edit: FieldEdit<*>,
    onEdit: (text: String, inserted: String) -> Unit,
    onStep: (Int) -> Unit,
    onKey: (Key) -> Boolean,
    centiseconds: Boolean = false,
    invalid: String? = null,
) {
    val scheme = MaterialTheme.colorScheme
    val interaction = remember { MutableInteractionSource() }
    val focus = LocalFocusManager.current
    var focused by remember { mutableStateOf(false) }
    var selection by remember(text) { mutableStateOf(TextRange(text.length)) }
    var composing by remember { mutableStateOf<TextFieldValue?>(null) }
    val value = TextFieldValue(text, selection)
    val step by rememberUpdatedState(onStep)
    val leave = { if (next != null) next.requestFocus() else focus.clearFocus() }
    // Moving to minutes within onValueChange ends the hour input session. Compose
    // synchronously sends that same edit again when it finishes the session.
    var handlingEdit = false
    val style = numStyle(if (centiseconds) 18f else 28f)
    LaunchedEffect(focused) {
        if (focused) selection = TextRange(0, text.length)
    }
    BasicTextField(
        value = composing ?: value,
        onValueChange = { typed ->
            composing = typed.takeIf { it.composition != null }
            if (typed.composition == null) {
                if (typed.text == text) selection = typed.selection
                else if (!handlingEdit) {
                    handlingEdit = true
                    val inserted = value.insertion(typed.text)
                    onEdit(typed.text, inserted)
                    handlingEdit = false
                }
            }
        },
        modifier = modifier.editZone().editsText()
            .onFocusChanged {
                if (focused && !it.isFocused) {
                    composing = null
                    edit.save()
                }
                focused = it.isFocused
            }
            .then(
                if (!focused || centiseconds || composing != null) Modifier else Modifier.pointerInput(Unit) {
                    awaitPointerEventScope {
                        while (true) {
                            val event = awaitPointerEvent()
                            if (event.type != PointerEventType.Scroll) continue
                            if (event.keyboardModifiers.isCtrlPressed || event.keyboardModifiers.isMetaPressed) continue
                            val change = event.changes.first()
                            val dy = change.scrollDelta.y
                            if (dy != 0f) {
                                step(if (dy < 0) 1 else -1)
                                change.consume()
                            }
                        }
                    }
                },
            )
            .onPreviewKeyEvent { e ->
                if (e.type != KeyEventType.KeyDown || composing != null || e.isCtrlPressed || e.isMetaPressed || e.isAltPressed) {
                    return@onPreviewKeyEvent false
                }
                // Hardware key repeats can arrive in the same frame, before a new text
                // value and selection have reached the IME.
                val ch = e.utf16CodePoint.toChar()
                if (!centiseconds && ch.isDigit()) {
                    onEdit("", ch.toString())
                    return@onPreviewKeyEvent true
                }
                when (e.key) {
                    Key.DirectionUp -> onStep(1)
                    Key.DirectionDown -> onStep(-1)
                    Key.Enter, Key.NumPadEnter -> {
                        edit.save()
                        leave()
                    }
                    Key.Escape -> {
                        edit.restore()
                        focus.clearFocus()
                    }
                    else -> return@onPreviewKeyEvent onKey(e.key)
                }
                true
            }
            .semantics {
                contentDescription = label
                if (invalid != null) error(invalid)
            },
        textStyle = style.copy(color = scheme.onSurface, textAlign = TextAlign.Center),
        singleLine = true,
        interactionSource = interaction,
        cursorBrush = SolidColor(if (invalid != null) scheme.error else scheme.primary),
        keyboardOptions = KeyboardOptions(
            keyboardType = KeyboardType.Number,
            imeAction = if (next == null) ImeAction.Done else ImeAction.Next,
        ),
        keyboardActions = KeyboardActions(onNext = { leave() }, onDone = { leave() }),
        decorationBox = { inner ->
            CompactField(
                text, interaction, { Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) { inner() } },
                isError = invalid != null,
                side = if (centiseconds) 12.dp else 4.dp,
                minHeight = if (centiseconds) 48.dp else 60.dp,
                shape = if (centiseconds) MaterialTheme.shapes.medium else MaterialTheme.shapes.large,
                prefix = if (!centiseconds) null else {
                    { Text(":", style = style, color = scheme.onSurfaceVariant, modifier = Modifier.clearAndSetSemantics {}) }
                },
            )
        },
    )
}
