/**
 * Her body on the player (no DOM, no clock of its own).
 *
 * `MotionTrack` plays the idle clip and named motions supplied by a
 * `MotionRig`. `FigureActor` uses the Spine 3.6 skeleton in figure.json
 * (format "nanaho-figure/2"). Its `parts` map identifies the gaze controls,
 * gesture clips (pose.ts) and face attachments.
 *
 * The clips supply all body motion. Adding procedural movement to the
 * idle pose can bend the legs through the rig's IK constraints.
 *
 * - the idle clip loops on track 0;
 * - consecutive clips meet pose to pose, so transitions need no crossfade.
 * - a motion plays its intro once, then its loop until its line is over
 *   (`release`) or another line comes (`stage`). Either way what is on stage
 *   comes to its end first (`finish`): an intro always plays whole, then its
 *   end clip; a loop is left at once, a hard cut into its end clip; an end
 *   clip plays out. Then the next intro, or the idle. A motion without a loop
 *   goes back to the idle by itself when its intro has played;
 * - so a line that comes over another waits for her body (`waiting`), and she
 *   takes a tap only while no intro and no end clip plays (`open`);
 * - on top only what the rig authored as controls: the face parts (slot
 *   attachments: brows, eyes, blink, mouth, blush) and the gaze (the rig's
 *   face-turn control and pupils). The face-turn control with the gaze added
 *   stays inside the range the clips themselves key on it (clamped; a gesture
 *   that already turns her face leaves the gaze less room).
 *
 * Clock-injected: `update(dt)` advances her animation by `dt` seconds of her
 * own clock. A host that stops stepping while she is paused carries on from
 * the same picture on return (no fade, no reset).
 */
import {
  AnimationState,
  AnimationStateData,
  Skeleton,
  applyTimeline,
  loadSkeletonData,
  parseAtlas,
  type Animation,
  type Bone,
  type SkeletonData,
  type TrackEntry,
} from "./spine/player";
import {
  LOOK,
  type BrowKey,
  type FaceEyes,
  type FaceSpec,
  type GestureName,
  type Look,
  type MotionName,
  type MouthKey,
  type MouthShape,
} from "./pose";
import type { MotionClips } from "./stage";

/* --------------------------------------------------------------- motions */

/** A rig's motions by name: one clip each, or an intro, a loop and an end. */
export interface MotionRig<Name extends string> {
  data: SkeletonData;
  /** The clip that loops under everything. */
  idle: string;
  chains: Readonly<Record<Name, readonly string[]>>;
}

/** A motion's clip lengths (stage.ts timelines): one clip has no loop and no end. */
function clipsOf(data: SkeletonData, seq: readonly string[]): MotionClips {
  const [intro, loop, end] = seq.map((clip) => data.animations.get(clip));
  return {
    intro: intro?.duration ?? 0,
    loop: loop?.duration ?? 0,
    end: end?.duration ?? 0,
  };
}

/** The motions of one figure on track 0 of its animation state. */
export class MotionTrack<Name extends string> {
  readonly state: AnimationState;
  private readonly rig: MotionRig<Name>;
  /** The motion staged now (null: the idle, or one released). */
  private staged: {
    name: Name;
    /** Its current loop cycle (null: a motion without a loop). */
    loop: TrackEntry | null;
  } | null = null;
  /** The clip a line waits for (its intro, or the idle), until it is on stage. */
  private awaited: TrackEntry | null = null;

  constructor(rig: MotionRig<Name>) {
    this.rig = rig;
    this.state = new AnimationState(new AnimationStateData(rig.data));
    this.state.setAnimation(0, rig.idle, true);
  }

  /**
   * The motion on stage, from its staging (the end before it may still play)
   * until its release (null: the idle, a motion released, or one without a
   * loop that has played through).
   */
  get motion(): Name | null {
    return this.moving ? (this.staged?.name ?? null) : null;
  }

  /** More than the idle shows. */
  get moving(): boolean {
    return this.state.getCurrent(0)?.animation.name !== this.rig.idle;
  }

  /** The motion staged last (or the idle, after `release`) has not begun: what was on stage still comes to its end. */
  get waiting(): boolean {
    return this.awaited !== null;
  }

