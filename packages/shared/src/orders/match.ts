/**
 * Which match the log belongs to.
 *
 * A host's schedule rolls to the next battle the moment one ends. The
 * tracker does not follow it there: the match it logged stays, frozen at
 * 0:00, until the player starts a new one or a later battle begins.
 */
import {
  BATTLE_DURATION_MS,
  type MatchSchedule,
  type OrderMatch,
  type OrderStamp,
} from "./types";

/** A host clock can choose the next battle this long before the raw clock
 * reaches the end (the display calibration is at most 1 s). */
const ROLLOVER_LEAD_MS = 2_000;

function bind(epoch: number, stamp: OrderStamp): OrderMatch {
  const { rawUtcMs, schedule } = stamp;
  const sure = stamp.synced !== false;
  const inside = during(schedule, rawUtcMs);
  return {
    epoch,
    phase: sure && rawUtcMs >= schedule.battleEndUtcMs ? "ended" : "live",
    schedule: { ...schedule },
    next: null,
    seen: sure && inside,
    waiting: !sure && !inside,
  };
}

const during = (schedule: MatchSchedule, utcMs: number) =>
  utcMs >= schedule.battleStartUtcMs && utcMs < schedule.battleEndUtcMs;

function another(match: OrderMatch, schedule: MatchSchedule) {
  return schedule.battleStartUtcMs === match.schedule.battleStartUtcMs
    ? null
    : { ...schedule };
}

/** The match after one authoritative reading. A new epoch means the log
 * starts over; `touched` says whether there is anything in it. */
export function observeMatch(
  match: OrderMatch | null,
  stamp: OrderStamp,
  touched: boolean,
): OrderMatch {
  if (!match) return bind(1, stamp);
  const { rawUtcMs, schedule } = stamp;
  const next = another(match, schedule);
  const follow = () => bind(match.epoch + 1, stamp);
  const { battleStartUtcMs, battleEndUtcMs } = match.schedule;

  const unsure = stamp.synced === false;
  if (match.phase === "live" && (unsure || rawUtcMs < battleEndUtcMs)) {
    const rollingOver = rawUtcMs >= battleEndUtcMs - ROLLOVER_LEAD_MS;
    if (next && !touched && !rollingOver) return follow();
    return {
      ...match,
      next,
      seen: match.seen || (!unsure && rawUtcMs >= battleStartUtcMs),
      waiting: unsure && !during(match.schedule, rawUtcMs),
    };
  }
  if (next && !touched && !match.seen) return follow();
  // Only a battle after this one, once it is under way, takes over by itself.
  // Not over orders by an unconfirmed clock: they are still being read.
  if (
    next &&
    !(unsure && touched) &&
    next.battleStartUtcMs >= battleEndUtcMs &&
    rawUtcMs >= next.prepStartUtcMs &&
    rawUtcMs < next.battleEndUtcMs
  )
    return follow();
  // Latched: a clock that steps back does not bring the match back.
  return { ...match, phase: "ended", waiting: false, next };
}

/** The player's explicit new match, or null while there is none to start
 * (the match is still on, or the host has not chosen the next one yet). */
export function startNewMatch(
  match: OrderMatch,
  stamp: OrderStamp,
): OrderMatch | null {
  if (match.phase === "live" && !match.next) return null;
  if (stamp.rawUtcMs >= stamp.schedule.battleEndUtcMs) return null;
  return bind(match.epoch + 1, stamp);
}

/** Battle-elapsed ms of a match at a clock reading, clamped to the battle;
 * an ended match reads its end whatever the clock says. */
export function matchElapsedMs(match: OrderMatch, utcMs: number): number {
  if (match.phase === "ended") return BATTLE_DURATION_MS;
  const elapsed = Math.floor(utcMs - match.schedule.battleStartUtcMs);
  return Math.min(Math.max(elapsed, 0), BATTLE_DURATION_MS);
}

export type HeaderPhase = "waiting" | "prep" | "battle" | "ended" | "syncing";

/** The header clock of a match: its phase and what remains of it, null while
 * no clock can tell. */
export function matchHeader(
  match: OrderMatch,
  utcMs: number,
): { phase: HeaderPhase; remaining: number | null } {
  if (match.waiting) return { phase: "syncing", remaining: null };
  const { prepStartUtcMs, battleStartUtcMs, battleEndUtcMs } = match.schedule;
  if (match.phase === "ended" || utcMs >= battleEndUtcMs)
    return { phase: "ended", remaining: 0 };
  if (utcMs < prepStartUtcMs)
    return { phase: "waiting", remaining: prepStartUtcMs - utcMs };
  if (utcMs < battleStartUtcMs)
    return { phase: "prep", remaining: battleStartUtcMs - utcMs };
  return { phase: "battle", remaining: battleEndUtcMs - utcMs };
}

/** Whether a window's clock says the match is due another reading: at every
 * step while it waits for the time, a battle it saw that has not started (the
 * clock was put back), its start
 * on a window the player can see (that is what keeps its end on screen, even
 * with nothing logged), its end, or the preparation of the battle after it. */
export function matchNeedsReading(
  match: OrderMatch,
  utcMs: number,
  visible = true,
): boolean {
  if (match.waiting) return true;
  if (match.phase === "live") {
    const { battleStartUtcMs, battleEndUtcMs } = match.schedule;
    return (
      utcMs >= battleEndUtcMs ||
      (match.seen && utcMs < battleStartUtcMs) ||
      (visible && !match.seen && utcMs >= battleStartUtcMs)
    );
  }
  return match.next !== null && utcMs >= match.next.prepStartUtcMs;
}
