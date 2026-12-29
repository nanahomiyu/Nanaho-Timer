package com.allbtimer.overlay.wizard

import android.icu.text.BreakIterator
import android.icu.util.ULocale

/*
 * Phrase-aware line breaks for Japanese and Chinese (the guide's own lines):
 * the desktop ui/src/lib/phrases.ts, rule for rule. Android breaks CJK text
 * between any two characters, so a narrow bubble can split a word; [phrases]
 * cuts a line with the platform's word segmenter (ICU BreakIterator) and glues
 * back what must not start a line (punctuation; in Japanese the hiragana run
 * after a word, kanji or katakana the dictionary split from their compound; in
 * Chinese the function characters, runs of single characters, a numeral or 不
 * with what follows; a short quote stays whole; a number keeps its unit
 * (「22 ms」, 「4 秒」), in Japanese also the particle after it (「56 になったら」),
 * and a spaced second mark its colon (「:90」)). [phrased]
 * then puts U+2060 WORD JOINER between the characters inside each phrase and
 * makes the space after a digit inside one a no-break space ([bound]), so the
 * line breaker breaks only between phrases. The catalogues stay plain text.
 */

const val WORD_JOINER = '⁠'

private val CJK = Regex("[぀-ヿ㐀-鿿豈-﫿]")
private val KANJI = Regex("[㐀-鿿豈-﫿々]")
private val KATAKANA = Regex("[゠-ヿ]")
private val KANA_TAIL = Regex("^[ぁ-ゟー]+$")
private val JA_PARTICLE_END = Regex("[がをにはでともへやかねよの]")
private val ZH_TAIL = Regex("^[的了吧嗎吗呢喔哦啊呀嘛囉啰啦得地著着過过們们窗率度時时後后前內内外間间裡里]$")
private val ZH_HEAD = Regex("^[一二兩两三四五六七八九十幾几每不全最]$")
private val PUNCT = Regex("[\\p{P}\\p{Zs}♪]+")
private val OPENING = Regex("[「『（(“‘【〈《]$")
private val CLOSING = Regex("[」』）)”’】〉》]")
/** A number at the end of a phrase (an optional space after it)... */
private val NUMBER_END = Regex("[0-9][ \u00A0]?$")
/** ...keeps the unit that follows (ms, s, min, %, 秒, 分, 点, 毫秒, 分鐘 ...). */
private val UNIT = Regex("^(?:ms|s|min|%|毫秒|分鐘|分钟|秒|分|点|點|位|名|枚|回|個|个|次|張|张)(?![A-Za-z])")
private const val MAX_PHRASE = 10
const val NO_BREAK_SPACE = '\u00A0'

fun isCjkLang(tag: String?): Boolean = tag != null && Regex("^(ja|zh)\\b", RegexOption.IGNORE_CASE).containsMatchIn(tag)

/** The word segments of [text] (ICU), in order: joined, they are [text] again. */
fun wordSegments(text: String, tag: String): List<String> {
    val it = BreakIterator.getWordInstance(ULocale.forLanguageTag(tag))
    it.setText(text)
    val out = ArrayList<String>()
    var start = it.first()
    var end = it.next()
    while (end != BreakIterator.DONE) {
        out += text.substring(start, end)
        start = end
        end = it.next()
    }
    return out
}

/** JS `string.length` of a segment is UTF-16 units: the same as Kotlin's. */
private fun String.lastChar(): String = if (isEmpty()) "" else substring(length - 1)

/**
 * [text] as phrases (joined, they are [text] again); one part when there is nothing to do.
 * [segments]: the word segmenter's output (default: ICU for a Japanese or Chinese [tag]).
 */
