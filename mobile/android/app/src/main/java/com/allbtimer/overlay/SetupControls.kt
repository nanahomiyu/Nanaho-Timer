package com.allbtimer.overlay

import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.exclude
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.ui.platform.LocalView
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.indication
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.selection.selectable
import androidx.compose.runtime.key as keyed
import androidx.compose.foundation.systemGestureExclusion
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.toRect
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionOnScreen
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.InteractionSource
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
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
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.InlineTextContent
import androidx.compose.foundation.text.appendInlineContent
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.SheetState
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.focus.FocusManager
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusTarget
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isAltPressed
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.layout.IntrinsicMeasurable
import androidx.compose.ui.layout.IntrinsicMeasureScope
import androidx.compose.ui.layout.LayoutModifier
import androidx.compose.ui.layout.Measurable
import androidx.compose.ui.layout.MeasureScope
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.text.Placeholder
import androidx.compose.ui.text.PlaceholderVerticalAlign
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.offset
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import kotlinx.coroutines.launch

/*
 * Controls of the setup screen on Material 3: one card, one list row, one switch, one connected
 * segmented group, one slider, one compact text field and one editor sheet, so every section
 * reads alike. The ones battle practice shares take every colour from the Material scheme.
 * Motion comes from [LocalSetupMotion] (snaps when the system turns animations off).
 */

val CardShape = RoundedCornerShape(20.dp)
internal val CardInset = 16.dp

@Composable
fun SetupCard(
    modifier: Modifier = Modifier,
    contentPadding: PaddingValues = PaddingValues(CardInset),
    hasPreview: Boolean = false,
    shape: Shape = CardShape,
    content: @Composable ColumnScope.() -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    if (!hasPreview) {
        Card(
            modifier.fillMaxWidth(), shape = shape,
            colors = CardDefaults.cardColors(containerColor = colors.surfaceContainerLow, contentColor = colors.onSurface),
        ) { Column(Modifier.fillMaxWidth().padding(contentPadding), content = content) }
        return
    }
    // The pinned stage leaves this card's bounds, so the card never clips. One branch for both
    // states: a pin must not recreate the preview's view.
    Column(
        modifier.zIndex(if (previewPinned()) 1f else 0f).fillMaxWidth()
            .background(colors.surfaceContainerLow, shape).padding(contentPadding),
    ) {
        CompositionLocalProvider(LocalContentColor provides colors.onSurface) { content() }
    }
}

@Composable
fun CardTitle(text: String, modifier: Modifier = Modifier) {
    Text(
        text,
        style = MaterialTheme.typography.titleMedium,
        color = MaterialTheme.colorScheme.onSurface,
        modifier = modifier.semantics { heading() },
    )
}

@Composable
fun RowLabel(text: String, modifier: Modifier = Modifier) {
    Text(text, style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.onSurface, modifier = modifier)
}

@Composable
fun Hint(text: String, modifier: Modifier = Modifier, color: Color = MaterialTheme.colorScheme.onSurfaceVariant) {
    Text(text, style = MaterialTheme.typography.bodySmall, color = color, modifier = modifier)
}

/**
 * "[from] -> [to]" in one wrapping line, the arrow a drawn icon: the UI's Latin face has no
 * arrow glyph. Read aloud (and in the semantics text) as "from - to".
 */
@Composable
internal fun ArrowText(from: String, to: String, style: TextStyle, color: Color) {
    Text(
        buildAnnotatedString {
            // No break between the arrow and its two ends.
            append(from + NBSP)
            appendInlineContent("arrow", "-")
            append(NBSP + to)
        },
        style = style,
        color = color,
        inlineContent = mapOf(
            "arrow" to InlineTextContent(Placeholder(1.em, 1.em, PlaceholderVerticalAlign.TextCenter)) {
                Icon(Icons.AutoMirrored.Filled.ArrowForward, null, Modifier.fillMaxSize(), tint = color)
            },
        ),
    )
}

private const val NBSP = "\u00A0"

@Composable
fun FieldLabel(text: String, modifier: Modifier = Modifier) {
    Text(text, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = modifier)
}

/** A hairline between the rows of a card. */
@Composable
fun RowDivider() {
    HorizontalDivider(Modifier.padding(vertical = 4.dp))
}

