/**
 * The clean-room Spine player: original implementation of the Spine 3.6 JSON
 * format, not derived from Esoteric runtimes. Plays animations on tracks
 * and crossfades between them, with the behaviour the Spine 3.6 runtime
 * API documents (set / queue, mix durations, layered tracks):
 *
 * - A crossfade from A to B over `mixDuration`: a property both animate
 *   goes from A's value to B's; one only A animates goes from A's value
 *   back to setup; one only B animates comes in from setup. Attachment
 *   and draw-order keys switch at the start of the crossfade (A's slots
 *   return to setup, B's keys take over).
 * - A crossfade interrupted by another one keeps the half-faded pose:
 *   the older entries keep contributing (paused once their own fade has
 *   ended) until they no longer show.
 * - Rotations crossfade the short way as measured on the fade's first
 *   frame and keep that direction (the angle may pass 180 degrees).
 * - A queued entry with delay <= 0 starts so that its crossfade ends when
 *   the previous entry's animation ends. It starts on the first update
 *   after the previous entry's time passes that point; its time includes
 *   the overshoot, its crossfade clock starts at that update.
 * - Higher tracks apply over lower ones.
 *
 * Unlike the 3.6 runtime, setting an animation always crossfades from the
 * entry already on the track (3.6 replaces an entry that was never
 * applied), and there are no events or listeners.
 *
 * One addition the format leaves to the runtime: a crossfade may be eased
 * (`TrackEntry.mixEase`, or `AnimationStateData.mixEase` for every new
 * entry). Without one the fade is linear, as the 3.6 runtime does it.
 */
import { applyTimeline, rotationAt, type Base } from "./animation";
import type { Animation, SkeletonData } from "./data";
import { sign, wrapDeg } from "./math";
import type { Skeleton } from "./skeleton";

/** Per-timeline role of an entry inside a crossfade chain. */
const FIRST = 0; // the first entry to animate this property: blends from setup
const SUBSEQUENT = 1; // a lower track or an older entry animates it: blends from current
const HOLD = 2; // leaving, and the entry it fades into animates it too: applies fully
const HOLD_FADE = 3; // as HOLD, fading with a newer crossfade that does not animate it

/** Maps a crossfade's linear progress 0..1 to its weight 0..1. */
export type MixEase = (x: number) => number;

/** Ease in and out (smoothstep): a crossfade that starts and lands softly. */
export const easeInOut: MixEase = (x) => x * x * (3 - 2 * x);

export class AnimationStateData {
  readonly skeletonData: SkeletonData;
  defaultMix = 0;
  /** Easing given to every new entry's crossfade (null: linear). */
  mixEase: MixEase | null = null;
  private readonly mixes = new Map<string, number>();

  constructor(skeletonData: SkeletonData) {
    this.skeletonData = skeletonData;
  }

  setMix(from: string, to: string, duration: number): void {
    this.mixes.set(`${from}\u0000${to}`, duration);
  }

  getMix(from: Animation, to: Animation): number {
    return this.mixes.get(`${from.name}\u0000${to.name}`) ?? this.defaultMix;
  }
}

export class TrackEntry {
  readonly animation: Animation;
  readonly trackIndex: number;
  loop: boolean;
  /** Seconds before this entry starts (queued entries count down). */
  delay = 0;
  /** Seconds this entry has played (times its timeScale). */
  trackTime = 0;
  /** Track time at the last apply (-1: never applied). */
  trackLast = -1;
  nextTrackLast = -1;
  timeScale = 1;
  alpha = 1;
  mixDuration = 0;
  mixTime = 0;
  /** Easing of the crossfade into this entry (null: linear). */
  mixEase: MixEase | null = null;
  /** How far the crossfade this entry interrupted had got (its older entries keep that share). */
  interruptAlpha = 1;
  /** Sum of the weights this entry applied with while leaving (0: it no longer shows). */
  totalAlpha = 0;
  mixingFrom: TrackEntry | null = null;
  next: TrackEntry | null = null;
  /** Below these crossfade fractions a leaving entry's attachment / draw-order keys still apply. */
  attachmentThreshold = 0;
  drawOrderThreshold = 0;
  /** Roles per timeline (see the constants above), and the newer entry a HOLD_FADE fades with. */
  roles: Uint8Array;
  fadeWith: (TrackEntry | null)[];
  /** Per rotate timeline: the direction memory of a rotation crossfade (total, last difference). */
  readonly turn: Float64Array;
  turnFresh = true;

