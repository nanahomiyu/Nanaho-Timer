/**
 * Floating timer overlay - the contract-critical surface.
 *
 * Renders ONLY timer text and the opt-in rhythm aids (no sync state -
 * timer-surface rule) through the shared `TimerSurface`: the frame loop
 * writes digits and cue transforms straight into the DOM; React re-renders
 * only on preference changes.
 *
 * Sizing:
 * - Where the host supports window/input clip regions (Windows `SetWindowRgn`,
 *   Linux X11/LayerShell `input_shape_combine_region`), the window stays at the
 *   300%-max size of the current look (reserving milliseconds and the battle's
 *   widest minutes) all the time. Size edits (`overlay_scale`, `show_ms`,
 *   colors, opacity) NEVER resize the window: the page draws the timer in the
 *   same frame anchored via `OverlayFrame`, expands the clip region to the full
 *   window once before growing past a resting box, and shrinks the clip region
 *   back to the exact box once after `SHRINK_DELAY_MS` (400 ms) of calm.
 * - On compositors without clip regions (plain Wayland), falls back to exact
 *   window sizing (`fit_overlay` per change, calm shrink, bounded retries).
 */

import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type PointerEvent,
} from "react";
import { flushSync } from "react-dom";
import type { OverlayFrame, OverlayRegion } from "@nanaho/shared/contracts";
import { fitScale } from "@nanaho/shared/surface";
import { api, onPush, type SettingsSnapshot } from "../lib/bridge";
import { defaultLook, CFG, rhythmFromStored } from "../lib/customization";
import { OVERLAY_FPS_DEFAULT, type Boundaries } from "../lib/timer";
import { useAppCore } from "../lib/useAppCore";
import { TimerSurface } from "../components/TimerSurface";
import { useHostState } from "../desktop/hostState";

export const BASE_MAIN_FONT = 34;
export const ROOM_WAIT_MS = 250;
export const SHRINK_DELAY_MS = 400;
export const FIT_TIMEOUT_MS = 1_000;
export const MAX_FIT_RETRIES = 3;
export const RETRY_BASE_MS = 100;
const MAX_SCALE_PCT = 300;
const FIT_MAX_W = 2400;
const FIT_MAX_H = 1200;
const NO_CLOCK_SHOW_MS = 2_000;
const DRAG_THRESHOLD_PX = 4;

interface Box {
  w: number;
  h: number;
}
interface FitReply {
  placed: Box;
  frame: OverlayFrame | null;
  regionAvailable: boolean;
}
interface FitSlot {
  id: number;
  req: Box;
  timer: number;
  awaiting: Box | null;
  onReply: (() => void) | null;
}

const windowSize = (): Box => ({
  w: window.innerWidth,
  h: window.innerHeight,
});
const ceilBox = (b: Box): Box => ({ w: Math.ceil(b.w), h: Math.ceil(b.h) });
const sameReq = (a: Box, b: Box): boolean => a.w === b.w && a.h === b.h;
const near = (a: Box, b: Box): boolean =>
  Math.abs(a.w - b.w) <= 1 && Math.abs(a.h - b.h) <= 1;
const fits = (b: Box, v: Box): boolean => b.w <= v.w + 1 && b.h <= v.h + 1;
const larger = (v: Box, b: Box): boolean =>
  v.w > Math.ceil(b.w) + 1 || v.h > Math.ceil(b.h) + 1;
const clamp = (v: number, lo: number, hi: number) =>
  Math.max(lo, Math.min(hi, v));
const round2 = (v: number) =>
  Math.abs(v) < 1e-6 ? 0 : Math.round(v * 100) / 100;

/** Fallback 300%-limit estimate when the 300% off-screen probe has not yet
 * reported. Preserves aspect ratio inside `OverlayFit::MAX`. */
export function roomBox(box: Box, scalePct: number): Box {
  const s = Math.max(50, scalePct || 100);
  const k = Math.max(
    1,
    Math.min(
      MAX_SCALE_PCT / s,
      FIT_MAX_W / Math.max(1, box.w),
      FIT_MAX_H / Math.max(1, box.h),
    ),
  );
  const pad = k > 1 ? 2 : 0;
  return {
    w: Math.min(FIT_MAX_W, Math.ceil(box.w * k) + pad),
    h: Math.min(FIT_MAX_H, Math.ceil(box.h * k) + pad),
  };
}

function battleMinDigits(
  boundaries: Boundaries | null,
  growMm?: string,
): number {
  let d = 2;
  if (growMm && growMm.length > d) d = growMm.length;
  if (boundaries) {
    const rem = boundaries.prepStartUtcMs - Date.now();
    if (rem > 0) d = Math.max(d, String(Math.floor(rem / 60_000)).length);
  }
  return d;
}

