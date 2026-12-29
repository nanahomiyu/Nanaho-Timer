/**
 * Reveal one character every REVEAL_MS. While text appears, the mouth
 * cycles through MOUTH_STEPS and then rests. During playback the voice
 * track controls the mouth instead, even for a short opening cue. A line
 * marked "shut" keeps the mouth closed throughout.
 *
 * Use elapsed milliseconds and a count of visible code points (excluding
 * newlines) so line breaks add no delay. The step index determines the
 * timing variation so redrawing a frame always gives the same pose.
 */
import type { MouthKey } from "./pose";

/** Milliseconds between visible characters. */
export const REVEAL_MS = 25;
/** Her mouth's steps while the text appears, repeating; 1 is the talking shape's least opening. */
export const MOUTH_STEPS: readonly MouthKey[] = [1, 2, 3, 1, 2];
/** Each step lasts MOUTH_STEP_MIN_MS + (0 .. MOUTH_STEP_SPREAD - 1) ms (0.8 to 1.4 of 100 ms). */
export const MOUTH_STEP_MIN_MS = 80;
export const MOUTH_STEP_SPREAD = 61;

const NEWLINE = 10;

/** Characters that show (code points, newlines excluded). */
export function talkLength(text: string): number {
  let n = 0;
  for (const ch of text) if (ch.codePointAt(0) !== NEWLINE) n++;
  return n;
}

/** When the reveal is over and her mouth closes (ms after the start). */
export function talkEndMs(len: number): number {
  return len * REVEAL_MS;
}

/** Characters shown `ms` after the start: the first at once, then one every REVEAL_MS. */
export function revealCount(ms: number, len: number): number {
  if (ms < 0 || len <= 0) return 0;
  return Math.min(len, Math.floor(ms / REVEAL_MS) + 1);
}

/** How long her mouth's step `i` lasts (ms). */
export function mouthStepMs(i: number): number {
  const h = Math.imul(i + 1, 0x9e3779b1) >>> 0;
  return MOUTH_STEP_MIN_MS + ((h >>> 16) % MOUTH_STEP_SPREAD);
}

/** Her mouth `ms` after the start of a line of `len` characters typing out (at rest outside the reveal). */
export function textMouth(ms: number, len: number): MouthKey {
  if (ms < 0 || ms >= talkEndMs(len)) return 0;
  let start = 0;
  for (let i = 0; ; i++) {
    start += mouthStepMs(i);
    if (ms < start) return MOUTH_STEPS[i % MOUTH_STEPS.length];
  }
}

/** UTF-16 index in `text` after its first `count` shown characters (newlines are not counted). */
export function revealCut(text: string, count: number): number {
  if (count <= 0) return 0;
  let n = 0;
  let i = 0;
  for (const ch of text) {
    i += ch.length;
    if (ch.codePointAt(0) !== NEWLINE && ++n === count) break;
  }
  return i;
}

/* ----------------------------------------------------------- mouth tracks */

/**
 * A mouth track: one character per 1/30 s, the mouth key her face shows then
 * ("0" her rest mouth, "1" to "3" the talking shape's openings).
 */
export const TRACK_RATE = 30;

/** Minimum RMS level in dB relative to full scale for mouth movement. */
export const VOICE_HEARD_DB = -40;

/**
 * The mouth follows the level of the mono samples. Each audible stretch
 * starts at the first mouth shape and silence returns it to rest. Step
 * durations follow a single sequence across the whole clip, so hosts
 * can read the same track without analysing the audio during playback.
 */
export function voiceTrack(samples: ArrayLike<number>, rate: number): string {
  const per = rate / TRACK_RATE;
  const heard = 10 ** (VOICE_HEARD_DB / 10);
  let out = "";
  /** The step's place in the cycle (-1: not heard), its end (ms), and the steps so far. */
  let at = -1;
  let until = 0;
  let steps = 0;
  for (let f = 0; f * per < samples.length; f++) {
    const from = Math.floor(f * per);
    const to = Math.min(samples.length, Math.floor((f + 1) * per));
    let sum = 0;
    for (let i = from; i < to; i++) sum += samples[i] * samples[i];
    const ms = (f * 1000) / TRACK_RATE;
    if (sum < heard * (to - from)) at = -1;
    else if (at < 0 || ms >= until) {
      until = (at < 0 ? ms : until) + mouthStepMs(steps++);
      at++;
    }
    out += at < 0 ? 0 : MOUTH_STEPS[at % MOUTH_STEPS.length];
  }
  return out;
}

/** Her mouth `t` seconds into a track: at rest before and after it. */
export function mouthAt(track: string, t: number): MouthKey {
  if (t < 0) return 0;
  const k = track.charCodeAt(Math.floor(t * TRACK_RATE)) - 48;
  return k === 1 || k === 2 || k === 3 ? k : 0;
}

/**
 * The track of a line with no recording, for a host that shows its pages whole:
 * her mouth moves as if each page typed out from its start (`starts`, s).
 */
export function textTrack(
  pages: readonly string[],
  starts: readonly number[],
): string {
  let out = "";
  pages.forEach((page, i) => {
    const len = talkLength(page);
    const from = Math.round((starts[i] ?? 0) * TRACK_RATE);
    out = out.slice(0, from).padEnd(from, "0");
    for (let f = 0; (f * 1000) / TRACK_RATE < talkEndMs(len); f++)
      out += textMouth((f * 1000) / TRACK_RATE, len);
  });
  return out;
}

/* ----------------------------------------------------------------- pages */

/** Subtitle page shown `t` seconds into a line (`turns`: when each page after the first starts). */
export function pageAt(turns: readonly number[], t: number): number {
  let k = 0;
  while (k < turns.length && t >= turns[k]) k++;
  return k;
}

/** Reading time for a page (s): a floor, then about 9 CJK or 16 Latin characters a second. */
export function readTime(text: string): number {
  const cjk = (text.match(/[\u3000-\u9fff\uff00-\uffef]/g) ?? []).length;
  const rest = text.length - cjk;
  return Math.min(7, Math.max(2.2, 0.9 + cjk / 9 + rest / 16));
}

/** When each page of an unvoiced line starts (s), every page up for its reading time. */
export function readStarts(pages: readonly string[]): number[] {
  const out: number[] = [];
  let at = 0;
  for (const page of pages) {
    out.push(at);
    at += readTime(page);
  }
  return out;
}

/**
 * When each page starts for a voiced line of `duration` s with `pauses`:
 * pages are given time by their length, each turn moved to the nearest
 * pause within 1.2 s.
 */
export function pageTimes(
  pages: readonly string[],
  duration: number,
  pauses: readonly number[],
): number[] {
  const len = pages.map((p) => Math.max(1, p.length));
  const total = len.reduce((a, b) => a + b, 0);
  const out = [0];
  let acc = 0;
  for (let i = 0; i < pages.length - 1; i++) {
    acc += len[i];
    const ideal = (acc / total) * duration;
    const after = out[out.length - 1] + 0.6;
    let best = ideal;
    let gap = 1.2;
    for (const p of pauses) {
      const d = Math.abs(p - ideal);
      if (d < gap && p > after) {
        gap = d;
        best = p;
      }
    }
    out.push(Math.max(after, best));
  }
  return out;
}
