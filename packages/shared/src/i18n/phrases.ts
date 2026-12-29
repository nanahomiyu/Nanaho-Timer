/**
 * Phrase-aware line breaks for Japanese and Chinese (the guide's own lines).
 *
 * Browsers break CJK text between any two characters, so a narrow bubble can
 * split a word (「い／っしょに」). `phrases` cuts a line into phrases with the
 * engine's own word segmenter (Intl.Segmenter: Chromium / WebView2, WKWebView,
 * WebKitGTK all ship it), then glues what must not start a line onto the
 * phrase before it: punctuation, and in Japanese the hiragana run after a word
 * (particles, endings: 「いっしょ」+「に」, also after 」), kanji or katakana
 * the dictionary split from their compound; in Chinese the function characters
 * (「好」+「吧」), runs of single characters (a compound the dictionary split:
 * 计|时|器), and a numeral or 不 with what follows; a short 「quote」 stays whole; a
 * number keeps its unit (「22 ms」, 「4 秒」, 「2 分」), in Japanese also the
 * particle after it (「56 になったら」), and a spaced second mark its colon (「:90」). The page renders the phrases with <wbr> between them under
 * `word-break: keep-all` (the apps' Phrased component), so lines break only there, at spaces
 * and after punctuation; a phrase wider than the line still breaks
 * (`overflow-wrap: anywhere`). Chromium's `word-break: auto-phrase` (Japanese)
 * adds its own phrase breaks on top.
 *
 * Pure, no markers in the strings: the catalogues (and the Android / Apple
 * copies) stay plain text. Without a segmenter, or for other languages, the
 * text comes back whole and the page breaks it as before.
 */

const CJK = /[぀-ヿ㐀-鿿豈-﫿]/;
const KANJI = /[㐀-鿿豈-﫿々]/;
const KATAKANA = /[゠-ヿ]/;
/** Hiragana (and the long-vowel mark) only: a Japanese particle or ending. */
const KANA_TAIL = /^[ぁ-ゟー]+$/;
/** Kana that close a Japanese phrase as a particle (が, を, に, は ...). */
const JA_PARTICLE_END = /[がをにはでともへやかねよの]/;
/** Chinese function characters and 1-char suffixes that close a phrase (的 / 了 / 吧 / 窗 ...). */
const ZH_TAIL =
  /^[的了吧嗎吗呢喔哦啊呀嘛囉啰啦得地著着過过們们窗率度時时後后前內内外間间裡里版]$/;
/** Chinese characters that open one (numerals, 不, and single-char prefixes like 全 / 最). */
const ZH_HEAD = /^[一二兩两三四五六七八九十幾几每不全最]$/;
/** Punctuation, space, or trailing musical note (closing marks never start a line). */
const PUNCT = /^[\p{P}\p{Zs}♪]+$/u;
/** Opening marks: they stick to what follows, up to their closing mark. */
const OPENING = /[「『（(“‘【〈《]$/;
const CLOSING = /[」』）)”’】〉》]/;
/** A number at the end of a phrase (an optional space after it)... */
const NUMBER_END = /\d[ \u00a0]?$/;
/** ...keeps the unit that follows (ms, s, min, %, 秒, 分, 点, 毫秒, 分鐘 ...). */
const UNIT =
  /^(?:ms|s|min|%|毫秒|分鐘|分钟|秒|分|点|點|位|名|枚|回|個|个|次|張|张)(?![A-Za-z])/;
/** A glued run stops growing past this many characters (unless the next part is tiny). */
const MAX_PHRASE = 10;

type Seg = { segment: string };
type SegmenterLike = { segment(text: string): Iterable<Seg> };

const cache = new Map<string, SegmenterLike | null>();

