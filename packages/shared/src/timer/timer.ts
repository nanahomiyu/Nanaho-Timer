/**
 * TypeScript wrappers for the shared Rust timer model
 * (`./core`, docs/core-contracts.md).
 */
import type { Boundaries } from "../contracts/dto";
import { core, type FrameRenderer } from "./core";

const C = core.constants();
export const PREP_DURATION_MS = C[0];
export const BATTLE_DURATION_MS = C[1];
export const OFFSET_MS_LIMIT = C[2];
export const MAX_OFFSETS = C[3];
export const CALIBRATION_MS_LIMIT = C[4];
export const CALIBRATION_STEP_MS = C[5];
export const FRAME_OFFSET_CAPACITY = C[6];
/** Every surface's default overlay fps, and what invalid input
 * degrades to. */
export const OVERLAY_FPS_DEFAULT = C[7];
export const OVERLAY_FPS_PRESETS: readonly number[] = Object.freeze(
  Array.from(C.slice(8)),
);

/** "00".."59" so offset readouts never format on the hot path. */
const TWO_DIGITS: readonly string[] = Array.from({ length: 60 }, (_, i) =>
  String(i).padStart(2, "0"),
);

export type Phase = "WAITING" | "PREP" | "BATTLE" | "DONE";
const PHASES: readonly Phase[] = ["WAITING", "PREP", "BATTLE", "DONE"];

export type { Boundaries };

/** `MM:SS:CC` (or `MM:SS`), centisecond snap, minutes grow past two digits. */
export function formatTimerCentiseconds(
  remainingMs: number,
  showCentiseconds = true,
): string {
  return core.formatTimer(remainingMs, showCentiseconds);
}

/** Two-digit "SS" readout of the timer state `offsetMs` from now. */
export function formatOffsetSeconds(
  remainingMs: number,
  offsetMs: number,
): string {
  return offsetLabel(core.offsetSeconds(remainingMs, offsetMs));
}

/** Seconds value (0-59) from the core to its two-digit label. */
export function offsetLabel(seconds: number): string {
  return TWO_DIGITS[seconds] ?? "00";
}

const shared = new core.FrameRenderer();

/** Phase + remaining at `nowUtcMs` for the battle these boundaries describe. */
export function classifyPhase(
  nowUtcMs: number,
  b: Pick<Boundaries, "battleStartUtcMs">,
): { phase: Phase; remainingMs: number } {
  shared.render(nowUtcMs, b.battleStartUtcMs, true);
  return {
    phase: PHASES[shared.phase()] ?? "DONE",
    remainingMs: shared.remainingMs(),
  };
}

/**
 * Per-frame renderer for the live overlays: `setOffsets` once, then one
 * `renderSnapped(now, battleStart, true)` per frame (snap + classify + format
 * in a single core call); `text()` only when it reports a change. Call
 * `free()` when the loop stops.
 */
export function createFrameRenderer(
  offsetsMs: readonly number[],
): FrameRenderer {
  const renderer = new core.FrameRenderer();
  renderer.setOffsets(Float64Array.from(offsetsMs));
  return renderer;
}

/** Snap a UTC millisecond reading to the nearest centisecond boundary. */
export function snapUtcMsToCentisecond(utcMs: number): number {
  return core.snapUtcMsToCentisecond(utcMs);
}

/** Canonical `hh:mm AM` text, or null outside the battle-time grammar. */
export function normalizeBattleTime(text: string): string | null {
  return core.normalizeBattleTime(text) ?? null;
}

/** `{ hour (0-23), minute }`, or null outside the grammar. */
export function parseBattleTime(
  text: string,
): { hour: number; minute: number } | null {
  const packed = core.parseBattleTime(text);
  return packed < 0
    ? null
    : { hour: Math.floor(packed / 60), minute: packed % 60 };
}

/** The next full hour after local wall-clock hour `localHour`. */
export function defaultBattleTime(localHour: number): string {
  return core.defaultBattleTime(localHour);
}

/** The core's "no instant" sentinel (i64 max; the binding saturates). A Date
 * outside the ECMAScript range is NaN, which must not reach the binding as 0. */
const UNREPRESENTABLE_MS = 2 ** 63;

/** Rollover rule over the host-resolved (yesterday, today, tomorrow) starts.
 * Non-finite candidates become the sentinel, which is never chosen. */
export function chooseBattleStartMs(
  candidates: readonly [number, number, number],
  nowMs: number,
): number {
  const c = (v: number) => (Number.isNaN(v) ? UNREPRESENTABLE_MS : v);
  return core.chooseBattleStartMs(
    c(candidates[0]),
    c(candidates[1]),
    c(candidates[2]),
    nowMs,
  );
}

/** Core cache rule: a start chosen at `computedAtMs` must be recomputed once
 * `nowMs` leaves `[computedAtMs, start + BATTLE]` (docs/core-contracts.md
 * section 3). */
export function scheduleNeedsRefresh(
  nowMs: number,
  computedAtMs: number,
  battleStartMs: number,
): boolean {
  return core.scheduleNeedsRefresh(nowMs, computedAtMs, battleStartMs);
}

/** Calibration rule; anything non-numeric degrades to 0. */
export function sanitizeCalibrationMs(value: unknown): number {
  const n = typeof value === "number" ? value : Number(value);
  return core.sanitizeCalibrationMs(n);
}

/** Frame grid (docs/core-contracts.md section 9) at display clock `utcMs`
 * (fractional ms) plus `leadMs`: the grid frame start, the snapped instant to
 * render, the next frame start and the (fractional) ms until it. */
export function frameTick(
  utcMs: number,
  leadMs: number,
  fps: number,
): { frameMs: number; renderMs: number; nextFrameMs: number; waitMs: number } {
  const [frameMs, renderMs, nextFrameMs, waitMs] = core.frameTick(
    utcMs,
    leadMs,
    fps,
  );
  return { frameMs, renderMs, nextFrameMs, waitMs };
}

/** Overlay fps rule: a preset as is, anything else (0, the retired smooth
 * value, included) the default (10). */
export function sanitizeOverlayFps(value: unknown): number {
  const n = typeof value === "number" ? value : Number(value);
  return core.sanitizeOverlayFps(n);
}

/** Whether one offset value is inside +-OFFSET_MS_LIMIT. */
export function offsetInRange(value: number): boolean {
  return core.offsetInRange(value);
}

/** Non-negative millisecond duration as `M:SS` (order tracker, not timer math). */
export function formatSecondsClock(ms: number): string {
  const totalSeconds = Math.floor(Math.max(ms, 0) / 1000);
  const minutes = Math.floor(totalSeconds / 60);
  const seconds = totalSeconds % 60;
  return `${minutes}:${TWO_DIGITS[seconds] ?? "00"}`;
}
