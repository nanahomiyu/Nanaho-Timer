/**
 * The room at the end of the setup scroll (--mascot-room, setup.css): how far
 * below the last control the page must end so that, at the bottom of the
 * scroll, every control sits above the band her silhouette covers.
 *
 * Pure, so it can be pinned without layout. Two rules keep it from feeding a
 * ResizeObserver loop (the room is padding inside the observed column):
 * - sub-pixel stable: the scroller's scrollHeight is a whole number while
 *   rects are fractional, so the distance from the footer to the page end is
 *   kept until it moves by a whole pixel; a column whose height animates
 *   through fractions (the preview stage) then gives the same room every frame;
 * - room-independent: the result never depends on the room already applied,
 *   so applying it does not change it.
 */

import type { HitMask } from "./mascotModel";

/** The shoes occupy the bottom tenth of the mask. Using the canvas (or
 * the skirt) would lift her long after both feet cleared the dock. */
export function dockClearance(
  hit: HitMask,
  box: Pick<DOMRect, "left" | "width">,
  dock: Pick<DOMRect, "left" | "right" | "height">,
  dockBottom: number,
): number {
  const scale = box.width / hit.w;
  const overDock = hit.rects.some(
    ([x, y, w, h]) =>
      y + h > hit.h * 0.9 &&
      box.left + x * scale < dock.right &&
      box.left + (x + w) * scale > dock.left,
  );
  return overDock ? dock.height + dockBottom : 0;
}

/** Clear space kept between the last control and her silhouette at the bottom of the scroll. */
export const ROOM_MARGIN_PX = 8;
/** Float noise allowed before a fraction counts as another pixel. */
const EPS_PX = 1e-3;

export interface RoomMeasure {
  /** Height of her band above the window's bottom (0: she stands beside the column). */
  band: number;
  /** Viewport y of the bottom of the last control (-Infinity: none). */
  lastBottom: number;
  /** Viewport y of the footer's bottom edge, the room (its padding) included. */
  footBottom: number;
  /** Viewport y where the scroll content ends (from scrollHeight, whole pixels), the room included. */
  pageEnd: number;
  /** The room currently applied (px). */
  room: number;
}

/**
 * The room the page needs and the footer-to-end tail used for it. Pass the
 * previous call's tail back in: it is kept while the new reading is within a
 * pixel of it (rounding noise), replaced when the layout below really moved.
 */
export function mascotRoom(
  m: RoomMeasure,
  prevTail: number | null,
): { room: number; tail: number } {
  const read = m.pageEnd - m.footBottom;
  const tail =
    prevTail !== null && Math.abs(read - prevTail) < 1 ? prevTail : read;
  if (!(m.band > 0) || m.lastBottom === -Infinity) return { room: 0, tail };
  // Where the page ends without the room, measured from the last control.
  const gap = m.footBottom - m.room - m.lastBottom + tail;
  return {
    room: Math.max(0, Math.ceil(m.band + ROOM_MARGIN_PX - gap - EPS_PX)),
    tail,
  };
}
