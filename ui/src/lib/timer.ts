/**
 * TypeScript ports of the cross-platform timer-format contract.
 *
 * Reference implementation: `src/allb_timer/core/simple_timer.py`
 * (`format_timer_centiseconds`, `format_offset_seconds`) and
 * `core/orders.py` (`format_seconds_clock`).
 *
 * `Math.floor(x / n)` has the same floor semantics as Python `//` for
 * all integers (including negatives), so the snap arithmetic transfers
 * directly.
 */

export const BATTLE_DURATION_MS = 900_000;
export const OFFSET_MS_LIMIT = 3_600_000;
export const MAX_OFFSETS = 2;
// Manual-calibration bounds — mirror of `core/simple_timer.py`
// (`CALIBRATION_MS_LIMIT`, `CALIBRATION_STEP_MS`). Signed ms nudge to the
// displayed time; Python is authoritative and re-snaps/clamps server-side.
export const CALIBRATION_MS_LIMIT = 1_000;
export const CALIBRATION_STEP_MS = 5;
// Overlay render-rate cap presets — mirror of `core/simple_timer.py`
// (`OVERLAY_FPS_SMOOTH`, `OVERLAY_FPS_PRESETS`). `0` = smooth (render the
// rAF loop at the display refresh, no throttle); a preset caps redraws.
export const OVERLAY_FPS_SMOOTH = 0;
export const OVERLAY_FPS_PRESETS = [10, 15, 30, 60, 120] as const;

const pad2 = (n: number): string => String(n).padStart(2, "0");

/** `MM:SS:CC` with centisecond snap `(remaining_ms + 5) // 10`. */
export function formatTimerCentiseconds(remainingMs: number): string {
  const totalCentiseconds = Math.max(Math.floor((remainingMs + 5) / 10), 0);
  const minutes = Math.floor(totalCentiseconds / 6000);
  const rest = totalCentiseconds % 6000;
  const seconds = Math.floor(rest / 100);
  const centiseconds = rest % 100;
  return `${pad2(minutes)}:${pad2(seconds)}:${pad2(centiseconds)}`;
}

/** Two-digit "SS" readout of the timer state `offsetMs` from now. */
export function formatOffsetSeconds(
  remainingMs: number,
  offsetMs: number,
): string {
  const offsettedMs = remainingMs - offsetMs;
  if (offsettedMs <= 0) return "00";
  const totalCentiseconds = Math.floor((offsettedMs + 5) / 10);
  const seconds = Math.floor((totalCentiseconds % 6000) / 100);
  return pad2(seconds);
}

/** Non-negative millisecond duration as `M:SS` (order tracker). */
export function formatSecondsClock(ms: number): string {
  const totalSeconds = Math.floor(Math.max(ms, 0) / 1000);
  const minutes = Math.floor(totalSeconds / 60);
  const seconds = totalSeconds % 60;
  return `${minutes}:${pad2(seconds)}`;
}

type Phase = "WAITING" | "PREP" | "BATTLE" | "DONE";

export interface Boundaries {
  battleTime: string;
  prepStartUtcMs: number;
  battleStartUtcMs: number;
  battleEndUtcMs: number;
  tzLabel: string;
  tzIana: string;
  tzOffsetMinutes: number;
  /** Pool family auto-detection would pick for this zone ("hk"/"cn"/…/"auto"). */
  detectedRegion: string;
}

/**
 * Phase + remaining from absolute boundaries — mirrors the legacy
 * overlay's cached-boundary fast path (three comparisons, one subtract).
 * `nowUtcMs` should already be centisecond-snapped by the caller.
 */
export function classifyPhase(
  nowUtcMs: number,
  b: Pick<Boundaries, "prepStartUtcMs" | "battleStartUtcMs" | "battleEndUtcMs">,
): { phase: Phase; remainingMs: number } {
  if (nowUtcMs < b.prepStartUtcMs) {
    return {
      phase: "WAITING",
      remainingMs: Math.floor(b.prepStartUtcMs - nowUtcMs),
    };
  }
  if (nowUtcMs < b.battleStartUtcMs) {
    return {
      phase: "PREP",
      remainingMs: Math.floor(b.battleStartUtcMs - nowUtcMs),
    };
  }
  if (nowUtcMs < b.battleEndUtcMs) {
    return {
      phase: "BATTLE",
      remainingMs: Math.floor(b.battleEndUtcMs - nowUtcMs),
    };
  }
  return { phase: "DONE", remainingMs: 0 };
}

/** Snap a UTC millisecond reading to the nearest centisecond boundary.
 * Floor-of-(x+5) mirrors Python `snap_utc_ns_to_centisecond`'s integer
 * round-half-up exactly (Math.round would round half-away-from-zero,
 * which can disagree by one centisecond at the boundary). */
export function snapUtcMsToCentisecond(utcMs: number): number {
  return Math.floor((utcMs + 5) / 10) * 10;
}