fun phrases(text: String, tag: String?, segments: List<String>? = if (isCjkLang(tag)) wordSegments(text, tag!!) else null): List<String> {
    if (segments == null || !CJK.containsMatchIn(text)) return listOf(text)
    val ja = tag?.startsWith("ja", ignoreCase = true) == true
    val out = ArrayList<String>()
    var forward = false
    var quoted = false
    var single = false
    for (s in segments) {
        if (out.isEmpty()) {
            out += s
        } else {
            val prev = out[out.size - 1]
            val last = prev.lastChar()
            val open = !PUNCT.matches(last) || CLOSING.containsMatchIn(last)
            val small = s.length <= 2
            val fits = prev.length + s.length <= MAX_PHRASE || small
            val glue = forward ||
                (NUMBER_END.containsMatchIn(prev) && UNIT.containsMatchIn(s)) ||
                // ja: a number keeps the particle after it (「56 になったら」).
                (ja && NUMBER_END.containsMatchIn(prev) && KANA_TAIL.matches(s)) ||
                (quoted && fits) ||
                (PUNCT.matches(s) && !OPENING.containsMatchIn(s) && !(s == ":" && prev.endsWith(" "))) ||
                (
                    open && fits && (
                        if (ja) {
                            (KANA_TAIL.matches(s) && (small || !JA_PARTICLE_END.containsMatchIn(last))) ||
                                (KANJI.containsMatchIn(last) && KANJI.containsMatchIn(s.substring(0, 1))) ||
                                (KATAKANA.containsMatchIn(last) && KATAKANA.containsMatchIn(s.substring(0, 1)))
                        } else {
                            ZH_TAIL.matches(s) ||
                                (prev.endsWith("的") && (s == "時候" || s == "时候")) ||
                                (single && s.length == 1 && CJK.containsMatchIn(s) && !ZH_HEAD.matches(s) && !PUNCT.matches(last))
                        }
                        )
                    )
            if (glue) out[out.size - 1] = prev + s else out += s
        }
        if (OPENING.containsMatchIn(s)) quoted = true
        if (CLOSING.containsMatchIn(s)) quoted = false
        // A spaced ":" opens a second mark (":90") and sticks to it.
        forward = OPENING.containsMatchIn(s) || (!ja && ZH_HEAD.matches(s)) || (s == ":" && out[out.size - 1] == ":")
        single = s.length == 1 && CJK.containsMatchIn(s)
    }
    // Keep a short Chinese ending like 心算。 with the preceding phrase.
    if (!ja && out.size >= 4 && text.last() in "。！？" && '%' !in text) {
        val tail = out.last()
        val letters = tail.trimEnd { PUNCT.matches(it.toString()) }
        if (letters.length in 1..2 && letters.all { CJK.matches(it.toString()) } &&
            out[out.lastIndex - 1].length + tail.length <= MAX_PHRASE + 4
        ) {
            out.removeAt(out.lastIndex)
            out[out.lastIndex] += tail
        }
    }
    return out
}

/**
 * A phrase as drawn: the space between a digit and a following non-space becomes a no-break
 * space (「4 秒」, 「22 ms」: a plain space still breaks). Same length, so typed reveals line up.
 */
fun bound(part: String): String {
    if (part.length < 3) return part
    var out: CharArray? = null
    for (i in 1 until part.length - 1) {
        if (part[i] == ' ' && part[i - 1] in '0'..'9' && !Character.isWhitespace(part[i + 1])) {
            val o = out ?: part.toCharArray().also { out = it }
            o[i] = NO_BREAK_SPACE
        }
    }
    return out?.let { String(it) } ?: part
}

// ICU dictionaries vary across Android versions. Repair only the guide's
// vocabulary, including boundaries swallowed by a neighbouring word (各|自設,
// 不同時|區). Longest matches first so a shorter suffix cannot split them again.
// The same words in the same order as phrases.ts and Phrases.swift.
private val ZH_GUIDE = Regex(
    "幫指揮報秒用|帮指挥报秒用|指揮報秒|指挥报秒|報秒|报秒|" +
        "計時器會直接顯示|计时器会直接显示|算好的秒數|算好的秒数|算好的|照著報就好|照着报就好|" +
        "準備好|准备好|各自設好後|各自选好后|各自設|各自选|各自|設好後|時間後的|时间后的|" +
        "戰鬥時間|战斗时间|不同時區|不同时区|時區|时区|設定畫面|设置界面|我會幫你|我会帮你|" +
        "多少會跑掉|多少会有点偏|大家的徽章|都顯示|都显示|彼此就差|大概百分之一秒|大约百分之一秒|百分之一秒|" +
        "隨你配|随你搭配|怎麼配|怎么配|畫面花的時候|画面花的时候|花的時候|花的时候|比較好讀|最清楚|" +
        "邊看預覽|边看预览|看預覽|看着预览|看预览|" +
        "在約好的|在约好的|時間窗|时间窗|亮起或移動|亮起或移动|或移動|或移动|一起出刀|合刀|" +
        "抓準時機|抓准时机|把握时机|倒计时|全隊|全队|新功能",
)
private val JA_GUIDE = Regex(
    "みんなで|みんなとの差は|少しずつ|ずれちゃうんだよね|ずれちゃう|新しく|ロックしてる|" +
        "暗算しなくて済むの|全画面に|自分が|やりやすい|大きさに|つかみやすい|時間枠に|オンに|「ロック」に|" +
        "準備|好きな|にぎやかな|確かめて|あとで|変えられる|いちばん下から|" +
        "[0-9]+ 分の [0-9]+ 秒",
)

