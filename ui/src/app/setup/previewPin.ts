/** Room between the pinned strip and the scrolling area's top edge. */
export const PIN_GAP = 8;

export interface Pin {
  top: number;
  left: number;
  width: number;
  height: number;
}

/** Pinned from the moment the slot's top would scroll out, all the way to the
 * footer. The slot keeps the full stage's height, so the strip only ever
 * covers the slot. */
export function pinFor(
  slot: DOMRect,
  areaTop: number,
  height: number,
): Pin | null {
  if (!slot.width || !slot.height || slot.top >= areaTop) return null;
  return {
    top: areaTop + PIN_GAP,
    left: slot.left,
    width: slot.width,
    height,
  };
}