/** A round control whose corners tighten to 16 dp under the finger. */
@Composable
internal fun pressShape(interaction: InteractionSource, corner: Dp = Dp.Infinity): Shape {
    val motion = LocalSetupMotion.current
    val pressed by interaction.collectIsPressedAsState()
    val press by animateFloatAsState(if (pressed && !motion.reduced) 1f else 0f, motion.press(), label = "press")
    return PressShape(press, corner)
}

private data class PressShape(val press: Float, val corner: Dp) : Shape {
    override fun createOutline(size: Size, layoutDirection: LayoutDirection, density: Density): Outline {
        val round = with(density) { corner.toPx() }.coerceAtMost(size.minDimension / 2)
        val tight = with(density) { 16.dp.toPx() }.coerceAtMost(round)
        return Outline.Rounded(RoundRect(size.toRect(), CornerRadius((round + (tight - round) * press).coerceIn(0f, round))))
    }
}

/** Let a row reach past its column by [side] on both ends (into the card's inset). */
private fun Modifier.bleed(side: Dp): Modifier = layout { measurable, constraints ->
    val px = side.roundToPx()
    val child = measurable.measure(constraints.offset(horizontal = 2 * px))
    layout(child.width - 2 * px, child.height) { child.place(-px, 0) }
}

private val RowShape = RoundedCornerShape(12.dp)

/** One control as wide as its row: the highlight reaches 8 dp past the text into the card's
 * inset, so the labels and trailing controls still align with non-interactive rows. */
internal fun Modifier.rowHighlight(gesture: Modifier): Modifier =
    bleed(8.dp).keyRing(RowShape, inside = true).clip(RowShape).then(gesture).padding(horizontal = 8.dp)

/** A list row inside a card, 56 dp at least. [gesture] makes the whole row one control. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun SetupListItem(
    headline: @Composable () -> Unit,
    gesture: Modifier,
    modifier: Modifier = Modifier,
    supporting: String? = null,
    arrowTo: String? = null,
    leading: (@Composable () -> Unit)? = null,
    trailing: (@Composable () -> Unit)? = null,
) {
    val scheme = MaterialTheme.colorScheme
    CompositionLocalProvider(LocalPlainRippleColor provides scheme.primary) {
        Row(
            modifier.fillMaxWidth().rowHighlight(gesture).heightIn(min = 56.dp).padding(vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            leading?.invoke()
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                headline()
                when {
                    supporting == null -> Unit
                    arrowTo == null -> Hint(supporting)
                    else -> ArrowText(supporting, arrowTo, MaterialTheme.typography.bodySmall, scheme.onSurfaceVariant)
                }
            }
            if (trailing != null) CompositionLocalProvider(LocalContentColor provides scheme.onSurfaceVariant, content = trailing)
        }
    }
}

/** The tonal disc behind a row's leading icon. */
@Composable
internal fun RowIcon(on: Boolean = true, content: @Composable () -> Unit) {
    val colors = MaterialTheme.colorScheme
    Surface(
        shape = CircleShape,
        color = if (on) colors.primaryContainer else colors.surfaceContainerHighest,
        contentColor = if (on) colors.onPrimaryContainer else colors.onSurfaceVariant,
    ) { Box(Modifier.size(40.dp), contentAlignment = Alignment.Center) { content() } }
}

/** One button and announcement for the label and its current value ([arrowTo]: an arrow and its target end it). */
@Composable
internal fun SummaryRow(
    label: String,
    summary: String,
    icon: ImageVector,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    actionHint: String? = null,
    arrowTo: String? = null,
) {
    SetupListItem(
        headline = { RowLabel(label) },
        gesture = Modifier.clickable(role = Role.Button, onClick = onClick, onClickLabel = actionHint),
        modifier = modifier,
        supporting = summary,
        arrowTo = arrowTo,
        leading = { RowIcon { Icon(icon, null, Modifier.size(22.dp)) } },
        trailing = { Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null) },
    )
}

/**
 * What covers the setup page: every dialog, sheet and menu over it counts itself here with
 * [CoversPage] so components can pause or stay quiet while the page is covered.
 */
class PageCover {
    private var windows by mutableIntStateOf(0)
    val open: Boolean get() = windows > 0

