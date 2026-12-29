/**
 * The setup window loads MascotHost.tsx lazily. The build sets
 * `__NANAHO_MASCOT__` when the asset manifest is present and drops
 * the mascot code otherwise.
 *
 * Lightweight rule: she runs only while the setup screen is on screen.
 * `mascotPresence` is the whole state table.
 */
import {
  inHours,
  onMask,
  type ClipMeta,
  type HitMask,
  type LineRule,
} from "@nanaho/shared/mascot";

export {
  BLINK_HALF_S,
  TRACK_RATE,
  blinkPhase,
  inHours,
  mouthAt,
  nextBlinkGap,
  nextBlinkShut,
  pageAt,
  type ClipMeta,
  type HitMask,
  type LineRule,
  type MouthKey,
} from "@nanaho/shared/mascot";

/** Setup controls she introduces, once each, ever (the desktop host keeps the same list). */
export const MASCOT_TOPICS = [
  "battle_time",
  "size",
  "fps",
  "show_ms",
  "look",
  "advanced",
  "rhythm",
  "region",
  "calibration",
  "resync",
] as const;
export type MascotTopic = (typeof MASCOT_TOPICS)[number];

export interface MascotPrefs {
  shown: boolean;
  voice: boolean;
  seen: MascotTopic[];
}

export const MASCOT_DEFAULT: MascotPrefs = {
  shown: true,
  voice: true,
  seen: [],
};

export const isTopic = (v: unknown): v is MascotTopic =>
  typeof v === "string" && (MASCOT_TOPICS as readonly string[]).includes(v);

/** Same rule as the desktop's settings: only an explicit false hides. */
export function sanitizeMascotPrefs(raw: unknown): MascotPrefs {
  if (!raw || typeof raw !== "object") return { ...MASCOT_DEFAULT, seen: [] };
  const r = raw as Record<string, unknown>;
  const seen: MascotTopic[] = [];
  if (Array.isArray(r.seen)) {
    for (const t of r.seen) if (isTopic(t) && !seen.includes(t)) seen.push(t);
  }
  return { shown: r.shown !== false, voice: r.voice !== false, seen };
}

/* ------------------------------------------------------------ presence */

export type Presence = "live" | "paused" | "absent";

/**
 * Below this window width (CSS px) she is absent: the cards' right margin
 * is too narrow for her without hiding a control (mascot.css repeats it).
 */
export const MASCOT_MIN_WIDTH = 340;
/**
 * Where the setup screen has room for her: from MASCOT_MIN_WIDTH, and in
 * the wide screen's side column (from 960 px, previewDock SIDE_MIN_PX) only
 * in a window tall enough for her below the preview (setup.css repeats it).
 */
export const SETUP_FITS_QUERY =
  `(min-width: ${MASCOT_MIN_WIDTH}px) and (max-width: 959.98px), ` +
  `(min-width: 960px) and (min-height: 530px)`;

export interface PresenceInput {
  /** Built with her assets (and the manifest loaded, once asked). */
  available: boolean;
  shown: boolean;
  /** The window is wide enough for her beside the controls (MASCOT_MIN_WIDTH). */
  fits: boolean;
  /** The setup screen is on screen (not another tab, not minimised or hidden). */
  visible: boolean;
}

/**
 * She pauses only when the setup screen is not on
 * screen, never because the floating overlay or PiP is up or another window
 * has the focus (a setup screen in view beside the game keeps her live).
 *
 * - live: drawn and animating (the setup screen is on screen);
 * - paused: the window is hidden (another tab, minimised): she stays exactly
 *   as she was, last picture kept, no timer, no frame loop, audio paused, and
 *   picks up where she was on return, with no fade and no reload;
 * - absent: nothing exists: no element, no decoded frames, no audio, no timer
 *   (her assets missing, hidden from the header button, a window too narrow).
 */
export function mascotPresence(p: PresenceInput): Presence {
  if (!p.available || !p.shown || !p.fits) return "absent";
  return p.visible ? "live" : "paused";
}

/* ------------------------------------------------------------ manifest */

export interface MascotManifest {
  format: "nanaho-mascot/3";
  /** Her box: how a line is staged (face, motion, mouth) is staging.json's. */
  box: {
    /** The box's aspect (CSS px she was framed for). */
    css: { w: number; h: number };
    /** The world rectangle her box shows (skeleton units, y up). */
    view: { x: number; y: number; width: number; height: number };
    hit?: HitMask;
  };
  clips: Record<string, ClipMeta>;
}

export function isManifest(v: unknown): v is MascotManifest {
  const m = v as MascotManifest | null;
  return (
    !!m &&
    m.format === "nanaho-mascot/3" &&
    typeof m.box?.css?.h === "number" &&
    typeof m.box.view?.height === "number" &&
    !!m.clips &&
    typeof m.clips === "object"
  );
}

/* ------------------------------------------------------------ choosing a line */

export type TapRegion = "body" | "head" | "ornament";

/**
 * Where a tap landed, in skeleton units (x right, y up, the soles near
 * y -1350): independent of how her box frames her. Only taps on her
 * silhouette reach here.
 */
