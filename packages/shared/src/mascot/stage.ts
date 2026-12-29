/**
 * The clips meet pose to pose, so the actor can switch clips without
 * a crossfade. The intro always finishes, but a loop can cut directly
 * to its end clip when the line closes.
 */

/** A motion's clip lengths (s): `loop` and `end` 0 for a motion without a loop. */
export interface MotionClips {
  intro: number;
  loop: number;
  end: number;
}

export type SegmentKind = "intro" | "loop" | "end" | "idle";

export interface Segment {
  kind: SegmentKind;
  /** Seconds after the line (and the motion) started that the clip starts. */
  from: number;
  /** When the clip ends (Infinity for the idle after). */
  to: number;
}

/**
 * A line of `lineS` seconds holds the loop until the line closes.
 * If the line closes during the intro, skip straight from the completed
 * intro to the end clip. Single clips (nod, shake) go straight back
 * to idle after the intro regardless of line length.
 */
export function stageTimeline(c: MotionClips, lineS: number): Segment[] {
  const out: Segment[] = [{ kind: "intro", from: 0, to: c.intro }];
  let at = c.intro;
  if (c.loop > 0) {
    if (lineS > at) out.push({ kind: "loop", from: at, to: (at = lineS) });
    out.push({ kind: "end", from: at, to: (at += c.end) });
  }
  out.push({ kind: "idle", from: at, to: Infinity });
  return out;
}

/** Seconds from the motion's start until the idle is back. */
export function backOnIdle(c: MotionClips, lineS: number): number {
  return stageTimeline(c, lineS).at(-1)!.from;
}
