/**
 * Typing rules for the segmented battle-time field on all platforms.
 *
 *  - Hour 1-12, minute 0-59, each shown as two digits.
 *  - Type-ahead: a digit that cannot start a longer value completes the
 *    segment and focus moves on (hour 2-9, minute 6-9); otherwise the digit
 *    waits for a second one (hour "1" -> 10 / 11 / 12, minute "4" -> 40-49).
 *    A second digit that makes no valid value starts over with that digit.
 *  - A pending digit completes on blur (hour "1" -> 01, minute "4" -> 04);
 *    a lone hour "0" has no value and keeps the previous one.
 *  - Arrow keys / the wheel step by one and wrap (12 -> 01, 59 -> 00).
 */

import { parseBattleTime } from "./timer";

/** ASCII digits of typed text (an IME's full-width digits included). */
export const digitsOf = (text: string) =>
  text.normalize("NFKC").replace(/\D/g, "");

export type TimeSegment = "hour" | "minute";

export interface SegmentState {
  /** The committed value (hour 1-12, minute 0-59). */
  value: number;
  /** Digits typed and not yet complete ("" when none). */
  pending: string;
}

const RANGE: Record<TimeSegment, { min: number; max: number }> = {
  hour: { min: 1, max: 12 },
  minute: { min: 0, max: 59 },
};

const valid = (seg: TimeSegment, n: number) =>
  Number.isInteger(n) && n >= RANGE[seg].min && n <= RANGE[seg].max;

/** Could `prefix` still grow into a valid two-digit value? */
const canGrow = (seg: TimeSegment, prefix: string) => {
  for (let d = 0; d <= 9; d++) if (valid(seg, Number(prefix + d))) return true;
  return false;
};

/** One typed digit. `done`: the segment is complete (focus moves on). */
export function typeDigit(
  seg: TimeSegment,
  s: SegmentState,
  digit: number,
): { state: SegmentState; done: boolean } {
  const d = String(digit);
  if (s.pending) {
    const n = Number(s.pending + d);
    if (valid(seg, n)) return { state: { value: n, pending: "" }, done: true };
    // no two-digit value: start over with this digit
    return typeDigit(seg, { ...s, pending: "" }, digit);
  }
  if (canGrow(seg, d)) return { state: { ...s, pending: d }, done: false };
  if (valid(seg, digit))
    return { state: { value: digit, pending: "" }, done: true };
  return { state: s, done: false };
}

/** Completes a pending digit (blur, Enter, leaving the segment). */
export function settle(seg: TimeSegment, s: SegmentState): SegmentState {
  if (!s.pending) return s;
  const n = Number(s.pending);
  return { value: valid(seg, n) ? n : s.value, pending: "" };
}

/** Arrow keys / the wheel: one step, wrapping at the ends. */
export function stepSegment(
  seg: TimeSegment,
  value: number,
  delta: number,
): number {
  const { min, max } = RANGE[seg];
  const span = max - min + 1;
  return ((((value - min + delta) % span) + span) % span) + min;
}

/** What the segment shows: the pending digit alone, else two digits. */
export function segmentText(s: SegmentState): string {
  return s.pending || String(s.value).padStart(2, "0");
}

export const pad2 = (n: number) => String(n).padStart(2, "0");

export type Meridiem = "AM" | "PM";

export interface BattleTimeParts {
  /** 1-12. */
  hour: number;
  minute: number;
  meridiem: Meridiem;
}

/** A battle time's three fields, or null outside the core's grammar. */
export function splitBattleTime(text: string): BattleTimeParts | null {
  const t = parseBattleTime(text);
  return t && clockParts(t.hour, t.minute);
}

/** The stored form, "hh:mm AM". */
export function joinBattleTime(p: BattleTimeParts): string {
  return `${pad2(p.hour)}:${pad2(p.minute)} ${p.meridiem}`;
}

/** The stored form of a local wall-clock instant. */
export function localBattleTime(utcMs: number): string {
  const d = new Date(utcMs);
  return joinBattleTime(clockParts(d.getHours(), d.getMinutes()));
}

function clockParts(hour24: number, minute: number): BattleTimeParts {
  return {
    hour: hour24 % 12 || 12,
    minute,
    meridiem: hour24 >= 12 ? "PM" : "AM",
  };
}
