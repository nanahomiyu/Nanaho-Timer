/**
 * Live overlays use the shared frame grid (docs/core-contracts.md).
 *
 * Each preset schedules one `setTimeout` per frame. At every wake, use
 * the synced display clock to find the current grid frame and the wait
 * until the next one. Render the frame's timestamp even after a late
 * wake, then subtract rendering time from the wait. A fixed delay after
 * each render could leave two devices a whole frame apart. The 120 fps
 * preset uses the 100 Hz centisecond grid because the text cannot change
 * any faster.
 *
 * If a clock correction shifts the deadline by more than a millisecond,
 * render the current frame immediately and re-arm from the new clock.
 * Do the same on return to the foreground because hidden tabs throttle
 * timers.
 */
/** Anything that renders the grid frame containing display "now" at rate
 * `fps` and returns the ms until the next frame start (`OverlayTicker`). */
export interface GridRenderer {
  tickGrid(nowUtcMs: number, fps: number): number;
}

export interface FrameLoopHost {
  /** Calibrated display clock in ms (fractional), or null before the first
   * anchor. */
  now(): number | null;
  /** Monotonic ms for timer bookkeeping (`performance.now`). */
  monotonic(): number;
  setTimeout(fn: () => void, ms: number): number;
  clearTimeout(id: number): void;
  /** Subscribe to clock re-anchors; returns the unsubscribe function. */
  onAnchor?: ((fn: () => void) => () => void) | undefined;
  /** Subscribe to the surface becoming visible; returns the unsubscribe. */
  onVisible?(fn: () => void): () => void;
}

/** Retry cadence while the clock has no anchor yet. */
export const NO_CLOCK_RETRY_MS = 50;
/** Re-arm a pending timer only when a re-anchor moved its deadline by more. */
const REALIGN_TOLERANCE_MS = 1;

export function browserFrameLoopHost(
  now: () => number | null,
  onAnchor?: (fn: () => void) => () => void,
  win: Window = window,
): FrameLoopHost {
  return {
    now,
    monotonic: () => win.performance.now(),
    setTimeout: (fn, ms) => win.setTimeout(fn, ms),
    clearTimeout: (id) => win.clearTimeout(id),
    onAnchor,
    onVisible: (fn) => {
      const doc = win.document;
      const listener = () => {
        if (doc.visibilityState === "visible") fn();
      };
      doc.addEventListener("visibilitychange", listener);
      return () => doc.removeEventListener("visibilitychange", listener);
    },
  };
}

/** Start the loop; returns `stop`. */
export function startFrameLoop(
  ticker: GridRenderer,
  fps: number,
  host: FrameLoopHost,
): () => void {
  let timer = 0;
  let stopped = false;
  // The pending timer's deadline on the display clock and when the timer
  // itself is due (monotonic), to detect a re-anchor moving one vs the other.
  let deadlineMs: number | null = null;
  let dueAt = 0;

  // `readAt` is the monotonic instant of the clock read the wait was
  // measured from. The timer is armed after the render, so the work done
  // since the read comes off the delay: render time never shifts the grid
  // (an 8 ms render would otherwise put every wake 8 ms past its frame).
  const arm = (readAt: number, waitMs: number) => {
    dueAt = readAt + waitMs;
    const delay = Math.max(1, Math.ceil(dueAt - host.monotonic()));
    timer = host.setTimeout(tick, delay);
  };

  function tick() {
    timer = 0;
    if (stopped) return;
    const readAt = host.monotonic();
    const now = host.now();
    if (now === null) {
      deadlineMs = null;
      timer = host.setTimeout(tick, NO_CLOCK_RETRY_MS);
      return;
    }
    const waitMs = ticker.tickGrid(now, fps);
    deadlineMs = now + waitMs;
    arm(readAt, waitMs);
  }

  const cancel = () => {
    if (timer) host.clearTimeout(timer);
    timer = 0;
  };

  const realign = () => {
    if (stopped || !timer) return;
    // The first reading: a hidden page's timers may come a second late.
    if (deadlineMs === null) return renderNow();
    const now = host.now();
    if (now === null) return;
    const byClock = deadlineMs - now;
    const byTimer = dueAt - host.monotonic();
    if (Math.abs(byClock - byTimer) <= REALIGN_TOLERANCE_MS) return;
    // The step may have moved "now" into another frame (or a backward step
    // put the old deadline seconds away): render the frame "now" is in and
    // re-arm from the new clock.
    host.clearTimeout(timer);
    timer = 0;
    tick();
  };

  const renderNow = () => {
    if (stopped) return;
    cancel();
    tick();
  };

  const offAnchor = host.onAnchor?.(realign);
  const offVisible = host.onVisible?.(renderNow);
  tick();
  return () => {
    stopped = true;
    cancel();
    offAnchor?.();
    offVisible?.();
  };
}
