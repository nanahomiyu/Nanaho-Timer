/**
 * Coercions of stored or typed timer settings, over the core's rules. Each
 * field stands alone: a bad value falls back without touching its siblings.
 */
import {
  MAX_OFFSETS,
  OVERLAY_FPS_DEFAULT,
  offsetInRange,
  sanitizeCalibrationMs,
  sanitizeOverlayFps,
} from "./timer";

export const SCALE_MIN_PCT = 50;
export const SCALE_MAX_PCT = 300;
export const SCALE_DEFAULT_PCT = 100;

/** Timer Size: a whole percent within 50-300; not a number, 100. */
export function sanitizeOverlayScale(value: unknown): number {
  if (typeof value !== "number" || !Number.isFinite(value))
    return SCALE_DEFAULT_PCT;
  return Math.max(SCALE_MIN_PCT, Math.min(SCALE_MAX_PCT, Math.round(value)));
}

/** One offset field: whole ms in range, else null (an empty field). */
export function sanitizeOffsetField(value: unknown): number | null {
  return Number.isInteger(value) && offsetInRange(value as number)
    ? (value as number)
    : null;
}

/** A stored offset list: whole ms, bad entries dropped, at most six. */
export function sanitizeOffsets(raw: unknown): number[] {
  if (!Array.isArray(raw)) return [];
  return raw
    .map((v) => (typeof v === "number" ? Math.trunc(v) : NaN))
    .filter((v) => Number.isFinite(v) && offsetInRange(v))
    .slice(0, MAX_OFFSETS);
}

export const sanitizeStoredCalibration = (raw: unknown): number =>
  typeof raw === "number" ? sanitizeCalibrationMs(raw) : 0;

/** Stored fps: a preset as is; anything else (a 1.2.x smooth 0 included) the
 * default. */
export const sanitizeStoredFps = (raw: unknown): number =>
  typeof raw === "number" ? sanitizeOverlayFps(raw) : OVERLAY_FPS_DEFAULT;

/** The offsets a live timer shows: none with Advanced Mode off, else the
 * filled fields in order, at most six. */
export function effectiveOffsets(
  advanced: boolean,
  offsets: readonly (number | null)[],
): number[] {
  if (!advanced) return [];
  return offsets.filter((o): o is number => o !== null).slice(0, MAX_OFFSETS);
}