    /** Where an editor's sheet hides the page (screen px; null: none is open). */
    internal var solid by mutableStateOf<Rect?>(null)

    /** Nothing of [area] (screen px) can be seen. */
    fun hides(area: Rect): Boolean = solid?.let { area.left >= it.left && area.top >= it.top && area.right <= it.right && area.bottom <= it.bottom } == true

    /** Told in the frame a window opens or closes, before the next composition. */
    var onChange: () -> Unit = {}

    internal fun count(n: Int) {
        windows += n
        onChange()
    }
}

internal val LocalPageCover = staticCompositionLocalOf { PageCover() }

/** Stands beside a dialog, sheet or menu while it is open. */
@Composable
internal fun CoversPage() {
    val cover = LocalPageCover.current
    DisposableEffect(cover) {
        cover.count(1)
        onDispose { cover.count(-1) }
    }
}

/** Reports IME visibility in this window to [OverlayEditHostBus] so stage mode yields to Gboard. */
@Composable
internal fun TrackImeForOverlay() {
    val imeOpen = WindowInsets.ime.getBottom(LocalDensity.current) > 0
    DisposableEffect(imeOpen) {
        if (imeOpen) OverlayEditHostBus.imeEnter()
        onDispose { if (imeOpen) OverlayEditHostBus.imeLeave() }
    }
}

/**
 * A sheet has its own window, focus manager and edit coordinates. Keep the preview out
 * of the scroll, giving its space back to the fields on short screens with the IME up.
 * [canClose] vetoes every way out (Done, a swipe, the scrim, Back) while an edit is invalid;
 * it points at the problem itself and may be asked more than once per gesture.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun SetupEditorSheet(
    title: @Composable () -> Unit,
    onClose: () -> Unit,
    canClose: () -> Boolean = { true },
    preview: (@Composable () -> Unit)? = null,
    editor: @Composable () -> Unit,
) {
    val allowed by rememberUpdatedState(canClose)
    val density = LocalDensity.current
    val minPullPx = with(density) { 140.dp.toPx() }
    val guard = remember { SheetDismissGuard() }
    val sheetRef = remember { arrayOfNulls<SheetState>(1) }
    val currentOffset: () -> Float? = { sheetRef[0]?.let { s -> runCatching { s.requireOffset() }.getOrNull() } }
    val sheet = rememberModalBottomSheetState(
        skipPartiallyExpanded = true,
        confirmValueChange = { target ->
            if (target != SheetValue.Hidden) true
            else guard.allowDragDismiss(currentOffset(), minPullPx) && allowed()
        },
    )
    sheetRef[0] = sheet
    val scope = rememberCoroutineScope()
    val sheetFocus = remember { arrayOfNulls<FocusManager>(1) }
    CoversPage()
    val cover = LocalPageCover.current
    DisposableEffect(cover) { onDispose { cover.solid = null } }
    val window = LocalView.current.rootView
    ModalBottomSheet(
        onDismissRequest = {
            // Back slides the sheet away before it asks: bring a vetoed one back up.
            if (allowed()) {
                sheetFocus[0]?.clearFocus()
                onClose()
            } else scope.launch { sheet.show() }
        },
        sheetState = sheet,
        dragHandle = {
            Box(
                Modifier.fillMaxWidth()
                    .trackSheetZone(guard, SheetDismissGuard.Zone.HEADER, currentOffset)
                    .testTag("setup-sheet-handle"),
                contentAlignment = Alignment.Center,
            ) {
                BottomSheetDefaults.DragHandle()
            }
        },
        contentWindowInsets = {
            // Only as far as a cutout reaches into the sheet: a wide screen's margin beside it counts.
            val beside = ((window.width - with(LocalDensity.current) { BottomSheetDefaults.SheetMaxWidth.roundToPx() }) / 2).coerceAtLeast(0)
            WindowInsets.navigationBars.union(
                WindowInsets.displayCutout.only(WindowInsetsSides.Horizontal).exclude(WindowInsets(left = beside, right = beside)),
            )
        },
        scrimColor = LocalSetupColors.current.scrim,
    ) {
        WindowBars()
        TrackImeForOverlay()
        val focus = LocalFocusManager.current
        SideEffect { sheetFocus[0] = focus }
        val zones = remember { EditZones() }
        CompositionLocalProvider(LocalEditZones provides zones) {
            BoxWithConstraints(
                Modifier.fillMaxWidth().onGloballyPositioned {
                    // From below its handle and rounded corners, to the end of the screen.
                    val at = it.positionOnScreen()
                    cover.solid = Rect(at.x, at.y, at.x + it.size.width, Float.POSITIVE_INFINITY)
                    guard.sheetHeightPx = it.size.height.toFloat() + with(density) { 48.dp.toPx() }
                }.imePadding().testTag("setup-sheet").watchKeys().focusTarget()
                    .endEditingOnTapOutside(zones, focus)
                    .blockSheetScrollDismiss()
                    .trackSheetZone(guard, SheetDismissGuard.Zone.BODY, currentOffset),
            ) {
                val tight = maxHeight < 330.dp
                val scroll = rememberScrollState()
                val bodyDrag = Modifier.sheetDrag(scroll)
                Column {
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = CardInset)
                            .trackSheetZone(guard, SheetDismissGuard.Zone.HEADER, currentOffset)
                            .testTag("setup-sheet-header"),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box(Modifier.weight(1f)) { title() }
                        Spacer(Modifier.width(8.dp))
                        ActionButton(
                            kind = ButtonKind.DONE, minHeight = 48.dp,
                            onClick = {
                                if (allowed()) {
                                    guard.zone = SheetDismissGuard.Zone.NONE
                                    focus.clearFocus()
                                    scope.launch {
                                        try {
                                            sheet.hide()
                                        } finally {
                                            if (!sheet.isVisible) onClose()
                                        }
                                    }
                                }
                            },
                        ) { Text(stringResource(R.string.practice_done)) }
                    }
                    // A drag can also begin beside the controls, in the spacer or on the preview.
                    Column(Modifier.fillMaxWidth().weight(1f, fill = false).then(bodyDrag).padding(horizontal = CardInset)) {
                        Spacer(Modifier.height(if (tight) 4.dp else 12.dp))
                        if (preview != null && !tight) preview()
                        Column(
                            Modifier.fillMaxWidth().weight(1f, fill = false)
                                .verticalScroll(scroll).then(bodyDrag)
                                .padding(top = if (preview == null || tight) 0.dp else 16.dp, bottom = 24.dp),
                        ) { editor() }
                    }
                }
            }
        }
    }
}

/**
 * Collapsible section: a list row (title, summary, optional value on the right, a turning
 * chevron) over content that expands and collapses. TalkBack hears the expanded state.
 */
