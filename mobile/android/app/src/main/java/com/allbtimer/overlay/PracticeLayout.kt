package com.allbtimer.overlay

import kotlin.math.max
import kotlin.math.min

/** Scene rectangle independent of `android.graphics`. */
internal data class Place(val x: Float, val y: Float, val w: Float, val h: Float) {
    val right: Float get() = x + w
    val bottom: Float get() = y + h
    val cx: Float get() = x + w / 2f
    val cy: Float get() = y + h / 2f

    fun contains(px: Float, py: Float) = px >= x && px < right && py >= y && py < bottom
}

private fun centred(cx: Float, cy: Float, w: Float, h: Float = w) = Place(cx - w / 2f, cy - h / 2f, w, h)

/**
 * [left], [right], [top]: a cutout or a visible system bar. [bottom]: a visible system bar.
 * [indicator]: the system's own swipe zone at the bottom edge, where pictures may lie but nothing
 * that takes a press.
 */
internal data class SceneInsets(
    val left: Float = 0f, val right: Float = 0f, val top: Float = 0f, val bottom: Float = 0f, val indicator: Float = 0f,
)

/** Where everything of the battle scene stands, with its text sizes ([practiceLayout]). */
internal class PracticePlaces(
    /** One unit of the game's 1334 x 750 canvas. */
    val u: Float,
    val menu: Place, val home: Place, val homeTouch: Place, val nameLeft: Place, val nameRight: Place,
    val battleClock: Place, val scoreLeft: Place, val scoreRight: Place, val scoreBar: Place,
    val cards: List<Place>, val badges: List<Place>, val ring: Place, val streak: Place, val emblem: Place,
    val auto: Place, val list: Place, val emote: Place, val pencil: Place, val bubble: Place,
    val chatStrip: Place, val chatText: Place,
    val timingBar: Place, val call: Place, val log: Place, val pill: Place, val subtitle: Place,
    val text: Text,
) {
    class Text(
        val menu: Float, val name: Float, val namePad: Float, val nameSquare: Float, val nameGap: Float,
        val pillTime: Float, val pillLevel: Float, val battleClock: Float, val score: Float, val auto: Float,
        val chat: Float, val ringCount: Float, val ringLabel: Float, val streak: Float, val timing: Float,
        /** Under 48 dp five Chinese letters would touch the ring's arc. */
        val showRingLabel: Boolean,
    )
}

/**
 * The shared battle layout for a [width] x [height] stage
 * (`packages/shared/src/practice/layout.ts`). The HUD stays centred while the court
 * extends to the edges. [dp] is one
 * dp in the unit of the other arguments; bare numbers times it are least sizes. [timer] is where
 * the player's timer rests: only the pill and the subtitle make room for it.
 */
