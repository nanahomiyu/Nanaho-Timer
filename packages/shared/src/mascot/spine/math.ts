/**
 * The clean-room Spine player: original implementation of the Spine 3.6 JSON
 * format, not derived from Esoteric runtimes. Plain 2D affine math in
 * degrees (the unit the format stores) with no dependencies.
 */

const RAD = Math.PI / 180;

export const cosDeg = (deg: number): number => Math.cos(deg * RAD);
export const sinDeg = (deg: number): number => Math.sin(deg * RAD);
export const toDeg = (rad: number): number => rad / RAD;
export const toRad = (deg: number): number => deg * RAD;

/** An angle in degrees brought into [-180, 180] (half turns round toward -180). */
export function wrapDeg(deg: number): number {
  return deg - 360 * Math.round(deg / 360);
}

/** An angle in radians brought into [-PI, PI]. */
export function wrapRad(rad: number): number {
  if (rad > Math.PI) return rad - 2 * Math.PI;
  if (rad < -Math.PI) return rad + 2 * Math.PI;
  return rad;
}

/** -1, 0 or 1. */
export const sign = (v: number): number => (v > 0 ? 1 : v < 0 ? -1 : 0);

/** A colour with straight (not premultiplied) channels in 0..1. */
export interface Rgba {
  r: number;
  g: number;
  b: number;
  a: number;
}

/** "rrggbbaa" (the format's colour notation) to channels in 0..1. */
export function parseColor(hex: string | undefined): Rgba {
  if (hex === undefined) return { r: 1, g: 1, b: 1, a: 1 };
  if (!/^[0-9a-fA-F]{8}$/.test(hex))
    throw new SpineFormatError(`colour "${hex}" is not rrggbbaa`);
  const ch = (i: number) => parseInt(hex.slice(i * 2, i * 2 + 2), 16) / 255;
  return { r: ch(0), g: ch(1), b: ch(2), a: ch(3) };
}

/** Thrown at load for anything the data uses that this player does not implement. */
export class SpineFormatError extends Error {
  constructor(message: string) {
    super(`spine: ${message}`);
    this.name = "SpineFormatError";
  }
}
