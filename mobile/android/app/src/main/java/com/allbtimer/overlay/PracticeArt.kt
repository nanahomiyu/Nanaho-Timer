package com.allbtimer.overlay

import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Path
import androidx.core.graphics.PathParser

/**
 * Colours and unit shapes of the practice scene, the web's values: our own marks and simple
 * paths, no game art. The scene is a night stage in both themes, like the overlay box.
 *
 * Paths are built once on their own box (sigils 48, glyphs and marks 24); the views scale them.
 */
object PracticeArt {
    val READOUT = Color.parseColor("#F5F9FF")

    /**
     * The countdown / Time banner: a deep ink with a pale halo. It sits on the court's
     * bright middle (49 % of the height, clear of the darkening), where READOUT reads under
     * 4.5:1; this ink reads at 7.7:1 or more on every part of the band at any aspect
     * (same on every host).
     */
    val BANNER_INK = Color.parseColor("#211642")
    val BANNER_HALO = Color.parseColor("#B3F5EAFF")

    /** The dark plates of the top row, AUTO and the log, with their hairline and lower edge. */
    val PLATE = alpha("#252B43", 0.80f)
    val PLATE_LINE = alpha("#9BAFD7", 0.20f)
    val PLATE_FOOT = alpha("#AFBEE6", 0.22f)
    val CAPS = Color.parseColor("#EEF3FF")
    val CAPS_GLOW = alpha("#B9CCFF", 0.72f)
    val NAME_LEFT = Color.parseColor("#80C0CD")
    val NAME_RIGHT = Color.parseColor("#FF8FAF")

    /** Dark behind white figures that stand straight on the court. */
    val SHADE = alpha("#040816", 0.80f)
    val SHADE_WIDE = alpha("#040816", 0.55f)
    val CLOCK_RED = Color.parseColor("#F47583")
    val SCORE_YOU = Color.parseColor("#FFFFFF")
    val SCORE_PAR = Color.parseColor("#FFFFFF")
    val GLOW_YOU = Color.parseColor("#2B93B8")
    val GLOW_PAR = Color.parseColor("#E0407F")

    /** The score bar, left to right; the last three of ours and the first three of theirs hang on the seam. */
    val BAR_YOU = colors("#128AC9", "#1193DA", "#11B7E8", "#18EFFA")
    val BAR_PAR = colors("#FF64E7", "#F52FAC", "#E12E70", "#D82D68")
    val SPARK_YOU = Color.parseColor("#B8FBFF")
    val SPARK_PAR = Color.parseColor("#FFC4F0")
    val SEAM = alpha("#24414B", 0.80f)

    val PILL = alpha("#2E3A70", 0.86f)
    val PILL_LINE = alpha("#96AADC", 0.35f)
    val PILL_LEVEL = Color.parseColor("#C3CDF2")

    val RING_GROUND = alpha("#2C354A", 0.84f)
    val RING_TRACK = alpha("#8CA5BE", 0.20f)
    val RING_ARC = Color.parseColor("#0BC2F0")
    val DISC_SHADOW = alpha("#060922", 0.50f)
    val EMBLEM_GROUND = alpha("#283148", 0.86f)
    val EMBLEM_BEZEL = Color.parseColor("#171F30")
    val EMBLEM_LINE = alpha("#B4CDEB", 0.28f)
    val EMBLEM_TICK = Color.parseColor("#8FA3C4")
    val EMBLEM_INK = Color.parseColor("#DBE6F5")
    val EMBLEM_FILL = alpha("#D9EBFF", 0.08f)
    val STREAK_COUNT = Color.parseColor("#FFFFFF")
    val STREAK_IDLE = Color.parseColor("#FFFFFF")
    val STREAK_HAZE = Color.parseColor("#0A1026")
    val STREAK_SHADE = alpha("#060B1E", 0.80f)
    val LEADER = Color.parseColor("#4CD6F6")
    val LEADER_CALL = Color.parseColor("#C4D1D9")

    /** The CALL panel and the HOME box: the game's own dialog. */
    val PANEL = alpha("#26305C", 0.93f)
    val PANEL_EDGE = Color.parseColor("#90B4F3")
    val PANEL_GLOW = alpha("#688CD6", 0.70f)
    val PANEL_LIP = alpha("#58AAAA", 0.80f)
    val PANEL_SHADOW = alpha("#060A1E", 0.45f)
    val HOME_GROUND = alpha("#4C5B82", 0.97f)
    val HOME_GLOW = alpha("#688CD6", 0.75f)
    val HOME_LIP = alpha("#58AAAA", 0.75f)
    val TAB_DARK = Color.parseColor("#7FA4EA")
    val TAB_LIGHT = Color.parseColor("#B4CBF8")
    val CALL_LABEL = Color.parseColor("#FFEA9F")

