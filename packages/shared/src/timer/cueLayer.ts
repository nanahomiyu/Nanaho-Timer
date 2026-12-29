/**
 * Rhythm aids v2 on the compositor (docs/core-contracts.md section 13).
 *
 * The core plans every cue as keyframed segments on the display clock
 * (`CueTrack`); this module turns each segment into one Web Animation on the
 * element the surface binds it to, with `startTime` mapped from the display
 * clock onto the element's document timeline. The browser then runs every
 * aid on the compositor: no JavaScript per frame, and the digits keep their
 * own frame grid (`frameLoop.ts`), untouched.
 *
 * Re-plan at the core horizon, on clock corrections and on resume.
 * The same repeating plan spans phase changes.
 *
 * Cue frame-rate cap: on a display faster than 1.1 x the cap (a 120 Hz
 * screen with the default 60), each run of motion is baked into step-end
 * keyframes drawn on every m-th vsync (m = ceil(hz / cap - 0.1)), counted
 * from the vsync nearest the contact so one cue frame shows it; each flips
 * half a vsync before its vsync, so frame-time jitter cannot move it to a
 * neighbour, and holds the curve's value at that vsync. Compositor
 * keyframes avoid recalculating styles on every refresh. Locking the
 * cap to vsync keeps frames evenly spaced even when a free-running
 * timer would drift. The lock uses requestAnimationFrame timestamps
 * (31 the first time a plan moves something, nine to re-lock every 8 s while
 * a capped plan moves, which also measures the drift); a display whose cue
 * grid cannot repeat every second within 0.25 ms (75 Hz at 60), one no
 * faster than the cap, or the cap at the display rate draws the curves as
 * planned. A plan with no motion (Window Accent alone) never touches rAF.
 */
import { BATTLE_DURATION_MS } from "./timer";
import type { BattleStart } from "./overlayTick";
import {
  EASE,
  EL,
  PROP,
  SEG_EMPH,
  copyIterations,
  cueTrack,
  parsePlan,
  type CuePlanView,
  type CueTrack,
  type PlanSegment,
} from "./customization";

/** One element a segment animates, and how a plan value becomes CSS. */
export interface CueBinding {
  el: HTMLElement;
  css(prop: number, value: number): string;
  /** Created for this plan (a target's emphasised copy): removed on stop. */
  temp?: boolean;
}

export interface CueSurface {
  /** Elements for one instance of `element` (`copy` of an every-second
   * segment, or an emphasised one-shot when `emph`). */
  bind(element: number, copy: number, emph: boolean): CueBinding[];
}

export interface CueLayerOptions {
  battleStartMs: BattleStart;
  config: Int32Array;
  env: number;
  /** Cue fps cap: 30, 60, or 0 = the display rate. */
  cueFps: number;
  /** Contact phase: display ms mod 1000 of every contact. */
  contactPhaseMs: number;
  surface: CueSurface;
  /** Calibrated display clock (ms, fractional), null before an anchor. It
   * reads the opener's `performance` (Document PiP keeps the opener's
   * clock). */
  now(): number | null;
  onAnchor?(fn: () => void): () => void;
  /** Window owning the elements, timers and rAF (Document PiP). */
  win?: Window;
  /** Starts at rest there (`rest`), null: moving. */
  still?: number | null;
}

export interface CueLayer {
  stop(): void;
  /** Re-plan now (geometry changed). */
  replan(): void;
  /** One still picture, of display instant `ms`: every aid stays in its frame
   * and nothing wakes up until the next one or `move`. */
  rest(ms: number): void;
  /** The aids follow `now` again. */
  move(): void;
  /** Plans built and active cap step (0 keeps the planned curves). */
  readonly stats: { plans: number; stepMs: number; hz: number };
  /** Convert a window timeline timestamp to the display clock. */
  toDisplay(timelineMs: number): number;
}

