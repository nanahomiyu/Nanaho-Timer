/**
 * Per-face timer metrics (`assets/fonts/timer-metrics.json`, generated from
 * the timer TTFs; a plain JSON file so the Android and Apple surfaces can
 * box their digits by the same numbers). A live surface
 * boxes the digits by their ink, not by the font's line box: the faces'
 * line boxes differ widely (Overpass Mono's tall ascent leaves its digits
 * high in a 1 em line, DSEG has no descent), so one padding never looked
 * the same on every face.
 *
 * All values are fractions of the em, baseline-relative (y up), except
 * where noted. Where the baseline sits inside a line box depends on the
 * engine and OS (hhea, typo or win metrics), so it is measured at run time
 * (`TimerSurface`'s baseline probe), never derived from these numbers.
 */
import doc from "../../../../ui/src/assets/fonts/timer-metrics.json";

interface Ink {
  xMin: number;
  yMin: number;
  xMax: number;
  yMax: number;
}
interface RawFace {
  unitsPerEm: number;
  digitAdvance: number;
  digits: Ink;
  colon: Ink;
}

export interface FaceBox {
  /** Digit ink above the baseline (em). */
  inkTop: number;
  /** Digit ink below the baseline (em, positive = below). */
  inkBottom: number;
  /** Smallest left side bearing of the ten digits (em). */
  inkLeft: number;
  /** Smallest right side bearing of the ten digits (em). */
  inkRight: number;
  /** Colon nudge in colon em (the colon is drawn at 0.9 em), negative =
   * up: puts the colon's ink centre on the digits' ink centre. */
  colonDy: number;
}

/** The size the colon is drawn at, relative to the digits (surface.css). */
export const COLON_SCALE = 0.9;

const faces = (doc as { faces: Record<string, RawFace> }).faces;

function box(f: RawFace): FaceBox {
  const em = (v: number) => v / f.unitsPerEm;
  const digitMid = em(f.digits.yMax + f.digits.yMin) / 2;
  const colonMid = (em(f.colon.yMax + f.colon.yMin) / 2) * COLON_SCALE;
  return {
    inkTop: em(f.digits.yMax),
    inkBottom: -em(f.digits.yMin),
    inkLeft: Math.max(em(f.digits.xMin), 0),
    inkRight: Math.max(em(f.digitAdvance - f.digits.xMax), 0),
    colonDy: -(digitMid - colonMid) / COLON_SCALE,
  };
}

const cache = new Map<string, FaceBox>();

/** Ink box of a timer face id (unknown ids: Inter, the default face). */
export function faceBox(font: string): FaceBox {
  let b = cache.get(font);
  if (!b) {
    b = box(faces[font] ?? faces.inter);
    cache.set(font, b);
  }
  return b;
}

export const TIMER_FACE_IDS = Object.keys(faces);
