package com.allbtimer.overlay

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.BringIntoViewSpec
import androidx.compose.foundation.gestures.LocalBringIntoViewSpec
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.onFocusedBoundsChanged
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import kotlin.math.roundToInt
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.drop

private val PinGap = 8.dp
private val PinBand = 18.dp

/** The web stage's pinFor, in unscrolled content pixels. The slot never follows the strip. */
internal data class PreviewSpan(val top: Int, val bottom: Int)

// The stage is pinned from the moment its top reaches [line], where the pinned picture's own top
// sits, so the page never clips it first. It follows its slot all the way to the footer: nothing
// below it (including a collapsing editor or Nanaho's bottom spacer) owns the pin.
internal fun pinPreview(slot: PreviewSpan?, line: Int): Boolean =
    slot != null && slot.bottom > slot.top && slot.top <= line

private val LocalPin = staticCompositionLocalOf<PreviewPin?> { null }

@OptIn(ExperimentalFoundationApi::class)
private class PreviewPin(
    val scroll: ScrollState,
    wide: Boolean,
    density: Density,
    safe: WindowInsets?,
    ime: WindowInsets,
    private val normal: BringIntoViewSpec,
) : BringIntoViewSpec {
    val height = if (wide) 112.dp else 92.dp
    private val gap = with(density) { PinGap.roundToPx() }
    val reserved = with(density) { gap + height.roundToPx() + PinBand.roundToPx() }
    // Leave at least two large touch rows below the strip, even with the number pad up.
    private val room = with(density) { (96.dp * fontScale.coerceAtLeast(1.5f)).roundToPx() }
    val top by derivedStateOf { safe?.getTop(density) ?: 0 }
    private val bottom by derivedStateOf {
        // imePadding already shrinks the viewport. The guide bars are outside its scroll.
        ((safe?.getBottom(density) ?: 0) - ime.getBottom(density)).coerceAtLeast(0)
    }
    lateinit var content: LayoutCoordinates
    var focused: LayoutCoordinates? = null
    var slot by mutableStateOf<PreviewSpan?>(null)

    fun span(child: LayoutCoordinates): PreviewSpan {
        val y = content.localPositionOf(child, Offset.Zero).y.roundToInt()
        return PreviewSpan(y, y + child.size.height)
    }

    fun pinsAt(y: Int): Boolean =
        y > 0 && scroll.viewportSize - top - bottom >= reserved + room &&
            pinPreview(slot, y + top + gap)

    val pinned by derivedStateOf { pinsAt(scroll.value) }

    // The scroll's normal focus relocation (including Shift+Tab and IME Next) must see
    // the shorter viewport, including when moving back from outside the edited section.
    override fun calculateScrollDistance(offset: Float, size: Float, containerSize: Float): Float {
        val distance = normal.calculateScrollDistance(offset, size, containerSize)
        if (!pinsAt(scroll.value + distance.roundToInt())) return distance
        val pad = top + reserved
        return super.calculateScrollDistance(offset - pad, size, containerSize - pad - bottom)
    }
}

