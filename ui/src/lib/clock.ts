/**
 * This window's disciplined clock: the shared midpoint anchor
 * (`createClockAnchor`) reading the host over the bridge. One per window.
 */
import { createClockAnchor } from "@nanaho/shared/timer";
import { api, onPush } from "./bridge";

const clock = createClockAnchor({
  ready: api,
  read: (bridge) =>
    bridge.get_clock_sample
      ? bridge.get_clock_sample()
      : bridge.get_clock_utc_ms(),
  projector: (bridge) => bridge.clock_projector,
});

/** Run `listener` after every accepted re-anchor; returns the unsubscribe. */
export const onAnchor = clock.onAnchor;

/** Start the 1 Hz re-anchor loop (idempotent). */
export function startClock(): void {
  clock.start((moved) => onPush("clockChanged", moved));
}

/** Park the re-anchor loop, for a window the host has hidden (idempotent). */
export const suspendClock = clock.suspend;
/** Un-park the re-anchor loop and refresh at once (idempotent). */
export const resumeClock = clock.resume;
/** One immediate round: a calibration edit shows without waiting. */
export const forceReanchor = clock.force;

/** Practice uses raw UTC throughout. Settings can change independently
 * of the accepted sample, including between Apply and Play Again. */
export const rawUtcAtMs = clock.rawUtcAt;
export const rawUtcNowMs = (): number | null =>
  clock.rawUtcAt(performance.now());

/** Calibrated UTC at a DOM event's monotonic timeStamp, in this window. */
export const utcAtMs = clock.utcAt;
/** Extrapolated display UTC in ms, or null before the first anchor. */
export const utcNowMs = (): number | null => clock.utcAt(performance.now());

/** True once at least one anchor round has landed. */
export const clockReady = clock.ready;
