import Foundation

/*
 * Phrase-aware line breaks for Japanese and Chinese (the guide's own lines):
 * the desktop ui/src/lib/phrases.ts, rule for rule (Android: Phrases.kt). Core
 * Text breaks CJK text between any two characters, so a narrow bubble can split
 * a word; `Phrases.split` cuts a line with the system word tokenizer
 * (CFStringTokenizer) and glues back what must not start a line (punctuation; in
 * Japanese the hiragana run after a word, kanji or katakana the dictionary split
 * from their compound; in Chinese the function characters, runs of single
 * characters, a numeral or 不 with what follows; a short quote stays whole; a
 * number keeps its unit (「22 ms」, 「4 秒」), in Japanese also the particle after
 * it (「56 になったら」), and a spaced second mark its colon
 * (「:90」)).
 * `Phrases.phrased` then puts U+2060 WORD JOINER between the characters inside
 * each phrase, so the line breaker breaks only between phrases.
 */
enum Phrases {
    static let wordJoiner: Character = "\u{2060}"
    private static let maxPhrase = 10

    static func isCjk(_ tag: String?) -> Bool {
        guard let tag = tag?.lowercased() else { return false }
        return tag == "ja" || tag == "zh" || tag.hasPrefix("ja-") || tag.hasPrefix("zh-")
    }

    private static func has(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }

    private static let cjk = "[\u{3040}-\u{30FF}\u{3400}-\u{9FFF}\u{F900}-\u{FAFF}]"
    private static let kanji = "[\u{3400}-\u{9FFF}\u{F900}-\u{FAFF}々]"
    private static let katakana = "[\u{30A0}-\u{30FF}]"
    private static let kanaTail = "^[\u{3041}-\u{309F}ー]+$"
    private static let jaParticleEnd = "[がをにはでともへやかねよの]"
    /// Function characters and the locatives after a noun (設定時間後, 開始前, 視窗內): never a
    /// line's first character. Not 上 / 下 / 中, which also start words.
    private static let zhTail = "^[的了吧嗎吗呢喔哦啊呀嘛囉啰啦得地著着過过們们窗率度時时後后前內内外間间裡里]$"
    private static let zhHead = "^[一二兩两三四五六七八九十幾几每不全最]$"
    private static let punct = "^[\\p{P}\\p{Zs}♪]+$"
    private static let opening = "[「『（(“‘【〈《]$"
    private static let closing = "[」』）)”’】〉》]"
    /// A number at the end of a phrase (an optional space after it) keeps the unit that follows.
    private static let numberEnd = "[0-9][ \u{00A0}]?$"
    private static let unit = "^(?:ms|s|min|%|毫秒|分鐘|分钟|秒|分|点|點|位|名|枚|回|個|个|次|張|张)(?![A-Za-z])"
    static let noBreakSpace: Character = "\u{00A0}"

    /// The word segments of `text` (CFStringTokenizer word units, gaps kept): joined, they are `text` again.
    static func wordSegments(_ text: String, tag: String) -> [String] {
        let ns = text as NSString
        let cf = text as CFString
        let tokenizer = CFStringTokenizerCreate(
            nil, cf, CFRangeMake(0, ns.length), kCFStringTokenizerUnitWordBoundary, Locale(identifier: tag) as CFLocale
        )
        var out: [String] = []
        var at = 0
        while true {
            let kind = CFStringTokenizerAdvanceToNextToken(tokenizer)
            if kind.isEmpty { break }
            let r = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            if r.location > at { out.append(ns.substring(with: NSRange(location: at, length: r.location - at))) }
            out.append(ns.substring(with: NSRange(location: r.location, length: r.length)))
            at = r.location + r.length
        }
        if at < ns.length { out.append(ns.substring(from: at)) }
        // The system cuts the greeting in two, which the desktop's and Android's tokenizer keeps whole.
        if let i = out.indices.dropLast().first(where: { out[$0] == "よう" && out[$0 + 1] == "こそ" }) {
            out.replaceSubrange(i...i + 1, with: ["ようこそ"])
        }
        return out
    }