  /**
   * Her expression holds: an intro still plays that a later line, or none,
   * follows. The next expression comes with the clip after that intro, so her
   * face and her body always change together.
   */
  get held(): boolean {
    return (
      this.waiting && this.partOf(this.state.getCurrent(0)?.animation)?.i === 0
    );
  }

  /** She takes a tap: no intro and no end clip plays (she stands on the idle or in a loop). */
  get open(): boolean {
    const on = this.partOf(this.state.getCurrent(0)?.animation);
    return !on || on.i === 1;
  }

  /** The rig has every clip of this motion. */
  has(name: Name): boolean {
    const seq = this.rig.chains[name];
    const { animations } = this.rig.data;
    return !!seq?.length && seq.every((clip) => animations.has(clip));
  }

  /** The motion a clip belongs to, and its place in it (0 intro, 1 loop, 2 end); null for the idle. */
  private partOf(
    clip: Animation | undefined,
  ): { name: Name; i: number } | null {
    if (clip)
      for (const name of Object.keys(this.rig.chains) as Name[]) {
        const i = this.rig.chains[name].indexOf(clip.name);
        if (i >= 0 && this.has(name)) return { name, i };
      }
    return null;
  }

  /**
   * What is on stage comes to its end, and whatever was to follow it is off:
   * an intro plays to its end, then its end clip; a loop cuts to its end clip
   * now; an end clip plays out. Returns the seconds that takes (0: the idle).
   */
  private finish(): number {
    const st = this.state;
    let cur = st.getCurrent(0)!;
    const on = this.partOf(cur.animation);
    if (!on) return 0;
    const end = this.rig.chains[on.name][2];
    if (on.i === 1) cur = st.setAnimation(0, end, false);
    st.clearNext(cur);
    let left = cur.animation.duration - cur.trackTime;
    if (on.i === 0 && end)
      left += st.addAnimation(0, end, false).animation.duration;
    return Math.max(0, left);
  }

  /** Plays `clip` when what is on stage has finished (at once from the idle). */
  private follow(clip: string, loop: boolean): TrackEntry {
    if (!this.moving) {
      this.awaited = null;
      return this.state.setAnimation(0, clip, loop);
    }
    return (this.awaited = this.state.addAnimation(0, clip, loop));
  }

  /**
   * Stages a line's motion: once what is on stage has finished (`finish`), its
   * intro, then its loop until another motion or `release`, or the idle right
   * after the intro for a motion without a loop. One staged before that has
   * not begun by then never shows.
   *
   * Returns the seconds until its intro starts, or null if the rig has no such
   * motion.
   */
  stage(name: Name): number | null {
    if (!this.has(name)) return null;
    const [intro, loop] = this.rig.chains[name];
    const left = this.finish();
    this.follow(intro, false);
    const entry = this.state.addAnimation(0, loop ?? this.rig.idle, !loop);
    this.staged = { name, loop: loop ? entry : null };
    return left;
  }

  /**
   * Cuts straight to a motion (or the idle when null): clears whatever was on
   * stage with no end clip or waiting intro, so the new motion's intro (or
   * idle) and expression begin together in the same frame.
   */
  cut(name: Name | null): void {
    this.awaited = null;
    if (name === null || !this.has(name)) {
      this.staged = null;
      if (this.moving) {
        this.state.clearTrack(0);
        this.state.setAnimation(0, this.rig.idle, true);
      }
      return;
    }
    const [intro, loop] = this.rig.chains[name];
    this.state.clearTrack(0);
    this.state.setAnimation(0, intro, false);
    const entry = this.state.addAnimation(0, loop ?? this.rig.idle, !loop);
    this.staged = { name, loop: loop ? entry : null };
  }

  /**
   * Back to the idle: a line is over and none follows at once. What is on
   * stage finishes first (`finish`). Returns the seconds until the idle is
   * back; from a motion staged on the idle that is stage.ts `backOnIdle`.
   */
  release(): number {
    this.staged = null;
    if (!this.moving) return 0;
    const left = this.finish();
    this.follow(this.rig.idle, true);
    return left;
  }

