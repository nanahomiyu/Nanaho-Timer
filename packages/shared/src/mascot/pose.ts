/**
 * Each line in assets/mascot/staging.json selects a motion, a face,
 * a blush flag and a mouth rule. A face combines brows, eyes and two
 * mouth shapes so she can change expression independently of the blush.
 *
 * A motion in `parts.clips` of figure.json plays once or has three parts.
 * The intro plays once, the loop holds while the line shows, and the end
 * returns her to idle. A single clip returns to idle even if the line
 * is still on screen.
 */

export type BrowKey = "calm" | "firm" | "worried";
/** The eye states: open, half-lidded, closed, closed in a smile, sparkling, and half-lidded with the sparkle (a blink's only). */
export type FaceEyes = "eye1" | "half" | "eye3" | "eye4" | "star" | "starHalf";
export type MouthShape = "soft" | "open" | "straight" | "wry";

export interface FaceSpec {
  readonly brows: BrowKey;
  readonly eyes: FaceEyes;
  /** The shape she talks with (its three openings). */
  readonly mouth: MouthShape;
  /** The shape her mouth rests in when no line moves it (its first opening). */
  readonly rest: MouthShape;
}

/**
 * Startled, pained and unsure use a different mouth shape at rest
 * than they do when talking.
 */
export const FACES = {
  calm: { brows: "calm", eyes: "eye1", mouth: "soft", rest: "soft" },
  /** Eyes closed in a smile. */
  beam: { brows: "calm", eyes: "eye4", mouth: "soft", rest: "soft" },
  cross: { brows: "firm", eyes: "eye1", mouth: "open", rest: "open" },
  downcast: {
    brows: "worried",
    eyes: "eye1",
    mouth: "straight",
    rest: "straight",
  },
  startled: { brows: "calm", eyes: "eye1", mouth: "open", rest: "wry" },
  pained: { brows: "worried", eyes: "eye4", mouth: "open", rest: "straight" },
  dreamy: { brows: "calm", eyes: "eye3", mouth: "soft", rest: "soft" },
  bashful: { brows: "worried", eyes: "eye4", mouth: "soft", rest: "soft" },
  unsure: { brows: "worried", eyes: "eye1", mouth: "open", rest: "wry" },
  sulky: { brows: "firm", eyes: "half", mouth: "soft", rest: "soft" },
  firm: { brows: "firm", eyes: "eye1", mouth: "soft", rest: "soft" },
  wry: { brows: "worried", eyes: "eye1", mouth: "soft", rest: "soft" },
  hum: { brows: "calm", eyes: "eye3", mouth: "open", rest: "open" },
  earnest: {
    brows: "calm",
    eyes: "eye1",
    mouth: "straight",
    rest: "straight",
  },
  bright: { brows: "calm", eyes: "star", mouth: "soft", rest: "soft" },
} as const satisfies Record<string, FaceSpec>;
export type FaceName = keyof typeof FACES;

/** Her motions (each one of the rig's authored motion types; `idle` is the base loop). */
export const GESTURES = [
  /** No loop: back to the idle once it has played. */
  "nod",
  /** No loop: back to the idle once it has played. */
  "shake",
  /** Hand to the chin. */
  "ponder",
  /** Hands together, pleased. */
  "cheer",
  /** Hands on hips (emphasis, rallying). */
  "ready",
  /** Hands drawn in, shy. */
  "demure",
  "startle",
  /** Calm pose changes. */
  "stance1",
  "stance2",
  "stance3",
] as const;
export type GestureName = (typeof GESTURES)[number];
export type MotionName = GestureName | "idle";

export const isFace = (v: unknown): v is FaceName =>
  typeof v === "string" && Object.hasOwn(FACES, v);
export const isGesture = (v: unknown): v is GestureName =>
  typeof v === "string" && (GESTURES as readonly string[]).includes(v);
export const isMotion = (v: unknown): v is MotionName =>
  v === "idle" || isGesture(v);

/**
 * Blink frame over a face's eyes: open ones shut, then half open (sparkling
 * ones keep their sparkle there); half-lidded, shut and smiling ones never
 * blink.
 */
export function blinkFace(eyes: FaceEyes, phase: 0 | 1 | 2): FaceEyes {
  if (phase === 0 || (eyes !== "eye1" && eyes !== "star")) return eyes;
  if (phase === 2) return "eye3";
  return eyes === "star" ? "starHalf" : "half";
}

