/**
 * Disciplined-clock anchor for the WebView side.
 *
 * Python remains the *only* time authority. JS measures its own offset
 * against the Python clock the same way an NTP client would: it brackets
 * `api.get_clock_utc_ms()` with `performance.now()` readings and anchors
 * at the half-RTT midpoint, keeping the best-RTT sample of each round so
 * bridge-dispatch jitter is filtered out (the Stage-0 spike measured a
 * ~3 ms one-way dispatch cost that this scheme cancels).
 *
 * Both `performance.now()` (Chromium) and Python's `time.monotonic()`
 * sit on QueryPerformanceCounter on Windows, so between re-anchors the
 * extrapolation drift is negligible; the 1 Hz re-anchor exists to track
 * the disciplined clock's own slew, not QPC drift.
 */

import { api } from "./bridge";

interface Anchor {
  utcMs: number;
  perfMs: number;
  rttMs: number;
}

let anchor: Anchor | null = null;
let started = false;
// When set, the 1 Hz re-anchor loop is parked: a window that Python has
// hidden behind the overlay paints nothing, so polling the bridge every
// second only burns a JS<->Python round trip and a disciplined-clock lock
// the sync thread (and the *visible* overlay's own anchor) want. The
// extrapolated clock keeps running off `performance.now()` while parked,
// so nothing goes stale; `resumeClock` re-anchors the instant the surface
// is shown again. See `useAppCore`'s setup-window suspend wiring.
let suspended = false;

const REANCHOR_INTERVAL_MS = 1000;
const SAMPLES_PER_ROUND = 3;
// A round only replaces the current anchor when its best RTT is not
// wildly worse — protects against a momentarily wedged bridge thread
// poisoning a good anchor. Stale anchors (> 10 s) are replaced
// unconditionally so the clock can never wedge permanently.
const RTT_ACCEPT_FACTOR = 4;
const ANCHOR_MAX_AGE_MS = 10_000;

async function sampleOnce(): Promise<Anchor | null> {
  try {
    const bridge = await api();
    const t0 = performance.now();
    const utcMs = await bridge.get_clock_utc_ms();
    const t1 = performance.now();
    return { utcMs, perfMs: (t0 + t1) / 2, rttMs: t1 - t0 };
  } catch {
    return null;
  }
}

async function reanchor(): Promise<void> {
  let best: Anchor | null = null;
  for (let i = 0; i < SAMPLES_PER_ROUND; i++) {
    const sample = await sampleOnce();
    if (sample && (!best || sample.rttMs < best.rttMs)) best = sample;
  }
  if (!best) return;
  const current = anchor;
  if (
    current &&
    performance.now() - current.perfMs < ANCHOR_MAX_AGE_MS &&
    best.rttMs > current.rttMs * RTT_ACCEPT_FACTOR &&
    best.rttMs > 5
  ) {
    return; // keep the better-quality anchor
  }
  anchor = best;
}

/** Start the 1 Hz re-anchor loop (idempotent). */
export function startClock(): void {
  if (started) return;
  started = true;
  void reanchor();
  window.setInterval(() => {
    // Skip the round while the window is parked (hidden); `forceReanchor`
    // stays unconditional so a calibration edit on a *visible* surface
    // still refreshes immediately.
    if (suspended) return;
    void reanchor();
  }, REANCHOR_INTERVAL_MS);
}

/** Park the re-anchor loop (idempotent). For a window Python has hidden. */
export function suspendClock(): void {
  suspended = true;
}

/** Un-park the re-anchor loop and refresh immediately (idempotent).
 *
 * Called when a parked window is revealed again. The eager re-anchor means
 * the surface shows fresh disciplined time the instant it returns rather
 * than waiting up to a second for the next scheduled round. */
export function resumeClock(): void {
  if (!suspended) return;
  suspended = false;
  void reanchor();
}

/** Force an immediate re-anchor round (fire-and-forget).
 *
 * The 1 Hz loop already picks up a server-side change within a second;
 * this exists so a manual-calibration edit reflects on the live timer
 * surface right away instead of on the next scheduled tick. Safe to call
 * before {@link startClock}: the first anchor it lands becomes current. */
export function forceReanchor(): void {
  void reanchor();
}

/** Extrapolated disciplined UTC in ms, or null before the first anchor. */
export function utcNowMs(): number | null {
  if (!anchor) return null;
  return anchor.utcMs + (performance.now() - anchor.perfMs);
}

/** True once at least one anchor round has landed. */
export function clockReady(): boolean {
  return anchor !== null;
}