internal fun practiceLayout(width: Float, height: Float, insets: SceneInsets, timer: Place?, dp: Float = 1f): PracticePlaces {
    // A cutout lives in the empty side margin. When it is wider the canvas moves aside, and
    // shrinks only when both sides together have no room.
    val u = min((width - insets.left - insets.right) / 1334f, height / 750f)
    val canvas = 1334f * u
    val l = max(insets.left, min((width - canvas) / 2f, width - insets.right - canvas))
    val r = l + canvas
    val t = insets.top
    val b = height - insets.bottom
    val mid = (l + r) / 2f

    // Top row.
    val topCy = t + max(30f * u, 16f * dp)
    val plateH = max(35f * u, 24f * dp)
    val plateY = topCy - plateH / 2f
    val barW = 640f * u
    val barX = mid - barW / 2f
    val menuW = max(80f * u, 44f * dp)
    val menu = Place(r - 10f * u - menuW, plateY, menuW, plateH)
    val home = Place(l + 10f * u, plateY, menuW, plateH)
    val nameX = max(121f * u, 10f * u + menuW + 4f * dp)
    val nameW = min(190f * u, barX - 8f * u - l - nameX)
    val namePad = max(3f * dp, 10f * u)
    val nameSquare = max(7f * dp, 13f * u)
    val nameGap = max(3f * dp, 8f * u)
    val nameRoom = nameW - namePad - nameSquare - nameGap - max(2f * dp, 4f * u)

    // The hand: the pitch keeps the discs apart, growing to the left.
    val d = max(96f * u, TOUCH * dp)
    val pitch = max(119f * u, d + 3f * dp)
    val lift = max(0f, insets.indicator + 2f * dp - (140f * u - d / 2f) - insets.bottom)
    val handCy = b - 140f * u - lift
    val s = d / 96f
    fun cardX(i: Int) = r - 171f * u - (4 - i) * pitch
    val cards = List(Practice.HAND_SIZE) { centred(cardX(it), handCy, d) }
    val ringD = 92f * u

    // Bottom row.
    val rowCy = b - 49f * u
    val autoW = max(80f * u, 40f * dp)
    val pencil = centred(r - 167.5f * u, rowCy, 25.5f * u)
    val stripX = l + 317f * u
    val chatH = max(18f * u, 12f * dp)
    val chatX = l + 343f * u

    // The app's own parts: the early / late bar just above the hand, CALL above it.
    val hitH = max(26f * u, 20f * dp)
    val hitW = max(400f * u, 262f * dp)
    val timingBar = Place(mid - hitW / 2f, handCy - 58.5f * s - max(8f * u, 4f * dp) - hitH, hitW, hitH)
    val callH = max(142f * u, 80f * dp)
    val call = centred(mid, min(t + 0.49f * (b - t), timingBar.y - 6f * dp - callH / 2f), max(225f * u, 146f * dp), callH)
    val logW = min(300f * u, menu.right - (barX + barW) - 8f * u)
    val log = Place(menu.right - logW, plateY + plateH + 7f * dp, logW, max(28f * u, 20f * dp))

    // The pill stands 4 dp under a timer that rests on its place, while it fits above CALL.
    val pillH = max(32f * u, 22f * dp)
    val pillW = max(176f * u, 112f * dp)
    val hangs = timer != null && timer.x < mid + pillW / 2f && timer.right > mid - pillW / 2f
    val timerEnd = timer?.bottom ?: 0f
    var pillY = t + 86f * u
    if (hangs && timer!!.y < pillY + pillH && timerEnd > pillY - 4f * dp && timerEnd + 4f * dp + pillH <= call.y) {
        pillY = timerEnd + 4f * dp
    }
    // The subtitle is centred in the gap above CALL, or under it when only that one holds a line.
    val pillEnd = pillY + pillH
    val from = if (hangs && timer!!.y < call.y) max(pillEnd, timerEnd) else pillEnd
    val above = call.y - from - 8f * dp
    val below = timingBar.y - call.bottom - 8f * dp
    val over = above >= 27f * dp || above >= below
    val subW = min(560f * u + 80f * dp, 2f * (log.x - 6f * dp - mid))

    return PracticePlaces(
        u = u, menu = menu, home = home,
        // HOME takes the whole corner.
        homeTouch = Place(l, t, max(TOUCH * dp, home.right - l), max(TOUCH * dp, topCy + plateH / 2f - t)),
        nameLeft = Place(l + nameX, plateY, nameW, plateH),
        nameRight = Place(r - nameX - nameW, plateY, nameW, plateH),
        battleClock = centred(mid, t + 32.2f * u, 100f * u, 32f * u),
        scoreLeft = Place(barX, t + 23f * u, 200f * u, 25f * u),
        scoreRight = Place(barX + barW - 200f * u, t + 23f * u, 200f * u, 25f * u),
        scoreBar = Place(barX, t + 56f * u, barW, 18f * u),
        cards = cards,
        badges = List(Practice.HAND_SIZE) { centred(cardX(it) + 38f * s, handCy - 32f * s, 53f * s) },
        ring = centred(min(r - 769f * u, cards[0].x - 4f * dp - ringD / 2f), handCy, ringD),
        streak = centred(r - 47f * u, b - 146f * u - lift, 66f * u),
        emblem = centred(l + 55f * u, b - 148f * u - lift, 85f * u),
        auto = centred(l + 16f * u + autoW / 2f, b - 48.5f * u, autoW, max(35f * u, 18f * dp)),
        list = centred(l + 170f * u, rowCy, 38f * u, 23f * u),
        emote = centred(l + 260.5f * u, rowCy, 29.3f * u),
        pencil = pencil,
        bubble = centred(r - 60f * u, rowCy, 35.7f * u, 27f * u),
        chatStrip = Place(stripX, b - 70f * u, r - 117f * u - stripX, 40f * u),
        chatText = Place(chatX, b - 50.5f * u - chatH / 2f, pencil.x - 12f * u - chatX, chatH),
        timingBar = timingBar, call = call, log = log,
        pill = Place(mid - pillW / 2f, pillY, pillW, pillH),
        subtitle = Place(mid - subW / 2f, (if (over) from else call.bottom) + 4f * dp, subW, max(0f, if (over) above else below)),
        text = PracticePlaces.Text(
            menu = max(23.5f * u, 12f * dp), name = min(max(17f * u, 11f * dp), nameRoom / 6.1f),
            namePad = namePad, nameSquare = nameSquare, nameGap = nameGap,
            pillTime = max(24f * u, 16f * dp), pillLevel = max(16f * u, 11f * dp), battleClock = 31f * u,
            score = max(23.5f * u, 12f * dp), auto = max(23.5f * u, 11f * dp), chat = chatH,
            ringCount = 30f * u, ringLabel = max(13f * u, 7f * dp), streak = max(24f * u, 11f * dp),
            timing = max(16f * u, 11f * dp), showRingLabel = ringD >= 48f * dp,
        ),
    )
}