  constructor(animation: Animation, trackIndex: number, loop: boolean) {
    this.animation = animation;
    this.trackIndex = trackIndex;
    this.loop = loop;
    const n = animation.timelines.length;
    this.roles = new Uint8Array(n);
    this.fadeWith = new Array<TrackEntry | null>(n).fill(null);
    this.turn = new Float64Array(n * 2);
  }

  /** The animation time this entry shows now. */
  animationTime(): number {
    const duration = this.animation.duration;
    if (this.loop) return duration === 0 ? 0 : this.trackTime % duration;
    return Math.min(this.trackTime, duration);
  }
}

export class AnimationState {
  readonly data: AnimationStateData;
  readonly tracks: (TrackEntry | null)[] = [];
  private rolesDirty = false;

  constructor(data: AnimationStateData) {
    this.data = data;
  }

  getCurrent(track: number): TrackEntry | null {
    return this.tracks[track] ?? null;
  }

  private find(name: string): Animation {
    const a = this.data.skeletonData.animations.get(name);
    if (!a) throw new Error(`spine: no animation "${name}"`);
    return a;
  }

  /** Plays `name` now on `track`, crossfading from whatever plays there. */
  setAnimation(track: number, name: string, loop: boolean): TrackEntry {
    const current = this.tracks[track] ?? null;
    if (current) current.next = null;
    const entry = this.entry(track, this.find(name), loop, current);
    this.setCurrent(track, entry);
    return entry;
  }

  /**
   * Queues `name` after the last entry of `track`. With `delay` <= 0 it
   * starts `-delay` seconds before its crossfade would end with the end of
   * the previous entry's animation.
   */
  addAnimation(
    track: number,
    name: string,
    loop: boolean,
    delay = 0,
  ): TrackEntry {
    let last = this.tracks[track] ?? null;
    while (last?.next) last = last.next;
    const animation = this.find(name);
    const entry = this.entry(track, animation, loop, last);
    if (!last) {
      this.setCurrent(track, entry);
    } else {
      last.next = entry;
      if (delay <= 0) {
        const duration = last.animation.duration;
        delay =
          duration !== 0
            ? delay + duration - this.data.getMix(last.animation, animation)
            : 0;
      }
    }
    entry.delay = delay;
    return entry;
  }

  /** Drops what is queued after `entry` (Spine's clearNext). */
  clearNext(entry: TrackEntry): void {
    entry.next = null;
  }

  clearTrack(track: number): void {
    this.tracks[track] = null;
    this.rolesDirty = true;
  }

  clearTracks(): void {
    this.tracks.length = 0;
    this.rolesDirty = true;
  }

  private entry(
    track: number,
    animation: Animation,
    loop: boolean,
    last: TrackEntry | null,
  ): TrackEntry {
    const e = new TrackEntry(animation, track, loop);
    e.mixDuration = last ? this.data.getMix(last.animation, animation) : 0;
    e.mixEase = this.data.mixEase;
    return e;
  }

  private setCurrent(track: number, entry: TrackEntry): void {
    while (this.tracks.length <= track) this.tracks.push(null);
    const from = this.tracks[track];
    this.tracks[track] = entry;
    if (from) {
      entry.mixingFrom = from;
      entry.mixTime = 0;
      // Interrupting a crossfade: the entries it was leaving keep the share they still had.
      if (from.mixingFrom && from.mixDuration > 0)
        entry.interruptAlpha *= Math.min(1, from.mixTime / from.mixDuration);
      from.turnFresh = true;
    }
    this.rolesDirty = true;
  }