/** 0: her face's rest mouth; 1-3: the openings of the shape she talks with (1 the least). */
export type MouthKey = 0 | 1 | 2 | 3;

/* ---------------------------------------------------------------- blinks */

/**
 * Blink cycle: open 1.5 to 2.5 s, shut 0.05 to 0.1 s, half shut
 * 0.05 s, open again.
 */
export const BLINK_HALF_S = 0.05;

export type BlinkPhase = 0 | 1 | 2;

/** Blink: 0 open, 1 half, 2 shut, for a blink that started `since` s ago and stays shut `shutS` s. */
export function blinkPhase(since: number, shutS: number): BlinkPhase {
  if (since < 0 || since >= shutS + BLINK_HALF_S) return 0;
  return since < shutS ? 2 : 1;
}

/** How long a blink stays shut: 0.05 to 0.1 s. */
export const nextBlinkShut = (rand: () => number = Math.random) =>
  0.05 + rand() * 0.05;

/** Seconds her eyes stay open after a blink: 1.5 to 2.5 s. */
export const nextBlinkGap = (rand: () => number = Math.random) => 1.5 + rand();

/** Her blinks on the host's clock, whose second is `second` units long (1000 on a millisecond clock). */
export class Blinker {
  private next: number;
  private start = -Infinity;
  private shut = 0;
  private readonly rand: () => number;
  private readonly second: number;

  constructor(now: number, rand: () => number = Math.random, second = 1) {
    this.rand = rand;
    this.second = second;
    this.next = now + nextBlinkGap(rand) * second;
  }

  /** When the next blink is due. */
  get due(): number {
    return this.next;
  }

  /** Starts the blink that is due. */
  update(now: number): void {
    if (now < this.next) return;
    this.start = now;
    this.shut = nextBlinkShut(this.rand);
    this.next = this.after(now);
  }

  phase(now: number): BlinkPhase {
    return blinkPhase((now - this.start) / this.second, this.shut);
  }

  /**
   * Her expression changes now: a blink under way is over, and the next one
   * is a whole wait away. No blink ever hides the change.
   */
  restart(now: number): void {
    this.start = -Infinity;
    this.next = now + nextBlinkGap(this.rand) * this.second;
  }

  /** Her clock stood still for `by`. */
  shift(by: number): void {
    this.start += by;
    this.next += by;
  }

  private after(now: number): number {
    return (
      now + (this.shut + BLINK_HALF_S + nextBlinkGap(this.rand)) * this.second
    );
  }
}

/* ------------------------------------------------------------------ gaze */

/** Gaze: -1..1 each way (right and up positive, from her head), and its weight 0..1. */
export interface Look {
  dx: number;
  dy: number;
  w: number;
}

/**
 * Gaze reach in skeleton units at full weight: the face-turn control (local x
 * is up on screen, local y is left: the rig turns the face, eyes, brows and
 * hair through its own constraints) and the pupils.
 */
export const LOOK = { faceX: 22, faceY: 34, eyeX: 7, eyeY: 13 } as const;

/** How far (CSS px from her head) a point turns her fully, at least. */
const GAZE_REACH = 320;
const GAZE_REACH_K = 1.2;
const clamp1 = (v: number) => Math.max(-1, Math.min(1, v));

/** The gaze toward a point `x` right of and `y` above her head (CSS px), for a figure `height` px tall. */
export function gazeToward(x: number, y: number, height: number): Look {
  const reach = Math.max(GAZE_REACH, height * GAZE_REACH_K);
  return { dx: clamp1(x / reach), dy: clamp1(y / reach), w: 1 };
}

/** Eases the shown gaze toward `want` (null: home) over `dt` seconds. */
export function easeGaze(look: Look, want: Look | null, dt: number): void {
  const k = Math.min(1, dt * 5);
  look.dx += ((want ? want.dx : look.dx) - look.dx) * k;
  look.dy += ((want ? want.dy : look.dy) - look.dy) * k;
  look.w += ((want ? want.w : 0) - look.w) * Math.min(1, dt * 3);
}

/** The gaze is still easing toward `want` (null: home). */
export function gazeMoving(want: Look | null, look: Look): boolean {
  const t = want ?? { dx: look.dx, dy: look.dy, w: 0 };
  return (
    Math.abs(t.w - look.w) > 0.02 ||
    Math.abs(t.dx - look.dx) > 0.01 ||
    Math.abs(t.dy - look.dy) > 0.01
  );
}
