/**
 * Hidden-window predicates shared by the per-window background loops.
 *
 * A host that tells its page when the window is hidden or minimised
 * (`setWindowHidden`, the desktop app) parks it; the disciplined-clock
 * re-anchor loop (`clock.ts`) and the battle-day rollover poll
 * (`useAppCore`) both consult the predicate. A covered window still renders
 * and is not hidden.
 */

let windowHidden = false;
const hiddenListeners = new Set<(hidden: boolean) => void>();

/** The host's word on this page's own window. Listeners react immediately so
 * background loops park while hidden and resume when shown. */
export function setWindowHidden(hidden: boolean): void {
  if (windowHidden === hidden) return;
  windowHidden = hidden;
  for (const listener of hiddenListeners) listener(hidden);
}

/** Subscribe to window hidden transitions; returns unsubscribe. */
export function onWindowHidden(
  listener: (hidden: boolean) => void,
): () => void {
  hiddenListeners.add(listener);
  return () => hiddenListeners.delete(listener);
}

/** Whether this window is hidden or minimised and may stop its loops. The
 * overlay never does. */
export function isParkedWindow(windowRole: string | undefined): boolean {
  return (
    windowHidden &&
    (windowRole === "setup" ||
      windowRole === "orders" ||
      windowRole === "practice")
  );
}

/** Guard band past battle end before pulling the next session's
 * boundaries. */
export const ROLLOVER_GUARD_MS = 100;

/** Whether the disciplined "now" has crossed this battle's end (plus the
 * guard band), i.e. the window should ask the host for the next day's
 * boundaries. `null` (no anchor yet) is never due. */
export function isPastBattleEnd(
  nowMs: number | null,
  battleEndUtcMs: number,
): boolean {
  return nowMs !== null && nowMs >= battleEndUtcMs + ROLLOVER_GUARD_MS;
}

/** Minimum spacing between two boundary pulls of one window. A check that
 * lands sooner is deferred to the end of the spacing, never dropped. */
export const MIN_PULL_INTERVAL_MS = 250;

/** Whether the retained boundaries must be pulled again at display "now"
 * `displayNowMs` (calibration included, as `utcNowMs()` returns it, and as
 * the host chose): past battle end (rollover), or before the instant the
 * choice was made (a clock step, a lower calibration). The choice is
 * only known to hold on `[computedAt, battleEnd]` (docs/core-contracts.md
 * section 3), so ANY step below it is due, however small: a 90 ms
 * correction from just past the previous battle's end to just before it
 * makes that battle live again. Null now is never due. */
export function scheduleIsStale(
  displayNowMs: number | null,
  b: { battleEndUtcMs: number; computedAtUtcMs?: number },
): boolean {
  if (displayNowMs === null) return false;
  if (isPastBattleEnd(displayNowMs, b.battleEndUtcMs)) return true;
  const computedAt = b.computedAtUtcMs;
  if (computedAt === undefined || !Number.isFinite(computedAt)) return false;
  return displayNowMs < computedAt;
}

interface ScheduleIdentity {
  battleStartUtcMs: number;
  computedAtUtcMs?: number;
  battleTime: string;
  tzIana: string;
  tzLabel: string;
}

/** The schedule to retain after a pull. The same battle chosen again at the
 * same or a later instant changes nothing (the retained choice already holds
 * from its own instant on), so the old object is kept and the effects keyed
 * on it do not restart: a host that stamps every answer afresh cannot drive
 * a pull loop. A different battle, zone or battle time, or the same battle
 * confirmed from an instant before the retained one (after a backward step),
 * replaces it. */
export function retainedSchedule<T extends ScheduleIdentity>(
  prev: T | null,
  next: T,
): T {
  if (
    prev &&
    prev.battleStartUtcMs === next.battleStartUtcMs &&
    prev.battleTime === next.battleTime &&
    prev.tzIana === next.tzIana &&
    prev.tzLabel === next.tzLabel &&
    (next.computedAtUtcMs ?? 0) >= (prev.computedAtUtcMs ?? 0)
  ) {
    return prev;
  }
  return next;
}