  /** Advances every track by `delta` seconds. */
  update(delta: number): void {
    for (let i = 0; i < this.tracks.length; i++) {
      const current = this.tracks[i];
      if (!current) continue;
      current.trackLast = current.nextTrackLast;
      let step = delta * current.timeScale;
      if (current.delay > 0) {
        current.delay -= step;
        if (current.delay > 0) continue;
        step = -current.delay;
        current.delay = 0;
      }
      const next = current.next;
      if (next) {
        const late = current.trackLast - next.delay;
        if (late >= 0) {
          next.delay = 0;
          next.trackTime = late + delta * next.timeScale;
          current.trackTime += step;
          this.setCurrent(i, next);
          for (let e: TrackEntry | null = next; e?.mixingFrom; e = e.mixingFrom)
            e.mixTime += step;
          continue;
        }
      }
      if (current.mixingFrom && this.advanceFades(current, delta)) {
        current.mixingFrom = null;
        this.rolesDirty = true;
      }
      current.trackTime += step;
    }
  }

  /**
   * Advances the crossfades into `to`. A leaving entry is dropped once its
   * fade has completed and it no longer shows (an older entry can still
   * show while a newer fade it is held for runs; it then stays, paused).
   * True when every fade down the chain has completed: the caller then
   * drops the whole chain.
   */
  private advanceFades(to: TrackEntry, delta: number): boolean {
    const from = to.mixingFrom;
    if (!from) return true;
    const finished = this.advanceFades(from, delta);
    from.trackLast = from.nextTrackLast;
    if (
      to.mixTime > 0 &&
      (to.mixTime >= to.mixDuration || to.timeScale === 0)
    ) {
      if (from.totalAlpha === 0 || to.mixDuration === 0) {
        to.mixingFrom = from.mixingFrom;
        to.interruptAlpha = from.interruptAlpha;
        this.rolesDirty = true;
      }
      return finished;
    }
    from.trackTime += delta * from.timeScale;
    to.mixTime += delta * to.timeScale;
    return false;
  }

  /** Poses `skeleton` from every track (bones and slots; call updateWorldTransform after). */
  apply(skeleton: Skeleton): void {
    if (this.rolesDirty) this.assignRoles();
    for (let i = 0; i < this.tracks.length; i++) {
      const current = this.tracks[i];
      if (!current || current.delay > 0) continue;
      const base: Base = i === 0 ? "current" : "layered";
      let mix = current.alpha;
      if (current.mixingFrom) mix *= this.applyLeaving(current, skeleton, base);
      const time = current.animationTime();
      const timelines = current.animation.timelines;
      if (mix === 1) {
        for (const tl of timelines)
          applyTimeline(tl, skeleton, time, 1, "setup");
      } else {
        const fresh = current.turnFresh;
        current.turnFresh = false;
        for (let t = 0; t < timelines.length; t++) {
          const tl = timelines[t];
          const b: Base = current.roles[t] === FIRST ? "setup" : base;
          if (tl.kind === "rotate")
            this.mixRotation(current, t, skeleton, time, mix, b, fresh);
          else applyTimeline(tl, skeleton, time, mix, b);
        }
      }
      current.nextTrackLast = current.trackTime;
    }
  }

  /** Applies the entries `to` is fading in from (oldest first); returns `to`'s crossfade fraction. */
  private applyLeaving(to: TrackEntry, skeleton: Skeleton, base: Base): number {
    const from = to.mixingFrom!;
    if (from.mixingFrom) this.applyLeaving(from, skeleton, base);
    let mix: number;
    if (to.mixDuration === 0) {
      // A cut: one frame that hands the leaving entry's properties back.
      mix = 1;
      base = "setup";
    } else {
      mix = Math.min(1, to.mixTime / to.mixDuration);
      if (to.mixEase) mix = to.mixEase(mix);
    }
    const attachments = mix < from.attachmentThreshold;
    const drawOrder = mix < from.drawOrderThreshold;
    const time = from.animationTime();
    const timelines = from.animation.timelines;
    const full = from.alpha * to.interruptAlpha;
    const fading = full * (1 - mix);
    const fresh = from.turnFresh;
    from.turnFresh = false;
    from.totalAlpha = 0;
    for (let t = 0; t < timelines.length; t++) {
      const tl = timelines[t];
      let b: Base;
      let alpha: number;
      switch (from.roles[t]) {
        case SUBSEQUENT:
          if (!attachments && tl.kind === "attachment") continue;
          if (!drawOrder && tl.kind === "drawOrder") continue;
          b = base;
          alpha = fading;
          break;
        case FIRST:
          b = "setup";
          alpha = fading;
          break;
        case HOLD:
          b = "setup";
          alpha = full;
          break;
        default: {
          const w = from.fadeWith[t]!;
          const x = Math.min(1, w.mixTime / w.mixDuration);
          b = "setup";
          alpha = full * Math.max(0, 1 - (w.mixEase ? w.mixEase(x) : x));
        }
      }
      from.totalAlpha += alpha;
      if (tl.kind === "rotate")
        this.mixRotation(from, t, skeleton, time, alpha, b, fresh);
      else applyTimeline(tl, skeleton, time, alpha, b, true);
    }
    from.nextTrackLast = from.trackTime;
    return mix;
  }