function segmenter(lang: string): SegmenterLike | null {
  if (cache.has(lang)) return cache.get(lang)!;
  let s: SegmenterLike | null = null;
  try {
    const I = Intl as unknown as {
      Segmenter?: new (l: string, o: { granularity: "word" }) => SegmenterLike;
    };
    if (typeof I.Segmenter === "function")
      s = new I.Segmenter(lang, { granularity: "word" });
  } catch {
    s = null;
  }
  cache.set(lang, s);
  return s;
}

export function isCjkLang(lang: string | undefined): boolean {
  return !!lang && /^(ja|zh)\b/i.test(lang);
}

/** A phrase as drawn: the space between a number and what follows inside
 * it (「4 秒」, 「22 ms」) becomes a no-break space, since keep-all still
 * breaks at a space. Same length, so typed reveals line up. */
export function bound(part: string): string {
  return part.replace(/(\d) (?=\S)/g, "$1\u00a0");
}

/** `text` as phrases (joined, they are `text` again); one part when there is nothing to do. */
export function phrases(
  text: string,
  lang: string | undefined,
  seg: SegmenterLike | null = isCjkLang(lang) ? segmenter(lang!) : null,
): string[] {
  if (!seg || !CJK.test(text)) return [text];
  const ja = /^ja/i.test(lang ?? "");
  const out: string[] = [];
  let forward = false; // the last part sticks to the next one
  let quoted = false; // inside 「...」 (kept whole when short)
  let single = false; // zh: the last segment was one character (a compound the dictionary split?)
  for (const { segment: s } of seg.segment(text)) {
    const prev = out.length ? out[out.length - 1] : null;
    if (prev === null) {
      out.push(s);
    } else {
      const last = prev.slice(-1);
      // after a word or a closing mark: particles / Chinese tails still stick to 」 / ”
      const open = !PUNCT.test(last) || CLOSING.test(last);
      const small = s.length <= 2;
      const fits = prev.length + s.length <= MAX_PHRASE || small;
      const glue =
        forward ||
        (NUMBER_END.test(prev) && UNIT.test(s)) ||
        // ja: a number keeps the particle after it (「56 になったら」).
        (ja && NUMBER_END.test(prev) && KANA_TAIL.test(s)) ||
        (quoted && fits) ||
        (PUNCT.test(s) &&
          !OPENING.test(s) &&
          !(s === ":" && / $/.test(prev))) ||
        (open &&
          fits &&
          (ja
            ? // a particle or a short ending; a longer kana run too unless the
              // phrase before already closed on a particle (then it is a word
              // of its own: 画面が | にぎやか, but 読み + やすい, 変え + られる)
              (KANA_TAIL.test(s) && (small || !JA_PARTICLE_END.test(last))) ||
              (KANJI.test(last) && KANJI.test(s[0])) ||
              (KATAKANA.test(last) && KATAKANA.test(s[0]))
            : ZH_TAIL.test(s) ||
              (prev.endsWith("的") && /^(時候|时候)$/.test(s)) ||
              (single &&
                s.length === 1 &&
                CJK.test(s) &&
                !ZH_HEAD.test(s) &&
                !PUNCT.test(last))));
      if (glue) out[out.length - 1] = prev + s;
      else out.push(s);
    }
    if (OPENING.test(s)) quoted = true;
    if (CLOSING.test(s)) quoted = false;
    // A spaced ":" opens a second mark (":90") and sticks to it.
    forward =
      OPENING.test(s) ||
      (!ja && ZH_HEAD.test(s)) ||
      (s === ":" && out[out.length - 1] === ":");
    single = s.length === 1 && CJK.test(s);
  }
  // Keep a short Chinese ending like 心算。 with the preceding phrase.
  if (
    !ja &&
    out.length >= 4 &&
    /[。！？]$/.test(text) &&
    !text.includes("%d")
  ) {
    const tail = out[out.length - 1];
    if (Array.from(tail).filter((c) => !PUNCT.test(c)).length <= 2) {
      out.pop();
      out[out.length - 1] += tail;
    }
  }
  return out;
}