@Composable
fun Disclosure(
    open: Boolean,
    onToggle: () -> Unit,
    title: @Composable () -> Unit,
    modifier: Modifier = Modifier,
    summary: String? = null,
    right: (@Composable () -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    val motion = LocalSetupMotion.current
    val turn by animateFloatAsState(if (open) 180f else 0f, motion.spec(SetupMotion.STATE_MS, SetupMotion.EaseOut), label = "chev")
    val expanded = stringResource(R.string.a11y_expanded)
    val collapsed = stringResource(R.string.a11y_collapsed)
    Column(modifier.fillMaxWidth()) {
        SetupListItem(
            headline = title,
            gesture = Modifier.clickable(role = Role.Button, onClick = onToggle)
                .semantics { stateDescription = if (open) expanded else collapsed },
            supporting = summary,
            trailing = {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    right?.invoke()
                    Icon(Icons.Filled.ExpandMore, contentDescription = null, modifier = Modifier.rotate(turn))
                }
            },
        )
        Expand(open) {
            Spacer(Modifier.height(8.dp))
            content()
        }
    }
}

/** Content that expands and collapses in place (300 ms decelerating open, 220 ms close). */
@Composable
fun Expand(open: Boolean, content: @Composable ColumnScope.() -> Unit) {
    val motion = LocalSetupMotion.current
    AnimatedVisibility(
        visible = open,
        enter = expandVertically(motion.spec(SetupMotion.EXPAND_MS, SetupMotion.EaseExpand), expandFrom = Alignment.Top) +
            fadeIn(motion.spec(200, SetupMotion.EaseOut)),
        exit = shrinkVertically(motion.spec(SetupMotion.COLLAPSE_MS, SetupMotion.EaseCollapse), shrinkTowards = Alignment.Top) +
            fadeOut(motion.spec(SetupMotion.MICRO_MS)),
    ) {
        Column(Modifier.fillMaxWidth(), content = content)
    }
}

