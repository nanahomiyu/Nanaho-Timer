/**
 * The live timer surface shared by the floating overlay window, the browser
 * app's in-page / Picture-in-Picture overlay and the setup screen's preview.
 *
 * React renders the structure once per preference change; the frame loop
 * (`overlayTick.ts` on the core frame grid) writes digit text straight into
 * the DOM. Rhythm aids (docs/core-contracts.md section 13) run on the
 * compositor (`cueLayer.ts`, Web Animations from the core's cue plan),
 * independent of the digits' frame rate; with no aid, a frame changes text
 * only.
 *
 * Layout: the box hugs its content (inline-block). Offsets go in a rail
 * under the digits ("auto" / "below", up to three per line) or in two
 * columns beside them ("sides"; one offset takes the left column only, no
 * empty gutter on the right). Every cue element lives in one out-of-flow
 * layer: the gutter (beat pulse outside, bounce dot inside, next to the
 * digits) hangs in a wider left padding, level with the digit ink; the note
 * highway lane sits directly below (or above) the digits in `.ts-core`
 * padding so the vertical order is always digits, note highway, offsets
 * (side-column offsets stay beside); brackets, the accent and the flashes
 * float over the digits. `onSize` reports the box (layout px) so the
 * desktop window can be fitted to it.
 *
 * The clock (`now`, `onAnchor`), the battle and the settings come in as
 * props, and the frame loop runs on the window of `ownerDocument`: nothing
 * reads a global until the surface is mounted, so it also prerenders.
 *
 * Compact box: the digits are boxed by their ink (`timer/timerMetrics.ts`),
 * so every face gets the same small, even margin and sits centred. A
 * zero-size probe at the digits' baseline measures where the engine puts
 * the baseline in a 1 em line (it differs per face and OS); the ink
 * metrics do the rest in CSS (surface.css `.ts-main`).
 */
import { useEffect, useLayoutEffect, useMemo, useRef } from "react";
import { alignHighway } from "./highway";
import { watchDpr } from "../design/dpr";
import { usePrefersReducedMotion } from "../timer/usePrefersReducedMotion";
import type { ClockPort } from "../contracts/ports";
import {
  startCueLayer,
  type CueBinding,
  type CueLayer,
} from "../timer/cueLayer";
import {
  ACCENT_STYLE,
  AID,
  CFG,
  EL,
  MAX_COPIES,
  NOTE_SHAPES,
  PROP,
  RHYTHM_ENV,
  SURFACE_OVERLAY,
  drawnAids,
  offsetTagsVisible,
  resolveLook,
  windowGeometry,
  type StoredLook,
} from "../timer/customization";
import { browserFrameLoopHost, startFrameLoop } from "../timer/frameLoop";
import { lookVars, luminance, offsetTag } from "../timer/look";
import { createOverlayTicker, type BattleStart } from "../timer/overlayTick";
import { BATTLE_DURATION_MS, frameTick } from "../timer/timer";
import { faceBox } from "../timer/timerMetrics";

/** What the visitor chose for the timer. */
export interface SurfaceSettings {
  offsetsMs: readonly number[];
  showMs: boolean;
  /** Frame rate (a preset); null stops the loop (hidden setup screen). */
  fps: number | null;
  look: StoredLook;
  /** 0 auto, 1 below, 2 sides. */
  layout: number;
  /** Offset tag setting: 0 off, 1 on. */
  tags: number;
  /** Sanitized packed rhythm config, or null for no aids. */
  rhythm: Int32Array | null;
}

/** `now` and `onAnchor` must keep their identity between renders. */
export interface TimerSurfaceProps extends ClockPort {
  kind: "overlay" | "preview" | "pip" | "web" | "practice";
  /** The battle (UTC ms); null renders a static `00:00:00`. */
  boundaries: { battleStartUtcMs: BattleStart } | null;
  settings: SurfaceSettings;
  /** `now` stands still: the digits and the aids stay in the frame they are
   * in, and nothing wakes up until it goes on. */
  paused?: boolean;
  /** Main digit size in px. */
  fontPx: number;
  /** Document whose window owns the frame loop's timers (Document PiP);
   * default: the one the surface is mounted in. */
  ownerDocument?: Document | undefined;
  /** The box in layout px: a transform in `style` does not change it. */
  onSize?: (width: number, height: number) => void;
  /** The first real time is on the page, in its face, and `onSize` has had its
   * box. Not called for the static `00:00:00` of a surface without a clock. */
  onDrawn?: () => void;
  /** A longer minutes field needs this box: what is drawn stays as it is until
   * the answer settles, so a window can be made wide enough first. `mm` is the
   * pending minutes text so an overlapping settings probe measures with it. */
  onGrow?: (width: number, height: number, mm?: string) => Promise<unknown>;
  /** Initial minutes digits when `boundaries` is null (used by an off-screen
   * size-measurement probe to match a live surface's digit count). */
  sampleMinutes?: string | undefined;
  /** Report the measured box after every render (used by the overlay's
   * off-screen probe so same-size layout or offset edits are never skipped). */
  reportEveryRender?: boolean | undefined;
  className?: string;
  style?: React.CSSProperties;
  onContextMenu?: React.MouseEventHandler<HTMLDivElement>;
  onPointerDown?: React.PointerEventHandler<HTMLDivElement>;
  children?: React.ReactNode;
}