// ICU dictionaries can put the boundary in 各|自設 or 不同時|區 and
// sometimes return a Japanese predicate as a single oversized word.
// Correct just the guide vocabulary, leaving the rest to the segmenter.
// The same words in the same order (longer before shorter) as Phrases.kt and
// Phrases.swift.
// Only here: だからネットで. The browser's balance leaves だから hanging; the native
// balancers would pay for the unit with an extra row on a phone.
const GUIDE_ZH =
  /幫指揮報秒用|帮指挥报秒用|指揮報秒|指挥报秒|報秒|报秒|計時器會直接顯示|计时器会直接显示|算好的秒數|算好的秒数|算好的|照著報就好|照着报就好|準備好|准备好|各自設好後|各自选好后|各自設|各自选|各自|設好後|時間後的|时间后的|戰鬥時間|战斗时间|不同時區|不同时区|時區|时区|設定畫面|设置界面|我會幫你|我会帮你|多少會跑掉|多少会有点偏|大家的徽章|都顯示|都显示|彼此就差|大概百分之一秒|大约百分之一秒|百分之一秒|隨你配|随你搭配|怎麼配|怎么配|畫面花的時候|画面花的时候|花的時候|花的时候|比較好讀|最清楚|邊看預覽|边看预览|看預覽|看着预览|看预览|在約好的|在约好的|時間窗|时间窗|亮起或移動|亮起或移动|或移動|或移动|一起出刀|合刀|抓準時機|抓准时机|把握时机|倒计时|全隊|全队|新功能/g;
const GUIDE_JA =
  /みんなで|みんなとの差は|少しずつ|ずれちゃうんだよね|ずれちゃう|だからネットで|新しく|ロックしてる|暗算しなくて済むの|全画面に|自分が|やりやすい|大きさに|つかみやすい|時間枠に|オンに|「ロック」に|準備|好きな|にぎやかな|確かめて|あとで|変えられる|いちばん下から|[0-9]+ 分の [0-9]+ 秒/g;

/** keep-all still permits a break at spaces, hyphens and before ♪. */
export const GUIDE_UNIT = /\d \S|\w-\w|♪/;

export function guidePhrases(
  text: string,
  lang: string | undefined,
  seg?: SegmenterLike | null,
): string[] {
  // WebKit can rebalance the entire line when typing through "pop-out".
  if (lang === "en" && text.includes("-"))
    return text.split(/(\b[a-z]+(?:-[a-z]+)+\b)/i).filter(Boolean);
  const parts = phrases(text, lang, seg);
  if (!isCjkLang(lang) || !CJK.test(text)) return parts;
  const ja = /^ja/i.test(lang!);
  const cuts = new Set<number>();
  let at = 0;
  for (const part of parts) {
    at += part.length;
    cuts.add(at);
  }
  for (const match of text.matchAll(ja ? GUIDE_JA : GUIDE_ZH)) {
    const start = match.index!;
    const end = start + match[0].length;
    if (start && !OPENING.test(text[start - 1])) cuts.add(start);
    for (let i = start + 1; i < end; i++) cuts.delete(i);
    const next = text[end];
    if (
      next &&
      !PUNCT.test(next) &&
      !(ja ? JA_PARTICLE_END : ZH_TAIL).test(next)
    )
      cuts.add(end);
  }
  // Balance short Chinese clauses as units. A dictionary break before
  // 自己心算, for example, leaves 不用 stranded on the preceding line.
  if (!ja && /[。！？]$/.test(text)) {
    for (const clause of text.matchAll(/[^，。！？]+[，。！？]/g)) {
      if (clause[0].length > MAX_PHRASE) continue;
      const end = clause.index! + clause[0].length;
      for (let i = clause.index! + 1; i < end; i++) cuts.delete(i);
      cuts.add(end);
    }
  }
  at = 0;
  return [...cuts]
    .sort((a, b) => a - b)
    .map((end) => {
      const part = text.slice(at, end);
      at = end;
      return part;
    });
}