const QUAD_IN = "cubic-bezier(0.3333, 0, 0.6667, 0.3333)";
const QUAD_OUT = "cubic-bezier(0.3333, 0.6667, 0.6667, 1)";
export const cueEasing = (ease: number): string =>
  ease === EASE.STEP
    ? "step-end"
    : ease === EASE.QUAD_IN
      ? QUAD_IN
      : ease === EASE.QUAD_OUT
        ? QUAD_OUT
        : "linear";

const CSS_PROP = ["opacity", "transform", "transform", "transform"];

/** One keyframe of a segment, before the CSS mapping. */
export interface CueKeyframe {
  offset: number;
  easing: string;
  value: number;
}

/**
 * A segment's keys as Web Animation keyframes over one period. The core
 * holds the first key's value before it and the last key's value after it
 * (to the period end); Web Animations would instead synthesize neutral
 * keyframes at offsets 0 and 1 (the element's base style), so both ends are
 * closed explicitly with the held value.
 */
export function segmentKeyframes(seg: PlanSegment): CueKeyframe[] {
  const period = Math.max(1, seg.periodMs);
  const frames: CueKeyframe[] = seg.keys.map((k) => ({
    offset: Math.min(1, Math.max(0, k.at / period)),
    easing: cueEasing(k.ease),
    value: k.value,
  }));
  if (!frames.length) return frames;
  const first = frames[0];
  if (first.offset > 0)
    frames.unshift({ ...first, offset: 0, easing: "step-end" });
  const last = frames[frames.length - 1];
  if (last.offset < 1) frames.push({ ...last, offset: 1, easing: "linear" });
  return frames;
}

/** A key interval moves something: eased (not a step) between two values. */
const movingInterval = (seg: PlanSegment, i: number): boolean =>
  seg.keys[i].ease !== EASE.STEP && seg.keys[i].value !== seg.keys[i + 1].value;

/** The segment's curve `t` ms into one period, unrounded (the core's
 * `cue_sample` rounds it): held before the first key and after the last. */
export function segmentValueAt(seg: PlanSegment, t: number): number {
  const keys = seg.keys;
  if (!keys.length) return 0;
  if (t < keys[0].at) return keys[0].value;
  for (let i = 0; i + 1 < keys.length; i++) {
    const a = keys[i];
    const b = keys[i + 1];
    if (t >= b.at) continue;
    if (a.ease === EASE.STEP || b.at <= a.at) return a.value;
    const x = (t - a.at) / (b.at - a.at);
    const e =
      a.ease === EASE.QUAD_IN
        ? x * x
        : a.ease === EASE.QUAD_OUT
          ? 1 - (1 - x) * (1 - x)
          : x;
    return a.value + (b.value - a.value) * e;
  }
  return keys[keys.length - 1].value;
}

/** The cap grid of one copy, in its period's ms: cue frames are shown on
 * the vsyncs `phaseMs + j * stepMs`; each flips `leadMs` (half a vsync)
 * before its vsync, so frame-time jitter never moves it to a neighbour. */
export interface CueGrid {
  phaseMs: number;
  stepMs: number;
  leadMs: number;
}

/**
 * A moving segment's keyframes under a frame-rate cap. Inside each run of
 * moving key intervals (and on the first grid vsync after it, which shows
 * where the motion ended) the segment is drawn only on the grid vsyncs: one
 * step-end keyframe per grid vsync, flipping `leadMs` before it and holding
 * the curve's value at the vsync itself. Keys away from motion stay exact.
 * Keyframes that would repeat the previous value are left out, so a hold
 * costs no frames. `wrap`: the segment repeats (a value past the period end
 * is the next iteration's); otherwise the curve holds its ends.
 */