export function regionAt(x: number, y: number): TapRegion {
  if (x >= -224 && x <= -96 && y >= 540 && y <= 700) return "ornament";
  if (y > 400 && x >= -240 && x <= 240) return "head";
  return "body";
}

/** Fractions of her box, measured from the top left. The mask is y-down,
 * the tap regions are skeleton units, y-up. */
export function figureRegion(
  { hit, view }: MascotManifest["box"],
  u: number,
  v: number,
): TapRegion | null {
  if (!onMask(hit, u, v)) return null;
  return regionAt(view.x + u * view.width, view.y + (1 - v) * view.height);
}

export interface TapMemory {
  headTaps: number;
  last: string | null;
  /** Shuffled general pool still to play before any repeats. */
  queue: string[];
  /** Special rows (date / season) already played this session. */
  played: string[];
}
export const FRESH_MEMORY: TapMemory = {
  headTaps: 0,
  last: null,
  queue: [],
  played: [],
};

const pad = (n: number) => String(n).padStart(2, "0");

/** "MM-DD" of a local date. */
export const monthDay = (now: Date) =>
  `${pad(now.getMonth() + 1)}-${pad(now.getDate())}`;

/**
 * Play today's matching lines in descending priority. At equal priority,
 * put a single date before a season so the shorter window takes precedence.
 * Break any remaining ties by clip id for a stable order.
 */
export function specialsFor(
  clips: Record<string, ClipMeta>,
  now: Date,
): string[] {
  const md = monthDay(now);
  const month = now.getMonth() + 1;
  const rank = (r: LineRule) => (r.kind === "date" ? 0 : 1);
  return Object.entries(clips)
    .filter(
      ([, c]) =>
        (c.rule.kind === "date" && c.rule.date === md) ||
        (c.rule.kind === "season" && c.rule.months.includes(month)),
    )
    .sort(([a, x], [b, y]) => {
      const pa = (x.rule as { prio: number }).prio;
      const pb = (y.rule as { prio: number }).prio;
      if (pa !== pb) return pb - pa;
      if (rank(x.rule) !== rank(y.rule)) return rank(x.rule) - rank(y.rule);
      return a < b ? -1 : a > b ? 1 : 0;
    })
    .map(([id]) => id);
}

/** The general rows a body tap may draw now: every pool line, and the hour line whose window holds now (none 16:00-16:59). */
export function generalFor(
  clips: Record<string, ClipMeta>,
  now: Date,
): string[] {
  const h = now.getHours();
  return Object.entries(clips)
    .filter(
      ([, c]) =>
        c.rule.kind === "pool" ||
        (c.rule.kind === "hour" && inHours(h, c.rule.from, c.rule.to)),
    )
    .map(([id]) => id)
    .sort();
}

/**
 * Prefer the tapped ornament's clip, then cycle through head clips for
 * head or ornament taps. Body taps play each of today's special lines
 * once per session in priority order (`specialsFor`), then shuffle the
 * available general lines (`generalFor`) without an immediate repeat.
 * Return null if no clip fits.
 */
export function chooseLine(
  clips: Record<string, ClipMeta>,
  region: TapRegion,
  now: Date,
  memory: TapMemory,
  rand: () => number = Math.random,
): { id: string | null; memory: TapMemory } {
  const entries = Object.entries(clips);
  const of = (kind: LineRule["kind"]) =>
    entries.filter(([, c]) => c.rule.kind === kind);
  if (region === "ornament") {
    const o = of("ornament")[0];
    if (o) return { id: o[0], memory: { ...memory, last: o[0] } };
  }
  if (region === "head" || region === "ornament") {
    const heads = of("head").sort(
      (a, b) =>
        (a[1].rule as { order: number }).order -
        (b[1].rule as { order: number }).order,
    );
    if (heads.length) {
      const id = heads[memory.headTaps % heads.length][0];
      return {
        id,
        memory: { ...memory, headTaps: memory.headTaps + 1, last: id },
      };
    }
  }
  const special = specialsFor(clips, now).find(
    (id) => !memory.played.includes(id),
  );
  if (special)
    return {
      id: special,
      memory: {
        ...memory,
        played: [...memory.played, special],
        last: special,
      },
    };
  const eligible = generalFor(clips, now);
  if (!eligible.length) return { id: null, memory };
  let queue = memory.queue.filter((id) => eligible.includes(id));
  if (!queue.length) {
    queue = [...eligible];
    for (let i = queue.length - 1; i > 0; i--) {
      const j = Math.floor(rand() * (i + 1));
      [queue[i], queue[j]] = [queue[j], queue[i]];
    }
    if (queue.length > 1 && queue[0] === memory.last)
      queue.push(queue.shift()!);
  }
  const [id, ...rest] = queue;
  return { id, memory: { ...memory, queue: rest, last: id } };
}

/* ------------------------------------------------------------ playback */

/** How long an intro bubble stays: long enough to read, never long. */
export function introMs(text: string): number {
  return Math.min(9000, Math.max(4000, [...text].length * 90));
}