@Composable
fun SetupSwitch(checked: Boolean, enabled: Boolean = true) {
    Switch(
        checked = checked,
        onCheckedChange = null,
        enabled = enabled,
        thumbContent = if (checked) {
            { Icon(Icons.Filled.Check, null, Modifier.size(SwitchDefaults.IconSize)) }
        } else null,
    )
}

/** Label + hint + switch, one toggleable row (TalkBack reads all three; the label toggles too). */
@Composable
fun SwitchRow(
    label: String,
    checked: Boolean,
    onChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
    hint: String? = null,
    enabled: Boolean = true,
    leading: (@Composable () -> Unit)? = null,
    titleStyle: @Composable (String) -> Unit = { RowLabel(it) },
) {
    SetupListItem(
        headline = { titleStyle(label) },
        gesture = Modifier.toggleable(value = checked, enabled = enabled, role = Role.Switch, onValueChange = onChange),
        modifier = modifier,
        supporting = hint,
        leading = leading,
        trailing = { SetupSwitch(checked, enabled) },
    )
}

/** One tab stop, following the checked option. Touch changes never steal keyboard focus. */
@Composable
internal fun radioKeys(index: Int, count: Int, pick: (Int) -> Unit): (Int) -> Modifier {
    val active = remember { FocusRequester() }
    var moving by remember { mutableStateOf(false) }
    LaunchedEffect(index) {
        if (moving) {
            moving = false
            active.requestFocus()
        }
    }
    return { i ->
        if (i != index) Modifier.focusProperties { canFocus = false }
        else Modifier.focusRequester(active).onPreviewKeyEvent { e ->
            if (e.type != KeyEventType.KeyDown || e.isCtrlPressed || e.isAltPressed || e.isMetaPressed) {
                return@onPreviewKeyEvent false
            }
            val next = when (e.key) {
                Key.DirectionRight, Key.DirectionDown -> (i + 1) % count
                Key.DirectionLeft, Key.DirectionUp -> (i + count - 1) % count
                Key.MoveHome -> 0
                Key.MoveEnd -> count - 1
                else -> return@onPreviewKeyEvent false
            }
            if (i != next) {
                moving = true
                pick(next)
            }
            true
        }
    }
}

/** Label sizes a segment may use, largest first: a tight row shrinks before it stacks. */
private val SEGMENT_SIZES = listOf(14.5f, 13.5f, 12.5f, 11.5f, 11f)
private val SLAB_INSET = 4.dp
private val SEGMENT_SIDE = SLAB_INSET + 3.dp

/** The row's natural width for parents that ask before measuring: its labels at full size,
 * whatever size the last layout chose. */
private data class SegmentIntrinsics(val px: Int) : LayoutModifier {
    override fun MeasureScope.measure(measurable: Measurable, constraints: Constraints) =
        measurable.measure(constraints).let { p -> layout(p.width, p.height) { p.place(0, 0) } }
    override fun IntrinsicMeasureScope.minIntrinsicWidth(measurable: IntrinsicMeasurable, height: Int) = px
    override fun IntrinsicMeasureScope.maxIntrinsicWidth(measurable: IntrinsicMeasurable, height: Int) = px
}

/**
 * The track of a single choice: equal [Segment]s in a round well, the chosen one ([index], -1 for
 * none) on a slab that slides to it. The slab moves in the draw phase only.
 */
