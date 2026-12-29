/**
 * A renderer's disciplined-clock anchor.
 *
 * The host stays the only time authority. The renderer measures its own offset
 * against the host clock the way an NTP client would: it brackets each
 * `read()` with `performance.now()` and anchors at the half-RTT midpoint,
 * keeping the best-RTT sample of each round to limit dispatch jitter.
 *
 * Between re-anchors the clock extrapolates on `performance.now()`; the 1 Hz
 * round follows the disciplined clock's own slew. A host that can project its
 * clock in this window (`HostClock.projector`) is asked at each stamp instead:
 * a line through one sample is a few ms off inside a slew.
 */
import type { ClockProjector } from "../contracts/ports";

/** The host's clock. Only `read` is timed, never the wait for the host. */
export interface HostClock<Host> {
  ready(): Promise<Host>;
  /** `[raw UTC, calibration]` in ms, or the calibrated UTC alone from a host
   * that gives no raw clock. */
  read(host: Host): Promise<[rawUtcMs: number, calibrationMs: number] | number>;
  /** The host's own projection, when it has one. */
  projector?(host: Host): ClockProjector | undefined;
}

export interface ClockAnchor {
  /** Start the 1 Hz re-anchor loop (idempotent). `onSourceMoved` subscribes
   * to the host's "clock moved" push. */
  start(onSourceMoved?: (listener: () => void) => unknown): void;
  /** Park the re-anchor loop (idempotent), for a window the host has hidden. */
  suspend(): void;
  /** Un-park the loop and refresh at once, so a revealed surface shows fresh
   * time without waiting for the next scheduled round (idempotent). */
  resume(): void;
  /** One immediate round (fire-and-forget): the source moved under this page
   * (a calibration edit), so rounds in flight are dropped too. Safe before
   * `start`. */
  force(): void;
  /** Run `listener` after every accepted re-anchor (a clock step becomes
   * visible to this window only then). Returns the unsubscribe. */
  onAnchor(listener: () => void): () => void;
  /** Calibrated UTC at a monotonic `timeStamp` of this window. */
  utcAt(stamp: number): number | null;
  /** Raw UTC (no calibration) at a monotonic stamp, or null when the host
   * does not give it. */
  rawUtcAt(stamp: number): number | null;
  /** True once at least one round has landed. */
  ready(): boolean;
}

interface Anchor {
  utcMs: number;
  rawUtcMs: number | null;
  perfMs: number;
  rttMs: number;
  // The generation when the bridge call was sent and when it returned: the
  // native clock was read in between, so the reading is at least as new as
  // the source state `sentGen` names and at most as new as `returnedGen`'s.
  sentGen: number;
  returnedGen: number;
}

const REANCHOR_INTERVAL_MS = 1000;
const SAMPLES_PER_ROUND = 3;
// Reject a much slower sample while the current anchor is fresh. A
// stalled bridge thread can inflate the RTT, but once an anchor is
// stale (> 10 s) even a slow sample must be able to replace it.
const RTT_ACCEPT_FACTOR = 4;
const ANCHOR_MAX_AGE_MS = 10_000;

export function createClockAnchor<Host>(source: HostClock<Host>): ClockAnchor {
  let anchor: (Anchor & { generation: number }) | null = null;
  let projector: ClockProjector | undefined;
  // Bumped each time the source clock moves under this page (a `clockChanged`
  // push, a calibration edit). Each round and anchor carry the generation the
  // round started in; a round may hold a pre-move sample as its best, so it
  // never replaces an anchor of its own or a newer generation once the source
  // has moved since it started (see `reanchor`).
  let generation = 0;
  let started = false;
  // While set, the 1 Hz loop is parked: a hidden window paints nothing, so a
  // bridge round trip a second would only take the lock the sync thread and
  // the visible surfaces want. The extrapolated clock keeps running.
  let suspended = false;

  const listeners = new Set<() => void>();

  async function sampleOnce(): Promise<Anchor | null> {
    try {
      const host = await source.ready();
      projector = source.projector?.(host);
      const sentGen = generation;
      const t0 = performance.now();
      const reading = await source.read(host);
      const t1 = performance.now();
      return {
        utcMs: typeof reading === "number" ? reading : reading[0] + reading[1],
        rawUtcMs: typeof reading === "number" ? null : reading[0],
        perfMs: (t0 + t1) / 2,
        rttMs: t1 - t0,
        sentGen,
        returnedGen: generation,
      };
    } catch {
      return null;
    }
  }

  async function reanchor(): Promise<void> {
    const startedAt = generation;
    let best: Anchor | null = null;
    for (let i = 0; i < SAMPLES_PER_ROUND; i++) {
      const sample = await sampleOnce();
      if (sample && (!best || sample.rttMs < best.rttMs)) best = sample;
    }
    if (!best) return;
    const current = anchor;
    if (current && current.generation > startedAt) return; // a newer anchor
    // A sample sent before the current anchor's sample returned may have read
    // an older source state than it: an older round can hold a reading taken
    // after a later move, so the round order alone let the anchor step back a
    // move.
    if (current && best.sentGen < current.returnedGen) return;
    if (current && current.generation === startedAt) {
      // The source moved since this round started: its best sample may be from
      // before the move, so it must not replace an anchor taken no earlier.
      if (startedAt !== generation) return;
      if (
        performance.now() - current.perfMs < ANCHOR_MAX_AGE_MS &&
        best.rttMs > current.rttMs * RTT_ACCEPT_FACTOR &&
        best.rttMs > 5
      ) {
        return; // keep the better-quality anchor
      }
    }
    // Otherwise the current anchor predates this round's source state, so this
    // round is better whatever its RTT (a calibration drag that outpaces a
    // round still lands one anchor per round).

    anchor = { ...best, generation: startedAt };
    for (const fn of listeners) fn();
  }

  const force = () => {
    generation++;
    void reanchor();
  };

  return {
    start(onSourceMoved) {
      if (started) return;
      started = true;
      void reanchor();
      // Take one fresh sample at once rather than render the old
      // extrapolation until the next 1 Hz round. An accepted anchor then
      // re-ticks the frame loops (`onAnchor`).
      onSourceMoved?.(() => {
        generation++;
        if (!suspended) void reanchor();
      });
      window.setInterval(() => {
        if (!suspended) void reanchor();
      }, REANCHOR_INTERVAL_MS);
    },
    suspend() {
      suspended = true;
    },
    resume() {
      if (!suspended) return;
      suspended = false;
      void reanchor();
    },
    force,
    onAnchor(listener) {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
    // Null before the first anchor either way: it is what starts the surfaces.
    utcAt: (stamp) =>
      anchor
        ? (projector?.utcAt(stamp) ?? anchor.utcMs + (stamp - anchor.perfMs))
        : null,
    rawUtcAt: (stamp) =>
      anchor?.rawUtcMs == null
        ? null
        : (projector?.rawUtcAt(stamp) ??
          anchor.rawUtcMs + (stamp - anchor.perfMs)),
    ready: () => anchor !== null,
  };
}
