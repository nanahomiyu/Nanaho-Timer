/**
 * TypeScript wrappers for the shared Rust customisation rules
 * (`./core`, docs/core-contracts.md).
 *
 * Storage shape (Windows `~/.nanaho_timer.json` and the browser's
 * localStorage, the same keys): `appearance.overlay` {font, digit_rgba,
 * ground_rgba, opacity_pct} with -1 = unset (the built-in look),
 * `offset_layout`, `offset_tags`, and `rhythm` as named fields + `targets`.
 * The overlay-position rules (Android only) are not bound in this wasm.
 */
import { core } from "./core";

const K = core.customConstants();
/** Stored colour / opacity / position value meaning "unset". */
export const UNSET = K[0];
export const POSITION_SCALE = K[1];
export const OUTLINE_BELOW_OPACITY_PCT = K[2];
export const CONTRAST_LOW_X100 = K[3];
export const RHYTHM_CONFIG_LEN = K[4];
export const PLAN_FLAT_LEN = K[5];
export const MAX_TARGETS = K[6];
const FONT_COUNT = K[7];
export const DIGIT_PRESETS: readonly number[] = Object.freeze(
  Array.from(K.slice(8, 15)),
);
export const GROUND_PRESETS: readonly number[] = Object.freeze(
  Array.from(K.slice(15, 23)),
);
/** Timer face ids (assets/fonts/manifest.json order); index 0 is the default. */
export const TIMER_FONT_IDS: readonly string[] = Object.freeze(
  Array.from({ length: FONT_COUNT }, (_, i) => core.timerFontId(i)),
);

export const SURFACE_OVERLAY = 0;
export const SURFACE_FULLSCREEN = 1;
export const SURFACE_PIP = 2;

/** Rhythm aid codes in the core's v2 layout. */
export const AID = {
  ACCENT: 1,
  HIGHWAY: 2,
  BRACKETS: 4,
  BOUNCE: 8,
  PULSE: 16,
  MOVING: 2 | 4 | 8,
} as const;
export const WHEN = { EVERY_SECOND: 0, TARGETS: 1 } as const;
export const ACCENT_STYLE = { UNDERLINE: 0, BOX: 1, DIGITS: 2 } as const;
export const NOTE_SHAPES = Object.freeze([
  "capsule",
  "bar",
  "disc",
  "ring",
  "diamond",
  "chevron",
  "star",
] as const);
export const RHYTHM_ENV = { REDUCED_MOTION: 1, SYNC_VOID: 2 } as const;
export const EL = {
  ACCENT: 0,
  READY: 1,
  NOTE: 2,
  BRACKET: 3,
  BRACKET_FLASH: 4,
  DOT: 5,
  FLOOR_FLASH: 6,
  PIP: 7,
  RING: 8,
} as const;
export const PROP = { OPACITY: 0, TX: 1, TY: 2, SCALE: 3 } as const;
export const EASE = { LINEAR: 0, STEP: 1, QUAD_IN: 2, QUAD_OUT: 3 } as const;
export const PLAN_FLAG = { REDUCED: 1, SYNC_VOID: 2 } as const;
export const SEG_EMPH = 1;
export const TARGET_ERR = {
  EMPTY: -1,
  FORMAT: -2,
  SECONDS: -3,
  RANGE: -4,
  DUPLICATE: -5,
  FULL: -6,
} as const;

/** The Windows / browser overlay's built-in look (tokens.css --t-digits /
 * --t-ground, opaque): what an unset field resolves to. */
export const WINDOWS_OVERLAY_LOOK: HostLook = Object.freeze({
  digitRgba: 0xf8fbffff,
  groundRgba: 0x0f141fff,
  opacityPct: 100,
});

export interface HostLook {
  digitRgba: number;
  groundRgba: number;
  opacityPct: number;
}

/** Stored appearance of one surface (-1 = unset). Keys as stored. */
export interface StoredLook {
  font: string;
  digit_rgba: number;
  ground_rgba: number;
  opacity_pct: number;
}