/** One scope per scrolling page. Nested pickers and text fields keep their own scroll policy. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun PreviewScroll(
    scroll: ScrollState,
    wide: Boolean,
    modifier: Modifier,
    padding: Modifier,
    page: String? = null,
    keep: ScrollKeep? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    val density = LocalDensity.current
    val safe = if (page == null) WindowInsets.safeDrawing else null
    val ime = WindowInsets.ime
    val normal = LocalBringIntoViewSpec.current
    val pin = remember(scroll, page, wide, density, safe, ime, normal) {
        PreviewPin(scroll, wide, density, safe, ime, normal)
    }
    // An IME resize can remove the strip or bring it back over a still-focused editor.
    // Only recheck on viewport changes, so dragging the page never fights focus relocation.
    val reveal = remember { BringIntoViewRequester() }
    LaunchedEffect(pin) {
        snapshotFlow { scroll.viewportSize }.drop(1).collectLatest {
            val focused = pin.focused?.takeIf { it.isAttached } ?: return@collectLatest
            val rect = pin.content.localBoundingBoxOf(focused, clipBounds = false)
            if (rect.top >= (pin.slot?.bottom ?: return@collectLatest)) reveal.bringIntoView(rect)
        }
    }
    if (keep != null) {
        keep.inset = { y -> if (pin.pinsAt(y)) pin.reserved else 0 }
        LaunchedEffect(keep) {
            snapshotFlow { keep.placed }.collect {
                val target = keep.take() ?: return@collect
                scroll.scrollTo(target)
            }
        }
    }
    CompositionLocalProvider(LocalBringIntoViewSpec provides pin) {
        Column(
            modifier.verticalScroll(scroll)
                .bringIntoViewRequester(reveal)
                .onFocusedBoundsChanged { pin.focused = it }
                .onPlaced { pin.content = it }
                .then(padding),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            CompositionLocalProvider(LocalPin provides pin, LocalBringIntoViewSpec provides normal) { content() }
        }
    }
}

@Composable
internal fun previewPinned(): Boolean = LocalPin.current?.pinned == true

/** Only the stage moves. Keep the old in-flow height even if an edit changes the HUD's size. */
@Composable
internal fun Modifier.previewSlot(): Modifier {
    val pin = LocalPin.current ?: return this
    val pinned = pin.pinned
    val focus = LocalFocusManager.current
    DisposableEffect(pin) { onDispose { pin.slot = null } }
    // Measure the opaque band out to the card edges. Move in placement so a scroll
    // does not recompose the AndroidView or touch its clock and cue driver.
    val slot = zIndex(if (pinned) 1f else 0f)
        .onGloballyPositioned { pin.slot = pin.span(it) }
        .layout { measurable, constraints ->
            val side = if (pinned) CardInset.roundToPx() else 0
            val stage = measurable.measure(Constraints.fixedWidth(constraints.maxWidth + 2 * side))
            val h = if (pinned) pin.slot?.let { it.bottom - it.top } ?: stage.height else stage.height
            layout(constraints.maxWidth, h) {
                val dy = if (pinned) pin.scroll.value + pin.top - (pin.slot?.top ?: 0) else 0
                stage.place(-side, dy)
            }
        }
    if (!pinned) return slot
    return slot
        .background(LocalSetupColors.current.surf)
        .pointerInput(focus) { detectTapGestures { focus.clearFocus() } }
        .padding(start = CardInset, end = CardInset, top = PinGap, bottom = PinBand)
        .height(pin.height)
}

/**
 * The scroll position across a change of layout (crossing [SetupColumns.MIN_DP], which on a
 * rotation or a window resize also recreates the Activity): the first section that starts in
 * view (or the one the reader is inside) comes back to the same height in the viewport, below
 * the pinned strip when there is one. A raw scroll offset would land elsewhere, since the
 * display card loses or gains its stage and every card rewraps.
 */
internal class ScrollKeep(private val scroll: ScrollState) {
    /** Each section's top in [SectionColumn] (px), set by its placement. */
    private var tops = IntArray(0)
    /** [SectionColumn]'s top in the scroll content (px). */
    var origin = 0
    private var pending: IntArray? = null
    /** Bumped by a placement that may consume [pending]. */
    var placed by mutableIntStateOf(0)
        private set
    var inset: (Int) -> Int = { 0 }
    private var columns: Boolean? = null

    /** (section, its top minus the visible top), or null before the first layout. */
    fun anchor(): IntArray? {
        if (tops.isEmpty()) return null
        val y = scroll.value + inset(scroll.value) - origin
        var i = tops.indexOfFirst { it >= y }
        if (i < 0 || tops[i] >= y + scroll.viewportSize) i = (tops.indexOfLast { it <= y }).coerceAtLeast(0)
        return intArrayOf(i, tops[i] - y)
    }