internal fun guidePhrases(parts: List<String>, japanese: Boolean): List<String> {
    val text = parts.joinToString("")
    val cuts = BooleanArray(text.length + 1)
    var offset = 0
    for (part in parts) {
        offset += part.length
        cuts[offset] = true
    }
    val words = if (japanese) JA_GUIDE else ZH_GUIDE
    val suffix = if (japanese) JA_PARTICLE_END else ZH_TAIL
    for (word in words.findAll(text)) {
        val start = word.range.first
        val end = word.range.last + 1
        cuts[start] = true
        cuts.fill(false, start + 1, end)
        if (end < text.length) {
            val next = text[end].toString()
            // Only adds: the segmenter's own cut before an opening quote stays.
            if (!PUNCT.matches(next) && !suffix.matches(next)) cuts[end] = true
        }
    }
    return buildList {
        var start = 0
        for (i in 1..text.length) if (cuts[i]) {
            add(text.substring(start, i))
            start = i
        }
    }
}

/**
 * Balance a narrow guide column using the advances from one unwrapped layout.
 * Every row, including the last, pays for its squared unused width. Prefer a
 * sentence or clause boundary over a comparable break inside a clause. A row before the
 * last that stops far short of the column mid-sentence costs more than any weak ending
 * saves ("Offsets are" / "for your team's caller."); a short whole sentence may stand alone.
 * Keep spaces in the original text so only the inserted newlines are skipped
 * by the reveal clock. A single over-wide word can still wrap at large type.
 */
internal fun balancedGuide(text: String, tag: String, width: Int, xAt: (Int) -> Float): String {
    if (width <= 0 || text.isEmpty() || xAt(text.length) <= width) return text
    val parts = if (isCjkLang(tag)) {
        guidePhrases(phrases(text, tag), tag.startsWith("ja", ignoreCase = true))
    } else {
        text.split(Regex("(?<= )"))
    }
    val n = parts.size
    val offsets = IntArray(n + 1)
    val starts = FloatArray(n + 1)
    val costs = FloatArray(n + 1) { Float.POSITIVE_INFINITY }
    val previous = IntArray(n + 1)
    costs[0] = 0f
    for (end in 1..n) {
        val part = parts[end - 1]
        val word = part.trimEnd()
        offsets[end] = offsets[end - 1] + part.length
        starts[end] = xAt(offsets[end])
        val right = if (word == part) starts[end] else xAt(offsets[end - 1] + word.length)
        val last = word.lastOrNull() ?: ' '
        val penalty = when {
            end == n -> 0f
            last in "。！？.!?♪" -> -0.22f
            last in "、，,：" -> -0.04f
            word in WEAK_ENDINGS || word.endsWith("'s") -> 0.28f
            else -> 0.16f
        }
        val mayBeShort = end == n || last in "。！？.!?♪"
        for (start in end - 1 downTo 0) {
            val used = right - starts[start]
            if (used > width && start != end - 1) break
            val slack = 1f - used / width
            val short = if (!mayBeShort && used < width * SHORT_ROW) SHORT_ROW_COST else 0f
            val cost = costs[start] + slack * slack + penalty + short
            if (cost < costs[end]) {
                costs[end] = cost
                previous[end] = start
            }
        }
    }
    val result = StringBuilder(text)
    var cut = previous[n]
    while (cut > 0) {
        result.insert(offsets[cut], '\n')
        cut = previous[cut]
    }
    return result.toString()
}

/** The share of the column under which a row reads as a stray fragment. */
private const val SHORT_ROW = 0.42f

/** More than the widest gap between two endings (a weak word 0.28, a full stop -0.22). */
private const val SHORT_ROW_COST = 0.6f

private val WEAK_ENDINGS = setOf("a", "the", "your", "and", "or", "so", "to", "of", "in", "for", "with")

/**
 * [text] ready to draw: inside each phrase a WORD JOINER between every two characters (not
 * around spaces) and a no-break space after a digit ([bound]), so lines break only between
 * phrases. Other languages: [text] itself.
 */
fun phrased(text: String, tag: String?, guide: Boolean = false): String {
    if (tag == null || !isCjkLang(tag) || !CJK.containsMatchIn(text)) return text
    val words = phrases(text, tag)
    val parts = if (guide) guidePhrases(words, tag.startsWith("ja", ignoreCase = true)) else words
    if (!guide && parts.size < 2) return text
    val sb = StringBuilder(text.length * 2)
    for (raw in parts) {
        val p = bound(raw)
        var i = 0
        var prevJoinable = false
        while (i < p.length) {
            val cp = p.codePointAt(i)
            val joinable = !Character.isWhitespace(cp)
            if (prevJoinable && joinable) sb.append(WORD_JOINER)
            sb.appendCodePoint(cp)
            prevJoinable = joinable
            i += Character.charCount(cp)
        }
    }
    return sb.toString()
}
