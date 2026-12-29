/**
 * packages/shared/scripts/build-core.mjs embeds core/bindings/wasm_practice
 * as base64 like the timer module. Keep it separate so it loads only when
 * practice opens. The core owns the cards, cooldowns, calls, judgements,
 * reports, recommendations and distraction plan.
 *
 * Records use the flat slot layouts in docs/core-contracts.md. All values
 * are integers well inside 2^53. Elapsed instants are whole milliseconds
 * on the synced clock since the round started.
 */
import init, * as wasm from "../../../../ui/src/lib/practice/generated/nanaho_wasm_practice.js";
import wasmBase64 from "../../../../ui/src/lib/practice/generated/wasm_b64.js";
import { decodeBase64 } from "../timer/decodeBase64";

await init({ module_or_path: decodeBase64(wasmBase64) });

export const practiceCore = wasm;
export type PracticeSession = wasm.PracticeSession;

/** Layout constants, in the core's `CONSTANTS` order (checked below). */
export const EVENT_LEN = 17;
export const STATE_LEN = 16;
export const REPORT_LEN = 21;
export const HIST_LEN = 52;
export const RECO_LEN = 3;
export const MAX_RECOMMENDATIONS = 4;
export const DISTRACTION_EVENT_LEN = 8;
export const HAND_SIZE = 5;
export const SANITIZED_LEN = 5;
export const COOLDOWN_MS = 4000;
export const EARLY_MS = 1000;
export const LATE_MS = 600;
export const MINUTES_MIN = 1;
export const MINUTES_MAX = 15;
export const MINUTES_DEFAULT = 3;
export const DISTRACTION_DEFAULT = 2;
export const PRACTICE_CONSTANTS = [
  EVENT_LEN,
  STATE_LEN,
  REPORT_LEN,
  HIST_LEN,
  RECO_LEN,
  MAX_RECOMMENDATIONS,
  DISTRACTION_EVENT_LEN,
  HAND_SIZE,
  SANITIZED_LEN,
  COOLDOWN_MS,
  EARLY_MS,
  LATE_MS,
  MINUTES_MIN,
  MINUTES_MAX,
  MINUTES_DEFAULT,
  DISTRACTION_DEFAULT,
] as const;
{
  const core = wasm.practiceConstants();
  if (
    core.length !== PRACTICE_CONSTANTS.length ||
    PRACTICE_CONSTANTS.some((v, i) => core[i] !== v)
  ) {
    throw new Error("practice core layout differs from practiceCore.ts");
  }
}

// Flat record indices, docs/core-contracts.md 14.8.
export const EV = {
  kind: 0,
  wake: 1,
  callIndex: 2,
  label: 3,
  centreRemaining: 4,
  centreElapsed: 5,
  issued: 6,
  reason: 7,
  offset: 8,
  judgement: 9,
  points: 10,
  hit: 11,
  slot: 12,
  card: 13,
  drawn: 14,
  ringed: 15,
  streak: 16,
} as const;
export const EVENT = {
  idle: 0,
  call: 1,
  expired: 2,
  finished: 3,
  judged: 4,
  stray: 5,
  locked: 6,
  behind: 7,
  ended: 8,
  badSlot: 9,
  notStarted: 10,
} as const;
export const ST = {
  r0: 0,
  lastElement: 1,
  unlock: 2,
  finished: 3,
  issued: 4,
  callOpen: 5,
  hand: 6,
  rings: 11,
} as const;
export const RP = {
  calls: 0,
  taps: 1,
  hits: 2,
  score: 3,
  maxScore: 4,
  accuracyPermille: 5,
  hitRatePermille: 6,
  meanX100: 7,
  sdX100: 8,
  seX100: 9,
  grade: 10,
  perfect: 11,
  great: 12,
  good: 13,
  miss: 14,
  noTap: 15,
  rowResting: 16,
  strays: 17,
  sumMs: 18,
  sumSqMs: 19,
  windowMs: 20,
} as const;
export const RECO = {
  moreTaps: 1,
  calibration: 2,
  highwayOn: 3,
  highwayApproach: 4,
  windowWider: 5,
  windowTighter: 6,
  nextDistraction: 7,
  rowResting: 8,
  noChange: 9,
  missedCalls: 10,
  calLimit: 11,
} as const;