    /** Called in composition: a switch of [wide] keeps the section in view. */
    fun layout(wide: Boolean) {
        if (columns != null && columns != wide) anchor()?.let { pending = it }
        columns = wide
    }

    fun restore(anchor: IntArray) {
        pending = anchor
    }

    fun place(next: IntArray) {
        val changed = !next.contentEquals(tops)
        tops = next
        if (pending != null && changed) placed++
    }

    /** The scroll offset that puts the pending anchor back, once. */
    fun take(): Int? {
        val a = pending ?: return null
        if (tops.isEmpty()) return null
        pending = null
        val i = a[0].coerceIn(0, tops.lastIndex)
        val y = origin + tops[i] - a[1]
        return (y - inset(y)).coerceAtLeast(0)
    }

    companion object {
        fun saver(scroll: ScrollState) = androidx.compose.runtime.saveable.Saver<ScrollKeep, IntArray>(
            save = { it.anchor() },
            restore = { a -> ScrollKeep(scroll).also { it.restore(a) } },
        )
    }
}

@Composable
internal fun rememberScrollKeep(scroll: ScrollState): ScrollKeep =
    androidx.compose.runtime.saveable.rememberSaveable(scroll, saver = ScrollKeep.saver(scroll)) { ScrollKeep(scroll) }

/**
 * The setup sections, one under the other [gap] apart (a Column), reporting each section's
 * top to [keep].
 */
@Composable
internal fun SectionColumn(keep: ScrollKeep, gap: androidx.compose.ui.unit.Dp, modifier: Modifier, content: @Composable () -> Unit) {
    val pin = LocalPin.current
    val placed = Modifier.onPlaced { keep.origin = pin?.span(it)?.top ?: 0 }
    androidx.compose.ui.layout.Layout(content, modifier.then(placed)) { ms, c ->
        val g = gap.roundToPx()
        val ps = ms.map { it.measure(Constraints(maxWidth = c.maxWidth)) }
        val h = ps.sumOf { it.height } + g * (ps.size - 1).coerceAtLeast(0)
        layout(c.maxWidth, h) {
            var y = 0
            val tops = IntArray(ps.size)
            ps.forEachIndexed { i, p ->
                tops[i] = y
                p.place(0, y)
                y += p.height + g
            }
            keep.place(tops)
        }
    }
}

/**
 * The page's columns: [controls] alone below [SetupColumns.MIN_DP] (its 680 dp, centred by the
 * scroll), else [controls] on the left and [side] to its right, placed at the top of the
 * viewport on every scroll (sticky, moved in placement: a scroll never recomposes the
 * stage). The side never adds to the page's height, and a drag over it scrolls the page.
 * One layout node either way, so a switch keeps the controls' state.
 */
@Composable
internal fun SideColumns(
    columns: SetupColumns?,
    scroll: ScrollState,
    controls: @Composable () -> Unit,
    side: @Composable () -> Unit,
) {
    androidx.compose.ui.layout.Layout(
        content = {
            controls()
            // Never pinned: on the frame the inline slot leaves, the pin still reads it.
            if (columns != null) CompositionLocalProvider(LocalPin provides null, content = side)
        },
    ) { ms, c ->
        if (columns == null) {
            val p = ms[0].measure(c)
            return@Layout layout(p.width, p.height) { p.place(0, 0) }
        }
        val cw = columns.controls.dp.roundToPx()
        val gap = SetupColumns.GAP.dp.roundToPx()
        val sw = columns.side.dp.roundToPx()
        val p = ms[0].measure(Constraints.fixedWidth(cw))
        // The side preview has its own node in wide mode. Offset it by
        // the scroll in placement so the controls alone determine travel.
        val s = ms.getOrNull(1)?.measure(Constraints.fixedWidth(sw))
        layout(cw + gap + sw, p.height) {
            p.place(0, 0)
            s?.place(cw + gap, scroll.value)
        }
    }
}