@Composable
internal fun SegmentTrack(
    index: Int,
    modifier: Modifier = Modifier,
    stacked: Boolean = false,
    enabled: Boolean = true,
    minHeight: Dp = 48.dp,
    segments: @Composable () -> Unit,
) {
    val scheme = MaterialTheme.colorScheme
    val fade = if (enabled) 1f else DISABLED
    // A choice made from none has nowhere to slide from.
    val at = keyed(index < 0) { animateFloatAsState(index.toFloat(), LocalSetupMotion.current.slab(), label = "slab") }
    var count by remember { mutableIntStateOf(1) }
    Layout(
        segments,
        modifier.selectableGroup().drawBehind {
            val radius = CornerRadius(minOf(size.minDimension / 2, 24.dp.toPx()))
            drawRoundRect(scheme.surfaceContainerHighest.copy(alpha = fade), cornerRadius = radius)
            if (index < 0) return@drawBehind
            val inset = SLAB_INSET.toPx()
            val cell = if (stacked) Size(size.width, size.height / count) else Size(size.width / count, size.height)
            val slot = if (layoutDirection == LayoutDirection.Rtl && !stacked) count - 1 - at.value else at.value
            val slab = Size(cell.width - 2 * inset, cell.height - 2 * inset)
            drawRoundRect(
                scheme.primary.copy(alpha = fade),
                if (stacked) Offset(inset, slot * cell.height + inset) else Offset(slot * cell.width + inset, inset),
                slab, CornerRadius(minOf(slab.minDimension / 2, 20.dp.toPx())),
            )
        },
    ) { cells, constraints ->
        count = cells.size
        val natural = cells.maxOf { it.maxIntrinsicWidth(Constraints.Infinity) } * if (stacked) 1 else cells.size
        val w = if (constraints.hasBoundedWidth) constraints.maxWidth else natural
        fun edge(i: Int) = if (stacked) 0 else w * i / cells.size
        val h = maxOf(minHeight.roundToPx(), cells.maxOf { it.minIntrinsicHeight(if (stacked) w else w / cells.size) })
        val placed = cells.mapIndexed { i, cell -> cell.measure(Constraints.fixed(if (stacked) w else edge(i + 1) - edge(i), h)) }
        layout(w, if (stacked) h * cells.size else h) {
            placed.forEachIndexed { i, p -> p.placeRelative(edge(i), if (stacked) i * h else 0) }
        }
    }
}

/** One option of a [SegmentTrack]: the whole cell is the target. */
@Composable
internal fun Segment(on: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier, enabled: Boolean = true, content: @Composable () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    val interaction = remember { MutableInteractionSource() }
    val ink = stateColor(if (on) scheme.onPrimary else scheme.onSurfaceVariant, LocalSetupMotion.current.colour(), "segment")
    Box(
        modifier.keyRing(CircleShape, inside = true)
            .selectable(on, interaction, null, enabled, Role.RadioButton, onClick)
            .padding(SLAB_INSET).clip(CircleShape).indication(interaction, plainRipple()),
        contentAlignment = Alignment.Center,
    ) {
        CompositionLocalProvider(LocalContentColor provides if (enabled) ink else ink.copy(alpha = DISABLED), content = content)
    }
}

/**
 * A single choice of two to five options, always one tap: a full-width [SegmentTrack]. A radio group for TalkBack and the
 * keyboard. A label that cannot fit its share even at the smallest size stacks the options one
 * per line instead of breaking a word.
 */
@Composable
fun <T> Segmented(
    options: List<Pair<T, String>>,
    selected: T,
    onSelect: (T) -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    icons: List<ImageVector>? = null,
    availableWidthPx: Int? = null,
    /** What TalkBack reads instead of a short label ("30 fps" for "30"). */
    spoken: ((T) -> String)? = null,
    /** Each label's own face (the languages, by their endonyms). */
    faces: List<FontFamily>? = null,
    minHeight: Dp = 48.dp,
) {
    val index = options.indexOfFirst { it.first == selected }
    val keys = radioKeys(index.coerceAtLeast(0), options.size) { if (enabled) onSelect(options[it].first) }
    val label = MaterialTheme.typography.labelLarge
    val measurer = rememberTextMeasurer()
    val density = LocalDensity.current
    // Other callers need intrinsics, so keep BoxWithConstraints out of the shared control.
    var measuredWidthPx by remember { mutableIntStateOf(0) }
    val widthPx = availableWidthPx ?: measuredWidthPx
    val sized = if (availableWidthPx == null) modifier.onSizeChanged { measuredWidthPx = it.width } else modifier
    val widths = remember(options.map { it.second }, label, density, icons, faces) {
        val icon = if (icons == null) 0 else with(density) { 24.dp.roundToPx() }
        SEGMENT_SIZES.associateWith { size ->
            icon + options.indices.maxOf { i ->
                val style = label.copy(fontSize = size.sp, fontFamily = faces?.get(i) ?: label.fontFamily)
                measurer.measure(options[i].second, style, softWrap = false).size.width
            }
        }
    }
    val side = with(density) { SEGMENT_SIDE.roundToPx() }
    val room = if (widthPx <= 0) Int.MAX_VALUE else widthPx / options.size - 2 * side
    val fitting = SEGMENT_SIZES.firstOrNull { widths.getValue(it) <= room }
    val stacked = fitting == null
    val style = label.copy(fontSize = (fitting ?: SEGMENT_SIZES.first()).sp)
    val intrinsic = SegmentIntrinsics(options.size * (widths.getValue(SEGMENT_SIZES.first()) + 4 * side))

    @Composable
    fun Content(i: Int, text: String) {
        Row(
            // The label may use Material's side padding; [room] already keeps it off the edges.
            Modifier.wrapContentWidth(unbounded = true),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            if (icons != null) Icon(icons[i], null, Modifier.size(18.dp))
            val said = spoken?.invoke(options[i].first)
            Text(
                text, style = if (faces == null) style else style.copy(fontFamily = faces[i]),
                softWrap = false, maxLines = 1,
                modifier = if (said == null) Modifier else Modifier.semantics { contentDescription = said },
            )
        }
    }

    SegmentTrack(index, sized.then(intrinsic).fillMaxWidth(), stacked, enabled, minHeight) {
        options.forEachIndexed { i, (value, text) ->
            Segment(i == index, { onSelect(value) }, keys(i), enabled) { Content(i, text) }
        }
    }
}