export interface ResolvedLook {
  font: string;
  digitRgba: number;
  /** Alpha byte = effective background opacity. */
  groundRgba: number;
  opacityPct: number;
  outline: boolean;
  contrastX100: number;
}

const num = (v: unknown): number =>
  typeof v === "number" && Number.isInteger(v) ? v : UNSET;

export function defaultLook(): StoredLook {
  return {
    font: "inter",
    digit_rgba: UNSET,
    ground_rgba: UNSET,
    opacity_pct: UNSET,
  };
}

/** A stored look from untrusted JSON; every bad field is unset. */
export function sanitizeLook(raw: unknown): StoredLook {
  if (!raw || typeof raw !== "object") return defaultLook();
  const r = raw as Record<string, unknown>;
  return {
    font: TIMER_FONT_IDS[timerFontIndex(r.font)],
    digit_rgba: core.sanitizeRgba(num(r.digit_rgba)),
    ground_rgba: core.sanitizeGroundRgba(num(r.ground_rgba)),
    opacity_pct: core.sanitizeOpacityPct(num(r.opacity_pct)),
  };
}

export function timerFontIndex(id: unknown): number {
  return typeof id === "string" ? core.timerFontIndex(id) : 0;
}

export function resolveLook(
  look: StoredLook,
  surface: number = SURFACE_OVERLAY,
  host: HostLook = WINDOWS_OVERLAY_LOOK,
): ResolvedLook {
  const r = core.resolveLook(
    surface,
    timerFontIndex(look.font),
    look.digit_rgba,
    look.ground_rgba,
    look.opacity_pct,
    host.digitRgba,
    host.groundRgba,
    host.opacityPct,
  );
  return {
    font: TIMER_FONT_IDS[r[0]] ?? "inter",
    digitRgba: r[1],
    groundRgba: r[2],
    opacityPct: r[3],
    outline: r[4] === 1,
    contrastX100: r[5],
  };
}

export const contrastX100 = (a: number, b: number): number =>
  core.contrastX100(a, b);
/** Offset tag setting (core `OFFSET_TAGS_*`): off, the default, or on.
 * Keep these values aligned with the core because WASM exports no map. */
export const OFFSET_TAGS_OFF = 0;
export const OFFSET_TAGS_ON = 1;
export const offsetTagsVisible = (
  setting: number,
  count: number,
  surface: number,
): boolean => core.offsetTagsVisible(setting, count, surface);
// Integers only: the WASM binding floors a double, so 1.9 would select 1
// where Windows (and the core rule) reads a non-integer as auto.
export const sanitizeOffsetLayout = (v: unknown): number =>
  core.sanitizeOffsetLayout(Number.isInteger(v) ? (v as number) : 0);
export const sanitizeOffsetTags = (v: unknown): number =>
  core.sanitizeOffsetTags(Number.isInteger(v) ? (v as number) : 0);

/** Named fields of the packed v2 rhythm config, core `CFG_*` order (slot 0
 * = version), without the targets, which persist as `targets`. The same
 * names as the desktop's settings file. */
export const RHYTHM_FIELDS = Object.freeze([
  "version",
  "aids",
  "when",
  "window_start_cs",
  "window_end_cs",
  "cue_fps",
  "allow_motion",
  "target_rgb",
  "accent_rgb",
  "accent_opacity",
  "accent_size",
  "accent_style",
  "accent_ready_ms",
  "accent_light_bar",
  "highway_rgb",
  "highway_opacity",
  "highway_size",
  "highway_approach_ms",
  "highway_shape",
  "highway_side",
  "highway_lane",
  "highway_zone",
  "brackets_rgb",
  "brackets_opacity",
  "brackets_size",
  "brackets_approach_ms",
  "brackets_travel",
  "bounce_rgb",
  "bounce_opacity",
  "bounce_size",
  "bounce_fall_ms",
  "pulse_rgb",
  "pulse_opacity",
  "pulse_size",
  "pulse_hold_ms",
  "pulse_fade_ms",
  "ring",
  "ring_approach_ms",
  "ring_rgb",
  "ring_opacity",
  "ring_width",
  "ring_start",
] as const);
export type RhythmField = (typeof RHYTHM_FIELDS)[number];
const TARGET_COUNT = RHYTHM_FIELDS.length;
const BOOL_FIELDS: ReadonlySet<string> = new Set([
  "allow_motion",
  "accent_light_bar",
  "highway_zone",
  "ring",
]);
/** Slot of a named field in the packed config. */
export const CFG = Object.freeze(
  Object.fromEntries(RHYTHM_FIELDS.map((name, i) => [name, i])) as Record<
    RhythmField,
    number
  >,
);
export const CFG_TARGET_COUNT = TARGET_COUNT;