/** The least side of anything that takes a press, dp. */
private const val TOUCH = 48f

/**
 * The scene's places for the stage as it is now, in px: [practiceLayout] run again only when the
 * size, an inset or the timer's resting place changes. Shared by every view of the stage.
 */
class PracticeLayout(private val density: Float) {
    var w = 0f; private set
    var h = 0f; private set
    internal var at = practiceLayout(1334f, 750f, SceneInsets(), null); private set

    private var cut = SceneInsets()
    private var bars = SceneInsets()
    private var timer: Place? = null
    private var screen: PlacementScreen? = null

    fun dp(v: Float) = v * density

    /** [cutout]: the display cutout. [visible]: the system bars on show and the swipe zone under the scene. */
    internal fun setInsets(cutout: SceneInsets, visible: SceneInsets): Boolean {
        if (cutout == cut && visible == bars) return false
        cut = cutout
        bars = visible
        screen = null
        solve()
        return true
    }

    fun update(width: Float, height: Float) {
        if (w == width && h == height) return
        w = width
        h = height
        screen = null
        solve()
    }

    /** Where the timer rests (never mid-drag); true when the pill or the subtitle must follow. */
    internal fun setTimer(place: Place): Boolean {
        if (place == timer) return false
        timer = place
        val before = at
        solve()
        return at.pill != before.pill || at.subtitle != before.subtitle
    }

    private fun solve() {
        if (w <= 0f || h <= 0f) return
        val insets = SceneInsets(
            max(cut.left, bars.left), max(cut.right, bars.right), max(cut.top, bars.top), max(cut.bottom, bars.bottom), bars.indicator,
        )
        at = practiceLayout(w, h, insets, timer, density)
    }

    /** What words over the scene stay inside. */
    val l: Float get() = max(cut.left, bars.left) + dp(8f)
    val t: Float get() = max(cut.top, bars.top) + dp(8f)
    val r: Float get() = w - max(cut.right, bars.right) - dp(8f)
    val b: Float get() = h - max(cut.bottom, bars.bottom) - dp(8f)

    /** The game canvas inside the stage: HOME stands at its left edge, CALL in its middle. */
    val canvasX: Float get() = at.homeTouch.x
    val canvasW: Float get() = 2f * (at.call.cx - canvasX)

    val u: Float get() = at.u
    /** The scene's hairline and glow unit: never under half a dp. */
    val us: Float get() = max(at.u, dp(0.5f))
    val d: Float get() = at.cards[0].w
    val pitch: Float get() = at.cards[1].x - at.cards[0].x
    val cardCy: Float get() = at.cards[0].cy
    fun cardCx(slot: Float) = at.cards[0].cx + slot * pitch

    /** Which hand slot a touch at ([x], [y]) hits (a little larger than the disc, never into the next one), or -1. */
    fun slotAt(x: Float, y: Float): Int {
        val reach = min(d * 0.6f, pitch / 2f)
        val dy = y - cardCy
        for (s in 0 until Practice.HAND_SIZE) {
            val dx = x - cardCx(s.toFloat())
            if (dx * dx + dy * dy <= reach * reach) return s
        }
        return -1
    }

    /**
     * The stage as the battle overlay's screen: the practice window fills the display
     * (immersive, short-edge cutout mode), so its size and cutout insets are the overlay's
     * [PlacementScreen]. The timer box travels over it ([PracticeTimerBox]), the bars do not
     * count; rotation 1: practice is always landscape.
     */
    fun placementScreen(): PlacementScreen = screen
        ?: PlacementScreen(w.toInt(), h.toInt(), 1, cut.left.toInt(), cut.top.toInt(), cut.right.toInt(), cut.bottom.toInt(), 0).also { screen = it }
}