  /**
   * On the idle at once: for a host whose figure cannot be seen
   * any more, so what still played (a loop, an end clip) is over. An idle
   * that is fully there plays on.
   */
  settle(): void {
    this.staged = this.awaited = null;
    if (!this.moving) return;
    this.state.clearTrack(0);
    this.state.setAnimation(0, this.rig.idle, true);
  }

  /** Advances the clips by `dt` seconds. */
  update(dt: number): void {
    const s = this.staged;
    if (s?.loop) {
      // Each loop cycle is an entry of its own, queued once the one before it
      // shows (a cycle's last frame holds until the next starts, never
      // wrapping for a frame).
      const cur = this.state.getCurrent(0);
      if (cur && cur.animation === s.loop.animation && !cur.next)
        s.loop = this.state.addAnimation(0, s.loop.animation.name, false, 0);
    }
    this.state.update(dt);
    if (this.state.getCurrent(0) === this.awaited) this.awaited = null;
  }
}

/* ------------------------------------------------------------------ gaze */

/** Offsets from a bone's setup position. */
export interface KeyedRange {
  x0: number;
  x1: number;
  y0: number;
  y1: number;
}

/** The min / max every clip keys on `bone`'s translation (0 included). */
export function keyedTranslateRange(
  data: SkeletonData,
  bone: string,
): KeyedRange {
  const r = { x0: 0, x1: 0, y0: 0, y1: 0 };
  for (const a of data.animations.values())
    for (const tl of a.timelines) {
      if (tl.kind !== "translate" || data.bones[tl.bone].name !== bone)
        continue;
      for (let i = 0; i < tl.frames.length; i += 3) {
        r.x0 = Math.min(r.x0, tl.frames[i + 1]);
        r.x1 = Math.max(r.x1, tl.frames[i + 1]);
        r.y0 = Math.min(r.y0, tl.frames[i + 2]);
        r.y1 = Math.max(r.y1, tl.frames[i + 2]);
      }
    }
  return r;
}

/**
 * Turns her gaze, after the clips are applied: the offset adds to what they
 * key on the face-turn control, and the sum stays inside `range`.
 */
export function applyGaze(
  face: Bone | null,
  pupils: Bone | null,
  range: KeyedRange,
  look: Look,
): void {
  if (face) {
    face.x = Math.min(
      face.data.x + range.x1,
      Math.max(face.data.x + range.x0, face.x + look.dy * LOOK.faceX * look.w),
    );
    face.y = Math.min(
      face.data.y + range.y1,
      Math.max(face.data.y + range.y0, face.y - look.dx * LOOK.faceY * look.w),
    );
  }
  if (pupils) {
    pupils.x = pupils.data.x + look.dy * LOOK.eyeX * look.w;
    pupils.y = pupils.data.y - look.dx * LOOK.eyeY * look.w;
  }
}

/* ------------------------------------------------------------ the figure */

export const FIGURE_FORMAT = "nanaho-figure/2";

/** [slot name, attachment name] pairs. */
type Pairs = [string, string][];

/** The gaze uses the `face` and `look` bones named in `parts.bones`. */
export type PartBone =
  | "torso"
  | "body"
  | "chest"
  | "neck"
  | "face"
  | "armL"
  | "armR"
  | "chestAcc"
  | "hair"
  | "cloth"
  | "look";

export interface FigureParts {
  bones: Record<PartBone, string | string[]>;
  /** Clip names per gesture (and `idle`): one clip, or intro / loop / end. */
  clips: Record<GestureName | "idle", string[]>;
  face: {
    /** Every slot the face switches. */
    slots: string[];
    brows: Record<BrowKey, Pairs>;
    eyes: Record<FaceEyes, Pairs>;
    mouths: Record<MouthShape, Record<"1" | "2" | "3", Pairs>>;
    blush: Pairs;
  };
}

export interface FigurePack {
  format: typeof FIGURE_FORMAT;
  atlas: string;
  skeleton: unknown;
  parts: FigureParts;
}

