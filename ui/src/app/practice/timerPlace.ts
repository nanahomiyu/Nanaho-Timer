/**
 * Save the top-left corner in viewport pixels and the box width so
 * a change of size preserves the horizontal centre. Browser practice
 * shares the floating timer's position. The desktop practice window
 * keeps a separate spot because it uses its own coordinate space.
 * Shrink the user's preferred scale only as much as the field requires.
 */
import { clampBoxX, clampBoxY, shrinkScale } from "@nanaho/shared/surface";

export interface Spot {
  /** Left edge, px from the stage's left. */
  x: number;
  /** Top edge, px from the stage's top. */
  y: number;
  /** Box width when saved: the centre survives a width change. */
  w?: number | undefined;
}

/** Position shared with the browser overlay. */
export const WEB_OVERLAY_POS_KEY = "nanaho.web.overlay-pos.v1";
/** Position within the desktop practice window. */
export const DESKTOP_SPOT_KEY = "nanaho.practice.timer-spot.v1";
/** Notify a mounted overlay after a position change. */
export const OVERLAY_SPOT_EVENT = "nanaho:overlay-spot";

/** The browser overlay's default: top centre, 16 px down. */
export const BROWSER_TOP = 16;
/** The desktop overlay window's default: top centre, 10 px down. */
export const DESKTOP_TOP = 10;

export interface TimerLayout {
  factor: number;
  width: number;
  height: number;
  left: number;
  top: number;
}

/** The timer's box in the stage `room` for a surface measuring `box` at 100 %,
 * at `spot`, or when none is saved at the overlay's default (centred,
 * `defaultTop` px down). `webFontPx`: the digits' size in the browser, whose
 * live timer keeps a margin at every edge; null on the desktop. */
export function layoutTimer(
  spot: Spot | null,
  room: { w: number; h: number },
  box: { w: number; h: number },
  defaultTop: number,
  webFontPx: number | null = null,
): TimerLayout {
  // The box is zero until the surface reports its size.
  box = { w: Math.max(1, box.w), h: Math.max(1, box.h) };
  const factor =
    webFontPx === null
      ? Math.max(0, Math.min(1, room.w / box.w, room.h / box.h))
      : shrinkScale(box, room, webFontPx);
  const width = box.w * factor;
  const height = box.h * factor;
  const left = clampBoxX(
    spot
      ? spot.x + ((spot.w && spot.w > 0 ? spot.w : width) - width) / 2
      : (room.w - width) / 2,
    width,
    room.w,
  );
  const y = spot ? spot.y : defaultTop;
  const top =
    webFontPx === null
      ? Math.min(Math.max(y, 0), Math.max(0, room.h - height))
      : clampBoxY(y, height, room.h);
  return { factor, width, height, left, top };
}

/** Register the patch sink from the lazy practice chunk so importing
 * the position helpers alone never loads the practice WASM. */
let desktopSpotPatcher: ((spot: Spot) => void) | null = null;
export function setDesktopSpotPatcher(fn: ((spot: Spot) => void) | null): void {
  desktopSpotPatcher = fn;
}

/** The desktop spot as the host holds it, once read: `localStorage` may be
 * full, denied or older. `undefined` resets back to localStorage. */
let hostSpot: Spot | null | undefined;
export function holdSpot(value: unknown): void {
  hostSpot = value === undefined ? undefined : validSpot(value);
}

/** How often this page has stored a place. */
let writes = 0;
export const spotWrites = (): number => writes;

function validSpot(value: unknown): Spot | null {
  const p = value as Partial<Spot> | null | undefined;
  if (!p || !Number.isFinite(p.x) || !Number.isFinite(p.y)) return null;
  return {
    x: p.x!,
    y: p.y!,
    w: Number.isFinite(p.w) && (p.w ?? 0) > 0 ? p.w : undefined,
  };
}

/** Spots `localStorage` refused: they last for this page. */
const held = new Map<string, Spot>();

/** A saved spot, or null when nothing valid is saved (never writes). */
export function readSpot(key: string): Spot | null {
  if (key === DESKTOP_SPOT_KEY && hostSpot !== undefined) return hostSpot;
  const kept = held.get(key);
  if (kept) return kept;
  try {
    return validSpot(JSON.parse(localStorage.getItem(key) ?? "null"));
  } catch {
    return null;
  }
}

/** Stores `spot` in the overlay's own format and tells a mounted overlay. */
export function writeSpot(key: string, spot: Spot): void {
  writes++;
  const value = {
    x: Math.round(spot.x),
    y: Math.round(spot.y),
    w: spot.w && spot.w > 0 ? Math.round(spot.w) : undefined,
  };
  try {
    localStorage.setItem(key, JSON.stringify(value));
    held.delete(key);
  } catch {
    held.set(key, value);
  }
  if (key === DESKTOP_SPOT_KEY) {
    if (desktopSpotPatcher) {
      holdSpot(value);
      desktopSpotPatcher(value);
    } else {
      const patch = window.pywebview?.api?.patch_practice_records;
      if (typeof patch === "function") {
        holdSpot(value);
        void patch({ kind: "timerSpot", spot: value }).catch((err) =>
          console.error("practice spot save failed", err),
        );
      }
    }
  }
  window.dispatchEvent(new Event(OVERLAY_SPOT_EVENT));
}

/** Forgets the browser overlay's spot: it goes back to its default place. */
export function resetWebSpot(): void {
  held.delete(WEB_OVERLAY_POS_KEY);
  try {
    localStorage.removeItem(WEB_OVERLAY_POS_KEY);
  } catch {
    /* storage is denied: nothing was kept there */
  }
  window.dispatchEvent(new Event(OVERLAY_SPOT_EVENT));
}
