/**
 * Each line in assets/mascot/staging.json ("nanaho-staging/2") selects
 * a motion, face, blush and mouth rule. A null motion or face keeps the
 * current one so a new line can continue the previous pose.
 *
 * The shared `stageTimeline` plays the intro once, loops while the line
 * shows and cuts to the end clip when the line closes. Closing during
 * the intro lets it finish first. A motion without a loop returns to
 * idle immediately after the intro.
 */
import {
  isFace,
  isMotion,
  type FaceName,
  type MotionName,
} from "@nanaho/shared/mascot";

export {
  backOnIdle,
  stageTimeline,
  type MotionClips,
  type Segment,
  type SegmentKind,
} from "@nanaho/shared/mascot";

export const STAGING_FORMAT = "nanaho-staging/2";

export type MouthRule = "talk" | "shut";

export interface StageRecord {
  /** null: keep the motion on screen. */
  motion: MotionName | null;
  /** null: keep the face on screen. */
  face: FaceName | null;
  cheek: boolean;
  /** "talk" follows the voice or typed text. "shut" keeps the mouth closed. */
  mouth: MouthRule;
  /** She fades in (only her arrival). */
  fadeIn?: boolean;
  /** (lines only) The utterance whose recorded cue voices the line's opening. */
  cue?: string;
}

export interface Staging {
  arrival: StageRecord;
  /** Relative weights of idle motions. */
  idle: Partial<Record<MotionName, number>>;
  /** By i18n key (wizard and setup-screen lines). */
  lines: Record<string, StageRecord>;
  /** By clip id (her voice lines). */
  clips: Record<string, StageRecord>;
}

/** A line nobody staged: her calm self, the body still. */
export const UNSTAGED: StageRecord = {
  motion: null,
  face: null,
  cheek: false,
  mouth: "talk",
};

function record(raw: unknown, where: string): StageRecord {
  const r = raw as Partial<StageRecord> | null;
  if (!r || typeof r !== "object") throw new Error(`staging: ${where}`);
  if (r.motion != null && !isMotion(r.motion))
    throw new Error(`staging: ${where} motion ${String(r.motion)}`);
  if (r.face != null && !isFace(r.face))
    throw new Error(`staging: ${where} face ${String(r.face)}`);
  if (r.mouth !== "talk" && r.mouth !== "shut")
    throw new Error(`staging: ${where} mouth`);
  const out: StageRecord = {
    motion: r.motion ?? null,
    face: r.face ?? null,
    cheek: r.cheek === true,
    mouth: r.mouth,
  };
  if (r.fadeIn) out.fadeIn = true;
  if (typeof r.cue === "string" && r.cue) out.cue = r.cue;
  return out;
}

export function loadStaging(raw: unknown): Staging {
  const s = raw as {
    format?: string;
    arrival?: unknown;
    idle?: Record<string, number>;
    lines?: Record<string, unknown>;
    clips?: Record<string, unknown>;
  } | null;
  if (!s || s.format !== STAGING_FORMAT)
    throw new Error(`not a ${STAGING_FORMAT} table`);
  const map = (o: Record<string, unknown> | undefined, what: string) =>
    Object.fromEntries(
      Object.entries(o ?? {}).map(([k, v]) => [k, record(v, `${what} ${k}`)]),
    );
  const idle: Partial<Record<MotionName, number>> = {};
  for (const [m, w] of Object.entries(s.idle ?? {}))
    if (isMotion(m) && m !== "idle" && w > 0) idle[m] = w;
  return {
    arrival: record(s.arrival, "arrival"),
    idle,
    lines: map(s.lines, "line"),
    clips: map(s.clips, "clip"),
  };
}

/** The face and blush hold for the whole line. A null face preserves both. */
export function recordFace(
  r: StageRecord,
): { face: FaceName; cheek: boolean } | null {
  return r.face ? { face: r.face, cheek: r.cheek } : null;
}