    /// `text` as phrases (joined, they are `text` again); one part when there is nothing to do.
    /// `segments`: the word tokenizer's output (default: the system's for a Japanese or Chinese tag).
    static func split(_ text: String, tag: String?, segments given: [String]?? = nil) -> [String] {
        let segments: [String]?
        if let given { segments = given } else { segments = isCjk(tag) ? wordSegments(text, tag: tag ?? "ja") : nil }
        guard let segments, has(text, cjk) else { return [text] }
        let ja = tag?.lowercased().hasPrefix("ja") == true
        var out: [String] = []
        var forward = false
        var quoted = false
        var single = false
        for s in segments {
            if let prev = out.last {
                let last = prev.isEmpty ? "" : String(prev.utf16.last.map { _ in (prev as NSString).substring(from: (prev as NSString).length - 1) } ?? "")
                let open = !has(last, punct) || has(last, closing)
                let small = (s as NSString).length <= 2
                let fits = (prev as NSString).length + (s as NSString).length <= maxPhrase || small
                let first = s.isEmpty ? "" : (s as NSString).substring(to: 1)
                let rule: Bool
                if ja {
                    rule = (has(s, kanaTail) && (small || !has(last, jaParticleEnd)))
                        || (has(last, kanji) && has(first, kanji))
                        || (has(last, katakana) && has(first, katakana))
                } else {
                    rule = has(s, zhTail)
                        || (prev.hasSuffix("的") && (s == "時候" || s == "时候"))
                        || (single && (s as NSString).length == 1 && has(s, cjk) && !has(s, zhHead) && !has(last, punct))
                }
                let spacedColon = s == ":" && prev.hasSuffix(" ")
                let glue = forward
                    || (has(prev, numberEnd) && has(s, unit))
                    // ja: a number keeps the particle after it (「56 になったら」).
                    || (ja && has(prev, numberEnd) && has(s, kanaTail))
                    || (quoted && fits)
                    || (has(s, punct) && !has(s, opening) && !spacedColon)
                    || (open && fits && rule)
                if glue { out[out.count - 1] = prev + s } else { out.append(s) }
            } else {
                out.append(s)
            }
            if has(s, opening) { quoted = true }
            if has(s, closing) { quoted = false }
            // A spaced ":" opens a second mark (":90") and sticks to it.
            forward = has(s, opening) || (!ja && has(s, zhHead)) || (s == ":" && out.last == ":")
            single = (s as NSString).length == 1 && has(s, cjk)
        }
        if !ja { joinShortTail(&out, text) }
        return out
    }

    /// The most characters a sentence's last phrase may have and still join the one before it.
    private static let shortTail = 2
    private static let sentenceEnd = "[。！？]$"

    /// Chinese: a sentence's last phrase of at most two characters before its full stop
    /// (「心算。」) never stands alone on the last line; it joins the phrase before it
    /// (「自己心算。」). Only sentences of four or more phrases, never a format string.
    private static func joinShortTail(_ out: inout [String], _ text: String) {
        guard out.count >= 4, has(text, sentenceEnd), !text.contains("%"), let last = out.last else { return }
        var core = Substring(last)
        while let c = core.last, has(String(c), punct) { core = core.dropLast() }
        guard (1...shortTail).contains(core.count), has(String(core), "^\(cjk)+$") else { return }
        let prev = out[out.count - 2]
        guard (prev as NSString).length + (last as NSString).length <= maxPhrase + 4 else { return }
        out.removeLast(2)
        out.append(prev + last)
    }

    // The system can segment 各|自設 and 不同時|區, or swallow a whole
    // Japanese predicate. Correct the guide's vocabulary at word boundaries,
    // without binding an entire clause to the next line of a phone bubble.
    // The same words in the same order (longer before shorter) as phrases.ts and
    // Phrases.kt, but for their number pattern: these are
    // literals, and the number rule already keeps 「100 分の 1 秒」 whole.
    private static let chineseWords = [
        "幫指揮報秒用", "帮指挥报秒用", "指揮報秒", "指挥报秒", "報秒", "报秒",
        "計時器會直接顯示", "计时器会直接显示", "算好的秒數", "算好的秒数", "算好的", "照著報就好", "照着报就好",
        "準備好", "准备好", "各自設好後", "各自选好后", "各自設", "各自选", "各自", "設好後", "時間後的", "时间后的",
        "戰鬥時間", "战斗时间", "不同時區", "不同时区", "時區", "时区", "設定畫面", "设置界面", "我會幫你", "我会帮你",
        "多少會跑掉", "多少会有点偏", "大家的徽章", "都顯示", "都显示", "彼此就差", "大概百分之一秒", "大约百分之一秒", "百分之一秒",
        "隨你配", "随你搭配", "怎麼配", "怎么配", "畫面花的時候", "画面花的时候", "花的時候", "花的时候", "比較好讀", "最清楚",
        "邊看預覽", "边看预览", "看預覽", "看着预览", "看预览",
        "在約好的", "在约好的", "時間窗", "时间窗", "亮起或移動", "亮起或移动", "或移動", "或移动", "一起出刀", "合刀",
        "抓準時機", "抓准时机", "把握时机", "倒计时", "全隊", "全队", "新功能",
    ]
    private static let japaneseWords = [
        "みんなで", "みんなとの差は", "少しずつ", "ずれちゃうんだよね", "ずれちゃう", "新しく", "ロックしてる",
        "暗算しなくて済むの", "全画面に", "自分が", "やりやすい", "大きさに", "つかみやすい", "時間枠に", "オンに", "「ロック」に",
        "準備", "好きな", "にぎやかな", "確かめて", "あとで", "変えられる", "いちばん下から",
    ]