function surfaceProps(settings: SettingsSnapshot) {
  const packed = rhythmFromStored(settings.rhythm ?? null);
  return {
    scale: (settings.overlay_scale ?? 100) / 100,
    look: settings.appearance?.overlay ?? defaultLook(),
    offsets:
      settings.advanced_mode_enabled && settings.offsets_ms
        ? settings.offsets_ms
        : [],
    showMs: settings.show_ms ?? true,
    layout: settings.offset_layout ?? 0,
    tags: settings.offset_tags ?? 0,
    rhythm: packed[CFG.aids] ? packed : null,
  };
}

/** Look properties that can change the 300%-max window envelope. Excludes
 * `overlay_scale`, `show_ms` (always reserved), colors, opacity and theme so
 * size/style edits never resize the window. */
function envelopeKey(settings: SettingsSnapshot, minDigits: number): string {
  const p = surfaceProps(settings);
  const tagKey = p.tags === 1 ? p.offsets.join(",") : String(p.offsets.length);
  return `${p.look.font}|${p.offsets.length}|${p.layout}|${p.tags}|${tagKey}|${p.rhythm ? p.rhythm.join(",") : ""}|${minDigits}`;
}

/** Single geometry calculation shared by CSS placement and native clip region,
 * keeping the drawn picture and its hit-test rectangle identical to subpixel. */
function placeBox(box: Box, view: Box, frame: OverlayFrame | null) {
  const scale = fitScale(box, view);
  const w = box.w * scale;
  const h = box.h * scale;
  const centeredX = (view.w - w) / 2;
  let x = centeredX;
  let y = 0;
  if (frame) {
    const exactLeft = clamp(
      frame.anchorX - w / 2,
      0,
      Math.max(0, frame.workW - w),
    );
    const exactTop = clamp(frame.anchorY, 0, Math.max(0, frame.workH - h));
    x = clamp(exactLeft - frame.x, 0, Math.max(0, view.w - w));
    y = clamp(exactTop - frame.y, 0, Math.max(0, view.h - h));
  }
  return { x, y, w, h, scale, centeredX };
}

function fitTransform(
  box: Box,
  view: Box,
  frame: OverlayFrame | null,
): { transform: string } | undefined {
  if (box.w <= 0 || box.h <= 0 || view.w <= 0 || view.h <= 0) return undefined;
  const p = placeBox(box, view, frame);
  if (
    p.scale === 1 &&
    Math.abs(p.x - p.centeredX) <= 0.1 &&
    Math.abs(p.y) <= 0.1
  ) {
    return undefined;
  }
  const x = round2(p.x);
  const y = round2(p.y);
  return {
    transform:
      p.scale === 1
        ? `translate(${x}px, ${y}px)`
        : `translate(${x}px, ${y}px) scale(${p.scale})`,
  };
}

function regionFor(
  box: Box,
  view: Box,
  frame: OverlayFrame | null,
): OverlayRegion {
  const p = placeBox(box, view, frame);
  return { x: p.x, y: p.y, width: p.w, height: p.h };
}

function regionCovers(outer: OverlayRegion, inner: OverlayRegion): boolean {
  return (
    inner.x >= outer.x - 0.5 &&
    inner.y >= outer.y - 0.5 &&
    inner.x + inner.width <= outer.x + outer.width + 0.5 &&
    inner.y + inner.height <= outer.y + outer.height + 0.5
  );
}

function useHostDrag(enabled: boolean) {
  const press = useRef<{
    id: number;
    x: number;
    y: number;
    drags: boolean;
  } | null>(null);
  if (!enabled) return {};
  const release = (e: PointerEvent<HTMLElement>) => {
    if (press.current?.id !== e.pointerId) return;
    press.current = null;
    void api()
      .then((b) => b.overlay_released?.())
      .catch((err) => console.error("overlay release failed", err));
  };
  return {
    onPointerDown: (e: PointerEvent<HTMLElement>) => {
      if (e.button === 2) return;
      press.current = {
        id: e.pointerId,
        x: e.screenX,
        y: e.screenY,
        drags: e.button === 0,
      };
      e.currentTarget.setPointerCapture(e.pointerId);
    },
    onPointerMove: (e: PointerEvent<HTMLElement>) => {
      const from = press.current;
      if (from?.id !== e.pointerId || !from.drags) return;
      if (
        Math.hypot(e.screenX - from.x, e.screenY - from.y) < DRAG_THRESHOLD_PX
      )
        return;
      press.current = null;
      e.currentTarget.releasePointerCapture(e.pointerId);
      void api()
        .then((b) => b.begin_overlay_drag?.())
        .catch((err) => console.error("overlay drag failed", err));
    },
    onPointerUp: release,
    onPointerCancel: release,
  };
}

function windowMatches(box: Box): Promise<void> {
  if (near(windowSize(), box)) return Promise.resolve();
  return new Promise((resolve) => {
    const done = () => {
      window.removeEventListener("resize", look);
      window.clearTimeout(timer);
      resolve();
    };
    const look = () => {
      if (near(windowSize(), box)) done();
    };
    const timer = window.setTimeout(done, ROOM_WAIT_MS);
    window.addEventListener("resize", look);
  });
}