export function steppedKeyframes(
  seg: PlanSegment,
  grid: CueGrid,
  wrap: boolean,
): CueKeyframe[] {
  const period = Math.max(1, seg.periodMs);
  const keys = seg.keys;
  const { phaseMs, stepMs, leadMs } = grid;
  if (!keys.length || !(stepMs > 0)) return segmentKeyframes(seg);
  const mod = (t: number) => ((t % period) + period) % period;
  const curve = (t: number) => segmentValueAt(seg, wrap ? mod(t) : t);
  const pts: { t: number; v: number }[] = [];
  // Runs of consecutive moving intervals.
  const runs: [number, number][] = [];
  const near = new Set<number>();
  for (let i = 0; i + 1 < keys.length; i++) {
    if (!movingInterval(seg, i)) continue;
    near.add(i);
    near.add(i + 1);
    const last = runs[runs.length - 1];
    if (last && last[1] >= keys[i].at) last[1] = keys[i + 1].at;
    else runs.push([keys[i].at, keys[i + 1].at]);
  }
  for (const [a, b] of runs) {
    for (let j = Math.ceil((a - phaseMs) / stepMs - 1e-9); ; j++) {
      const g = phaseMs + j * stepMs;
      pts.push({ t: g - leadMs, v: curve(g) });
      if (g >= b - 1e-9) break;
    }
  }
  // Exact keys hold the curve's own value (a key on the period end is the
  // held last value, not the next iteration's first).
  keys.forEach((k, i) => {
    if (near.has(i) || (wrap && k.at >= period)) return;
    pts.push({ t: k.at, v: segmentValueAt(seg, k.at) });
  });
  // Into one period: a repeating segment's flips wrap round; otherwise those
  // before 0 only set the start value and those past the end are dropped.
  let start: { t: number; v: number } | null = null;
  const inside: { t: number; v: number }[] = [];
  for (const p of pts) {
    const t = wrap ? mod(p.t) : p.t;
    if (t >= 0 && t < period) inside.push({ t, v: p.v });
    else if (!wrap && t < 0 && (!start || t >= start.t)) start = p;
  }
  inside.sort((x, y) => x.t - y.t);
  const v0 = wrap
    ? inside.length
      ? (inside.find((p) => p.t === 0) ?? inside[inside.length - 1]).v
      : curve(0)
    : (start?.v ?? curve(0));
  const frames: CueKeyframe[] = [{ offset: 0, easing: "step-end", value: v0 }];
  for (const p of inside) {
    const last = frames[frames.length - 1];
    if (p.t === 0) {
      last.value = p.v;
      continue;
    }
    if (p.v === last.value) continue;
    if (p.t / period - last.offset < 1e-9) {
      last.value = p.v;
      continue;
    }
    frames.push({ offset: p.t / period, easing: "step-end", value: p.v });
  }
  frames.push({
    offset: 1,
    easing: "linear",
    value: frames[frames.length - 1].value,
  });
  return frames;
}

/** A segment moves something (a non-opacity property changing smoothly). */
function isMotion(seg: PlanSegment): boolean {
  if (seg.prop === PROP.OPACITY) return false;
  for (let i = 0; i + 1 < seg.keys.length; i++)
    if (movingInterval(seg, i)) return true;
  return false;
}

/** Vsync model of a window: `t0` is a frame time (its document timeline,
 * where rAF stamps and compositor animation frames both come from), every
 * `period` ms. `hz` is the nominal rate it was snapped to. */
interface Vsync {
  t0: number;
  period: number;
  hz: number;
}
const COMMON_HZ = [50, 60, 72, 75, 90, 100, 120, 144, 165, 180, 240];
const vsyncs = new WeakMap<Window, Vsync>();
/** Per window: the timeline instant of the last cap grid vsync chosen for a
 * (contact phase, m) pair, shared by every layer of the window. */
const gridAnchors = new WeakMap<Window, Map<string, number>>();

/** Phase of `stamps` on a `period` grid: the median residual, so one late
 * frame does not move it. */
function vsyncPhase(stamps: number[], period: number): number {
  const ref = stamps[stamps.length - 1];
  const r = stamps
    .map((s) => {
      const d = s - ref;
      return d - Math.round(d / period) * period;
    })
    .sort((x, y) => x - y);
  return ref + r[r.length >> 1];
}

/**
 * Lock (or re-lock) the vsync model of `win` from `n` rAF stamps. The first
 * lock snaps the median interval to a common rate; a re-lock keeps the rate
 * and refines the period from the phase moved since the last lock (exact
 * after a few seconds), so drift is measured, not guessed.
 */
