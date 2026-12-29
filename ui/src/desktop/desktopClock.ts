/**
 * The desktop host's clock, projected in this window.
 *
 * The page keeps two things apart: the host's clock model (`ClockModel`, the
 * core's own slew and drift curve) and the mapping from `performance.now()`
 * to the host's monotonic clock, measured the way an NTP client would. Both
 * hold for as long as nothing moves, so a visible window asks the host once
 * every 10 s and a hidden one never. `read()` answers the 1 Hz anchor loop
 * (`lib/clock.ts`) from the projection, without a call, and `projector` every
 * frame and input stamp between two of them.
 *
 * Without the core's `ClockModel` a flat line would miss drift and slew, so
 * `read()` then passes each reading through from the host, as before.
 */
import type {
  ClockChange,
  ClockModelSnapshot,
  ClockProjector,
} from "@nanaho/shared/contracts";

/** `ClockModel` of the core's WASM binding. */
export interface ClockProjection {
  utcNs(monoNs: bigint): bigint;
  free(): void;
}
export type ClockProjectionClass = new (
  utcRef: bigint,
  monoRef: bigint,
  driftPpm: number,
  slewStart: bigint,
  slewEnd: bigint,
  slewTotal: bigint,
) => ClockProjection;

/** The binding's projection, or null from a core built without it. */
export function clockProjection(exports: object): ClockProjectionClass | null {
  const found: unknown = Reflect.get(exports, "ClockModel");
  return typeof found === "function" ? (found as ClockProjectionClass) : null;
}

export interface DesktopClockPorts {
  projection: ClockProjectionClass | null;
  model(): Promise<ClockModelSnapshot>;
  sample(): Promise<[rawUtcMs: number, calibrationMs: number]>;
  /** The projected clock changed: anchors taken from it are out of date. */
  moved(): void;
}

export interface DesktopClock {
  /** The first round, visible or not: a window needs time to draw. */
  start(): void;
  /** Raw UTC and calibration now, as the host's `get_clock_sample`. */
  read(): Promise<[rawUtcMs: number, calibrationMs: number]>;
  /** The same at any `performance.now()` stamp, at once. */
  projector: ClockProjector;
  /** The host published a new clock. */
  changed(change: ClockChange): void;
  /** The stored calibration, from the settings. */
  setCalibration(ms: number): void;
  /** The one a drag shows over it, or null once it has ended. */
  previewCalibration(ms: number | null): void;
  setVisible(visible: boolean): void;
  dispose(): void;
}

export const WATCHDOG_MS = 10_000;
/** Past this a mapping is no longer held against a consistent sample, and
 * one that nothing confirmed is replaced by the next sample. */
const MAX_AGE_MS = 30_000;
const PROBES = 3;
const PROBE_TIMEOUT_MS = 2_000;
const RETRY_MS = 250;
/** Rounds the host may answer from before an announced change. */
const LATE_ROUNDS = 4;
/** A shift the frame loops do not realign for. */
const QUIET_SHIFT_MS = 1;
/** A sample this much worse than the mapping is confirmed before use. */
const RTT_FACTOR = 4;
const RTT_FLOOR_MS = 5;

interface Probe {
  snapshot: ClockModelSnapshot;
  monoNs: bigint;
  perfMs: number;
  rttMs: number;
  sentEdit: number;
}
type Mapping = Pick<Probe, "monoNs" | "perfMs" | "rttMs">;

/** Why a round runs, least to most: a stronger one replaces a waiting one. */
const REASONS = ["watchdog", "change", "confirm", "resume"] as const;
type Reason = (typeof REASONS)[number];

const COUNTERS = [
  "source_revision",
  "model_revision",
  "calibration_revision",
] as const;
const behind = (a: ClockChange, b: ClockChange | null): boolean =>
  b !== null && COUNTERS.some((key) => a[key] < b[key]);

const nsToMs = (ns: bigint): number =>
  Number(ns / 1_000_000n) + Number(ns % 1_000_000n) / 1e6;

