package com.allbtimer.overlay

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.indication
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Colorize
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.min
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlin.math.roundToInt

/** `0xAARRGGBB` to the core's opaque `0xRRGGBBFF`. */
fun rgbaOf(argb: Int): Long = ((argb.toLong() and 0xFFFFFFL) shl 8) or 0xFFL

/** What a colour is judged on: the mark it paints (or sits behind) and that pair's two colours. */
@Immutable
internal class ColorSample(
    /** Digits and ground (`0xRRGGBBFF`) once this colour is chosen. */
    val pair: (Long) -> Pair<Long, Long>,
    val mark: @Composable (Color) -> Unit,
) {
    /** The core's contrast of the pair at full opacity, times 100. */
    fun contrastX100(rgba: Long): Int {
        val (digits, ground) = pair(rgba)
        val look = Customization.SurfaceLook(digitRgba = digits, groundRgba = ground)
        return Customization.resolveLook(look, Customization.SURFACE_OVERLAY, Customization.OVERLAY_HOST_LOOK).contrastX100
    }
}

/**
 * Colour swatches: the built-in colour as a labelled pill (a choice of its own), the core
 * presets as dots, then a custom colour. The chosen one carries a check.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun Swatches(
    label: String,
    defaultArgb: Int,
    presets: List<Pair<Long, String>>,
    selected: Long,
    sample: ColorSample,
    onPick: (Long) -> Unit,
    onCustom: (Long, Boolean) -> Unit,
) {
    val scheme = MaterialTheme.colorScheme
    val isPreset = selected == Customization.UNSET || presets.any { it.first == selected }
    // The colour when the picker opened (null = closed): its previews
    // overwrite `selected`, so Cancel puts this one back.
    var pickerFrom by rememberSaveable { mutableStateOf<Long?>(null) }
    FlowRow(
        Modifier.fillMaxWidth().selectableGroup().semantics { contentDescription = label },
        horizontalArrangement = Arrangement.spacedBy(2.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        val byDefault = selected == Customization.UNSET
        SwatchTarget(byDefault, stringResource(R.string.color_default), pill = true, onClick = { onPick(Customization.UNSET) }) {
            Row(
                Modifier.height(36.dp).background(if (byDefault) scheme.primaryContainer else scheme.surfaceContainerHighest, CircleShape).padding(start = 6.dp, end = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Dot(Color(defaultArgb), 24.dp, byDefault)
                Spacer(Modifier.width(8.dp))
                Text(stringResource(R.string.color_default), style = MaterialTheme.typography.labelMedium, color = scheme.onSurface)
            }
        }
        presets.forEach { (rgba, name) ->
            SwatchTarget(selected == rgba, name, onClick = { onPick(rgba) }) { Dot(Color(LiveLook.argb(rgba)), 36.dp, selected == rgba) }
        }
        SwatchTarget(!isPreset, stringResource(R.string.color_custom), onClick = { pickerFrom = selected }) {
            val fill = if (isPreset) scheme.surfaceContainerLow else Color(LiveLook.argb(selected))
            Box(Modifier.size(36.dp), contentAlignment = Alignment.Center) {
                Canvas(Modifier.fillMaxSize()) {
                    val ring = 4.dp.toPx()
                    drawCircle(fill)
                    drawCircle(Brush.sweepGradient(SPECTRUM), radius = (size.minDimension - ring) / 2, style = Stroke(ring))
                }
                Icon(if (isPreset) Icons.Filled.Colorize else Icons.Filled.Check, null, Modifier.size(16.dp), tint = if (isPreset) scheme.onSurface else inkOn(fill))
            }
        }
    }
    pickerFrom?.let { from ->
        // The picker belongs to this editor. Leaving its sheet or wizard step disposes the
        // window without a dismiss request: undo only the transient preview in that case,
        // never a colour accepted with Done.
        DisposableEffect(from) {
            onDispose { if (pickerFrom != null) onCustom(from, false) }
        }
        CoversPage()
        ColorPicker(
            title = label,
            initialArgb = if (from == Customization.UNSET) defaultArgb else LiveLook.argb(from),
            sample = sample,
            onPreview = { onCustom(rgbaOf(it), false) },
            onDone = { pickerFrom = null; onCustom(rgbaOf(it), true) },
            onCancel = { pickerFrom = null; onCustom(from, false) },
        )
    }
}

/** The full 360 degrees, red to red. */
private val SPECTRUM = listOf(Color.Red, Color.Yellow, Color.Green, Color.Cyan, Color.Blue, Color.Magenta, Color.Red)

