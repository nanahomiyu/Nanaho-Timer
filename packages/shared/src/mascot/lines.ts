/**
 * Balance the fewest possible lines while keeping phrases together.
 * Native line balancing can split phrases or crash the renderer when
 * parts of the text must stay together.
 */
const CJK = /[\u3040-\u30ff\u3400-\u9fff]/;
const letters = (s: string): number => s.replace(/[\p{P}\s]/gu, "").length;
/** A phrase longer than this is offered a break inside, for the narrowest slip at the largest text. */
const LONG = 7;

/** Inside a katakana word, or before the particle or ending that belongs to the word before it. */
const INSIDE = /[\u30a1-\u30ff]\|[\u30a1-\u30ff]|[\u30a1-\u30ff\u3400-\u9fff]\|[\u3041-\u3096]/;

/**
 * A long phrase in pieces of two characters or more; a mark that closes never starts one, a mark that opens
 * never ends one. `any`: words may be cut too, when the slip is narrower than a word.
 */
export function pieces(phrase: string, any = false): string[] {
  const chars = [...phrase];
  const out: string[] = [];
  let run = "";
  for (let i = 0; i < chars.length; i++) {
    run += chars[i];
    const rest = chars.slice(i + 1).join("");
    const may =
      letters(run) >= 2 &&
      letters(rest) >= 2 &&
      /^[\u3040-\u30fa\u3400-\u9fff「『（]/.test(rest) &&
      !/^[ゃゅょっぁぃぅぇぉャュョッァィゥェォーんン]/.test(rest) &&
      /[^\u00a0\s「『（“‘±]$/.test(run) &&
      (any || !INSIDE.test(`${chars[i]}|${chars[i + 1]}`));
    if (may) {
      out.push(run);
      run = "";
    }
  }
  return run ? [...out, run] : out;
}

/** One character that ends a clause, or a word's own ending the dictionary cut off (拉麵店, 女兒節人偶): it never opens a line. */
const ENDING = /^(?:[\p{L}\p{N}][\p{Po}\p{Pe}\p{Pf}]+\s*$|店|[節节]人偶)/u;

/** The text's units: phrases in Chinese and Japanese (`cut`: the caller's phrase rule), words (each with its space) in English. */
export const units = (text: string, cut: (text: string) => string[]): string[] =>
  CJK.test(text)
    ? // A sigh or an "ah," (……, 啊，) goes with what it opens.
      // 「～るよう」 ends a clause the phrase rule runs on from (応えられるよう / がんばらないとね。).
      // (Written without a lookbehind: Safari before 16.4 refuses the whole script.)
      cut(text).flatMap((u) => u.replace(/るよう(?![なにだでと\p{P}])/gu, "$&\0").split("\0")).filter(Boolean).reduce<string[]>((out, u) => {
        if (out.length && (letters(out[out.length - 1]) < 2 || ENDING.test(u))) out[out.length - 1] += u;
        else out.push(u);
        return out;
      }, [])
    : // A long compound may break after its hyphen (chocolate-covered).
      (text.match(/[^\s-]{4,}-(?=\w{4})|\S+\s*/g) ?? [text]);

export interface Unit {
  text: string;
  /** Its drawn width (px), without the space after it. */
  width: number;
  /** The space after it, drawn only inside a line. */
  space: number;
}

/** Units as lines no wider than `max`: the fewest there can be, as even as they come, a sentence's end at a line's end when it costs nothing much. */
export function breakLines(list: readonly Unit[], max: number): string[] {
  const n = list.length;
  const widthOf = (i: number, j: number) => {
    let w = 0;
    for (let k = i; k < j; k++) w += list[k].width + (k < j - 1 ? list[k].space : 0);
    return w;
  };
  /** Best from unit i on: lines, then unevenness. */
  const best: { lines: number; cost: number; next: number }[] = Array.from({ length: n + 1 }, () => ({ lines: 0, cost: 0, next: n }));
  for (let i = n - 1; i >= 0; i--) {
    best[i] = { lines: Infinity, cost: Infinity, next: i + 1 };
    for (let j = i + 1; j <= n; j++) {
      const w = widthOf(i, j);
      // One unit wider than the slip stands alone: there is nothing better.
      if (w > max && j > i + 1) break;
      const slack = Math.max(0, max - w) / max;
      const stop = j === n || /[。！？!?…～♪.]["」』）)”’]*\s*$/.test(list[j - 1].text) ? 0 : /[，、,]\s*$/.test(list[j - 1].text) ? 0.02 : 0.06;
      const lines = 1 + best[j].lines;
      const cost = slack * slack + stop + best[j].cost;
      if (lines < best[i].lines || (lines === best[i].lines && cost < best[i].cost)) best[i] = { lines, cost, next: j };
    }
  }
  const out: string[] = [];
  for (let i = 0; i < n; i = best[i].next)
    out.push(
      list
        .slice(i, best[i].next)
        .map((u) => u.text)
        .join("")
        .trimEnd(),
    );
  return out;
}

/** The units that fit a slip `max` wide: a phrase wider than it in its pieces. */
export const fitting = (list: readonly string[], fits: (text: string) => boolean): string[] =>
  list.flatMap((u) => {
    if (u.length <= LONG || !CJK.test(u) || fits(u.trimEnd())) return [u];
    const whole = pieces(u);
    return whole.every((p) => fits(p.trimEnd())) ? whole : pieces(u, true);
  });
