/**
 * Her session on the page: when she may start a line, whether the page is on
 * screen, and the alarm of a call on the synced clock.
 */

/**
 * A tap can start a line only when the actor is idle or looping, so it
 * never interrupts an intro or an end clip (`MotionTrack.open`).
 *
 * An idle line uses the same selection rule as a tap. Wait IDLE_LINE_MS
 * after both the last interaction and the last line so a new line never
 * competes with either. The host decides when idle lines are enabled.
 */
export const IDLE_LINE_MS = 30_000;

/** When her idle line is due: IDLE_LINE_MS after the later of the last
 * interaction and the end of her last line. */
export function idleLineAt(
  lastInteraction: number,
  lastLineEnd: number,
): number {
  return Math.max(lastInteraction, lastLineEnd) + IDLE_LINE_MS;
}

/* ------------------------------------------------------------ visibility */

export const pageVisible = (): boolean => document.visibilityState !== "hidden";

/** Calls `fn` when the page goes off screen or comes back; returns the unsubscribe. */
export function watchVisibility(fn: (visible: boolean) => void): () => void {
  const on = () => fn(pageVisible());
  document.addEventListener("visibilitychange", on);
  return () => document.removeEventListener("visibilitychange", on);
}

/* ------------------------------------------------------------ the alarm */

/**
 * The start call's alarm: one timer to the battle's
 * start on the synced clock, re-aimed whenever that clock moves (a sync round
 * or a calibration edit re-anchors it), so a clock step between arming and the
 * start never makes her miss it: a wake before the start (the clock stepped
 * back) waits again, a clock that stepped past the start fires at once if it is
 * still within `lateMs`. The phones do the same (Android: SharedRemoteClock
 * anchors, Apple: SharedRemoteClock.didRealign).
 */

export interface CallClock {
  /** The synced UTC now (ms). */
  now: () => number;
  /** Runs `fn` after every clock re-anchor; returns the unsubscribe. */
  onRealign: (fn: () => void) => () => void;
  setTimer: (fn: () => void, ms: number) => number;
  clearTimer: (id: number) => void;
}

/** A wake this early before the start is the clock moving back: it waits again. */
export const CALL_EARLY_MS = 250;
/** The longest single timer (setTimeout's limit); a longer wait re-arms on waking. */
const MAX_TIMER_MS = 2 ** 31 - 1;

/**
 * Calls `fire` once at the synced instant `at` (UTC ms), at most `lateMs` late.
 * Nothing when the start has already passed at arming. Returns the disposer.
 */
export function armCallAt(
  at: number,
  lateMs: number,
  clock: CallClock,
  fire: () => void,
): () => void {
  let id = 0;
  let done = false;
  const check = (): void => {
    if (done) return;
    const late = clock.now() - at;
    if (late < -CALL_EARLY_MS) return aim();
    done = true;
    stop();
    if (late <= lateMs) fire();
  };
  const aim = (): void => {
    clock.clearTimer(id);
    id = clock.setTimer(check, Math.min(MAX_TIMER_MS, at - clock.now()));
  };
  const off = clock.onRealign(() => {
    if (done) return;
    if (clock.now() - at < -CALL_EARLY_MS) aim();
    else check();
  });
  const stop = (): void => {
    clock.clearTimer(id);
    off();
  };
  if (at - clock.now() < 0) {
    done = true;
    off();
    return () => undefined;
  }
  aim();
  return () => {
    done = true;
    stop();
  };
}