/** Rebuild the packed 24-integer v1 config from pre-release builds so
 * the core can migrate it. Field order must match the v1 layout. */
const V1_FIELDS = Object.freeze([
  "cues",
  "mode",
  "window_start_cs",
  "window_ms",
  "lead_beats",
  "lead_period_ms",
  "opacity_pct",
  "aid_offset_ms",
  "fall_ms",
  "rebound",
  "motion_fps",
  "allow_motion",
  "ready_ms",
  "pulse_hold_ms",
  "pulse_fade_ms",
]);
const V1_DEFAULT = [0, 0, 90, 100, 4, 1000, 60, 0, 400, 0, 60, 0, 300, 50, 150];
const RHYTHM_V1_CONFIG_LEN = 24;

const RC = core.rhythmConstants();
/** Packed layout from `rhythm::CONSTANTS`. */
export const RHYTHM_CONSTANTS: readonly number[] = Object.freeze(
  Array.from(RC),
);
/** The rhythm layout this module (and the stored named fields) was written
 * against: version, config len, v1 len, max targets, plan capacity, plan
 * header len, segment header len, segment len, max keys, max copies, flat plan
 * len, sample len, one-shot lead ms, SAMPLE_NONE, field spec len, field count.
 * Checked whole at module load (Android checks the same tuple). */
export const RHYTHM_LAYOUT: readonly number[] = Object.freeze([
  2,
  51,
  24,
  8,
  72,
  4,
  8,
  23,
  5,
  4,
  1660,
  288,
  2000,
  -(2 ** 31),
  6,
  42,
]);
export function rhythmLayoutMatches(constants: ArrayLike<number>): boolean {
  return (
    constants.length === RHYTHM_LAYOUT.length &&
    RHYTHM_LAYOUT.every((v, i) => constants[i] === v)
  );
}
if (!rhythmLayoutMatches(RC)) {
  throw new Error(`nanaho_core rhythm layout mismatch: ${Array.from(RC)}`);
}
const SEG_LEN = RC[7];
const PLAN_HEADER_LEN = RC[5];
const MAX_KEYS = RC[8];
export const MAX_COPIES = RC[9];
/** `cueSample`: not drawn. */
export const SAMPLE_NONE = RC[13];

/** `[slot, kind, min, max, step, default]` per field (core `FIELD_SPECS`). */
export const RHYTHM_FIELD_SPECS: readonly (readonly number[])[] = (() => {
  const flat = core.rhythmFieldSpecs();
  const rows: number[][] = [];
  for (let i = 0; i + 6 <= flat.length; i += 6) {
    rows.push(Array.from(flat.slice(i, i + 6)));
  }
  return Object.freeze(rows);
})();
/** `[min, max, step]` of a ranged field, for its control. */
export function fieldRange(name: RhythmField): {
  min: number;
  max: number;
  step: number;
} {
  const row = RHYTHM_FIELD_SPECS[CFG[name]];
  return { min: row[2], max: row[3], step: Math.max(1, row[4]) };
}

/** The default packed config (Window Accent on, every second, :90-:80). */
export const RHYTHM_DEFAULT: readonly number[] = Object.freeze(
  Array.from(core.rhythmSanitize(new Int32Array())),
);

export function rhythmSanitize(packed: ArrayLike<number>): Int32Array {
  return core.rhythmSanitize(Int32Array.from(packed));
}