const noteCopies = Array.from({ length: MAX_COPIES }, (_, i) => i);

const rgbCss = (rgb: number): string =>
  `#${(rgb & 0xffffff).toString(16).padStart(6, "0")}`;

/** `el`'s box in `root`'s padding box (layout px, transforms ignored),
 * through any positioned ancestors in between. */
function boxIn(
  el: HTMLElement,
  root: HTMLElement,
): { left: number; top: number; width: number; height: number } {
  let top = 0;
  let left = 0;
  let node: HTMLElement | null = el;
  while (node && node !== root) {
    top += node.offsetTop;
    left += node.offsetLeft;
    node = node.offsetParent as HTMLElement | null;
  }
  return { left, top, width: el.offsetWidth, height: el.offsetHeight };
}

const startAt = (start: BattleStart, ms: number): number =>
  typeof start === "number" ? start : start(Math.floor(ms));

/** The window a mounted surface schedules on. */
const windowOf = (root: HTMLElement, doc = root.ownerDocument) =>
  doc.defaultView ?? window;

export function TimerSurface(props: TimerSurfaceProps) {
  const {
    kind,
    now,
    onAnchor,
    boundaries,
    fontPx,
    ownerDocument,
    onSize,
    reportEveryRender = false,
  } = props;
  const paused = props.paused ?? false;
  const { offsetsMs, showMs, fps, look, layout, tags, rhythm } = props.settings;
  const battleStartUtcMs = boundaries?.battleStartUtcMs ?? null;
  const reducedMotion = usePrefersReducedMotion();

  const rootRef = useRef<HTMLDivElement>(null);
  const mainRef = useRef<HTMLSpanElement>(null);
  const rowRef = useRef<HTMLDivElement>(null);
  const laneRef = useRef<HTMLSpanElement>(null);
  const layerRef = useRef<HTMLDivElement>(null);
  const baselineRef = useRef<HTMLElement>(null);
  const mmRef = useRef<HTMLSpanElement>(null);
  const ssRef = useRef<HTMLSpanElement>(null);
  const ccRef = useRef<HTMLSpanElement>(null);
  const offsetEls = useRef<(HTMLSpanElement | null)[]>([]);
  const bounceRef = useRef(0);
  const layerHandle = useRef<CueLayer | null>(null);
  /** The instant of the digits' last frame while the aids rest. */
  const restMs = useRef<number | null>(null);

  const resolved = useMemo(() => resolveLook(look, SURFACE_OVERLAY), [look]);
  const vars = useMemo(() => lookVars(resolved, look), [resolved, look]);
  const ink = faceBox(resolved.font);

  const env = reducedMotion ? RHYTHM_ENV.REDUCED_MOTION : 0;
  const drawn = useMemo(
    () => (rhythm ? drawnAids(rhythm, env) : { aids: 0, ring: false }),
    [rhythm, env],
  );
  const cfg = (name: keyof typeof CFG): number =>
    rhythm ? rhythm[CFG[name]] : 0;
  const aids = drawn.aids;
  const accent = (aids & AID.ACCENT) !== 0;
  const highway = (aids & AID.HIGHWAY) !== 0;
  const brackets = (aids & AID.BRACKETS) !== 0;
  const bounce = (aids & AID.BOUNCE) !== 0;
  const pulse = (aids & AID.PULSE) !== 0;
  const ring = pulse && drawn.ring;
  const gutter = bounce || pulse;
  const accentStyle = cfg("accent_style");
  /** How far out the brackets start, em. Without milliseconds there are no
   * digits to pass over on the right: a long way would only be an empty box,
   * so both start closer, at most 0.5 em out at the longest Travel (200 %). */
  const bracketTravel = (showMs ? 1.2 : 0.25) * (cfg("brackets_travel") / 100);
  const laneAbove = cfg("highway_lane") === 1;
  const barRight = cfg("highway_side") === 1;
  const shape = NOTE_SHAPES[cfg("highway_shape")] ?? "capsule";

  const n = offsetsMs.length;
  const sides = layout === 2 && n > 0;
  const tagsOn = offsetTagsVisible(tags, n, SURFACE_OVERLAY);
  const offsetsKey = offsetsMs.join(",");
  const rhythmKey = rhythm ? Array.from(rhythm).join(",") : "";

  // A preview at 1 Hz or stopped (the game has the focus): the aids rest as a
  // still picture, drawn with the digits' own frames.
  const resting = !paused && (fps === null || fps <= 1);
  /** Where the aids stand still for a frame of the digits: a paused surface in
   * that frame, a resting one at the middle of the target window in the second
   * the digits show. Only there is every aid that is on seen. */
  const stillAt = (frameMs: number): number => {
    if (!resting || !rhythm || battleStartUtcMs === null) return frameMs;
    const end = startAt(battleStartUtcMs, frameMs) + BATTLE_DURATION_MS;
    const second = Math.floor((end - frameMs + 5) / 1000) * 1000;
    const { centreMs } = windowGeometry(
      cfg("window_start_cs"),
      cfg("window_end_cs"),
    );
    return Math.min(end - 1, end - second - centreMs);
  };
  // The frame loop outlives an edit of the window.
  const latestStillAt = useRef(stillAt);
  const host = useRef({ onDrawn: props.onDrawn, onGrow: props.onGrow });
  useLayoutEffect(() => {
    latestStillAt.current = stillAt;
    host.current = { onDrawn: props.onDrawn, onGrow: props.onGrow };
  });
  /** Whether a real time has been drawn since the mount. */
  const drawnOnce = useRef(false);
  /** Measures now; `again` reports a box that did not change as well. */
  const measureNow = useRef<((again?: boolean) => void) | null>(null);

  // A stage transform or a move to another monitor can change the
  // physical grid without a change to the timer's layout box.
  useLayoutEffect(() => {
    const lane = laneRef.current;
    const root = rootRef.current;
    if (!lane || !root) return;
    const view = windowOf(root, ownerDocument);
    const update = () => alignHighway(lane);
    const observer = new MutationObserver(update);
    if (root.parentElement)
      observer.observe(root.parentElement, {
        attributes: true,
        attributeFilter: ["style"],
      });
    const stop = watchDpr(update, view);
    return () => {
      observer.disconnect();
      stop();
    };
  }, [highway, ownerDocument]);

  /** Cue geometry: written as CSS custom properties (layout px) on the root
   * and kept for the plan's value mapping. Only after a layout change. */
  const applyGeometry = () => {
    const root = rootRef.current;
    if (!rhythm)
      for (const side of ["t", "r", "b", "l"])
        root?.style.removeProperty(`--room-${side}`);
    const ss = ssRef.current;
    const main = mainRef.current;
    const row = rowRef.current;
    if (!root || !ss || !main || !row || !rhythm) return;
    const st = root.style;
    const px = (name: string, v: number) =>
      st.setProperty(name, `${v.toFixed(2)}px`);
    const fs = fontPx;
    const slot = ss.offsetWidth / 2 || fs * 0.6;
    // Gutter geometry: the row is 1.6 cap
    // heights, the dot 0.18 of it, the bounce two dots high, the floor on
    // the digits' baseline, the pip on their mid-height.
    const asc = ink.inkTop * fs;
    const rowH = asc * 1.6;
    const lw = Math.max(1.2, rowH * 0.022);
    const kb = cfg("bounce_size") / 100;
    const kp = cfg("pulse_size") / 100;
    const dot = 0.18 * rowH * kb;
    const pr = 0.095 * rowH * kp;
    // A least line width belongs to 100 %, so every step of a slider shows.
    const ringT = Math.max(1, fs * 0.035) * (cfg("ring_width") / 100);
    const ringR = pr * 1.3 + ringT / 2;
    const gwB = bounce
      ? Math.max(0.55 * slot, dot * 1.9, 0.5 * rowH * kb + 4)
      : 0;
    let gwP = pulse ? Math.max(0.55 * slot, 2 * pr * 1.5 + 4) : 0;
    // The approach circle at its start size fits its column (alone it may
    // overhang the box padding a little; beside the bounce column, never).
    const ringD = (2 * ringR + ringT) * (cfg("ring_start") / 100);
    if (ring) gwP = Math.max(gwP, bounce ? ringD : ringD - fs * 0.2);
    const colGap = bounce && pulse ? fs * 0.1 : 0;
    px("--col-gap", colGap);
    px("--gw-p", gwP);
    px("--gw-b", gwB);
    px("--gut-w", gwP + colGap + gwB);
    px("--gut-gap", Math.max(2, fs * 0.12));
    px("--dot", dot);
    px("--lw", lw);
    px("--floor-y", asc + Math.max(1, rowH * 0.01));
    px("--pip-r", pr);
    px("--pip-cy", asc / 2);
    px("--ring-r", ringR);
    px("--ring-t", ringT);
    root.style.setProperty("--ring-k", String(cfg("ring_start") / 100));
    // Set --lane-h before reading boxIn(row/inner) so .ts-core's lane padding
    // (in the "below" layout) is already reflected in r and inner.
    const k = cfg("highway_size") / 100;
    const laneH = fs * 0.34 * k;
    px("--lane-h", laneH);
    const r0 = boxIn(row, root);
    const sb0 = boxIn(ss, root);
    // The least padding that keeps whole what an aid draws past the digits
    // and offsets: the approach circle at its start size above and below the
    // pip, the brackets' way in on both sides of the seconds, and in "sides"
    // layout the note highway below (or above) the digits without shifting
    // their vertical anchor inside `.ts-in`.
    const inner = boxIn(row.closest<HTMLElement>(".ts-in") ?? row, root);
    const cy = r0.top + asc / 2;
    const reach = ring ? ringD / 2 : 0;
    const way = brackets
      ? fs * (0.06 + 0.2 * (cfg("brackets_size") / 100) + bracketTravel)
      : 0;
    const laneRoom = sides && highway ? laneH + fs * 0.34 : 0;
    const laneNeedT = laneAbove ? laneRoom - (r0.top - inner.top) : 0;
    const laneNeedB = !laneAbove
      ? laneRoom - (inner.top + inner.height - (r0.top + r0.height))
      : 0;
    const ringNeedT = ring ? reach - (cy - inner.top) : 0;
    const ringNeedB = ring ? reach - (inner.top + inner.height - cy) : 0;
    const brNeedL = brackets ? way - (sb0.left - inner.left) : 0;
    const brNeedR = brackets
      ? way - (inner.left + inner.width - sb0.left - sb0.width)
      : 0;
    px("--room-t", Math.max(0, ringNeedT, laneNeedT));
    px("--room-b", Math.max(0, ringNeedB, laneNeedB));
    px("--room-l", Math.max(0, brNeedL));
    px("--room-r", Math.max(0, brNeedR));
    // Positions after every padding above (gutter, core lane, and --room-*).
    const r = boxIn(row, root);
    const sb = boxIn(ss, root);
    px("--row-l", r.left);
    px("--row-t", r.top);
    px("--row-w", r.width);
    px("--row-h", r.height);
    px("--ss-l", sb.left);
    px("--ss-t", sb.top);
    px("--ss-w", sb.width);
    px("--ss-h", sb.height);
    // Highway: the lane spans the digits; notes travel at one constant rate
    // (lane travel / approach) whatever the frame rate. Its size scales the
    // whole lane alike: the height, the bar, the notes, every line.
    const b = laneH * 0.78;
    const note =
      shape === "bar"
        ? { w: b * 0.26, h: b * 1.1 }
        : shape === "capsule"
          ? { w: b * 0.5, h: b * 1.1 }
          : shape === "chevron"
            ? { w: b * 0.75, h: b }
            : { w: b, h: b };
    const w = windowGeometry(cfg("window_start_cs"), cfg("window_end_cs"));
    const approach = Math.max(1, cfg("highway_approach_ms"));
    px("--nw", note.w);
    px("--nh", note.h);
    st.setProperty("--zone-ratio", String(w.widthMs / approach));
    if (laneRef.current) alignHighway(laneRef.current);
    if (bounceRef.current !== 2 * dot) {
      bounceRef.current = 2 * dot;
      layerHandle.current?.replan();
    }
  };

  /* -------------------------------------------- geometry + size report */
  const tagKey = tagsOn ? offsetsMs.join(",") : "";
  useLayoutEffect(() => {
    const root = rootRef.current;
    if (!root) return;
    let lastW = -1;
    let lastH = -1;
    const measure = (again = false) => {
      // Baseline of the digits in their 1 em line, as a fraction of the em
      // (layout only; the result feeds CSS margins, never itself).
      const main = mainRef.current;
      const probe = baselineRef.current;
      if (main && probe && fontPx > 0) {
        // Whole px, from the drawn boxes as a share of the line: a CSS zoom
        // around the surface is in both, while WebKit's `offsetTop` is off by it.
        const line = main.getBoundingClientRect();
        const share =
          (probe.getBoundingClientRect().bottom - line.top) / line.height;
        const bl = Math.round(share * main.offsetHeight) / fontPx;
        const lh = main.offsetHeight / fontPx;
        if (bl > 0 && lh > 0) {
          root.style.setProperty("--bl", bl.toFixed(4));
          root.style.setProperty("--lh", lh.toFixed(4));
        }
      }
      applyGeometry();
      const w = root.offsetWidth;
      const h = root.offsetHeight;
      if ((again || w !== lastW || h !== lastH) && onSize) onSize(w, h);
      lastW = w;
      lastH = h;
    };
    measureNow.current = measure;
    measure();
    const view = windowOf(root);
    const ro =
      typeof view.ResizeObserver === "function"
        ? new view.ResizeObserver(() => measure())
        : null;
    ro?.observe(root);
    if (mainRef.current) ro?.observe(mainRef.current);
    // A face that loads after first paint changes every width; also nudge
    // layout so WebKitGTK's software backing store repaints after font load.
    // Not for a layout that has been replaced meanwhile: `ready` has no
    // way to be called off, and the old size would be drawn over the new.
    let current = true;
    const onFontsReady = () => {
      if (!current) return;
      measure();
      void root.offsetWidth;
    };
    const fonts = root.ownerDocument.fonts;
    void fonts?.ready.then(onFontsReady);
    fonts?.addEventListener?.("loadingdone", onFontsReady);
    return () => {
      current = false;
      measureNow.current = null;
      ro?.disconnect();
      fonts?.removeEventListener?.("loadingdone", onFontsReady);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [
    onSize,
    rhythmKey,
    env,
    sides,
    n,
    tagsOn,
    tagKey,
    showMs,
    fontPx,
    resolved.font,
    props.style?.transform,
  ]);

  useLayoutEffect(() => {
    if (reportEveryRender) measureNow.current?.(true);
  });

  /* ------------------------------------------------------- frame loop */
  useEffect(() => {
    if (battleStartUtcMs === null) return;
    const root = rootRef.current;
    if (!root) return;
    const live = fps !== null && !paused;
    // Digits that wait for a wider window (`onGrow`), newest last.
    let held: Map<Element, string> | null = null;
    const write = (el: Element | null, text: string) => {
      if (!el) return;
      if (held) held.set(el, text);
      else el.textContent = text;
    };
    const makeRoom = (el: HTMLElement, mm: string) => {
      const { onGrow } = host.current;
      const old = el.textContent ?? "";
      // Before the first real time nobody sees the window yet.
      if (!onGrow || !drawnOnce.current || held || mm.length <= old.length)
        return;
      // Within one task: the longer text is measured, never painted.
      el.textContent = mm;
      const w = root.offsetWidth;
      const h = root.offsetHeight;
      el.textContent = old;
      const mine = (held = new Map<Element, string>());
      const go = () => {
        if (held !== mine) return;
        held = null;
        mine.forEach((text, at) => (at.textContent = text));
        measureNow.current?.(true);
      };
      onGrow(w, h, mm).then(go, go);
    };
    const ticker = createOverlayTicker(battleStartUtcMs, offsetsMs, showMs, {
      minutes: (mm) => {
        const el = mmRef.current;
        const oldLen = el ? (el.textContent ?? "").length : 0;
        if (el) makeRoom(el, mm);
        write(el, mm);
        if (el && !held && drawnOnce.current && mm.length < oldLen) {
          measureNow.current?.();
        }
      },
      seconds: (ss) => {
        write(ssRef.current, ss);
        // The digits accent and every target's emphasised clone of it (made
        // when the plan binds it, seconds ahead of its window).
        layerRef.current
          ?.querySelectorAll<HTMLElement>(".cue-ss")
          .forEach((el) => write(el, ss));
      },
      centiseconds: (cc) => write(ccRef.current, cc),
      offset: (i, value) => {
        const el = offsetEls.current[i];
        if (el) el.textContent = value;
      },
    });
    const rest = (nowMs: number) => {
      restMs.current = frameTick(nowMs, 0, 1).renderMs;
      layerHandle.current?.rest(latestStillAt.current(restMs.current));
    };
    /** The frame `nowMs` is in; the first one of all is told to the host. */
    const draw = (nowMs: number, rate: number) => {
      const wait = ticker.tickGrid(nowMs, rate);
      if (resting) rest(nowMs);
      if (!drawnOnce.current) {
        drawnOnce.current = true;
        // Lays the digits out, which is what starts the load of their face.
        measureNow.current?.();
        const told = () => {
          if (!measureNow.current) return;
          measureNow.current();
          host.current.onDrawn?.();
        };
        void Promise.resolve(root.ownerDocument.fonts?.ready).then(told, told);
      }
      return wait;
    };
    if (live && !resting) {
      restMs.current = null;
      layerHandle.current?.move();
    }
    // Stopped (setup screen hidden or behind a running overlay, a practice
    // round that stands still): one static frame, so the surface shows the
    // time it was left at, not 00:00:00.
    if (!live) {
      const paintOnce = () => {
        const nowMs = now();
        if (nowMs === null) return false;
        draw(nowMs, fps ?? 1);
        return true;
      };
      if (paintOnce()) {
        ticker.free();
        return () => {
          if (held) {
            held = null;
            measureNow.current?.(true);
          }
        };
      }
      // No clock yet: paint on the first anchor.
      const off = onAnchor(() => {
        if (paintOnce()) off();
      });
      return () => {
        if (held) {
          held = null;
          measureNow.current?.(true);
        }
        off();
        ticker.free();
      };
    }
    // Frame-grid loop (`frameLoop.ts`): capped rates wake on the grid
    // phase-locked to the synced second. In Document PiP the timers and
    // visibility are the PiP window's; the clock reads stay the opener's.
    const stop = startFrameLoop(
      { tickGrid: draw },
      fps,
      browserFrameLoopHost(now, onAnchor, windowOf(root, ownerDocument)),
    );
    return () => {
      if (held) {
        held = null;
        measureNow.current?.(true);
      }
      stop();
      ticker.free();
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [
    now,
    onAnchor,
    battleStartUtcMs,
    offsetsKey,
    showMs,
    fps,
    paused,
    ownerDocument,
    sides,
    tagsOn,
  ]);

  /* ------------------------------------------------------- rhythm aids */
  useEffect(() => {
    const root = rootRef.current;
    const layer = layerRef.current;
    if (battleStartUtcMs === null || !rhythm || !aids) return;
    if (!root || !layer) return;
    const op = (name: keyof typeof CFG) => rhythm[CFG[name]] / 100;
    const q = (sel: string) => layer.querySelector<HTMLElement>(sel);
    const level = (mult: number) => (v: number) =>
      String(Math.round(mult * v) / 1000);
    /** One binding: opacity scaled by `mult`, `tf` for the transform. */
    const bindOne = (
      el: HTMLElement | null,
      mult: number,
      tf?: (v: number) => string,
      temp = false,
    ): CueBinding[] => {
      if (!el) return [];
      const opacity = level(mult);
      return [
        {
          el,
          temp,
          css: (prop, v) =>
            prop === PROP.OPACITY ? opacity(v) : tf ? tf(v) : "",
        },
      ];
    };
    /** A target's emphasised copy of `el` (target colour, larger). */
    const emphOf = (el: HTMLElement | null): HTMLElement | null => {
      if (!el?.parentElement) return null;
      const c = el.cloneNode(true) as HTMLElement;
      c.setAttribute("data-emph", "");
      c.removeAttribute("data-copy");
      el.parentElement.appendChild(c);
      return c;
    };
    const scale = (v: number) => `scale(${(v / 1000).toFixed(4)})`;
    // Only expose the layer and its clock on the root element when
    // the page explicitly requests them before the layer starts.
    const cueProbe = (window as { __nanahoCueProbe?: unknown })
      .__nanahoCueProbe;
    const atRest = paused ? now() : restMs.current;
    const layerOf = startCueLayer({
      battleStartMs: battleStartUtcMs,
      config: rhythm,
      env,
      cueFps: rhythm[CFG.cue_fps],
      contactPhaseMs: (() => {
        const w = windowGeometry(
          rhythm[CFG.window_start_cs],
          rhythm[CFG.window_end_cs],
        );
        // Rolling starts are a whole number of seconds apart.
        const end = startAt(battleStartUtcMs, now() ?? 0) + BATTLE_DURATION_MS;
        return (((end - w.centreMs) % 1000) + 1000) % 1000;
      })(),
      now,
      onAnchor,
      win: windowOf(root, ownerDocument),
      still: atRest === null ? null : stillAt(atRest),
      surface: {
        bind(element, copy, emph) {
          const bounceHeight = bounceRef.current;
          const pick = (sel: string) => (emph ? emphOf(q(sel)) : q(sel));
          const temp = emph;
          switch (element) {
            case EL.ACCENT: {
              const style =
                accentStyle === ACCENT_STYLE.BOX
                  ? ".cue-abox"
                  : accentStyle === ACCENT_STYLE.DIGITS
                    ? ".cue-ss"
                    : ".cue-ul";
              const out = bindOne(
                pick(style),
                op("accent_opacity"),
                undefined,
                temp,
              );
              if (emph && style !== ".cue-ul")
                out.push(
                  ...bindOne(
                    emphOf(q(".cue-ul")),
                    op("accent_opacity"),
                    undefined,
                    true,
                  ),
                );
              out.push(...bindOne(q(".cue-dot > .cue-hot"), 1));
              out.push(
                ...bindOne(q(".cue-ftint"), op("bounce_opacity") * 0.55),
              );
              if (rhythm[CFG.accent_light_bar])
                out.push(...bindOne(q(".cue-bar-acc"), 1));
              return out;
            }
            case EL.READY:
              return [
                ...bindOne(
                  pick(".cue-ul-rdy"),
                  op("accent_opacity"),
                  undefined,
                  temp,
                ),
                ...bindOne(q(".cue-dot > .cue-rdy"), 1),
                ...bindOne(q(".cue-pip > .cue-rdy"), 1),
              ];
            case EL.NOTE:
              return bindOne(
                emph
                  ? emphOf(q('.cue-note[data-copy="0"]'))
                  : q(`.cue-note[data-copy="${copy}"]`),
                op("highway_opacity"),
                (v) => `translateX(${(barRight ? -v : v) / 10}%)`,
                temp,
              );
            case EL.BRACKET: {
              const c = emph ? 0 : copy;
              const tx = (sign: number) => (v: number) =>
                `translateX(${((sign * -bracketTravel * v) / 1000).toFixed(4)}em)`;
              return [
                ...bindOne(
                  pick(`.cue-br[data-side="l"][data-copy="${c}"]`),
                  op("brackets_opacity"),
                  tx(1),
                  temp,
                ),
                ...bindOne(
                  pick(`.cue-br[data-side="r"][data-copy="${c}"]`),
                  op("brackets_opacity"),
                  tx(-1),
                  temp,
                ),
              ];
            }
            case EL.BRACKET_FLASH:
              return [
                ...bindOne(pick('.cue-brf[data-side="l"]'), 1, undefined, temp),
                ...bindOne(pick('.cue-brf[data-side="r"]'), 1, undefined, temp),
              ];
            case EL.DOT:
              return bindOne(
                pick(".cue-dot"),
                op("bounce_opacity"),
                (v) =>
                  `translateY(${((-bounceHeight * v) / 1000).toFixed(2)}px)`,
                temp,
              );
            case EL.FLOOR_FLASH:
              return bindOne(
                pick(".cue-fflash"),
                op("bounce_opacity"),
                undefined,
                temp,
              );
            case EL.PIP:
              return bindOne(
                pick(".cue-pip"),
                op("pulse_opacity"),
                scale,
                temp,
              );
            case EL.RING:
              return bindOne(
                emph
                  ? emphOf(q('.cue-ring[data-copy="0"]'))
                  : q(`.cue-ring[data-copy="${copy}"]`),
                op("ring_opacity"),
                (v) => scale((v * 100) / rhythm[CFG.ring_start]),
                temp,
              );
            default:
              return [];
          }
        },
      },
    });
    layerHandle.current = layerOf;
    if (cueProbe) Object.assign(root, { __cueLayer: layerOf, __cueNow: now });
    return () => {
      layerOf.stop();
      layerHandle.current = null;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [
    now,
    onAnchor,
    battleStartUtcMs,
    rhythmKey,
    env,
    ownerDocument,
    sides,
    tagsOn,
    n,
    showMs,
  ]);
  // Hold the aids at the paused instant before paint. The frame loop
  // releases them when the parent resumes the clock.
  useLayoutEffect(() => {
    const at = paused ? now() : null;
    if (at !== null) layerHandle.current?.rest(at);
  }, [paused, now]);

  /* ------------------------------------------------------------ render */
  const cell = (i: number) => (
    <span className="ts-o" key={i}>
      {tagsOn && <b className="ts-tag">{offsetTag(offsetsMs[i])}</b>}
      <span
        ref={(el) => {
          offsetEls.current[i] = el;
        }}
      >
        00
      </span>
    </span>
  );
  const half = Math.ceil(n / 2);
  const railCols = n <= 3 ? n : Math.ceil(n / 2);

  const core = (
    <div className="ts-core">
      <div ref={rowRef} className="ts-row">
        <span ref={mainRef} className="ts-main">
          <i ref={baselineRef} className="ts-bl" aria-hidden="true" />
          <span ref={mmRef}>{props.sampleMinutes ?? "00"}</span>
          <span className="ts-c">:</span>
          <span ref={ssRef}>00</span>
          {showMs && (
            <>
              <span className="ts-c">:</span>
              <span ref={ccRef}>00</span>
            </>
          )}
        </span>
      </div>
    </div>
  );

  const darkDigits = luminance(resolved.digitRgba) < 0.4;
  const twoCopies = [0, 1];
  const cueVars: Record<string, string> = rhythm
    ? {
        "--c-acc": rgbCss(cfg("accent_rgb")),
        "--c-hw": rgbCss(cfg("highway_rgb")),
        "--c-br": rgbCss(cfg("brackets_rgb")),
        "--c-bo": rgbCss(cfg("bounce_rgb")),
        "--c-pu": rgbCss(cfg("pulse_rgb")),
        "--c-ring": rgbCss(cfg("ring_rgb")),
        "--c-tgt": rgbCss(cfg("target_rgb")),
        "--acc-k": String(cfg("accent_size") / 100),
        "--br-k": String(cfg("brackets_size") / 100),
        "--bo-op": String(cfg("bounce_opacity") / 100),
        "--hw-k": String(cfg("highway_size") / 100),
        "--hw-op": String(cfg("highway_opacity") / 100),
        "--acc-op": String(cfg("accent_opacity") / 100),
      }
    : {};

  return (
    <div
      ref={rootRef}
      className={`ts${props.className ? ` ${props.className}` : ""}`}
      data-kind={kind}
      data-font={resolved.font}
      data-layout={sides ? "sides" : "below"}
      data-n={n}
      data-halo={resolved.outline ? "on" : undefined}
      data-dark-digits={darkDigits ? "true" : undefined}
      data-gutter={gutter ? "" : undefined}
      data-lane={highway ? (laneAbove ? "above" : "below") : undefined}
      data-see-through={resolved.opacityPct < 100 ? "" : undefined}
      style={
        {
          ...vars,
          ...cueVars,
          "--ts": `${fontPx}px`,
          "--ink-t": ink.inkTop,
          "--ink-b": ink.inkBottom,
          "--ink-l": ink.inkLeft,
          "--ink-r": ink.inkRight,
          "--colon-dy": `${ink.colonDy.toFixed(4)}em`,
          "--rail-cols": String(Math.max(railCols, 1)),
          ...props.style,
        } as React.CSSProperties
      }
      onContextMenu={props.onContextMenu}
      onPointerDown={props.onPointerDown}
    >
      {aids !== 0 && (
        <div ref={layerRef} className="cue-layer" aria-hidden="true">
          {gutter && (
            <span
              className="cue-gut"
              data-both={bounce && pulse ? "" : undefined}
            >
              {pulse && (
                <span className="cue-col" data-col="pulse">
                  <i className="cue-pip">
                    <i className="cue-rdy" />
                  </i>
                  {ring &&
                    twoCopies.map((c) => (
                      <i key={c} className="cue-ring" data-copy={c} />
                    ))}
                </span>
              )}
              {bounce && (
                <span className="cue-col" data-col="bounce">
                  <i className="cue-floor" />
                  <i className="cue-ftint" />
                  <i className="cue-fflash" />
                  <i className="cue-dot">
                    <i className="cue-hot" />
                    <i className="cue-rdy" />
                  </i>
                </span>
              )}
            </span>
          )}
          {highway && (
            <span
              ref={laneRef}
              className="cue-lane"
              data-side={barRight ? "r" : "l"}
            >
              <i className="cue-track" />
              <canvas className="cue-recv" data-shape={shape} />
              <i className="cue-path">
                {noteCopies.map((c) => (
                  <i key={c} className="cue-note" data-copy={c}>
                    {cfg("highway_zone") !== 0 && <i className="cue-zone" />}
                    <i className="cue-shape" data-shape={shape} />
                  </i>
                ))}
              </i>
              <canvas className="cue-bar" />
              <canvas className="cue-bar-acc" />
              <i className="cue-fade" />
            </span>
          )}
          {accent && (
            <>
              {accentStyle === ACCENT_STYLE.UNDERLINE && (
                <i className="cue-ul-base" />
              )}
              <i className="cue-ul" />
              <i className="cue-ul-rdy" />
              {accentStyle === ACCENT_STYLE.BOX && <i className="cue-abox" />}
              {accentStyle === ACCENT_STYLE.DIGITS && (
                <span
                  // Mounted mid-second (the style switched to digits): the
                  // live seconds, not "00" until the next one.
                  ref={(el) => {
                    if (el && ssRef.current)
                      el.textContent = ssRef.current.textContent;
                  }}
                  className="cue-ss"
                >
                  00
                </span>
              )}
            </>
          )}
          {brackets && (
            <>
              {twoCopies.map((c) => (
                <i
                  key={`l${c}`}
                  className="cue-br"
                  data-side="l"
                  data-copy={c}
                />
              ))}
              {twoCopies.map((c) => (
                <i
                  key={`r${c}`}
                  className="cue-br"
                  data-side="r"
                  data-copy={c}
                />
              ))}
              <i className="cue-brf" data-side="l" />
              <i className="cue-brf" data-side="r" />
            </>
          )}
        </div>
      )}
      {sides ? (
        <div className="ts-in">
          <div className="ts-col" data-side="l">
            {Array.from({ length: half }, (_, i) => cell(i))}
          </div>
          {core}
          {n > half && (
            <div className="ts-col" data-side="r">
              {Array.from({ length: n - half }, (_, i) => cell(half + i))}
            </div>
          )}
        </div>
      ) : (
        <div className="ts-in">
          {core}
          {n > 0 && (
            <div className="ts-offs">
              {Array.from({ length: n }, (_, i) => cell(i))}
            </div>
          )}
        </div>
      )}
      {props.children}
    </div>
  );
}
