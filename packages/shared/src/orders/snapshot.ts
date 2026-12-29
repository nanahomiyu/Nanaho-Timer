/**
 * One running match as text, for a host to keep while the page is away (the
 * window closed, the page reloaded). The host never reads it; only
 * `readKeptMatch` does, and what it cannot trust entirely is no match at all.
 */
import {
  BATTLE_DURATION_MS,
  PREP_DURATION_MS,
  SIDES,
  type OrderMatch,
  type OrderStamp,
} from "./types";
import type { ActiveOrder } from "./resolve";

const VERSION = 1;

/** The logged orders at one point of the history, and the next sequence. */
export type LogStep = [Map<string, ActiveOrder>, number];

export interface KeptLog {
  now: LogStep;
  undo: LogStep[];
  redo: LogStep[];
}

export interface KeptMatch {
  match: OrderMatch;
  log: KeptLog;
}

/** `[next seq, then id, side, start and seq of each order]`. */
const packStep = ([active, seq]: LogStep): number[] => [
  seq,
  ...[...active.values()].flatMap((a) => [
    a.orderId,
    SIDES.indexOf(a.side),
    a.activatedElapsedMs,
    a.seq,
  ]),
];

export function keepMatch({ match, log }: KeptMatch): string {
  return JSON.stringify({
    v: VERSION,
    epoch: match.epoch,
    seen: match.seen,
    start: match.schedule.battleStartUtcMs,
    now: packStep(log.now),
    undo: log.undo.map(packStep),
    redo: log.redo.map(packStep),
  });
}

/** The kept match if it is whole, of this version, made of orders the
 * catalogue knows, and its battle is not over at a `stamp` to be trusted. */
export function readKeptMatch(
  text: unknown,
  stamp: OrderStamp,
  knows: (orderId: number) => boolean,
  historyLimit: number,
): KeptMatch | null {
  if (typeof text !== "string") return null;
  let raw: Record<string, unknown> | null;
  try {
    raw = JSON.parse(text) as typeof raw;
  } catch {
    return null;
  }
  if (typeof raw !== "object" || raw === null || raw.v !== VERSION) return null;
  const { epoch, seen, start } = raw;
  if (!count(epoch) || epoch < 1 || typeof seen !== "boolean") return null;
  if (typeof start !== "number" || !Number.isFinite(start)) return null;
  const over = stamp.rawUtcMs >= start + BATTLE_DURATION_MS;
  if (over && stamp.synced !== false) return null;

  const now = readStep(raw.now, knows);
  const undo = readSteps(raw.undo, knows, historyLimit);
  const redo = readSteps(raw.redo, knows, historyLimit);
  if (!now || !undo || !redo) return null;
  return {
    match: {
      epoch,
      seen,
      waiting: false,
      phase: "live",
      schedule: {
        prepStartUtcMs: start - PREP_DURATION_MS,
        battleStartUtcMs: start,
        battleEndUtcMs: start + BATTLE_DURATION_MS,
      },
      next: null,
    },
    log: { now, undo, redo },
  };
}

const count = (n: unknown): n is number =>
  typeof n === "number" && Number.isSafeInteger(n) && n >= 0;

function readSteps(
  raw: unknown,
  knows: (orderId: number) => boolean,
  limit: number,
): LogStep[] | null {
  if (!Array.isArray(raw) || raw.length > limit) return null;
  const steps = raw.map((step) => readStep(step, knows));
  return steps.every((step) => step !== null) ? steps : null;
}

function readStep(
  raw: unknown,
  knows: (orderId: number) => boolean,
): LogStep | null {
  if (!Array.isArray(raw) || raw.length % 4 !== 1 || !raw.every(count))
    return null;
  const [next, ...cells] = raw as number[];
  const active = new Map<string, ActiveOrder>();
  for (let i = 0; i < cells.length; i += 4) {
    const [orderId, sideAt, activatedElapsedMs, seq] = cells.slice(i, i + 4);
    const side = SIDES[sideAt];
    const key = `${side}:${orderId}`;
    if (
      side === undefined ||
      !knows(orderId) ||
      activatedElapsedMs > BATTLE_DURATION_MS ||
      seq >= next ||
      active.has(key)
    )
      return null;
    active.set(key, { orderId, side, activatedElapsedMs, seq });
  }
  return [active, next];
}