const int32 = (v: unknown): number | null => {
  const n = typeof v === "boolean" ? Number(v) : v;
  return typeof n === "number" && Number.isInteger(n)
    ? Math.max(-(2 ** 31), Math.min(2 ** 31 - 1, n))
    : null;
};

function storedTargets(raw: unknown, limit: number): number[] {
  if (!Array.isArray(raw)) return [];
  return [
    ...new Set(
      raw
        .slice(0, 4 * MAX_TARGETS)
        .filter(
          (t): t is number =>
            typeof t === "number" && Number.isInteger(t) && t > 0 && t < 900,
        ),
    ),
  ]
    .sort((a, b) => b - a)
    .slice(0, limit);
}

/** Stored (named) rhythm settings from untrusted JSON to the sanitized packed
 * v2 form; a stored v1 object (`cues` / `mode` / `window_ms`) migrates. */
export function rhythmFromStored(raw: unknown): Int32Array {
  if (!raw || typeof raw !== "object") return Int32Array.from(RHYTHM_DEFAULT);
  const r = raw as Record<string, unknown>;
  if (!("version" in r) && !("aids" in r) && "cues" in r) {
    const v1 = new Array<number>(RHYTHM_V1_CONFIG_LEN).fill(0);
    V1_FIELDS.forEach((name, i) => (v1[i] = int32(r[name]) ?? V1_DEFAULT[i]));
    const targets = storedTargets(
      r.targets,
      RHYTHM_V1_CONFIG_LEN - V1_FIELDS.length - 1,
    );
    v1[V1_FIELDS.length] = targets.length;
    targets.forEach((t, j) => (v1[V1_FIELDS.length + 1 + j] = t));
    return rhythmSanitize(v1);
  }
  const packed = Array.from(RHYTHM_DEFAULT);
  // A missing version selects v2. Only integers identify versions,
  // so the core uses its defaults for strings, booleans and unknown ids.
  if ("version" in r) {
    const ver = r.version;
    packed[0] =
      typeof ver === "number" && Number.isInteger(ver)
        ? Math.max(-(2 ** 31), Math.min(2 ** 31 - 1, ver))
        : 0;
  }
  RHYTHM_FIELDS.forEach((name, i) => {
    if (i === 0) return;
    const v = int32(r[name]);
    if (v !== null) packed[i] = v;
  });
  const targets = storedTargets(r.targets, MAX_TARGETS);
  packed[TARGET_COUNT] = targets.length;
  targets.forEach((t, j) => (packed[TARGET_COUNT + 1 + j] = t));
  return rhythmSanitize(packed);
}

export function rhythmToStored(
  packed: ArrayLike<number>,
): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  RHYTHM_FIELDS.forEach((name, i) => {
    out[name] = BOOL_FIELDS.has(name) ? packed[i] !== 0 : packed[i];
  });
  out.targets = rhythmTargets(packed);
  return out;
}

/** The targets (seconds left, descending) of a packed config. */
export function rhythmTargets(packed: ArrayLike<number>): number[] {
  const count = packed[TARGET_COUNT];
  return Array.from(packed).slice(TARGET_COUNT + 1, TARGET_COUNT + 1 + count);
}

/** A copy of `packed` with `name` set, sanitized by the core. */
export function rhythmWith(
  packed: ArrayLike<number>,
  changes: Partial<Record<RhythmField, number | boolean>>,
  targets?: readonly number[],
): Int32Array {
  const next = Array.from(packed);
  for (const [name, v] of Object.entries(changes)) {
    next[CFG[name as RhythmField]] = Number(v);
  }
  if (targets) {
    const list = targets.slice(0, MAX_TARGETS);
    next[TARGET_COUNT] = list.length;
    for (let j = 0; j < MAX_TARGETS; j++)
      next[TARGET_COUNT + 1 + j] = list[j] ?? 0;
  }
  return rhythmSanitize(next);
}

