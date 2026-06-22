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
  window.setInterval(() => void reanchor(), REANCHOR_INTERVAL_MS);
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