function lockVsync(
  win: Window,
  n: number,
  done: (v: Vsync) => void,
): () => void {
  const stamps: number[] = [];
  let raf = 0;
  const frame = (t: number) => {
    stamps.push(t);
    if (stamps.length < n) {
      raf = win.requestAnimationFrame(frame);
      return;
    }
    raf = 0;
    const old = vsyncs.get(win);
    let v: Vsync;
    if (old) {
      const t0 = vsyncPhase(stamps, old.period);
      const k = Math.round((t0 - old.t0) / old.period);
      // Refine only over a long baseline: two layers in one window re-lock
      // frames apart, and one stamp's jitter over a few frames would skew it.
      const period =
        k > 0 &&
        t0 - old.t0 >= 2000 &&
        Math.abs((t0 - old.t0) / k - old.period) < old.period * 0.005
          ? (t0 - old.t0) / k
          : old.period;
      v = { t0: vsyncPhase(stamps, period), period, hz: old.hz };
    } else {
      const d = stamps
        .slice(1)
        .map((x, i) => x - stamps[i])
        .filter((x) => x > 2 && x < 60)
        .sort((a, b) => a - b);
      let hz = 60;
      if (d.length > 10) {
        // Stamps are coarsened and jittered: snap the median to a common rate.
        const raw = 1000 / d[d.length >> 1];
        hz =
          COMMON_HZ.find((x) => Math.abs(raw - x) / x < 0.03) ??
          Math.round(raw);
      }
      v = { t0: vsyncPhase(stamps, 1000 / hz), period: 1000 / hz, hz };
    }
    vsyncs.set(win, v);
    done(v);
  };
  raf = win.requestAnimationFrame(frame);
  return () => {
    if (raf) win.cancelAnimationFrame(raf);
  };
}

/** Re-lock interval while a capped plan moves; a baked grid tolerates
 * this much drift (the lead is half a vsync, the stamps jitter about 1.5 ms). */
const RELOCK_MS = 8000;
const MAX_DRIFT_MS_PER_S = 0.25;

interface Running {
  anim: Animation;
  /** Timeline start of the animation. */
  start: number;
}