function windowAtLeast(w: number): Promise<void> {
  const wide = () => window.innerWidth + 1 >= w;
  if (wide()) return Promise.resolve();
  return new Promise((resolve) => {
    const done = () => {
      window.removeEventListener("resize", look);
      window.clearTimeout(timer);
      resolve();
    };
    const look = () => {
      if (wide()) done();
    };
    const timer = window.setTimeout(done, ROOM_WAIT_MS);
    window.addEventListener("resize", look);
  });
}

function callFitOverlay(w: number, h: number): Promise<FitReply | null> {
  return api()
    .then((b) => b.fit_overlay(w, h))
    .then(
      (res) => {
        if (!res || !res.ok) return null;
        const placed =
          typeof res.width === "number" && typeof res.height === "number"
            ? { w: res.width, h: res.height }
            : { w, h };
        return {
          placed,
          frame: res.frame ?? null,
          regionAvailable: Boolean(res.regionAvailable),
        };
      },
      (err) => {
        console.error("overlay not fitted", err);
        return null;
      },
    );
}

function callSetRegion(region: OverlayRegion | null): Promise<boolean> {
  return new Promise<boolean>((resolve) => {
    let done = false;
    const finish = (ok: boolean) => {
      if (done) return;
      done = true;
      window.clearTimeout(timer);
      resolve(ok);
    };
    const timer = window.setTimeout(() => finish(false), ROOM_WAIT_MS);
    void api()
      .then((b) => b.set_overlay_region?.(region))
      .then(
        (res) => finish(res?.ok !== false),
        () => finish(false),
      );
  });
}