/**
 * On a drag handle: a finger that starts on it (48 dp wide) keeps its drag, where the system would take it
 * for Back near a side of the screen. Only what is seen of the handle, so the rest of the edge is Back's;
 * the system grants 200 dp of each edge, counted from the bottom.
 */
@Composable
internal fun Modifier.ownsEdgeDrag(): Modifier {
    val grip = with(LocalDensity.current) { 48.dp.toPx() }
    return systemGestureExclusion { handle ->
        val more = maxOf(0f, grip - handle.size.width) / 2
        if (handle.boundsInRoot().isEmpty) Rect.Zero else Rect(-more, 0f, handle.size.width + more, handle.size.height.toFloat())
    }
}

/**
 * Material's slider without tick dots: a fine step would draw a solid dotted line.
 * [onValueChangeFinished] stores the value: a lift, a tap, a key or an accessibility step.
 * [keyStep]: one arrow key's step ([SliderEdit.key]; Material 1.3.1 answers no key).
 * [onCancel] puts the stored one back everywhere it shows: every other end of a drag ([SliderEdit]).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SetupSlider(
    value: Float,
    onValueChange: (Float) -> Unit,
    valueRange: ClosedFloatingPointRange<Float>,
    label: String,
    modifier: Modifier = Modifier,
    steps: Int = 0,
    enabled: Boolean = true,
    onValueChangeFinished: () -> Unit = {},
    onCancel: () -> Unit = {},
    valueText: String? = null,
    keyStep: Float = 1f,
) {
    val interaction = remember { MutableInteractionSource() }
    val focused by interaction.collectIsFocusedAsState()
    val edit = rememberSliderEdit(onValueChange, onValueChangeFinished, onCancel)
    val direction = LocalLayoutDirection.current
    Slider(
        value = value,
        interactionSource = interaction,
        thumb = {
            SliderDefaults.Thumb(interaction, Modifier.ownsEdgeDrag().keyRing(CircleShape, focused = focused), enabled = enabled)
        },
        onValueChange = edit::change,
        modifier = modifier.then(edit.watch(direction)).onKeyEvent { edit.key(it, valueRange, keyStep, direction) }.semantics {
            contentDescription = label
            if (valueText != null) stateDescription = valueText
        },
        enabled = enabled,
        valueRange = valueRange,
        steps = steps,
        onValueChangeFinished = edit::finish,
        track = {
            edit.slider = it
            SliderDefaults.Track(sliderState = it, enabled = enabled, drawTick = { _, _ -> })
        },
    )
}

/** What a button is for: the main action, a quiet one, closing an editor, stopping, words alone. */
enum class ButtonKind { PRIMARY, SECONDARY, DONE, STOP, TEXT }

internal const val DISABLED = 0.42f