    /**
     * The card face per element (0 fire, 1 wind, 2 water): `--hi`, `--mid`, `--low`,
     * `--badge-a` (ring too) and `--badge-b` of the web's `ui/src/app/practice/cards.css`.
     */
    val HI = colors("#F7C3B4", "#BFE8D6", "#C3DEF5")
    val MID = colors("#CB6470", "#3F9482", "#5584C4")
    val LOW = colors("#A4566F", "#3B7A86", "#5068A8")
    val BADGE_A = colors("#F36F62", "#50D4A9", "#40ABEA")
    val BADGE_B = colors("#E15B4E", "#40B18E", "#427EC9")

    /** The cooldown over the face, under the rim and the badge. */
    val REST = Color.parseColor("#202120")
    const val REST_ALPHA = 0.85f

    /** Judgement tones: perfect, great, good (shown as "close"), miss, neutral (no call). */
    val TONE = intArrayOf(
        Color.parseColor("#FFD479"),
        Color.parseColor("#9DB9FF"),
        Color.parseColor("#C4B5FD"),
        Color.parseColor("#98A7C4"),
        Color.parseColor("#98A7C4"),
    )
    const val TONE_PERFECT = 0
    const val TONE_GREAT = 1
    const val TONE_GOOD = 2
    const val TONE_MISS = 3
    const val TONE_NEUTRAL = 4
    const val TONE_RESTING = 5

    /**
     * Tones of the centre word and the emblem: perfect, great,
     * close, missed, no call (stray), cards resting.
     */
    val JUDGE_TONE = intArrayOf(
        Color.parseColor("#FFD479"),
        Color.parseColor("#9DB9FF"),
        Color.parseColor("#C4B5FD"),
        Color.parseColor("#BECBE6"),
        Color.parseColor("#BECBE6"),
        Color.parseColor("#BECBE6"),
    )

    /** Burst ring colours per element (fire, wind, water); a miss burst is [JUDGE_TONE] 3. */
    val BURST = colors("#FF786D", "#55F0B2", "#62C8FF")

    const val EARLY = 0xFF92E6FF.toInt()
    const val LATE = 0xFFFFA3C8.toInt()
    val WORD_PLATE = 0xD90C122B.toInt()
    val WORD_SHADOW = 0x4D091227

    /** Distraction bloom hues (core plan hue 0-3). */
    val FX_HUE = intArrayOf(
        Color.argb(153, 157, 185, 255),
        Color.argb(153, 255, 170, 220),
        Color.argb(140, 255, 214, 140),
        Color.argb(153, 200, 160, 255),
    )

    private fun alpha(hex: String, a: Float) = (Color.parseColor(hex) and 0xFFFFFF) or ((a * 255f + 0.5f).toInt() shl 24)
    private fun colors(vararg hex: String) = IntArray(hex.size) { Color.parseColor(hex[it]) }
    private fun path(d: String): Path = PathParser.createPathFromPathData(d)

    /**
     * The web's eight sigils (`Cards.tsx` `sigils`, a 48 box, stroked white 2.3, round caps and
     * joins): compass, star, crystal, sprout, moon, bloom, sunrise, prism. Card kind k shows
     * sigil `k % 8`, as on the web.
     */
    val SIGIL_DATA = arrayOf(
        "M24 3 29 18 43 24 29 30 24 45 19 30 5 24 19 18Z M24 17 31 24 24 31 17 24Z",
        "M24 4 40 32 8 32Z M24 44 8 16 40 16Z",
        "M24 4 39 13 39 31 24 44 9 31 9 13Z M9 13 24 19 39 13 M24 19V44 M9 31 24 25 39 31",
        "M24 43V15 M24 28Q7 24 7 10Q22 11 24 28 M24 33Q41 29 41 15Q26 16 24 33 M20 10 24 5 28 10 24 15Z",
        "M27 5A19 19 0 1 0 43 30Q22 37 27 5Z M36 9 38 15 44 17 38 19 36 25 34 19 28 17 34 15Z",
        "M24 4Q4 24 24 44Q44 24 24 4Z M4 24Q24 4 44 24Q24 44 4 24Z M24 17 31 24 24 31 17 24Z",
        "M5 25Q14 13 23 23T43 20 M7 33Q16 21 25 31T41 29 M14 15A11 11 0 0 1 35 16 M24 3V7 M8 9 11 12 M40 9 37 12",
        "M24 5 42 24 24 43 6 24Z M24 13 35 24 24 35 13 24Z M6 24H42 M24 5V43",
    )

    /** The element badges' glyphs (`Cards.tsx` `badges`, a 24 box, white): flame (fill), wind (stroke 2.6), drop (fill). */
    val BADGE_DATA = arrayOf(
        "M13 1C15 7 21 9 20 15A8 8 0 0 1 4 15Q4 11 8 8Q8 12 11 13Q10 8 13 1Z",
        "M2 8H13A3 3 0 1 0 10 5M2 12H18A3 3 0 1 1 15 15M3 17H10",
        "M12 1C15 7 20 10 20 15A8 8 0 0 1 4 15C4 10 9 6 12 1Z",
    )