export interface Figure {
  data: SkeletonData;
  parts: FigureParts;
  idle: Animation;
  /** Each gesture's clips. */
  chains: Record<GestureName, Animation[]>;
  /** Idle clip length (s). */
  idleS: number;
  /**
   * The range every clip keys on the face-turn control (offsets from its setup
   * position, 0 included): the gaze never takes the control outside it.
   */
  faceRange: KeyedRange;
}

export function loadFigure(raw: unknown): Figure {
  const p = raw as Partial<FigurePack> | null;
  if (
    !p ||
    p.format !== FIGURE_FORMAT ||
    typeof p.atlas !== "string" ||
    !p.parts?.clips
  )
    throw new Error(`not a ${FIGURE_FORMAT} figure`);
  const data = loadSkeletonData(p.skeleton, parseAtlas(p.atlas));
  const clip = (n: string) => {
    const a = data.animations.get(n);
    if (!a) throw new Error(`figure: clip ${n} missing`);
    return a;
  };
  const { idle: idleNames, ...rest } = p.parts.clips;
  const chains = Object.fromEntries(
    Object.entries(rest).map(([g, names]) => [g, names.map(clip)]),
  ) as Record<GestureName, Animation[]>;
  if (!chains.nod) throw new Error("figure: no nod");
  const idle = clip(idleNames[0]);
  const face = p.parts.bones?.face;
  const faceRange =
    typeof face === "string"
      ? keyedTranslateRange(data, face)
      : { x0: 0, x1: 0, y0: 0, y1: 0 };
  return {
    data,
    parts: p.parts,
    idle,
    chains,
    idleS: idle.duration,
    faceRange,
  };
}

/** A gesture's clip lengths (stage.ts timelines). */
export const motionClips = (fig: Figure, name: GestureName): MotionClips =>
  clipsOf(
    fig.data,
    (fig.chains[name] ?? []).map((a) => a.name),
  );

const figureRig = (fig: Figure): MotionRig<GestureName> => ({
  data: fig.data,
  idle: fig.idle.name,
  chains: Object.fromEntries(
    Object.entries(fig.chains).map(([g, seq]) => [g, seq.map((a) => a.name)]),
  ) as Record<GestureName, string[]>,
});

/**
 * Picture pacing: her clock always steps at 60 fps,
 * but while she only idles (no gesture, the gaze at rest, not talking) a
 * picture is drawn on every IDLE_DRAW_EVERY-th step (30 fps), and on every
 * step while something more moves. The grid step a picture shows:
 */
export const IDLE_DRAW_EVERY = 2;
export function pictureStep(k: number, lively: boolean): number {
  return lively ? k : k - (k % IDLE_DRAW_EVERY);
}

export interface FaceInput {
  face: FaceSpec;
  /** The blush (a flag of its own, never part of a face). */
  cheek?: boolean;
  /** Eyes shown instead of the face's (a blink). */
  eyes?: FaceEyes;
  open: MouthKey;
  look?: Look | null;
}

/** One figure on its own animation state, on her host's clock. */
export class FigureActor {
  readonly skeleton: Skeleton;
  /** Seconds of her clock the animation has advanced. */
  now = 0;
  private readonly fig: Figure;
  private readonly track: MotionTrack<GestureName>;
  private readonly faceBone: Bone | null;
  private readonly neck: Bone | null;
  private readonly lookBone: Bone | null;
  private readonly faceSlots: number[];
  private readonly slotIndex: (name: string) => number;
  private readonly faceOn = new Map<string, Map<number, string>>();

  constructor(fig: Figure) {
    this.fig = fig;
    const sk = new Skeleton(fig.data);
    this.skeleton = sk;
    const one = (n: string | string[] | undefined): Bone | null =>
      typeof n === "string" ? sk.findBone(n) : null;
    const b = fig.parts.bones;
    this.faceBone = one(b.face);
    this.neck = one(b.neck);
    this.lookBone = one(b.look);
    this.slotIndex = (name) => sk.slots.findIndex((s) => s.data.name === name);
    this.faceSlots = fig.parts.face.slots
      .map(this.slotIndex)
      .filter((i) => i >= 0);
    this.track = new MotionTrack(figureRig(fig));
  }

