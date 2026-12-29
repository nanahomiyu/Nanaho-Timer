/**
 * What draws her body into the stage's canvas (MascotStage owns everything
 * else: the voice, the bubble and its reveal, blinks and the mouth, taps, the
 * hit mask): live/livePainter.ts, the clean-room Spine player drawing the
 * figure at up to 60 fps through WebGL. It
 * poses her on a 60 fps grid of her own clock, so a faster display never
 * draws more pictures than that. Without WebGL there is no painter: her
 * lines and bubble still run (MascotStage), with no figure.
 */
import type { HitMask } from "@nanaho/shared/mascot";
import type { FaceName, MotionName } from "./expression";
import type { MascotManifest, MouthKey, TapRegion } from "./mascotModel";

/** Her face for one picture (MascotStage works it out: the line, its page, blinks, the mouth). */
export interface FaceFrame {
  /** Her face, before the blink. */
  face: FaceName;
  /** The blush (its own flag). */
  cheek: boolean;
  blink: 0 | 1 | 2;
  mouth: MouthKey;
}

/** Swept silhouette for the active clip in the painter's canvas coordinate space. */
export interface PainterHit {
  mask: HitMask;
  path: string;
  /** Canvas overhang fractions past her box (each side, above), matching canvas style. */
  overhang?: { x: number; top: number };
}

export interface Painter {
  /** Her body moves on to `now` (performance.now() ms): what shows then is known before her face is chosen. */
  advance(now: number): void;
  /**
   * Draws her at `now` if the picture changed.
   * Returns ms until it next changes by itself (-1: never; `still`).
   */
  draw(now: number, face: FaceFrame, still: boolean): number;
  /**
   * A line stages its motion at `now` (staging.ts): the intro (once what is on
   * stage has finished: `waiting` until then), then its loop until `release`.
   * null keeps what plays; `idle` releases it.
   */
  stage(now: number, motion: MotionName | null): void;
  /**
   * Cuts straight to a text-only line's motion (or idle when null/"idle") with
   * no waiting intro or end clip, so face, motion and text switch in the same frame.
   */
  cut?(now: number, motion: MotionName | null): void;
  /** More than the idle shows on stage. */
  readonly moving?: boolean;
  /** The motion staged last has not begun: the one before still comes to its end. */
  readonly waiting: boolean;
  /** Her expression holds: an intro plays that is not the newest line's (MotionTrack.held). */
  readonly held: boolean;
  /** She takes a tap: no intro and no end clip plays. */
  readonly open: boolean;
  /** Live skeleton hit test at fractions `(u, v)` of her hit SVG / canvas rect (y down). */
  regionAt?(u: number, v: number): TapRegion | null;
  /** The line closed: what is on stage comes to its end, the idle returns. */
  release(now: number): void;
  /** Nothing of her can be seen: whatever still plays is over, she stands on her idle, eyes ahead. */
  settle(): void;
  /** Where to look: a point in her box (fractions, y down), or null (ahead). */
  look(target: { x: number; y: number } | null): void;
  /** Moves her clock on by `ms` (she was paused that long). */
  shift(ms: number): void;
  /** Her box changed size (a resize, a rotation): a new backing store and gaze reach; the next draw repaints. */
  resize(box: PainterOptions["box"]): void;
  /** Frees everything (GL objects, the context). */
  dispose(): void;
}

export interface PainterOptions {
  canvas: HTMLCanvasElement;
  manifest: MascotManifest;
  base: string;
  /** Her box in CSS px and the device pixel ratio when she mounts (`resize` follows it). */
  box: { w: number; h: number; dpr: number };
  /** The picture was lost (false: a lost GL context) or is back (true). */
  onShown: (shown: boolean) => void;
  /** The device pixel ratio changed (another monitor, a page zoom). */
  onScale: () => void;
  /** Active clip's outline piece changed (null when lost or disposed). */
  onHit?: (hit: PainterHit | null) => void;
  /** Aborted if unmounted while preparing the idle outline. */
  signal?: AbortSignal;
}

export type PainterFactory = (o: PainterOptions) => Promise<Painter>;

/** The picture grid of a painter that animates continuously (frames per second). */
export const GRID_FPS = 60;
