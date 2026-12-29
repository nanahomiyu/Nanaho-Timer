/**
 * Fitting a floating timer into its viewport. Plain geometry: the desktop
 * practice screen and the browser overlay share it, so this module imports
 * nothing.
 */

/** The box never gets closer than this to a viewport edge while it fits: on a
 * phone a large Timer Size, six offsets or a far-out battle's long minutes
 * field shrink the digits instead of running off. */
export const VIEWPORT_MARGIN = 8;

/** The scale at which a measured box just fits a room (1 until measured).
 * Draw it as a transform, which leaves the measured box alone. Never turn it
 * into another digit size: the box is not exactly proportional to its digits
 * (whole px, least sizes), so the next measurement can ask for the last size
 * again, without end. */
export function fillScale(
  box: { w: number; h: number },
  room: { w: number; h: number },
): number {
  if (box.w <= 0 || box.h <= 0) return 1;
  return Math.max(0, Math.min(room.w / box.w, room.h / box.h));
}

/** The scale of a floating timer in a page: its own size, or as much less as
 * keeps it between the margins, down to digits of 8 px. */
export function shrinkScale(
  box: { w: number; h: number },
  viewport: { w: number; h: number },
  fontPx: number,
): number {
  const room = {
    w: viewport.w - 2 * VIEWPORT_MARGIN,
    h: viewport.h - 2 * VIEWPORT_MARGIN,
  };
  return Math.min(1, Math.max(8 / fontPx, fillScale(box, room)));
}

/** How much to shrink a whole measured box so all of it shows in a window the
 * host could not make as large as asked; 1 when it fits. The host rounds the
 * window to whole physical pixels, so one px short still fits. */
export function fitScale(
  box: { w: number; h: number },
  viewport: { w: number; h: number },
): number {
  const side = (size: number, room: number) =>
    size > 0 && room > 0 && size > room + 1 ? room / size : 1;
  return Math.min(side(box.w, viewport.w), side(box.h, viewport.h));
}

/** The box's left edge kept on screen: inside the margins when the box
 * fits between them (a width change re-centres it, which can push it past
 * an edge), else as far on screen as it goes. */
export function clampBoxX(x: number, width: number, viewportW: number): number {
  const lo = VIEWPORT_MARGIN;
  const hi = viewportW - width - VIEWPORT_MARGIN;
  if (hi >= lo) return Math.min(Math.max(x, lo), hi);
  return Math.min(Math.max(x, 0), Math.max(viewportW - width, 0));
}

/** The box's top edge kept inside the margins, so a place saved in a taller
 * window stays reachable. A box taller than the viewport starts at the top
 * margin: its digits, at its top, stay in view. */
export function clampBoxY(
  y: number,
  height: number,
  viewportH: number,
): number {
  const hi = Math.max(VIEWPORT_MARGIN, viewportH - height - VIEWPORT_MARGIN);
  return Math.min(Math.max(y, VIEWPORT_MARGIN), hi);
}
