/**
 * Where she is touched: her traced silhouette (a grid of rectangles over her
 * box), her box on the page against the world her rig lives in, and how far a
 * press may travel and still be a tap. Which part a point belongs to, and
 * what a tap does, are the host's.
 */

/** Her silhouette: [x, y, w, h] rectangles in a w x h grid over her box. */
export interface HitMask {
  w: number;
  h: number;
  rects: [number, number, number, number][];
}

/** Whether the point at fractions (u, v) of her box, from its top left, is on her silhouette. */
export function onMask(
  hit: HitMask | undefined,
  u: number,
  v: number,
): boolean {
  if (!hit || !(hit.w > 0 && hit.h > 0) || !Array.isArray(hit.rects))
    return false;
  if (!(u >= 0 && u < 1 && v >= 0 && v < 1)) return false;
  const x = u * hit.w;
  const y = v * hit.h;
  return hit.rects.some(
    ([l, t, w, h]) => x >= l && x < l + w && y >= t && y < t + h,
  );
}

/** Per mask row, the leftmost x her silhouette reaches (Infinity: an empty row). */
export function maskLeft(hit: HitMask | undefined): number[] | null {
  if (!hit || !(hit.w > 0) || !(hit.h > 0)) return null;
  const left = new Array<number>(hit.h).fill(Infinity);
  for (const [x, y, , h] of hit.rects)
    for (let r = Math.max(0, y); r < Math.min(hit.h, y + h); r++)
      if (x < left[r]) left[r] = x;
  return left;
}

/**
 * Her silhouette as one SVG path. A nonzero fill joins the rectangles into
 * one native target, including when the finger crosses a seam.
 */
export function maskPath(hit: HitMask | undefined): string | undefined {
  return hit?.rects
    .map(([x, y, w, h]) => `M${x} ${y}h${w}v${h}h-${w}Z`)
    .join("");
}

export interface Box {
  left: number;
  top: number;
  width: number;
  height: number;
}

/** A world rectangle (skeleton units, y up). */
export interface WorldRect {
  readonly x: number;
  readonly y: number;
  readonly width: number;
  readonly height: number;
}

/** A page point (y down) in the world her box shows. */
export function pageToWorld(
  box: Box,
  view: WorldRect,
  x: number,
  y: number,
): { x: number; y: number } {
  return {
    x: view.x + ((x - box.left) / box.width) * view.width,
    y: view.y + (1 - (y - box.top) / box.height) * view.height,
  };
}

/** Where a world point is on the page. */
export function worldToPage(
  box: Box,
  view: WorldRect,
  x: number,
  y: number,
): { x: number; y: number } {
  return {
    x: box.left + ((x - view.x) / view.width) * box.width,
    y: box.top + (1 - (y - view.y) / view.height) * box.height,
  };
}

/** A press that travels further than this (CSS px) is a drag or a scroll. */
const TAP_SLOP_PX = 10;

export function dragged(
  from: Pick<PointerEvent, "clientX" | "clientY">,
  to: Pick<PointerEvent, "clientX" | "clientY">,
): boolean {
  return (
    Math.hypot(to.clientX - from.clientX, to.clientY - from.clientY) >
    TAP_SLOP_PX
  );
}