  get state(): AnimationState {
    return this.track.state;
  }

  /** The motion on stage (MotionTrack.motion). */
  get motion(): GestureName | null {
    return this.track.motion;
  }

  /** Her body shows more than the idle (MotionTrack.moving). */
  get moving(): boolean {
    return this.track.moving;
  }

  /** The motion staged last has not begun (MotionTrack.waiting): its line's voice waits with it. */
  get waiting(): boolean {
    return this.track.waiting;
  }

  /** Her expression holds (MotionTrack.held). */
  get held(): boolean {
    return this.track.held;
  }

  /** She takes a tap (MotionTrack.open). */
  get open(): boolean {
    return this.track.open;
  }

  /**
   * Stages a line's motion (MotionTrack.stage): seconds until it begins.
   * `idle` releases the one on stage; null, or a motion the figure lacks,
   * keeps it (0).
   */
  stage(name: MotionName | null): number {
    if (name === null) return 0;
    return name === "idle" ? this.release() : (this.track.stage(name) ?? 0);
  }

  /**
   * Cuts straight to a line's motion (or idle when null or "idle"): clears
   * whatever played before with no waiting intro or end clip (MotionTrack.cut).
   */
  cut(name: MotionName | null): void {
    this.track.cut(name === null || name === "idle" ? null : name);
  }

  /** Back to the idle, only on purpose (MotionTrack.release): seconds until her body is there. */
  release(): number {
    return this.track.release();
  }

  /** On the idle at once: nothing of her can be seen (MotionTrack.settle). */
  settle(): void {
    this.track.settle();
  }

  /** Advances her animation by `dt` seconds. */
  update(dt: number): void {
    this.now += dt;
    this.track.update(dt);
  }

  /** Slot -> attachment for one face (built once per combination). */
  private faceMap(
    f: FaceSpec,
    eyes: FaceEyes,
    open: MouthKey,
    cheek: boolean,
  ): Map<number, string> {
    const shape = open === 0 ? f.rest : f.mouth;
    const key = `${f.brows}${eyes}${shape}${open === 0 ? 1 : open}${cheek ? 1 : 0}`;
    let on = this.faceOn.get(key);
    if (!on) {
      const p = this.fig.parts.face;
      on = new Map();
      const pairs = [
        ...(p.brows[f.brows] ?? p.brows.calm),
        ...(p.eyes[eyes] ?? p.eyes.eye1),
        ...((p.mouths[shape] ?? p.mouths.soft)[`${open === 0 ? 1 : open}`] ??
          []),
        ...(cheek ? p.blush : []),
      ];
      for (const [s, a] of pairs) on.set(this.slotIndex(s), a);
      this.faceOn.set(key, on);
    }
    return on;
  }

  /** Poses the skeleton for this instant: the clips, the gaze, the face. World transforms are up to date after. */
  apply(p: FaceInput): void {
    const sk = this.skeleton;
    sk.setToSetupPose();
    this.state.apply(sk);
    this.finish(p);
  }

  /** Reduced motion: the idle's first pose, the face (nothing moves). */
  applyStill(p: FaceInput): void {
    const sk = this.skeleton;
    sk.setToSetupPose();
    for (const tl of this.fig.idle.timelines)
      applyTimeline(tl, sk, 0, 1, "setup");
    this.finish({ ...p, look: null });
  }

  private finish(p: FaceInput): void {
    const sk = this.skeleton;
    if (p.look && p.look.w > 0.001)
      applyGaze(this.faceBone, this.lookBone, this.fig.faceRange, p.look);
    const on = this.faceMap(p.face, p.eyes ?? p.face.eyes, p.open, !!p.cheek);
    for (const si of this.faceSlots) {
      const a = on.get(si);
      sk.slots[si].attachment = a === undefined ? null : sk.attachment(si, a);
    }
    sk.updateWorldTransform();
  }

  /** Where her head is (world units), for the gaze. */
  headWorld(): { x: number; y: number } | null {
    const f = this.faceBone ?? this.neck;
    return f ? { x: f.worldX, y: f.worldY } : null;
  }
}