    /** The sigil card kind [kind] shows (the web's `sigils[kind % 8]`). */
    fun sigilOf(kind: Int): Int = Math.floorMod(kind, SIGIL_DATA.size)

    val SIGILS: Array<Path> by lazy { Array(SIGIL_DATA.size) { path(SIGIL_DATA[it]) } }
    val GLYPHS: Array<Path> by lazy { Array(BADGE_DATA.size) { path(BADGE_DATA[it]) } }

    /** The bottom row's icons (the web's `Hud.tsx`, even-odd), each stretched from its own box: x, y, w, h. */
    val CHAT_LIST: Path by lazy { icon("M1 3h28v14l-4 4H1zm4 4v1.6h2V7zm4 0v1.6h16V7zm-4 4v1.6h2V11zm4 0v1.6h16V11zm-4 4v1.6h2V15zm4 0v1.6h14V15z", 1f, 3f, 28f, 18f) }
    val CHAT_FACE: Path by lazy { icon("M1 12a11 11 0 1 0 22 0 11 11 0 1 0-22 0m6-3a2 2 0 1 0 4 0 2 2 0 1 0-4 0m6 0a2 2 0 1 0 4 0 2 2 0 1 0-4 0M5.6 14a6.7 6.7 0 0 0 12.8 0Z", 1f, 1f, 22f, 22f) }
    val CHAT_PENCIL: Path by lazy { icon("m2 20 1.4-6.2L14 3.2l5 5L8.4 18.8zm13-18 1-1q1-1 2 0l3 3q1 1 0 2l-1 1zM7 21.6h14V23H7z", 2f, 0f, 20.5f, 23f) }
    val CHAT_BUBBLE: Path by lazy { icon("M3 1h22q2 0 2 2v14q0 2-2 2v4l-5-4H3q-2 0-2-2V3q0-2 2-2zm3 9a1.6 1.6 0 1 0 3.2 0 1.6 1.6 0 1 0-3.2 0m6.4 0a1.6 1.6 0 1 0 3.2 0 1.6 1.6 0 1 0-3.2 0m6.4 0a1.6 1.6 0 1 0 3.2 0 1.6 1.6 0 1 0-3.2 0", 1f, 1f, 26f, 22f) }

    /** [d] on a unit square. */
    private fun icon(d: String, x: Float, y: Float, w: Float, h: Float) = path(d).apply {
        fillType = Path.FillType.EVEN_ODD
        transform(Matrix().apply { setTranslate(-x, -y); postScale(1f / w, 1f / h) })
    }

    /** The emblem's ticks (an 85 box) and crest (a 48 box), the seam's mark (20 x 16) and the swap sign (32). */
    val EMBLEM_TICKS: Path by lazy { path("M12.4 12.4l3.2 3.2M72.6 12.4l-3.2 3.2M12.4 72.6l3.2-3.2M72.6 72.6l-3.2-3.2") }
    val CREST: Path by lazy { path("M24 3l6 12-6 15-6-15zM9 33l5-9-10-9 11 3 6 15zm30 0-5-9 10-9-11 3-6 15z") }
    val CREST_LINES: Path by lazy { path("M24 3v27M18 15l6-2 6 2M4 15l17 18M44 15 27 33M14 37l10 7 10-7") }
    val SEAM_MARK: Path by lazy { path("M2 1.5h16L10 14Z") }
    val SEAM_LINE: Path by lazy { path("M10 14v12") }
    val SWAP: Path by lazy { path("M3 15a13 13 0 0 1 23-7l1 2m2 7A13 13 0 0 1 6 24l-1-2m16-13 6 1 1-6M4 28l1-6 6 1") }

    /** The square before a legion's name (a 16 box): its back, its corners, its front. */
    val NAME_BACK: Path by lazy { path("M7 7h11v11H7z") }
    val NAME_CORNERS: Path by lazy { path("M1 5V1h4M11 1h4v4M15 11v4h-4M5 15H1v-4") }
    val NAME_FRONT: Path by lazy { path("M4.5 4.5h7v7h-7z") }

    /** Judgement marks for the call chips: check, tilde, cross (shapes, so no font needs the glyph). */
    val MARK_CHECK: Path by lazy { path("M5 12.5 10 17.5 19 7") }
    val MARK_CLOSE: Path by lazy { path("M4.5 13.5c2.5-3.5 5-3.5 7.5 0s5 3.5 7.5 0") }
    val MARK_CROSS: Path by lazy { path("M6.5 6.5l11 11M17.5 6.5l-11 11") }
}