private fun inkOn(fill: Color) = if (fill.luminance() > 0.36f) Color(0xFF0B0E15) else Color.White

@Composable
private fun Dot(fill: Color, size: Dp, on: Boolean) {
    Box(
        Modifier.size(size).background(fill, CircleShape).border(1.dp, MaterialTheme.colorScheme.outlineVariant, CircleShape),
        contentAlignment = Alignment.Center,
    ) { if (on) Icon(Icons.Filled.Check, null, Modifier.size(size / 2), tint = inkOn(fill)) }
}

@Composable
private fun SwatchTarget(on: Boolean, name: String, pill: Boolean = false, onClick: () -> Unit, content: @Composable () -> Unit) {
    val interaction = remember { MutableInteractionSource() }
    val focused by interaction.collectIsFocusedAsState()
    Box(
        Modifier
            .heightIn(min = 48.dp)
            .widthIn(min = 48.dp)
            .selectable(on, interactionSource = interaction, indication = null, role = Role.RadioButton, onClick = onClick)
            .semantics { contentDescription = name }
            .padding(horizontal = if (pill) 2.dp else 0.dp),
        contentAlignment = Alignment.Center,
    ) {
        Box(Modifier.keyRing(CircleShape, focused = focused).clip(CircleShape).indication(interaction, plainRipple())) { content() }
    }
}

// ------------------------------------------------------------------ picker

/**
 * The picked colour. Hue, saturation and value are kept beside the exact colour: a grey has no
 * hue and black no saturation, so deriving them back would throw the thumbs to a corner, and a
 * typed code must come back digit for digit.
 */
@Stable
internal class PickedColor(argb: Int, hue: Float, saturation: Float, value: Float) {
    var argb by mutableIntStateOf(argb)
        private set
    var hue by mutableFloatStateOf(hue)
        private set
    var saturation by mutableFloatStateOf(saturation)
        private set
    var value by mutableFloatStateOf(value)
        private set

    val hex: String get() = "%06X".format(java.util.Locale.ROOT, argb and 0xFFFFFF)

    fun pick(hue: Float = this.hue, saturation: Float = this.saturation, value: Float = this.value) {
        this.hue = hue.coerceIn(0f, 360f)
        this.saturation = saturation.coerceIn(0f, 1f)
        this.value = value.coerceIn(0f, 1f)
        argb = android.graphics.Color.HSVToColor(floatArrayOf(this.hue % 360f, this.saturation, this.value))
    }

    fun copy() = PickedColor(argb, hue, saturation, value)

    /** Back to [other], its hue and saturation included (a grey keeps the ones it was picked with). */
    fun restore(other: PickedColor) {
        hue = other.hue
        saturation = other.saturation
        value = other.value
        argb = other.argb
    }

    /** A typed code: true when it is a whole one. */
    fun type(code: String): Boolean {
        val rgb = code.takeIf { it.length == 6 }?.toIntOrNull(16) ?: return false
        if (rgb == argb and 0xFFFFFF) return true
        argb = 0xFF000000.toInt() or rgb
        val hsv = FloatArray(3).also { android.graphics.Color.colorToHSV(argb, it) }
        if (hsv[1] > 0f && hsv[2] > 0f) hue = hsv[0]
        if (hsv[2] > 0f) saturation = hsv[1]
        value = hsv[2]
        return true
    }