export function createDesktopClock(
  ports: DesktopClockPorts,
  visibleNow: boolean,
): DesktopClock {
  let visible = visibleNow;
  let disposed = false;

  let held: ClockModelSnapshot | null = null;
  let model: ClockProjection | null = null;
  let mapping: Mapping | null = null;
  let validatedAt = -Infinity;
  let announced: ClockChange | null = null;
  // The stored calibration and the one a drag shows over it. Samples and
  // settings name the stored one, so neither can move a held thumb.
  let committed: number | null = null;
  let draft: number | null = null;
  const calibration = () => draft ?? committed;
  /** Change either; says whether the clock moved with it. */
  function calibrate(change: () => void): boolean {
    const before = calibration();
    change();
    return calibration() !== before;
  }

  // Bumped when the host's clock moves or the window comes back: a probe that
  // crossed that describes neither side of it. A calibration edit has its own
  // counter, since only the calibration of a crossing probe is in doubt.
  let generation = 0;
  let edit = 0;

  let pending: Reason | null = null;
  let running: Promise<void> | null = null;
  let timer: number | undefined;
  let failures = 0;
  /** Pass-through only: the last reading, for a hidden window. */
  let last: { rawUtcMs: number; perfMs: number } | null = null;

  const monoAt = (from: Mapping, perfMs: number): bigint =>
    from.monoNs + BigInt(Math.round((perfMs - from.perfMs) * 1e6));

  async function probe(): Promise<Probe | null> {
    const sentGen = generation;
    const sentEdit = edit;
    let timeout: number | undefined;
    try {
      const t0 = performance.now();
      const snapshot = await Promise.race([
        ports.model(),
        new Promise<never>((_, reject) => {
          timeout = window.setTimeout(
            () => reject(new Error("the clock did not answer")),
            PROBE_TIMEOUT_MS,
          );
        }),
      ]);
      const t1 = performance.now();
      if (disposed || sentGen !== generation) return null;
      // Captured before a change this page already knows of.
      if (behind(snapshot, held) || behind(snapshot, announced)) return null;
      return {
        snapshot,
        monoNs: BigInt(snapshot.mono_ns),
        perfMs: (t0 + t1) / 2,
        rttMs: t1 - t0,
        sentEdit,
      };
    } catch {
      return null;
    } finally {
      window.clearTimeout(timeout);
    }
  }

  /** Whether `p` only repeats the mapping, within what its own delay and the
   * mapping's can explain, or the page timer's resolution (1 ms in WebKit). */
  function noise(p: Probe, from: Mapping, shiftMs: number): boolean {
    return (
      shiftMs <= Math.max(QUIET_SHIFT_MS, p.rttMs / 2) ||
      (p.rttMs >= from.rttMs && shiftMs <= (p.rttMs + from.rttMs) / 2)
    );
  }

  function adopt(p: Probe, reason: Reason): void {
    const now = performance.now();
    const { snapshot } = p;
    const before = held;
    const newSource =
      !before || snapshot.source_revision > before.source_revision;
    const newModel =
      newSource || snapshot.model_revision > before.model_revision;
    const newCalibration =
      !before || snapshot.calibration_revision > before.calibration_revision;

    let moved = newModel;
    if (newModel) {
      const next = new ports.projection!(
        BigInt(snapshot.utc_ref),
        BigInt(snapshot.mono_ref),
        snapshot.drift_ppm,
        BigInt(snapshot.slew_start),
        BigInt(snapshot.slew_end),
        BigInt(snapshot.slew_total),
      );
      model?.free();
      model = next;
    }
    held = snapshot;

    const force =
      newSource ||
      reason === "resume" ||
      reason === "confirm" ||
      now - validatedAt > MAX_AGE_MS;
    if (!mapping || force) {
      mapping = p;
      moved = true;
      validatedAt = now;
    } else {
      const shift = Math.abs(nsToMs(p.monoNs - monoAt(mapping, p.perfMs)));
      if (noise(p, mapping, shift)) {
        // Confirmed, not replaced. An old mapping follows the two clocks'
        // slow drift apart in steps too small to realign for.
        validatedAt = now;
        if (
          now - mapping.perfMs > MAX_AGE_MS &&
          p.rttMs <= mapping.rttMs &&
          shift <= QUIET_SHIFT_MS
        )
          mapping = p;
      } else if (
        reason === "watchdog" &&
        p.rttMs > Math.max(RTT_FLOOR_MS, mapping.rttMs * RTT_FACTOR)
      ) {
        request("confirm");
      } else {
        mapping = p;
        moved = true;
        validatedAt = now;
      }
    }

    // The settings name the calibration; a sample does only when it holds a
    // newer one and no edit here was made since it was sent.
    if (
      (committed === null || (newCalibration && p.sentEdit === edit)) &&
      calibrate(() => (committed = snapshot.calibration_ms))
    )
      moved = true;
    // The push for this change was missed: read it properly.
    if (reason === "watchdog" && newModel) request("change");
    if (moved) ports.moved();
  }

  async function round(reason: Reason): Promise<void> {
    let best: Probe | null = null;
    const probes = reason === "watchdog" ? 1 : PROBES;
    for (let i = 0; i < probes; i++) {
      // Hidden: only the first reading is needed; showing starts afresh.
      if (disposed || (!visible && mapping)) return;
      const p = await probe();
      if (
        p &&
        (!best ||
          behind(best.snapshot, p.snapshot) ||
          (p.rttMs < best.rttMs && !behind(p.snapshot, best.snapshot)))
      )
        best = p;
      if (pending && REASONS.indexOf(pending) >= REASONS.indexOf(reason)) break;
    }
    if (disposed) return;
    try {
      if (best) adopt(best, reason);
      failures = best ? 0 : failures + 1;
    } catch (err) {
      console.error("clock model refused", err);
      failures++;
    }
    if (failures >= LATE_ROUNDS) announced = null;
  }

  function schedule(from: number): void {
    window.clearTimeout(timer);
    if (disposed || (!visible && mapping)) return;
    const wait = failures
      ? Math.min(RETRY_MS * 2 ** (failures - 1), WATCHDOG_MS)
      : Math.max(0, from + WATCHDOG_MS - performance.now());
    const reason = failures ? (mapping ? "change" : "resume") : "watchdog";
    timer = window.setTimeout(() => request(reason), wait);
  }

  async function drain(): Promise<void> {
    let from = performance.now();
    while (pending && !disposed) {
      const reason = pending;
      pending = null;
      from = performance.now();
      await round(reason);
    }
    running = null;
    schedule(from);
  }

  /** One round at a time; a request made meanwhile waits for it. */
  function request(reason: Reason): void {
    if (disposed || !ports.projection) return;
    if (!pending || REASONS.indexOf(reason) > REASONS.indexOf(pending))
      pending = reason;
    if (running) return;
    window.clearTimeout(timer);
    running = drain();
  }

  async function passThrough(): Promise<[number, number]> {
    if (!visible && last)
      return [
        last.rawUtcMs + performance.now() - last.perfMs,
        calibration() ?? 0,
      ];
    const t0 = performance.now();
    const [rawUtcMs, calibrationMs] = await ports.sample();
    last = { rawUtcMs, perfMs: (t0 + performance.now()) / 2 };
    return [rawUtcMs, calibration() ?? calibrationMs];
  }

  const rawUtcAt = (stamp: number): number | null =>
    mapping && model ? nsToMs(model.utcNs(monoAt(mapping, stamp))) : null;

  return {
    start: () => request("resume"),
    async read() {
      if (!ports.projection) return passThrough();
      if (!mapping) await running;
      const raw = rawUtcAt(performance.now());
      if (raw === null) throw new Error("the clock is not ready");
      return [raw, calibration() ?? 0];
    },
    projector: {
      rawUtcAt,
      utcAt(stamp) {
        const raw = rawUtcAt(stamp);
        return raw === null ? null : raw + (calibration() ?? 0);
      },
    },
    changed(change) {
      const known = announced ?? held;
      if (known && !behind(known, change)) return;
      const model =
        !known ||
        change.source_revision > known.source_revision ||
        change.model_revision > known.model_revision;
      announced = {
        source_revision: Math.max(
          change.source_revision,
          known?.source_revision ?? 0,
        ),
        model_revision: Math.max(
          change.model_revision,
          known?.model_revision ?? 0,
        ),
        calibration_revision: Math.max(
          change.calibration_revision,
          known?.calibration_revision ?? 0,
        ),
      };
      // The new calibration arrives with the settings, for this model.
      if (!model) return;
      generation++;
      if (!ports.projection) ports.moved();
      else if (visible || !mapping) request("change");
    },
    setCalibration(ms) {
      if (committed === ms) return;
      edit++;
      if (calibrate(() => (committed = ms))) ports.moved();
    },
    previewCalibration(ms) {
      if (calibrate(() => (draft = ms))) ports.moved();
    },
    setVisible(next) {
      if (visible === next) return;
      visible = next;
      window.clearTimeout(timer);
      generation++;
      if (!next) return;
      failures = 0;
      if (ports.projection) request("resume");
      else ports.moved();
    },
    dispose() {
      disposed = true;
      pending = null;
      window.clearTimeout(timer);
      model?.free();
      model = null;
      mapping = null;
    },
  };
}