    static func guidePhrases(_ parts: [String], japanese: Bool) -> [String] {
        let text = parts.joined()
        var cuts = Set<String.Index>()
        var end = text.startIndex
        for part in parts {
            end = text.index(end, offsetBy: part.count)
            cuts.insert(end)
        }
        var covered: [Range<String.Index>] = []
        for word in japanese ? japaneseWords : chineseWords {
            for range in text.ranges(of: word) {
                if covered.contains(where: { $0.lowerBound <= range.lowerBound && range.upperBound <= $0.upperBound }) { continue }
                covered.append(range)
                cuts.subtract(text[range].indices)
                cuts.insert(range.lowerBound)
                let next = range.upperBound
                if next < text.endIndex, !text[next].isPunctuation, !text[next].isWhitespace,
                   !(japanese ? has(String(text[next]), "^" + jaParticleEnd + "$") : has(String(text[next]), zhTail)) {
                    cuts.insert(next)
                }
            }
        }
        var start = text.startIndex
        return cuts.sorted().compactMap { end in
            defer { start = end }
            return start < end ? String(text[start..<end]) : nil
        }
    }

    // The same localized labels are requested again on a pin or model edit.
    // Keep the tokenizer and regex passes out of repeat view construction.
    private static let cache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 128
        return cache
    }()

    /// `text` ready to draw: inside each phrase a WORD JOINER between every two characters
    /// (not around spaces), and the space between a digit and what follows it a no-break
    /// space (「4 秒」: a plain space still breaks), so lines break only between phrases.
    /// Other languages: `text`.
    static func phrased(_ text: String, tag: String?, guide: Bool = false) -> String {
        guard let tag, isCjk(tag) else { return text }
        let key = "\(tag)|\(guide)|\(text)" as NSString
        if let hit = cache.object(forKey: key) { return hit as String }
        let parts = split(text, tag: tag)
        let phrases = guide ? guidePhrases(parts, japanese: tag.hasPrefix("ja")) : parts
        guard phrases.count > 1 else { return text }
        var out = ""
        for p in phrases {
            var prevJoinable = false
            for ch in bound(p) {
                let joinable = !ch.isWhitespace
                if prevJoinable && joinable { out.append(wordJoiner) }
                out.append(ch)
                prevJoinable = joinable
            }
        }
        cache.setObject(out as NSString, forKey: key)
        return out
    }

    /// A phrase as drawn: a space between a digit and a following non-space becomes a
    /// no-break space (desktop `bound`). Same length, so typed reveals line up.
    static func bound(_ part: String) -> String {
        let chars = Array(part)
        guard chars.count > 2 else { return part }
        var out = chars
        var i = 1
        while i + 1 < chars.count {
            if chars[i] == " " && chars[i - 1].isASCII && chars[i - 1].isNumber && !chars[i + 1].isWhitespace {
                out[i] = noBreakSpace
            }
            i += 1
        }
        return String(out)
    }

    /// The text without its joiners (what a screen reader reads, what the typing counts).
    static func plain(_ text: String) -> String { text.replacingOccurrences(of: String(wordJoiner), with: "") }

    /// The UTF-16 offset in a `phrased` text after its first `count` shown characters
    /// (MascotTalk's count: joiners and newlines not counted).
    static func cut(_ text: String, _ count: Int) -> Int {
        guard count > 0 else { return 0 }
        var n = 0
        var i = 0
        for s in text.unicodeScalars {
            i += s.utf16.count
            if s != "\n" && s != "\u{2060}" {
                n += 1
                if n == count { break }
            }
        }
        return i
    }
}
