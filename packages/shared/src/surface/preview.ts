/**
 * The setup preview uses the same demo battle and sizing rules on
 * every platform.
 */
import { BATTLE_DURATION_MS } from "../timer/timer";

/** A repeating PREP lead-in (2:30) and battle (15:00), matching Apple PreviewDemo. */
export const PREVIEW_DEMO_LEAD_MS = 150_000;
export const PREVIEW_DEMO_LOOP_MS = PREVIEW_DEMO_LEAD_MS + BATTLE_DURATION_MS;

export function previewDemoStart(anchorMs: number, nowMs: number): number {
  const elapsed = Math.max(0, nowMs - anchorMs);
  return (
    anchorMs +
    (elapsed - (elapsed % PREVIEW_DEMO_LOOP_MS)) +
    PREVIEW_DEMO_LEAD_MS
  );
}

export interface PreviewSizeInput {
  stageW: number;
  /** The height something else fixes (pinned strip, sheet), else null. */
  stageH: number | null;
  /** The timer's box at 100 %, with its offsets and aids, and as wide as it
   * is with the centiseconds: hiding them never changes the digits' size. */
  faceW: number;
  faceH: number;
  /** The width really shown, for the map's bar alone (default `faceW`). */
  shownW?: number;
  /** The screen the timer floats over, in logical px. */
  screenW: number;
  screenH: number;
  /** The size setting as a factor: 0.5 to 3. */
  p: number;
}

export interface PreviewBox {
  x: number;
  y: number;
  w: number;
  h: number;
}

export interface PreviewSize {
  /** The map stands beside the timer, its label under it. */
  strip: boolean;
  height: number;
  /** The one transform of the timer, about its centre. */
  scale: number;
  centre: { x: number; y: number };
  /** The whole screen in small, and the timer's true share of it. */
  map: PreviewBox;
  bar: PreviewBox;
}

const STRIP_BELOW = 132;

/** Only `scale` and `bar` depend on `p`: nothing else moves while sizing.
 * Nothing is rounded, or the growth would show the steps. */
export function previewSize(input: PreviewSizeInput): PreviewSize {
  const { stageW, stageH, faceW, faceH, screenW, screenH, p } = input;
  const aspect = screenW / screenH;
  const mapW = Math.min(124, 56 * aspect);
  const mapH = mapW / aspect;
  const strip = stageH !== null && stageH < STRIP_BELOW;
  const roomW = Math.max(1, strip ? stageW - mapW - 36 : stageW - 32);
  const height =
    stageH ??
    Math.min(
      232,
      Math.max(168, 88 + 3 * faceH * Math.min(1, roomW / (3 * faceW))),
    );
  const roomH = Math.max(1, strip ? height - 16 : height - 88);
  // At 300 %, and at 100 %: the real size wherever a quarter is left to grow.
  const most = Math.min(3, roomW / faceW, roomH / faceH);
  const real = Math.min(1, most / 1.25);
  const map: PreviewBox = {
    x: stageW - 12 - mapW,
    y: strip ? (height - (mapH + 18)) / 2 : height - 12 - mapH,
    w: mapW,
    h: mapH,
  };
  const k = mapW / screenW;
  const barW = Math.min(mapW, Math.max(2, (input.shownW ?? faceW) * p * k));
  return {
    strip,
    height,
    scale: p <= 1 ? p * real : real + ((most - real) * (p - 1)) / 2,
    centre: strip
      ? { x: 12 + roomW / 2, y: height / 2 }
      : { x: stageW / 2, y: 12 + roomH / 2 },
    map,
    bar: {
      x: map.x + (mapW - barW) / 2,
      y: map.y + 0.04 * mapH,
      w: barW,
      h: Math.min(0.96 * mapH, Math.max(2, faceH * p * k)),
    },
  };
}