/** A typed target `MM:SS`: seconds left (1-899) or a `TARGET_ERR` code. */
export const parseTarget = (text: string): number => core.parseTarget(text);
export const targetAddCheck = (
  existing: readonly number[],
  seconds: number,
): number => core.targetAddCheck(Int32Array.from(existing), seconds);

export interface WindowGeometry {
  startCs: number;
  endCs: number;
  widthMs: number;
  /** Contact (window centre), ms into the second; negative when crossing. */
  centreMs: number;
  crosses: boolean;
}
export function windowGeometry(startCs: number, endCs: number): WindowGeometry {
  const w = core.windowGeometry(startCs, endCs);
  return {
    startCs: w[0],
    endCs: w[1],
    widthMs: w[2],
    centreMs: w[3],
    crosses: w[4] === 1,
  };
}
/** Window presets `[start_cs, end_cs]` (core `WINDOW_PRESETS`). */
export const WINDOW_PRESETS: readonly (readonly [number, number])[] =
  Object.freeze([
    [90, 80],
    [95, 85],
    [0, 90],
    [95, 80],
    [50, 40],
  ]);
/** Cue frame-rate cap presets (0 = the display rate). */
export const CUE_FPS_PRESETS: readonly number[] = Object.freeze([30, 60, 0]);

export interface PlanKey {
  at: number;
  value: number;
  ease: number;
}
export interface PlanSegment {
  element: number;
  prop: number;
  flags: number;
  copies: number;
  count: number;
  periodMs: number;
  /** Display ms of copy 0's first iteration. */
  originMs: number;
  keys: PlanKey[];
}
export interface CuePlanView {
  tMs: number;
  /** Display ms to plan again at (Infinity = never: header slot 3; a finite
   * deadline is always finite, capped at about 24.8 days ahead). */
  validUntilMs: number;
  flags: number;
  segments: PlanSegment[];
}

/** Parse a flat plan (`CueTrack.flat()`) planned at display ms `tMs`. */
export function parsePlan(flat: ArrayLike<number>, tMs: number): CuePlanView {
  const count = flat[0] ?? 0;
  const wait = flat[1] ?? 0;
  const never = (flat[3] ?? 0) !== 0;
  const segments: PlanSegment[] = [];
  for (let i = 0; i < count; i++) {
    const o = PLAN_HEADER_LEN + i * SEG_LEN;
    const keys: PlanKey[] = [];
    const n = Math.min(flat[o + 7], MAX_KEYS);
    for (let k = 0; k < n; k++) {
      const ko = o + 8 + 3 * k;
      keys.push({ at: flat[ko], value: flat[ko + 1], ease: flat[ko + 2] });
    }
    segments.push({
      element: flat[o],
      prop: flat[o + 1],
      flags: flat[o + 2],
      copies: flat[o + 3],
      count: flat[o + 4],
      periodMs: flat[o + 5],
      originMs: tMs + flat[o + 6],
      keys,
    });
  }
  return {
    tMs,
    validUntilMs: never ? Infinity : tMs + wait,
    flags: flat[2] ?? 0,
    segments,
  };
}

/** Iterations played by copy `k` of a segment (core `Segment::iterations`). */
export function copyIterations(seg: PlanSegment, k: number): number {
  const left = seg.count - k;
  return left <= 0 ? 0 : Math.ceil(left / Math.max(1, seg.copies));
}

/** The aids a surface draws under `env` and whether the approach circle is
 * on (core `drawn_aids`: reduced motion turns the moving aids into Beat
 * Pulse), so the surface renders exactly the elements the plan animates. */
export function drawnAids(
  packed: ArrayLike<number>,
  env: number,
): { aids: number; ring: boolean } {
  const r = core.drawnAids(Int32Array.from(packed), env);
  return { aids: r[0], ring: r[1] === 1 };
}

export type CueTrack = InstanceType<typeof core.CueTrack>;
/** The core cue plan at display instant `tMs` (free it when done). */
export function cueTrack(
  tMs: number,
  battleStartMs: number,
  packed: ArrayLike<number>,
  env: number,
): CueTrack {
  return new core.CueTrack(tMs, battleStartMs, Int32Array.from(packed), env);
}
