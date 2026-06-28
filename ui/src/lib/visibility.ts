/**
 * Hidden-window predicates shared by the per-window background loops.
 *
 * The setup window now stays visible alongside the overlay (so the user
 * can edit battle time / display options and watch the overlay update
 * live), so no window is ever alive-but-hidden anymore - nothing parks.
 * The predicate is kept as the single gate both the disciplined-clock
 * re-anchor loop (`clock.ts`) and the battle-day rollover poll
 * (`useAppCore`) consult, so re-introducing a hidden state later is a
 * one-line change here.
 */

/** No window is ever alive-but-hidden now, so nothing parks. Kept as the
 * shared gate so the clock loop and rollover poll have one place to flip
 * if a hidden state is reintroduced. */
export function isParkedSetupWindow(
  _windowRole: string | undefined,
  _overlayActive: boolean,
): boolean {
  return false;
}

/** Guard band past battle end before pulling the next session's
 * boundaries (matches the original inline `+100`). */
export const ROLLOVER_GUARD_MS = 100;

/** Whether the disciplined "now" has crossed this battle's end (plus the
 * guard band), i.e. the window should ask Python for the next day's
 * boundaries. `null` (no anchor yet) is never due. */
export function isPastBattleEnd(
  nowMs: number | null,
  battleEndUtcMs: number,
): boolean {
  return nowMs !== null && nowMs >= battleEndUtcMs + ROLLOVER_GUARD_MS;
}