/** Every button with words: round (to [corner] at most), 52 dp for a page's main action, growing with the font scale. */
@Composable
fun ActionButton(
    onClick: () -> Unit,
    kind: ButtonKind,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    minHeight: Dp = 52.dp,
    padding: PaddingValues = PaddingValues(horizontal = 20.dp, vertical = 8.dp),
    corner: Dp = Dp.Infinity,
    content: @Composable RowScope.() -> Unit,
) {
    val c = LocalSetupColors.current
    val interaction = remember { MutableInteractionSource() }
    val shape = pressShape(interaction, corner)
    val ground = when (kind) {
        ButtonKind.PRIMARY -> c.primary
        ButtonKind.SECONDARY -> c.well
        ButtonKind.DONE -> c.pick
        ButtonKind.STOP -> c.seal
        ButtonKind.TEXT -> Color.Transparent
    }
    val ink = when (kind) {
        ButtonKind.PRIMARY -> c.onPrimary
        ButtonKind.STOP -> c.onSeal
        ButtonKind.TEXT -> c.accent
        else -> c.ink
    }
    Button(
        onClick, modifier.keyRing(shape).heightIn(min = minHeight).indication(interaction, plainRipple(ink, shape = shape)), enabled, shape,
        ButtonDefaults.buttonColors(ground, ink, ground.copy(alpha = ground.alpha * DISABLED), ink.copy(alpha = DISABLED)),
        elevation = null, contentPadding = padding, interactionSource = interaction, content = content,
    )
}

@Composable
fun ButtonIcon(icon: ImageVector) {
    Icon(icon, contentDescription = null, modifier = Modifier.size(ButtonDefaults.IconSize))
    Spacer(Modifier.width(ButtonDefaults.IconSpacing))
}

/**
 * The outlined field around a [androidx.compose.foundation.text.BasicTextField], without
 * Material's 280 dp minimum width and 56 dp height: offsets, coordinates, times and hex codes
 * sit in cells a phone can hold several of.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun CompactField(
    value: String,
    interaction: InteractionSource,
    inner: @Composable () -> Unit,
    isError: Boolean = false,
    side: Dp = 12.dp,
    minHeight: Dp = 48.dp,
    shape: Shape = MaterialTheme.shapes.medium,
    prefix: (@Composable () -> Unit)? = null,
    placeholder: (@Composable () -> Unit)? = null,
) {
    val scheme = MaterialTheme.colorScheme
    val colors = OutlinedTextFieldDefaults.colors(
        focusedContainerColor = scheme.surfaceContainerLowest,
        unfocusedContainerColor = scheme.surfaceContainerHigh,
        errorContainerColor = scheme.surfaceContainerLowest,
        unfocusedBorderColor = scheme.outlineVariant,
    )
    Box(Modifier.heightIn(min = minHeight), propagateMinConstraints = true) {
        OutlinedTextFieldDefaults.DecorationBox(
            value = value,
            innerTextField = inner,
            enabled = true,
            singleLine = true,
            visualTransformation = VisualTransformation.None,
            interactionSource = interaction,
            isError = isError,
            prefix = prefix,
            placeholder = placeholder,
            colors = colors,
            contentPadding = PaddingValues(horizontal = side, vertical = 6.dp),
            container = {
                OutlinedTextFieldDefaults.Container(
                    enabled = true, isError = isError, interactionSource = interaction, colors = colors, shape = shape,
                    focusedBorderThickness = 1.5.dp, unfocusedBorderThickness = if (isError) 1.5.dp else 1.dp,
                )
            },
        )
    }
}

/** A small label chip used for state (sync chip, value badges). */
@Composable
fun Chip(text: String, bg: Color, fg: Color, modifier: Modifier = Modifier, dot: Boolean = true, textStyle: TextStyle? = null) {
    Row(
        modifier
            .heightIn(min = 30.dp)
            .background(bg, CircleShape)
            .padding(start = 12.dp, end = 14.dp, top = 4.dp, bottom = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (dot) {
            Box(Modifier.size(8.dp).background(fg, CircleShape))
            Spacer(Modifier.width(8.dp))
        }
        Text(text, style = textStyle ?: MaterialTheme.typography.labelSmall.copy(letterSpacing = 0.2.sp), color = fg)
    }
}