    companion object {
        fun of(argb: Int): PickedColor {
            val hsv = FloatArray(3).also { android.graphics.Color.colorToHSV(argb, it) }
            return PickedColor(argb or 0xFF000000.toInt(), hsv[0], hsv[1], hsv[2])
        }

        val Saver = listSaver<PickedColor, Any>(
            save = { listOf(it.argb, it.hue, it.saturation, it.value) },
            restore = { PickedColor(it[0] as Int, it[1] as Float, it[2] as Float, it[3] as Float) },
        )
    }
}

/**
 * The custom colour: a saturation by brightness field of the current hue, the hue spectrum, and
 * the exact code, all three moving together, with the colour on the surface it is for. Every
 * move previews; Done stores it, Cancel puts the previous colour back. One column in portrait,
 * the field beside the rest where height is short; the two actions never scroll away.
 */
@Composable
private fun ColorPicker(
    title: String,
    initialArgb: Int,
    sample: ColorSample,
    onPreview: (Int) -> Unit,
    onDone: (Int) -> Unit,
    onCancel: () -> Unit,
) {
    val color = rememberSaveable(saver = PickedColor.Saver) { PickedColor.of(initialArgb) }
    val preview by rememberUpdatedState(onPreview)
    LaunchedEffect(color.argb) { preview(color.argb) }
    Dialog(onDismissRequest = onCancel, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        WindowBars()
        // The window's own size, not the room the keyboard leaves: moving the code field to
        // another column while it is typed in would drop its focus.
        val window = LocalConfiguration.current
        val w = window.screenWidthDp.dp
        val h = window.screenHeightDp.dp
        val beside = (h < 460.dp || w > h) && w >= 480.dp
        val margin = if (beside) 12.dp else 16.dp
        Surface(
            shape = MaterialTheme.shapes.extraLarge,
            color = MaterialTheme.colorScheme.surfaceContainerLow,
            modifier = Modifier
                .watchKeys()
                .widthIn(max = min(w - margin * 2, if (beside) 640.dp else 400.dp))
                .then(if (beside) Modifier.height(min(h - margin * 2, 400.dp)) else Modifier.heightIn(max = h - margin * 2))
                .semantics { paneTitle = title }
                .testTag(COLOR_PICKER_TAG),
        ) {
            val focus = LocalFocusManager.current
            val zones = remember { EditZones() }
            androidx.compose.runtime.CompositionLocalProvider(LocalEditZones provides zones) {
                val frame = Modifier.endEditingOnTapOutside(zones, focus)
                if (beside) {
                    Row(frame.padding(16.dp), horizontalArrangement = Arrangement.spacedBy(20.dp)) {
                        ShadeField(color, Modifier.weight(1f).fillMaxHeight())
                        Column(Modifier.weight(1.15f).fillMaxHeight()) {
                            Column(
                                Modifier.weight(1f).verticalScroll(rememberScrollState()),
                                verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterVertically),
                            ) {
                                CodeRow(color, 48.dp)
                                HueBar(color)
                                SampleRow(color, sample)
                            }
                            Actions(onCancel) { onDone(color.argb) }
                        }
                    }
                } else {
                    Column(frame.padding(start = 20.dp, end = 20.dp, top = 20.dp, bottom = 12.dp)) {
                        CardTitle(title, Modifier.padding(start = 2.dp))
                        Column(
                            Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState()).padding(top = 14.dp),
                        ) {
                            ShadeField(color, Modifier.fillMaxWidth().height(if (h < 620.dp) 160.dp else 208.dp))
                            Spacer(Modifier.height(10.dp))
                            HueBar(color)
                            Spacer(Modifier.height(10.dp))
                            CodeRow(color, 56.dp)
                            Spacer(Modifier.height(12.dp))
                            SampleRow(color, sample)
                        }
                        Spacer(Modifier.height(12.dp))
                        Actions(onCancel) { onDone(color.argb) }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Actions(onCancel: () -> Unit, onDone: () -> Unit) {
    FlowRow(
        Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        ActionButton(onCancel, ButtonKind.TEXT, minHeight = 48.dp) {
            Text(stringResource(R.string.practice_cancel), maxLines = 1, softWrap = false)
        }
        ActionButton(onDone, ButtonKind.PRIMARY, minHeight = 48.dp) {
            Text(stringResource(R.string.practice_done), maxLines = 1, softWrap = false)
        }
    }
}

/** The large live swatch and the editable code. */
@Composable
private fun CodeRow(color: PickedColor, height: Dp) {
    val scheme = MaterialTheme.colorScheme
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(
            Modifier.size(height).background(Color(color.argb), MaterialTheme.shapes.medium)
                .border(1.dp, scheme.outlineVariant, MaterialTheme.shapes.medium).testTag(COLOR_SWATCH_TAG),
        )
        val focus = LocalFocusManager.current
        val interaction = remember { MutableInteractionSource() }
        // Only what is being typed lives here; otherwise the field shows the picked colour.
        var draft by remember { mutableStateOf<String?>(null) }
        val text = draft ?: color.hex
        var field by remember { mutableStateOf(TextFieldValue(text)) }
        val value = if (field.text == text) field else TextFieldValue(text, TextRange(text.length))
        var focused by remember { mutableStateOf(false) }
        val edit = remember { FieldEdit<PickedColor>() }
        edit.Follow(
            save = { draft = null },
            restore = {
                draft = null
                color.restore(it)
            },
        )
        // The code is whole when the field opens: typing replaces it.
        LaunchedEffect(focused) { if (focused) field = TextFieldValue(text, TextRange(0, text.length)) }
        BasicTextField(
            value = value,
            onValueChange = { typed ->
                field = typed.cleaned { raw ->
                    raw.filter { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }.uppercase(java.util.Locale.ROOT).take(6)
                }
                if (field.text != text) {
                    edit.begin(color.copy())
                    draft = field.text
                    color.type(field.text)
                }
            },
            singleLine = true,
            textStyle = numStyle(17f).copy(color = scheme.onSurface),
            cursorBrush = SolidColor(scheme.primary),
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.Characters, autoCorrectEnabled = false,
                keyboardType = KeyboardType.Ascii, imeAction = ImeAction.Done,
            ),
            keyboardActions = KeyboardActions(onDone = { focus.clearFocus() }),
            interactionSource = interaction,
            modifier = Modifier.weight(1f).widthIn(max = 200.dp).editZone()
                .fieldKeys(onEnter = { focus.clearFocus() }, onEscape = {
                    edit.restore()
                    focus.clearFocus()
                })
                .onFocusChanged {
                    focused = it.isFocused
                    if (!focused) edit.save()
                }
                .semantics { contentDescription = "HEX" }
                .testTag(COLOR_CODE_TAG),
            decorationBox = { inner ->
                CompactField(
                    text, interaction, inner, minHeight = height, side = 14.dp,
                    prefix = { Text("#", style = numStyle(17f), color = scheme.onSurfaceVariant) },
                )
            },
        )
    }
}

/** The colour doing its job, beside the contrast it gives. */
@Composable
private fun SampleRow(color: PickedColor, sample: ColorSample) {
    val rgba = rgbaOf(color.argb)
    val (mark, ground) = sample.pair(rgba)
    val x100 = remember(rgba) { sample.contrastX100(rgba) }
    val low = x100 < Customization.CONTRAST_LOW_X100
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(
            Modifier.heightIn(min = 36.dp).widthIn(min = 72.dp)
                .background(Color(LiveLook.argb(ground)), MaterialTheme.shapes.medium)
                .border(1.dp, MaterialTheme.colorScheme.outlineVariant, MaterialTheme.shapes.medium)
                .padding(horizontal = 10.dp, vertical = 5.dp),
            contentAlignment = Alignment.Center,
        ) { sample.mark(Color(LiveLook.argb(mark))) }
        val value = stringResource(R.string.contrast_value, "%.1f".format(java.util.Locale.ROOT, x100 / 100f))
        Text(
            if (low) "$value · ${stringResource(R.string.contrast_low)}" else value,
            style = MaterialTheme.typography.labelMedium,
            color = if (low) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

/**
 * A drag that starts anywhere on the control moves its thumb there, never scrolls the page, and ends
 * the typing of a code. One that ends without a lift puts [color] back as it was.
 */
@Composable
private fun Modifier.dragTo(color: PickedColor, onDrag: (Boolean) -> Unit, onMove: Density.(Offset, IntSize) -> Unit): Modifier {
    val focus = LocalFocusManager.current
    // The colour before the drag under way.
    val before = remember { arrayOfNulls<PickedColor>(1) }
    fun drop() {
        before[0]?.let(color::restore)
        before[0] = null
    }
    OnInterrupted(::drop)
    return pointerInput(Unit) {
        awaitEachGesture {
            val down = awaitFirstDown()
            down.consume()
            focus.clearFocus()
            onDrag(true)
            before[0] = color.copy()
            fun move(at: Offset) {
                if (before[0] != null && size.width > 0 && size.height > 0) onMove(at, size)
            }
            move(down.position)
            try {
                if (dragToLift(down.id, ::move)) before[0] = null
            } finally {
                drop()
                onDrag(false)
            }
        }
    }
}

private fun Modifier.keySteps(onStep: (dx: Int, dy: Int) -> Unit): Modifier = onKeyEvent { e ->
    val n = if (e.isShiftPressed) 10 else 1
    val (dx, dy) = when (e.key) {
        Key.DirectionLeft -> -n to 0
        Key.DirectionRight -> n to 0
        Key.DirectionUp -> 0 to n
        Key.DirectionDown -> 0 to -n
        else -> return@onKeyEvent false
    }
    if (e.type == KeyEventType.KeyDown) onStep(dx, dy)
    true
}

/** One adjustable value for TalkBack. A two-way field is two of them, one over the other. */
private fun Modifier.adjustable(label: String, value: Float, max: Float, text: String, onSet: (Float) -> Unit): Modifier = semantics {
    contentDescription = label
    stateDescription = text
    progressBarRangeInfo = ProgressBarRangeInfo(value, 0f..max)
    setProgress { onSet(it.coerceIn(0f, max)); true }
}

/** The ring that carries the live colour, centred on ([x], [y]) shares of its parent; it grows under the finger. */
@Composable
private fun PickerThumb(fill: () -> Color, held: Boolean, inset: Dp, x: () -> Float, y: () -> Float) {
    val motion = LocalSetupMotion.current
    val scale by animateFloatAsState(if (held) 1.22f else 1f, motion.spec(SetupMotion.MICRO_MS, SetupMotion.EaseOut), label = "thumb")
    Box(
        Modifier
            .layout { measurable, constraints ->
                val p = measurable.measure(Constraints())
                val side = inset.toPx()
                layout(p.width, p.height) {
                    val cx = side + x() * (constraints.maxWidth - 2 * side)
                    p.place((cx - p.width / 2f).roundToInt(), (y() * constraints.maxHeight - p.height / 2f).roundToInt())
                }
            }
            .ownsEdgeDrag()
            .graphicsLayer { scaleX = scale; scaleY = scale }
            .size(28.dp)
            .shadow(5.dp, CircleShape)
            .drawWithCache {
                onDrawBehind {
                    drawCircle(Color.White)
                    drawCircle(fill(), radius = size.minDimension / 2 - 3.5.dp.toPx())
                    // Keeps the ring readable where the field itself is white.
                    drawCircle(Color.Black.copy(alpha = 0.22f), radius = size.minDimension / 2 - 0.5.dp.toPx(), style = Stroke(1.dp.toPx()))
                }
            },
    )
}

/** Saturation across, brightness up, in the current hue. */
@Composable
private fun ShadeField(color: PickedColor, modifier: Modifier) {
    var held by remember { mutableStateOf(false) }
    val interaction = remember { MutableInteractionSource() }
    val shape = MaterialTheme.shapes.large
    val saturation = stringResource(R.string.color_saturation)
    val brightness = stringResource(R.string.color_brightness)
    Box(
        modifier
            .keyRing(shape)
            .testTag(COLOR_FIELD_TAG)
            .dragTo(color, { held = it }) { at, size -> color.pick(saturation = at.x / size.width, value = 1f - at.y / size.height) }
            .keySteps { dx, dy -> color.pick(saturation = color.saturation + dx / 100f, value = color.value + dy / 100f) }
            .focusable(interactionSource = interaction),
    ) {
        Box(
            Modifier.fillMaxSize().clip(shape).drawWithCache {
                val across = Brush.horizontalGradient(listOf(Color.White, Color.hsv(color.hue % 360f, 1f, 1f)))
                val down = Brush.verticalGradient(listOf(Color.Transparent, Color.Black))
                onDrawBehind {
                    drawRect(across)
                    drawRect(down)
                }
            },
        )
        Column(Modifier.fillMaxSize()) {
            Box(
                Modifier.weight(1f).fillMaxWidth().adjustable(brightness, color.value, 1f, "${(color.value * 100).roundToInt()}%") {
                    color.pick(value = it)
                },
            )
            Box(
                Modifier.weight(1f).fillMaxWidth().adjustable(saturation, color.saturation, 1f, "${(color.saturation * 100).roundToInt()}%") {
                    color.pick(saturation = it)
                },
            )
        }
        PickerThumb({ Color(color.argb) }, held, 0.dp, { color.saturation }, { 1f - color.value })
    }
}

/** The whole spectrum as one pill, its thumb the pure hue. */
@Composable
private fun HueBar(color: PickedColor) {
    var held by remember { mutableStateOf(false) }
    val interaction = remember { MutableInteractionSource() }
    val focused by interaction.collectIsFocusedAsState()
    // Red sits under the thumb at both ends, inside the pill's round caps.
    val inset = 8.dp
    Box(
        Modifier.fillMaxWidth().height(48.dp)
            .testTag(COLOR_HUE_TAG)
            .dragTo(color, { held = it }) { at, size ->
                val side = inset.toPx()
                val span = size.width - 2 * side
                if (span > 0f) color.pick(hue = (at.x - side) / span * 360f)
            }
            .keySteps { dx, dy -> color.pick(hue = color.hue + dx + dy) }
            .focusable(interactionSource = interaction)
            .adjustable(stringResource(R.string.color_hue), color.hue, 360f, "${color.hue.roundToInt()}°") { color.pick(hue = it) },
    ) {
        Box(
            Modifier.align(Alignment.CenterStart).fillMaxWidth()
                .keyRing(CircleShape, focused = focused)
                .height(16.dp).clip(CircleShape)
                .drawWithCache {
                    val side = inset.toPx()
                    val spectrum = Brush.horizontalGradient(SPECTRUM, startX = side, endX = size.width - side)
                    onDrawBehind { drawRect(spectrum) }
                },
        )
        PickerThumb({ Color.hsv(color.hue % 360f, 1f, 1f) }, held, inset, { color.hue / 360f }, { 0.5f })
    }
}

const val COLOR_PICKER_TAG = "color-picker"
const val COLOR_FIELD_TAG = "color-field"
const val COLOR_HUE_TAG = "color-hue"
const val COLOR_CODE_TAG = "color-code"
const val COLOR_SWATCH_TAG = "color-swatch"