export function startCueLayer(opts: CueLayerOptions): CueLayer {
  const win = opts.win ?? window;
  const perf = window.performance;
  const stats = { plans: 0, stepMs: 0, hz: 0 };
  // Every shipped engine (WebView2, WKWebView, WebKitGTK, the browsers the
  // web app supports) has Web Animations; without them the aids are simply
  // not drawn (the digits never depend on them).
  const proto = (win as Window & { Element?: typeof Element }).Element
    ?.prototype;
  if (typeof proto?.animate !== "function") {
    const none = () => {};
    return {
      stats,
      replan: none,
      rest: none,
      move: none,
      stop: none,
      toDisplay: (t) => t,
    };
  }
  // Opener performance -> the element window's timeline.
  const originShift = perf.timeOrigin - win.performance.timeOrigin;
  let stopped = false;
  let still = opts.still ?? null;
  let offset = 0; // display ms - opener performance.now()
  let plan: CuePlanView | null = null;
  let plannedMs = 0;
  let running: Running[] = [];
  let instances = new Map<string, CueBinding[]>();
  let planTimer = 0;
  let relockTimer = 0;
  // The cap, once the vsync is locked: `capM` vsyncs per cue frame on the
  // grid of `lock` (0 = the curves as planned).
  let lock: Vsync | null = null;
  let capM = 0;
  let measuring = false;
  let cancelMeasure: (() => void) | null = null;

  const timeline = (displayMs: number) => displayMs - offset + originShift;
  const display = (timelineMs: number) => timelineMs - originShift + offset;
  const mod = (x: number, m: number) => ((x % m) + m) % m;

  const clearTimers = () => {
    if (planTimer) win.clearTimeout(planTimer);
    if (relockTimer) win.clearTimeout(relockTimer);
    planTimer = relockTimer = 0;
  };

  const teardown = () => {
    clearTimers();
    for (const r of running) r.anim.cancel();
    running = [];
    for (const list of instances.values()) {
      for (const b of list) if (b.temp) b.el.remove();
    }
    instances = new Map();
    plan = null;
  };

  /** Cap the moving aids on this vsync model, or not: a display no faster
   * than 1.1 x the cap, or one whose cue grid cannot repeat every second
   * within the drift budget (75 Hz at 60), draws the curves as planned. */
  const applyLock = (v: Vsync) => {
    stats.hz = v.hz;
    lock = null;
    capM = 0;
    stats.stepMs = 0;
    if (!(1000 / v.period > opts.cueFps * 1.1)) return;
    const m = Math.max(2, Math.ceil(v.hz / opts.cueFps - 0.1));
    const step = m * v.period;
    if (Math.abs(Math.round(1000 / step) * step - 1000) > MAX_DRIFT_MS_PER_S)
      return;
    lock = v;
    capM = m;
    stats.stepMs = step;
  };

  /** The cap grid of a copy starting at display ms `origin`: the grid vsync
   * nearest the contact, then every `capM`-th vsync, on the window's latest
   * vsync model. Every layer of the window keeps the same grid lineage
   * (`gridAnchors`) while it stays within 0.75 vsync of the contact, so the
   * setup preview and the floating timer never draw a vsync apart because
   * their locks rounded differently. */
  const gridFor = (origin: number): CueGrid | null => {
    if (!lock || capM < 2) return null;
    const v = vsyncs.get(win) ?? lock;
    const step = capM * v.period;
    const contact = timeline(origin + mod(opts.contactPhaseMs - origin, 1000));
    let anchors = gridAnchors.get(win);
    if (!anchors) gridAnchors.set(win, (anchors = new Map()));
    const key = `${opts.contactPhaseMs}|${capM}`;
    let gc = v.t0 + Math.round((contact - v.t0) / v.period) * v.period;
    const prev = anchors.get(key);
    if (prev !== undefined) {
      const snapped = v.t0 + Math.round((prev - v.t0) / v.period) * v.period;
      const lineage = snapped + Math.round((contact - snapped) / step) * step;
      if (Math.abs(lineage - contact) <= 0.75 * v.period) gc = lineage;
    }
    anchors.set(key, gc);
    return {
      phaseMs: mod(display(gc) - origin, step),
      stepMs: step,
      leadMs: v.period / 2,
    };
  };

  const bindingsFor = (seg: PlanSegment, copy: number): CueBinding[] => {
    const emph = (seg.flags & SEG_EMPH) !== 0;
    const key = emph
      ? `e${seg.element}@${seg.originMs}`
      : `b${seg.element}#${copy}`;
    let list = instances.get(key);
    if (!list) {
      list = opts.surface.bind(seg.element, copy, emph);
      instances.set(key, list);
    }
    return list;
  };

  const animate = (seg: PlanSegment) => {
    const period = Math.max(1, seg.periodMs);
    const prop = CSS_PROP[seg.prop] ?? "opacity";
    const motion = isMotion(seg);
    // A capped transform can still be holding the preceding frame when
    // the wall-clock opacity step fires. Both resting positions are outside
    // the lane, so let the clip alone hide the note between approaches.
    const clipped =
      lock && seg.element === EL.NOTE && seg.prop === PROP.OPACITY;
    for (let copy = 0; copy < Math.max(1, seg.copies); copy++) {
      const iterations = copyIterations(seg, copy);
      if (iterations <= 0) continue;
      const origin = seg.originMs + copy * 1000;
      const grid = motion ? gridFor(origin) : null;
      const keyframes = grid
        ? steppedKeyframes(seg, grid, iterations > 1)
        : segmentKeyframes(seg);
      for (const b of bindingsFor(seg, copy)) {
        const frames: Keyframe[] = keyframes.map((k) => ({
          offset: k.offset,
          easing: k.easing,
          [prop]: b.css(seg.prop, clipped ? 1000 : k.value),
        }));
        const anim = b.el.animate(frames, {
          duration: period,
          iterations,
          fill: "none",
        });
        const start = timeline(origin);
        anim.startTime = start;
        running.push({ anim, start });
      }
    }
  };

  /** Lock the vsync (31 stamps the first time in a window, 9 to re-lock),
   * then bake the cap in (or not). */
  const measure = () => {
    if (measuring || stopped) return;
    measuring = true;
    cancelMeasure = lockVsync(win, vsyncs.has(win) ? 9 : 31, (v) => {
      measuring = false;
      cancelMeasure = null;
      applyLock(v);
      if (!stopped) build();
    });
  };

  /** Every animation at display instant `ms`, paused. */
  const freeze = (ms: number) => {
    clearTimers();
    cancelMeasure?.();
    cancelMeasure = null;
    measuring = false;
    for (const { anim, start } of running) {
      anim.pause();
      anim.currentTime = timeline(ms) - start;
    }
  };

  function build() {
    teardown();
    if (stopped) return;
    const now = still ?? opts.now();
    if (now === null) return;
    offset = now - perf.now();
    const t = Math.floor(now);
    plannedMs = t;
    const start =
      typeof opts.battleStartMs === "number"
        ? opts.battleStartMs
        : opts.battleStartMs(t);
    const track: CueTrack = cueTrack(t, start, opts.config, opts.env);
    plan = parsePlan(track.flat(), t);
    track.free();
    if (typeof opts.battleStartMs === "function") {
      // Practice supplies rolling starts. Resolve the next one at rollover.
      plan.validUntilMs = Math.min(
        plan.validUntilMs,
        start + BATTLE_DURATION_MS,
      );
    }
    stats.plans++;
    for (const seg of plan.segments) animate(seg);
    if (still !== null) return freeze(still);
    if (Number.isFinite(plan.validUntilMs)) {
      // The timer clamps at about 24.8 days; a farther entry re-plans early.
      const wait = Math.min(plan.validUntilMs - now, 2 ** 31 - 1);
      planTimer = win.setTimeout(build, Math.max(1, wait));
    }
    // rAF only for a plan that moves something under a cap: the first plan
    // with motion locks the vsync, a baked plan re-locks every RELOCK_MS
    // (nine frames) so drift never walks the grid off its vsyncs. An
    // opacity-only plan (Window Accent alone) never touches rAF.
    if (opts.cueFps <= 0 || !plan.segments.some(isMotion)) return;
    if (!lock && !stats.hz) measure();
    else if (lock) relockTimer = win.setTimeout(measure, RELOCK_MS);
  }

  const realign = () => {
    if (stopped || still !== null || !plan) return;
    const now = opts.now();
    if (now === null) return;
    const delta = now - perf.now() - offset;
    if (Math.abs(delta) <= 0.25) return;
    // A baked cap grid sits on the vsyncs: a slide would move it off them.
    if (Math.abs(delta) > 50 || lock) {
      build();
      return;
    }
    // A small re-anchor: slide every animation, keep the plan.
    offset += delta;
    for (const r of running) {
      r.start -= delta;
      r.anim.startTime = r.start;
    }
    if (Number.isFinite(plan.validUntilMs)) {
      if (planTimer) win.clearTimeout(planTimer);
      const wait = Math.min(plan.validUntilMs - now, 2 ** 31 - 1);
      planTimer = win.setTimeout(build, Math.max(1, wait));
    }
  };

  const onVisible = () => {
    if (win.document.visibilityState === "visible") build();
  };

  const offAnchor = opts.onAnchor?.(() => {
    if (!plan) build();
    else realign();
  });
  win.document.addEventListener("visibilitychange", onVisible);

  build();

  return {
    stats,
    replan: build,
    rest(ms) {
      if (ms === still || stopped) return;
      still = ms;
      if (plan && ms >= plannedMs && ms < plan.validUntilMs) freeze(ms);
      else build();
    },
    move() {
      if (still === null || stopped) return;
      still = null;
      build();
    },
    toDisplay: display,
    stop() {
      stopped = true;
      cancelMeasure?.();
      offAnchor?.();
      win.document.removeEventListener("visibilitychange", onVisible);
      teardown();
    },
  };
}