  /**
   * Rotation inside a crossfade. The difference to the keyed angle is
   * taken the short way on the fade's first frame; afterwards the turn
   * keeps its direction even when the short way flips (the difference
   * passing 180), and only re-picks it when the difference passes 0.
   */
  private mixRotation(
    entry: TrackEntry,
    t: number,
    skeleton: Skeleton,
    time: number,
    alpha: number,
    base: Base,
    fresh: boolean,
  ): void {
    const tl = entry.animation.timelines[t];
    if (tl.kind !== "rotate") return;
    const mem = entry.turn;
    if (fresh) mem[t * 2] = 0;
    if (alpha === 1) {
      applyTimeline(tl, skeleton, time, 1, base);
      return;
    }
    const bone = skeleton.bones[tl.bone];
    const keyed = rotationAt(tl, time);
    if (keyed === null) {
      if (base === "setup") bone.rotation = bone.data.rotation;
      return;
    }
    const target = bone.data.rotation + keyed;
    const from = base === "setup" ? bone.data.rotation : bone.rotation;
    let diff = target - from;
    let total: number;
    if (diff === 0) {
      total = mem[t * 2];
    } else {
      diff = wrapDeg(diff);
      const lastTotal = fresh ? 0 : mem[t * 2];
      const lastDiff = fresh ? diff : mem[t * 2 + 1];
      // Keep turning the way the last frame turned (the first frame turns the short way)...
      let keep = sign(lastTotal);
      // ...unless the difference passed through 0 (not 180): then the short way again.
      if (sign(lastDiff) !== sign(diff) && Math.abs(lastDiff) <= 90) keep = 0;
      total = diff;
      if (keep !== 0 && keep !== sign(diff)) total += 360 * keep;
      mem[t * 2] = total;
    }
    mem[t * 2 + 1] = diff;
    bone.rotation = wrapDeg(from + total * alpha);
  }

  /**
   * Gives every timeline of every entry its role, track by track, oldest
   * entry first: the first entry to animate a property blends it from
   * setup, later ones from what is there; a leaving entry holds a property
   * the entry it fades into also animates (so the fade goes A to B, not
   * through setup), unless a still newer fade does not animate it.
   */
  private assignRoles(): void {
    this.rolesDirty = false;
    const seen = new Set<number>();
    for (const head of this.tracks) {
      if (!head) continue;
      const chain: TrackEntry[] = [];
      for (let e: TrackEntry | null = head; e; e = e.mixingFrom)
        chain.unshift(e);
      for (let k = 0; k < chain.length; k++) {
        const e = chain[k];
        const to = chain[k + 1] ?? null;
        const ids = e.animation.propertyIds;
        for (let t = 0; t < ids.length; t++) {
          const id = ids[t];
          e.fadeWith[t] = null;
          if (seen.has(id)) {
            e.roles[t] = SUBSEQUENT;
            continue;
          }
          seen.add(id);
          if (!to || !to.animation.propertySet.has(id)) {
            e.roles[t] = FIRST;
            continue;
          }
          e.roles[t] = HOLD;
          for (let m = k + 2; m < chain.length; m++) {
            const newer = chain[m];
            if (newer.animation.propertySet.has(id)) continue;
            if (newer.mixDuration > 0) {
              e.roles[t] = HOLD_FADE;
              e.fadeWith[t] = newer;
            }
            break;
          }
        }
      }
    }
  }
}