export function OverlayWindow() {
  const [covered, setCovered] = useState(false);
  useEffect(
    () =>
      onPush("overlayCoveredChanged", ({ covered: next }) => setCovered(next)),
    [],
  );

  const core = useAppCore({ subscribeSync: false, parked: covered });
  const { settings, boundaries, bootstrap } = core;

  const [visible, setVisible] = useState(false);
  const [shown, setShown] = useState<SettingsSnapshot | null>(null);
  const [shownBox, setShownBox] = useState<Box>({ w: 0, h: 0 });
  const [view, setView] = useState<Box>(windowSize);
  const [viewFrame, setViewFrame] = useState<OverlayFrame | null>(null);
  const [minDigits, setMinDigits] = useState(2);
  const [fontTick, setFontTick] = useState(0);

  const pageRef = useRef<HTMLDivElement>(null);
  const probeWrapRef = useRef<HTMLDivElement>(null);
  const s = useRef({
    latest: null as SettingsSnapshot | null,
    shown: null as SettingsSnapshot | null,
    shownBox: { w: 0, h: 0 } as Box,
    view: windowSize(),
    visible: false,
    covered: false,
    regionMode: false,
    minDigits: 2,
    envKey: null as string | null,
    measured: { w: 0, h: 0 } as Box,
    probe: null as {
      key: string;
      forSettings: SettingsSnapshot;
      box: Box;
    } | null,
    grow: null as { w: number; h: number; mm?: string } | null,
    fitSeq: 0,
    slot: null as FitSlot | null,
    shrinkTimer: null as number | null,
    shrinkTarget: null as Box | null,
    regionState: "full" as "full" | "expanding" | OverlayRegion,
    expandPromise: null as Promise<void> | null,
    shrinkPromise: null as Promise<void> | null,
    previewActive: false,
    regionSeq: 0,
    lastFit: null as { req: Box; placed: Box } | null,
    frames: [] as Array<{ placed: Box; frame: OverlayFrame }>,
    pushedFrame: null as OverlayFrame | null,
    attempts: null as { target: Box; view: Box; count: number } | null,
    lastSettings: null as SettingsSnapshot | null,
    waitTimer: null as number | null,
    waitExpired: null as SettingsSnapshot | null,
    retryTimer: null as number | null,
    fontWait: null as string | null,
    fontReady: null as string | null,
    revealed: false,
    inLifecycle: false,
    disposed: false,
  }).current;
  s.latest = settings;
  s.shown = shown;
  s.shownBox = shownBox;
  s.view = view;
  s.visible = visible;
  s.covered = covered;
  if (!s.revealed && bootstrap?.overlayRegionAvailable) {
    s.regionMode = true;
  }

  const wantedDigits = battleMinDigits(boundaries, s.grow?.mm);
  const effectiveDigits = Math.max(minDigits, wantedDigits);
  s.minDigits = effectiveDigits;
  useEffect(() => {
    if (wantedDigits > minDigits) setMinDigits(wantedDigits);
  }, [wantedDigits, minDigits]);

  const ready = settings !== null;
  useLayoutEffect(() => {
    if (!ready) return;
    document.documentElement.style.background = "transparent";
    document.body.style.background = "transparent";
  }, [ready]);

  const frameForView = (v: Box): OverlayFrame | null =>
    s.pushedFrame ?? s.frames.find((e) => near(v, e.placed))?.frame ?? null;

  const clearTimer = (key: "waitTimer" | "retryTimer" | "shrinkTimer") => {
    if (s[key] !== null) {
      window.clearTimeout(s[key]!);
      s[key] = null;
    }
    if (key === "shrinkTimer") s.shrinkTarget = null;
  };
  const clearSlot = () => {
    if (!s.slot) return;
    const slot = s.slot;
    window.clearTimeout(slot.timer);
    s.slot = null;
    slot.onReply?.();
  };
  const applyState = (fn: () => void) => {
    if (s.inLifecycle) fn();
    else flushSync(fn);
  };
  const runInLifecycle = (fn: () => void) => {
    s.inLifecycle = true;
    try {
      fn();
    } finally {
      s.inLifecycle = false;
    }
  };

  /** Expand the native clip region to the full window once before drawing a
   * larger picture, bounded by `ROOM_WAIT_MS`. Waits for any in-flight shrink
   * to complete first so the host never applies a stale shrink after expand. */
  const expandRegion = (): Promise<void> => {
    if (!s.regionMode || s.regionState === "full") return Promise.resolve();
    clearTimer("shrinkTimer");
    if (s.expandPromise) return s.expandPromise;
    s.regionState = "expanding";
    const seq = ++s.regionSeq;
    const priorShrink = s.shrinkPromise ?? Promise.resolve();
    s.expandPromise = priorShrink
      .then(() => callSetRegion(null))
      .then(() => {
        s.expandPromise = null;
        if (s.regionSeq === seq) s.regionState = "full";
        if (!s.disposed && s.visible) reconcileRef.current();
      });
    return s.expandPromise;
  };

  /** Schedule one calm-time region shrink around the exact visible box. Never
   * shrinks while a preview drag is active. */
  const scheduleRegionShrink = () => {
    if (!s.regionMode) return;
    clearTimer("shrinkTimer");
    if (s.previewActive) return;
    s.shrinkTimer = window.setTimeout(() => {
      s.shrinkTimer = null;
      if (
        s.disposed ||
        !s.visible ||
        s.covered ||
        s.previewActive ||
        document.visibilityState !== "visible" ||
        s.slot !== null ||
        s.latest !== s.shown ||
        s.shownBox.w <= 0 ||
        s.shownBox.h <= 0
      ) {
        return;
      }
      const realView = windowSize();
      const rect = regionFor(s.shownBox, realView, frameForView(realView));
      // Mark region tight synchronously BEFORE the IPC starts so any reversal
      // arriving while this shrink is in flight waits for expandRegion() first.
      s.regionState = rect;
      const seq = ++s.regionSeq;
      const p = callSetRegion(rect).then(() => {
        if (s.shrinkPromise === p) s.shrinkPromise = null;
        if (!s.disposed && s.regionSeq === seq) {
          s.regionState = rect;
        }
      });
      s.shrinkPromise = p;
    }, SHRINK_DELAY_MS);
  };

  const commitShown = (
    next: SettingsSnapshot,
    box: Box,
    realView: Box,
    nextEnvKey?: string,
  ) => {
    clearTimer("waitTimer");
    s.waitExpired = null;
    s.grow = null;
    s.shown = next;
    if (box.w > 0 && box.h > 0) s.shownBox = box;
    s.view = realView;
    s.fontReady = next.appearance?.overlay.font ?? "inter";
    if (nextEnvKey) s.envKey = nextEnvKey;
    const frame = frameForView(realView);
    applyState(() => {
      setShown(next);
      if (box.w > 0 && box.h > 0) setShownBox(box);
      setView(realView);
      setViewFrame(frame);
    });
  };

  const recordMismatch = (target: Box) => {
    const curView = windowSize();
    s.lastFit = null;
    const same =
      s.attempts &&
      sameReq(s.attempts.target, target) &&
      near(s.attempts.view, curView);
    const count = same ? s.attempts!.count + 1 : 1;
    s.attempts = { target, view: curView, count };
    clearTimer("retryTimer");
    if (count <= MAX_FIT_RETRIES) {
      s.retryTimer = window.setTimeout(
        () => {
          s.retryTimer = null;
          if (!s.disposed) reconcileRef.current();
        },
        RETRY_BASE_MS * 2 ** (count - 1),
      );
    }
  };

  const canAsk = (req: Box, target: Box): boolean => {
    if (s.slot !== null) return false;
    const curView = windowSize();
    if (
      s.lastFit &&
      sameReq(s.lastFit.req, req) &&
      near(curView, s.lastFit.placed)
    ) {
      return false;
    }
    if (s.attempts) {
      if (
        sameReq(s.attempts.target, target) &&
        near(s.attempts.view, curView)
      ) {
        if (s.attempts.count > MAX_FIT_RETRIES || s.retryTimer !== null) {
          return false;
        }
      } else {
        s.attempts = null;
        clearTimer("retryTimer");
      }
    }
    return true;
  };

  const requestFit = (req: Box, target: Box): Promise<void> => {
    if (!canAsk(req, target)) return Promise.resolve();
    clearTimer("shrinkTimer");
    const id = ++s.fitSeq;
    return new Promise<void>((resolve) => {
      let replied = false;
      const doneReply = () => {
        if (replied) return;
        replied = true;
        resolve();
      };
      const fail = () => {
        if (s.slot?.id !== id) return;
        window.clearTimeout(s.slot.timer);
        s.slot = null;
        doneReply();
        if (s.disposed) return;
        recordMismatch(target);
        if (s.visible) reconcileRef.current();
      };
      s.slot = {
        id,
        req,
        timer: window.setTimeout(fail, FIT_TIMEOUT_MS),
        awaiting: null,
        onReply: doneReply,
      };
      void callFitOverlay(req.w, req.h).then((reply) => {
        if (s.slot?.id !== id) return;
        window.clearTimeout(s.slot.timer);
        if (s.disposed) {
          s.slot = null;
          doneReply();
          return;
        }
        if (!reply) {
          fail();
          return;
        }
        s.lastFit = { req, placed: reply.placed };
        s.pushedFrame = null;
        if (reply.regionAvailable) {
          s.regionMode = true;
          // Host clears native region on fit_overlay resize.
          s.regionState = "full";
          s.regionSeq++;
        } else if (!bootstrap?.overlayRegionAvailable) {
          s.regionMode = false;
        }
        if (reply.frame) {
          s.frames = [
            { placed: reply.placed, frame: reply.frame },
            ...s.frames.filter((f) => !near(f.placed, reply.placed)),
          ].slice(0, 3);
        }
        if (near(windowSize(), reply.placed)) {
          s.slot = null;
          s.attempts = null;
          clearTimer("retryTimer");
          doneReply();
          if (s.visible) reconcileRef.current();
          return;
        }
        s.slot = {
          id,
          req,
          timer: window.setTimeout(fail, ROOM_WAIT_MS),
          awaiting: reply.placed,
          onReply: null,
        };
        doneReply();
      });
    });
  };

  /** Fallback exact-window calm shrink (only when `regionMode` is false). */
  const scheduleWindowShrink = (target: Box) => {
    if (!canAsk(target, target)) {
      clearTimer("shrinkTimer");
      return;
    }
    if (s.shrinkTarget && sameReq(s.shrinkTarget, target)) return;
    clearTimer("shrinkTimer");
    s.shrinkTarget = target;
    s.shrinkTimer = window.setTimeout(() => {
      s.shrinkTimer = null;
      s.shrinkTarget = null;
      if (
        s.disposed ||
        !s.visible ||
        s.covered ||
        document.visibilityState !== "visible" ||
        s.slot !== null ||
        s.latest !== s.shown
      ) {
        return;
      }
      const box = s.grow ?? s.shownBox;
      const realView = windowSize();
      if (
        box.w > 0 &&
        box.h > 0 &&
        sameReq(ceilBox(box), target) &&
        fits(box, realView) &&
        larger(realView, box)
      ) {
        void requestFit(target, target);
      }
    }, SHRINK_DELAY_MS);
  };

  const waitForFont = (
    latest: SettingsSnapshot,
    currentShown: SettingsSnapshot,
  ): boolean => {
    const latestFont = latest.appearance?.overlay.font ?? "inter";
    if (latestFont === (currentShown.appearance?.overlay.font ?? "inter")) {
      s.fontWait = null;
      return false;
    }
    if (s.fontReady === latestFont || !document.fonts?.ready) return false;
    if (s.fontWait !== latestFont) {
      s.fontWait = latestFont;
      const onFonts = () => {
        if (s.disposed || s.fontWait !== latestFont) return;
        s.fontWait = null;
        s.fontReady = latestFont;
        const el = probeWrapRef.current?.querySelector<HTMLElement>(".ts");
        if (el && s.latest) {
          s.probe = {
            key: envelopeKey(s.latest, s.minDigits),
            forSettings: s.latest,
            box: { w: el.offsetWidth, h: el.offsetHeight },
          };
        }
        reconcileRef.current();
      };
      void document.fonts.ready.then(onFonts, onFonts);
    }
    return true;
  };

  const reconcile = () => {
    if (s.disposed || !s.visible || !s.latest || !s.shown) return;
    const latest = s.latest;
    const currentShown = s.shown;

    if (s.covered || document.visibilityState !== "visible") {
      clearTimer("waitTimer");
      clearTimer("retryTimer");
      clearTimer("shrinkTimer");
      if (s.slot?.awaiting) clearSlot();
      return;
    }

    const realView = windowSize();
    const frame = frameForView(realView);
    if (realView.w !== s.view.w || realView.h !== s.view.h) {
      s.view = realView;
      applyState(() => {
        setView(realView);
        setViewFrame(frame);
      });
    } else if (frame !== null) {
      applyState(() => setViewFrame(frame));
    }

    if (s.slot?.awaiting && near(realView, s.slot.awaiting)) {
      s.attempts = null;
      clearTimer("retryTimer");
      clearSlot();
    }

    // --- Fixed 300%-max window + native clip region mode (Windows / Linux) ---
    if (s.regionMode) {
      const nextEnv = envelopeKey(latest, s.minDigits);
      const envChanged = nextEnv !== s.envKey;

      if (s.slot?.awaiting) {
        clearTimer("shrinkTimer");
        if (latest !== currentShown && s.waitExpired === latest) {
          commitShown(latest, s.shownBox, realView, nextEnv);
          scheduleRegionShrink();
        }
        return;
      }

      if (!envChanged) {
        if (latest !== currentShown) {
          const mayGrow =
            (latest.overlay_scale ?? 100) >
              (currentShown.overlay_scale ?? 100) ||
            Boolean(latest.show_ms && !currentShown.show_ms);
          if (mayGrow && s.regionState !== "full") {
            void expandRegion();
            return;
          }
          commitShown(latest, s.shownBox, realView, nextEnv);
          scheduleRegionShrink();
        } else if (s.grow) {
          const g = s.grow;
          if (fits(g, realView)) {
            if (s.regionState !== "full") void expandRegion();
            scheduleRegionShrink();
          } else {
            const room = roomBox(g, latest.overlay_scale ?? 100);
            void requestFit(room, ceilBox(g));
          }
        }
        return;
      }

      // Envelope changed (font, offsets, layout, tags, rhythm aids, wider minutes).
      if (waitForFont(latest, currentShown)) return;
      if (!s.probe || s.probe.key !== nextEnv) return;
      const maxBox = s.probe.box;
      if (maxBox.w <= 0 || maxBox.h <= 0) return;
      const req = ceilBox(maxBox);
      const clampedHere =
        s.lastFit !== null &&
        sameReq(s.lastFit.req, req) &&
        near(realView, s.lastFit.placed);
      const windowReady =
        near(realView, req) || clampedHere || s.waitExpired === latest;

      if (windowReady) {
        if (s.regionState !== "full") {
          void expandRegion();
          return;
        }
        commitShown(latest, s.shownBox, realView, nextEnv);
        scheduleRegionShrink();
        return;
      }

      clearTimer("shrinkTimer");
      if (s.waitTimer === null) {
        s.waitTimer = window.setTimeout(() => {
          s.waitTimer = null;
          if (s.disposed) return;
          s.waitExpired = s.latest;
          reconcileRef.current();
        }, ROOM_WAIT_MS);
      }
      void requestFit(req, req);
      return;
    }

    // --- Fallback exact-window mode (compositors without clip regions) ---
    const needBox =
      latest !== currentShown
        ? s.probe?.forSettings === latest
          ? s.probe.box
          : null
        : (s.grow ?? s.shownBox);
    if (
      s.slot?.awaiting &&
      needBox &&
      needBox.w > 0 &&
      needBox.h > 0 &&
      !fits(needBox, realView) &&
      !fits(needBox, s.slot.req)
    ) {
      clearSlot();
    }
    if (s.slot?.awaiting) {
      clearTimer("shrinkTimer");
      if (
        latest !== currentShown &&
        s.waitExpired === latest &&
        s.probe?.forSettings === latest &&
        s.probe.box.w > 0 &&
        s.probe.box.h > 0
      ) {
        commitShown(latest, s.probe.box, realView);
      }
      return;
    }

    if (latest !== currentShown) {
      if (waitForFont(latest, currentShown)) return;
      if (!s.probe || s.probe.forSettings !== latest) return;
      const box = s.probe.box;
      if (box.w <= 0 || box.h <= 0) return;
      const exact = ceilBox(box);
      const clampedHere =
        s.lastFit !== null &&
        sameReq(s.lastFit.req, exact) &&
        near(realView, s.lastFit.placed);
      const readyToShow =
        fits(box, realView) || clampedHere || s.waitExpired === latest;

      if (readyToShow) {
        const timedOut =
          !fits(box, realView) && !clampedHere && s.waitExpired === latest;
        commitShown(latest, box, realView);
        if (timedOut) {
          s.lastFit = null;
          clearTimer("shrinkTimer");
        } else if (!fits(box, realView)) {
          clearTimer("shrinkTimer");
          void requestFit(exact, exact);
        } else if (larger(realView, box)) {
          scheduleWindowShrink(exact);
        } else {
          clearTimer("shrinkTimer");
        }
        return;
      }

      clearTimer("shrinkTimer");
      if (s.waitTimer === null) {
        s.waitTimer = window.setTimeout(() => {
          s.waitTimer = null;
          if (s.disposed) return;
          s.waitExpired = s.latest;
          reconcileRef.current();
        }, ROOM_WAIT_MS);
      }
      void requestFit(exact, exact);
      return;
    }

    clearTimer("waitTimer");
    s.waitExpired = null;
    const box = s.grow ?? s.shownBox;
    if (box.w <= 0 || box.h <= 0) return;
    const exact = ceilBox(box);
    if (!fits(box, realView)) {
      clearTimer("shrinkTimer");
      void requestFit(exact, exact);
    } else if (larger(realView, box)) {
      scheduleWindowShrink(exact);
    } else {
      clearTimer("shrinkTimer");
    }
  };

  const reconcileRef = useRef(reconcile);
  reconcileRef.current = reconcile;
  const resetAfterShow = () => {
    if (s.slot?.awaiting) clearSlot();
    s.lastFit = null;
    s.attempts = null;
    clearTimer("retryTimer");
  };

  useEffect(() => {
    s.disposed = false;
    const onResize = () => {
      const realView = windowSize();
      if (s.slot?.awaiting && near(realView, s.slot.awaiting)) {
        s.attempts = null;
        clearTimer("retryTimer");
        clearSlot();
      }
      if (!s.slot?.awaiting) {
        if (s.lastFit && !near(realView, s.lastFit.placed)) s.lastFit = null;
        s.attempts = null;
        clearTimer("retryTimer");
      }
      reconcileRef.current();
    };
    const onVisibility = () => {
      if (document.visibilityState === "visible" && !s.covered)
        resetAfterShow();
      reconcileRef.current();
    };
    const offPreview = onPush("overlayPreviewActive", ({ active }) => {
      if (s.disposed) return;
      s.previewActive = active;
      if (active) {
        clearTimer("shrinkTimer");
      } else if (
        s.regionMode &&
        s.visible &&
        !s.covered &&
        s.regionState === "full"
      ) {
        scheduleRegionShrink();
      }
    });
    const offFrame = onPush("overlayFrameChanged", (frame) => {
      if (s.disposed) return;
      s.pushedFrame = frame;
      setViewFrame(frame);
      if (
        s.regionMode &&
        s.visible &&
        !s.covered &&
        !s.previewActive &&
        s.slot === null &&
        s.latest === s.shown &&
        s.regionState !== "full" &&
        s.regionState !== "expanding" &&
        s.shrinkTimer === null &&
        s.shownBox.w > 0 &&
        s.shownBox.h > 0
      ) {
        const rect = regionFor(s.shownBox, windowSize(), frame);
        s.regionState = rect;
        const seq = ++s.regionSeq;
        const p = callSetRegion(rect).then(() => {
          if (s.shrinkPromise === p) s.shrinkPromise = null;
          if (!s.disposed && s.regionSeq === seq) s.regionState = rect;
        });
        s.shrinkPromise = p;
      }
    });
    window.addEventListener("resize", onResize);
    document.addEventListener("visibilitychange", onVisibility);
    return () => {
      s.disposed = true;
      offPreview();
      offFrame();
      window.removeEventListener("resize", onResize);
      document.removeEventListener("visibilitychange", onVisibility);
      clearTimer("waitTimer");
      clearTimer("retryTimer");
      clearTimer("shrinkTimer");
      clearSlot();
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  useEffect(() => {
    if (!covered) resetAfterShow();
    runInLifecycle(() => reconcileRef.current());
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [covered]);

  useLayoutEffect(() => {
    if (!visible || !settings) return;
    if (settings !== s.lastSettings) {
      s.lastSettings = settings;
      s.attempts = null;
      clearTimer("retryTimer");
    }
    runInLifecycle(() => reconcileRef.current());
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [visible, settings, effectiveDigits, fontTick]);

  const onProbeSize = useCallback((w: number, h: number) => {
    if (!s.latest) return;
    s.probe = {
      key: envelopeKey(s.latest, s.minDigits),
      forSettings: s.latest,
      box: { w, h },
    };
    runInLifecycle(() => reconcileRef.current());
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const onSize = useCallback((w: number, h: number) => {
    s.measured = { w, h };
    if (!s.revealed) {
      s.shownBox = { w, h };
      setShownBox({ w, h });
      return;
    }
    if (!s.visible) return;
    s.grow = null;
    if (s.shownBox.w !== w || s.shownBox.h !== h) {
      s.shownBox = { w, h };
      setShownBox({ w, h });
      if (s.regionMode) {
        if (
          s.regionState !== "full" &&
          s.regionState !== "expanding" &&
          !regionCovers(
            s.regionState,
            regionFor({ w, h }, windowSize(), frameForView(windowSize())),
          )
        ) {
          void expandRegion().then(() => {
            if (!s.disposed) scheduleRegionShrink();
          });
        } else {
          scheduleRegionShrink();
        }
      }
    }
    runInLifecycle(() => reconcileRef.current());
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const onGrow = useCallback((w: number, h: number, mm?: string) => {
    s.grow = mm !== undefined ? { w, h, mm } : { w, h };
    if (mm && mm.length > s.minDigits) {
      s.minDigits = mm.length;
      setMinDigits(mm.length);
    }
    clearTimer("shrinkTimer");
    if (s.regionMode && fits({ w, h }, windowSize())) {
      return expandRegion().then(() => {
        if (!s.disposed) scheduleRegionShrink();
      });
    }
    reconcileRef.current();
    return windowAtLeast(w);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const show = useCallback(() => {
    if (s.revealed || !s.latest) return;
    const initial = s.latest;
    s.revealed = true;
    s.lastSettings = initial;
    const initialBox = s.measured;
    const initEnv = envelopeKey(initial, s.minDigits);
    const req = s.regionMode
      ? ceilBox(
          s.probe?.key === initEnv && s.probe.box.w > 0
            ? s.probe.box
            : roomBox(initialBox, initial.overlay_scale ?? 100),
        )
      : ceilBox(initialBox);
    const firstFit =
      initialBox.w > 0 && initialBox.h > 0
        ? requestFit(req, req)
        : Promise.resolve();
    void firstFit
      .then(async () => {
        if (s.disposed) return;
        if (s.regionMode && s.slot?.awaiting) {
          await windowMatches(s.slot.awaiting);
          if (s.disposed) return;
          if (s.slot?.awaiting && near(windowSize(), s.slot.awaiting)) {
            clearSlot();
          }
        }
        const realView = windowSize();
        const regionView = s.lastFit?.placed ?? realView;
        const frame = frameForView(regionView);
        if (s.regionMode && initialBox.w > 0 && initialBox.h > 0) {
          const initRect = regionFor(initialBox, regionView, frame);
          const seq = ++s.regionSeq;
          const ok = await callSetRegion(initRect);
          if (!s.disposed && ok && s.regionSeq === seq) {
            s.regionState = initRect;
          }
        }
        if (s.disposed) return;
        s.envKey = initEnv;
        s.fontReady = initial.appearance?.overlay.font ?? "inter";
        if (s.regionMode && document.fonts?.status === "loading") {
          void document.fonts.ready.then(() => {
            if (!s.disposed && s.regionMode) {
              s.envKey = null;
              setFontTick((n) => n + 1);
            }
          });
        }
        flushSync(() =>
          runInLifecycle(() => {
            s.visible = true;
            s.shown = initial;
            s.shownBox = initialBox;
            s.view = realView;
            setShown(initial);
            setShownBox(initialBox);
            setView(realView);
            setViewFrame(frame);
            setVisible(true);
          }),
        );
        reconcileRef.current();
        requestAnimationFrame(() => {
          if (!s.disposed) reconcileRef.current();
        });
        const b = await api();
        await b?.window_ready?.();
      })
      .catch((err) => console.error("window not ready", err));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  useEffect(() => {
    if (!ready || visible) return;
    const late = window.setTimeout(show, NO_CLOCK_SHOW_MS);
    return () => window.clearTimeout(late);
  }, [ready, visible, show]);

  const drag = useHostDrag(useHostState() !== null);
  const activeSettings = visible && shown ? shown : settings;
  const active = useMemo(
    () => (activeSettings ? surfaceProps(activeSettings) : null),
    [activeSettings],
  );
  const latestProps = useMemo(
    () => (settings ? surfaceProps(settings) : null),
    [settings],
  );

  if (!settings || !active || !latestProps) return null;

  const isRegionMode = s.regionMode;
  const currentEnvKey = envelopeKey(settings, effectiveDigits);
  const needProbe = isRegionMode
    ? !covered && (!visible || s.envKey !== currentEnvKey)
    : visible && !covered && shown !== null && shown !== settings;
  const probeSampleMinutes = isRegionMode
    ? "0".repeat(effectiveDigits)
    : (s.grow?.mm ??
      pageRef.current?.querySelector(".ts-main > span")?.textContent ??
      "00");
  const fit = fitTransform(shownBox, view, viewFrame);

  return (
    <>
      <div
        ref={pageRef}
        className="overlay-page"
        data-shrunk={fit && ""}
        style={visible && !covered ? undefined : { opacity: 0 }}
        {...drag}
      >
        <TimerSurface
          kind="overlay"
          battleStartUtcMs={boundaries?.battleStartUtcMs ?? null}
          offsetsMs={active.offsets}
          showMs={active.showMs}
          fps={covered ? null : (settings.overlay_fps ?? OVERLAY_FPS_DEFAULT)}
          paused={covered}
          look={active.look}
          layout={active.layout}
          tags={active.tags}
          rhythm={active.rhythm}
          fontPx={BASE_MAIN_FONT * active.scale}
          onSize={onSize}
          onGrow={onGrow}
          onDrawn={show}
          {...(fit && { style: fit })}
          onContextMenu={(e) => {
            e.preventDefault();
            void api().then((b) => b.open_overlay_menu());
          }}
        />
      </div>
      {needProbe && (
        <div ref={probeWrapRef} className="overlay-probe" aria-hidden="true">
          <TimerSurface
            kind="overlay"
            battleStartUtcMs={null}
            offsetsMs={latestProps.offsets}
            showMs={isRegionMode ? true : latestProps.showMs}
            fps={null}
            paused
            look={latestProps.look}
            layout={latestProps.layout}
            tags={latestProps.tags}
            rhythm={latestProps.rhythm}
            fontPx={BASE_MAIN_FONT * (isRegionMode ? 3 : latestProps.scale)}
            sampleMinutes={probeSampleMinutes}
            reportEveryRender
            onSize={onProbeSize}
          />
        </div>
      )}
    </>
  );
}
