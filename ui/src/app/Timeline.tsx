/**
 * Vertical mirrored timeline. Time flows top (battle start, 15:00
 * remaining) to bottom (0:00) around a central remaining-time ruler; 自軍
 * bars on the left, 敵軍 on the right; a "now" line sweeps down across both
 * and the elapsed part of each column sits under a light veil, so the
 * future (what the player still has to plan) reads first.
 *
 * Layout per side, mirrored around the ruler: [text][icon column][bar].
 * The icon lives in its own column beside the duration bar (not on top
 * of it). Labels never overlap or leave the canvas: a crowd of short orders
 * is one line each, with a leader to its marker (`placeLabels`).
 *
 * Bars are draggable (1 s snap). The geometry, the hit test and the drag
 * layout are the shared ones (`@nanaho/shared/orders`), so the window's
 * pointer handlers hit exactly what was drawn, and a drag override shifts
 * the dragged order's windows before drawing.
 *
 * Drawn on demand: the window redraws on the 1 Hz battle-clock grid and on
 * every input (state push, drag, selection, resize, theme, fonts, icons);
 * `drawTimeline` returns true while an easing is still running, and only
 * then does the window keep a rAF going. Colours come from the `--tl-*`
 * tokens read off the canvas element, so the theme toggle (and the
 * tracker's own scoped overrides) re-skin the next draw.
 */

import {
  BATTLE_DURATION_MS,
  BLOCK_H,
  CHIP_R,
  LINE_H,
  STAMP_H,
  STAMP_ROW_Y,
  TWO_MIN_ELAPSED_CUTOFF_MS,
  activationRemainingMs,
  applyDragOverride,
  barGeometry,
  computeLayout,
  effectRemainingMs,
  endStampY,
  formatSecondsClock,
  markerY,
  phaseAt,
  placeChips,
  placeLabels,
  remainingInPhaseMs,
  shortName,
  type DragOverride,
  type LabelPlace,
  type OrderDefDto,
  type ResolvedOrderDto,
  type Side,
} from "@nanaho/shared/orders";
import type { Translate } from "../lib/i18n";
import { iconUrl } from "./ordersModel";

export {
  computeDragLayout,
  dragAtCanvasY,
  hitTestTimeline,
  layoutAnchored,
} from "@nanaho/shared/orders";

interface TimelineColors {
  bg: string;
  panel: string;
  past: string;
  ruler: string;
  grid: string;
  axis: string;
  now: string;
  nowText: string;
  twoMin: string;
  twoMinBg: string;
  empty: string;
  label: string;
  sub: string;
  prepUs: string;
  prepEnemy: string;
  ended: string;
  queued: string;
  us: string;
  enemy: string;
  /** The side's colour as words on a panel, and under white words. */
  usText: string;
  enemyText: string;
  usChip: string;
  enemyChip: string;
  fontBody: string;
  fontJa: string;
  fontTimer: string;
}

let colorCache: TimelineColors | null = null;
let observedTheme = "";

/** Force the next draw to re-read the palette (a scoped token changed
 * without a `data-theme` flip, e.g. the first draw after the stylesheet
 * loaded). */
export function invalidateTimelineColors(): void {
  colorCache = null;
}

function readColors(canvas: HTMLCanvasElement): TimelineColors {
  const theme = document.documentElement.dataset.theme ?? "";
  if (colorCache && theme === observedTheme) return colorCache;
  // Read the canvas first to include tracker-specific colours. Fall
  // back to the document root when the surface has no element.
  const host =
    typeof Element !== "undefined" && canvas instanceof Element
      ? canvas
      : document.documentElement;
  const style = getComputedStyle(host);
  const v = (name: string, fallback = "") =>
    style.getPropertyValue(name).trim() || fallback;
  observedTheme = theme;
  colorCache = {
    bg: v("--tl-bg"),
    panel: v("--tl-panel"),
    past: v("--tl-past", "rgba(127,127,127,0.08)"),
    ruler: v("--tl-ruler"),
    grid: v("--tl-grid"),
    axis: v("--tl-axis"),
    now: v("--tl-now"),
    nowText: v("--tl-now-text"),
    twoMin: v("--tl-two-min"),
    twoMinBg: v("--tl-two-min-bg", "transparent"),
    empty: v("--tl-empty"),
    label: v("--tl-label"),
    sub: v("--tl-sub"),
    prepUs: v("--tl-prep-us"),
    prepEnemy: v("--tl-prep-enemy"),
    ended: v("--tl-ended"),
    queued: v("--tl-queued"),
    us: v("--us"),
    enemy: v("--enemy"),
    usText: v("--tl-us-text"),
    enemyText: v("--tl-enemy-text"),
    usChip: v("--tl-us-chip"),
    enemyChip: v("--tl-enemy-chip"),
    fontBody: v("--font-body") || "Segoe UI, sans-serif",
    fontJa: v("--font-ja") || v("--font-body") || "sans-serif",
    fontTimer: v("--font-timer") || v("--font-body") || "sans-serif",
  };
  return colorCache;
}

const iconImages = new Map<number, HTMLImageElement>();
let iconLoadListener: (() => void) | null = null;

/** Called once per icon that finishes loading after the draw that asked for
 * it, so the on-demand renderer can paint it (nothing redraws by itself). */
export function onTimelineIconLoad(listener: (() => void) | null): void {
  iconLoadListener = listener;
}

function iconImage(orderId: number, icon: string): HTMLImageElement | null {
  let img = iconImages.get(orderId);
  if (!img) {
    img = new Image();
    img.onload = () => iconLoadListener?.();
    img.src = iconUrl(icon);
    iconImages.set(orderId, img);
  }
  return img.complete && img.naturalWidth > 0 ? img : null;
}

/* -- swap / nudge / appear easing ----------------------------------------- */

interface AnimWin {
  prepStartMs: number;
  prepEndMs: number;
  effectEndMs: number;
  activatedMs: number;
}

// Per-order eased window, keyed `side:orderId`. Bars slide toward their
// target windows so a swap or an arrow-key nudge re-pack animates instead
// of jumping. The order under the pointer is exempt — it must track the
// cursor 1:1, so it snaps to its target every frame.
const animWindows = new Map<string, AnimWin>();
// Orders that appeared after the first draw grow in from their start
// (performance.now() of their first frame).
const appearAt = new Map<string, number>();
let animLastTs = 0;
let primed = false;
// Exponential-smoothing time constant — ~70 ms reads as a quick, deliberate
// slide at 60 fps without feeling laggy.
const ANIM_TAU_MS = 70;
const ANIM_SNAP_MS = 1; // settle within 1 ms of target, then stop drawing
const APPEAR_MS = 280;

function prefersReducedMotion(): boolean {
  return (
    typeof window !== "undefined" &&
    typeof window.matchMedia === "function" &&
    window.matchMedia("(prefers-reduced-motion: reduce)").matches
  );
}

function easeAnimWindow(
  key: string,
  target: AnimWin,
  alpha: number,
  snap: boolean,
): { win: AnimWin; settled: boolean } {
  const prev = animWindows.get(key);
  if (!prev || snap) {
    animWindows.set(key, target);
    return { win: target, settled: true };
  }
  let settled = true;
  const lerp = (a: number, b: number) => {
    if (Math.abs(b - a) <= ANIM_SNAP_MS) return b;
    settled = false;
    return a + (b - a) * alpha;
  };
  const next: AnimWin = {
    prepStartMs: lerp(prev.prepStartMs, target.prepStartMs),
    prepEndMs: lerp(prev.prepEndMs, target.prepEndMs),
    effectEndMs: lerp(prev.effectEndMs, target.effectEndMs),
    activatedMs: lerp(prev.activatedMs, target.activatedMs),
  };
  animWindows.set(key, next);
  return { win: next, settled };
}

const easeOutCubic = (x: number) => 1 - Math.pow(1 - x, 3);

/* -- drawing -------------------------------------------------------------- */

/**
 * Draw one frame. Returns true while an animation (swap / nudge easing or
 * a new order growing in) is still running, so the caller keeps requesting
 * frames only until everything has settled.
 */
export function drawTimeline(
  canvas: HTMLCanvasElement,
  byId: Map<number, OrderDefDto>,
  resolved: ResolvedOrderDto[],
  nowElapsedMs: number,
  t: Translate,
  dragOverride: DragOverride | null = null,
  selected: { side: Side; orderId: number } | null = null,
): boolean {
  // Supersample the backing store to at least 2× CSS pixels. At a
  // scaled display (e.g. a 2K monitor at 150 %) `devicePixelRatio` is
  // already ≥ 1.5 and the small canvas text reads crisp; at 1080p / 100 %
  // `devicePixelRatio` is 1, so a 1:1 backing store renders the 9–11 px
  // labels (dense CJK order names especially) thin and rough. Rendering
  // into a ≥ 2× buffer and letting the browser downscale to the CSS box
  // gives the same crispness at every monitor density. Layout/hit-test
  // math stays in CSS px (the transform scales drawing to the backing
  // store).
  const renderScale = Math.max(
    (typeof window !== "undefined" && window.devicePixelRatio) || 1,
    2,
  );
  const w = canvas.clientWidth;
  const h = canvas.clientHeight;
  if (w < 160 || h < 160) return false;
  if (
    canvas.width !== Math.round(w * renderScale) ||
    canvas.height !== Math.round(h * renderScale)
  ) {
    canvas.width = Math.round(w * renderScale);
    canvas.height = Math.round(h * renderScale);
  }
  const ctx = canvas.getContext("2d");
  if (!ctx) return false;
  ctx.setTransform(renderScale, 0, 0, renderScale, 0, 0);
  const p = readColors(canvas);
  const L = computeLayout(w, h);
  const reduced = prefersReducedMotion();

  // Transparent ground: the timeline frame's own background (a theme
  // token) shows through, so the canvas always matches the surface.
  ctx.clearRect(0, 0, w, h);

  const { plotTop, plotBot, span, cx, cols, y, rulerW } = L;
  const nowY = y(nowElapsedMs);

  // Column panels, then the veil over the elapsed part of each column
  // (under every bar and label: the past stays readable, the future reads
  // first).
  for (const [x0, x1] of Object.values(cols)) {
    ctx.fillStyle = p.panel;
    roundedRect(ctx, x0, plotTop, x1 - x0, span, 6);
    ctx.fill();
    if (nowY > plotTop + 0.5) {
      ctx.save();
      roundedRect(ctx, x0, plotTop, x1 - x0, span, 6);
      ctx.clip();
      ctx.fillStyle = p.past;
      ctx.fillRect(x0, plotTop, x1 - x0, nowY - plotTop);
      ctx.restore();
    }
  }
  ctx.fillStyle = p.ruler;
  roundedRect(ctx, cx - rulerW / 2, plotTop, rulerW, span, 6);
  ctx.fill();

  // column headers: a side-coloured dot + the side name
  ctx.textBaseline = "middle";
  ctx.font = `bold 11px ${p.fontBody}`;
  for (const side of ["us", "enemy"] as Side[]) {
    const [x0, x1] = cols[side];
    const label = t(side === "us" ? "order_side_us" : "order_side_enemy");
    const tw = ctx.measureText(label).width;
    const mid = (x0 + x1) / 2;
    ctx.fillStyle = side === "us" ? p.us : p.enemy;
    ctx.beginPath();
    ctx.arc(mid - tw / 2 - 7, plotTop / 2, 3.5, 0, Math.PI * 2);
    ctx.fill();
    ctx.fillStyle = p.label;
    ctx.textAlign = "left";
    ctx.fillText(label, mid - tw / 2 + 1, plotTop / 2);
  }
  ctx.textAlign = "center";

  // gridlines; their labels come last, with the ruler's chips
  const step = span / 15 >= 26 ? 60_000 : 180_000;
  for (let elapsed = 0; elapsed <= BATTLE_DURATION_MS; elapsed += step) {
    if (elapsed === TWO_MIN_ELAPSED_CUTOFF_MS) continue;
    const gy = Math.round(y(elapsed)) + 0.5;
    ctx.strokeStyle = p.grid;
    ctx.lineWidth = 1;
    for (const [x0, x1] of Object.values(cols)) {
      ctx.beginPath();
      ctx.moveTo(x0 + 4, gy);
      ctx.lineTo(x1 - 4, gy);
      ctx.stroke();
    }
  }

  // 2:00-remaining cutoff: dashed amber rule
  const cy = Math.round(y(TWO_MIN_ELAPSED_CUTOFF_MS));
  ctx.strokeStyle = p.twoMin;
  ctx.lineWidth = 1.5;
  ctx.setLineDash([5, 4]);
  for (const [x0, x1] of Object.values(cols)) {
    ctx.beginPath();
    ctx.moveTo(x0 + 4, cy);
    ctx.lineTo(x1 - 4, cy);
    ctx.stroke();
  }
  ctx.setLineDash([]);
  ctx.lineWidth = 1;

  if (!resolved.length) {
    ctx.fillStyle = p.empty;
    ctx.font = `12px ${p.fontBody}`;
    ctx.textBaseline = "middle";
    for (const side of ["us", "enemy"] as Side[]) {
      const [x0, x1] = cols[side];
      wrapText(
        ctx,
        t("order_no_active"),
        (x0 + x1) / 2,
        plotTop + span * 0.38,
        x1 - x0 - 24,
        17,
      );
    }
  }

  const display = applyDragOverride(resolved, dragOverride);
  // Stable iteration & label-stacking order from the TARGET positions, so
  // a swap-in-progress never reorders the stack mid-slide; the bars
  // themselves are drawn at their eased (animated) positions below.
  const sorted = [...display].sort(
    (a, b) => a.prepStartMs - b.prepStartMs || a.seq - b.seq,
  );
  const { at: labels, more } = placeLabels(sorted, L, nowElapsedMs);

  // Advance the per-order easing once per frame (frame-rate independent).
  // The first frame after an idle gap advances one nominal frame, so a
  // change that lands after a quiet minute still eases instead of snapping.
  const nowPerf = typeof performance !== "undefined" ? performance.now() : 0;
  const dt =
    animLastTs && nowPerf - animLastTs < 100 ? nowPerf - animLastTs : 16;
  animLastTs = nowPerf;
  const alpha = 1 - Math.exp(-dt / ANIM_TAU_MS);
  const liveKeys = new Set(display.map((r) => `${r.side}:${r.orderId}`));
  for (const k of [...animWindows.keys()])
    if (!liveKeys.has(k)) {
      animWindows.delete(k);
      appearAt.delete(k);
    }
  let animating = false;

  // The "now" line goes UNDER the order content (bars / icons / labels)
  // so it never obscures them; only the small ruler chip sits on top.
  drawNowLine(ctx, p, nowY, cols);

  // The dragged bar is drawn LAST so it floats on top of the others; defer
  // it out of the stacking loop. The selection ring is deferred the same
  // way (under the dragged bar, above everything else) — see
  // drawSelectionRing for why inline drawing loses its bottom edge.
  let drawDragged: (() => void) | null = null;
  let drawRing: (() => void) | null = null;
  // Where each order's labels must stop: the next same-side block's top, or
  // the plot bottom for the last one. Only the end stamp consults it (it is
  // the one label allowed to render below its own block).
  const nextTops = new Map<string, number>();
  {
    const prevKey: Record<Side, string | null> = { us: null, enemy: null };
    for (const r of sorted) {
      const key = `${r.side}:${r.orderId}`;
      const prev = prevKey[r.side];
      if (prev !== null) {
        nextTops.set(prev, labels.get(key)?.y ?? plotBot);
      }
      prevKey[r.side] = key;
    }
    for (const key of Object.values(prevKey)) {
      if (key !== null) nextTops.set(key, plotBot);
    }
  }

  // While dragging, a dashed ghost marks where the order was picked up.
  if (dragOverride) {
    const origin = resolved.find(
      (r) =>
        r.side === dragOverride.side &&
        r.orderId === dragOverride.draggedOrderId,
    );
    if (origin) {
      const g = barGeometry(cols[origin.side], origin.side);
      const gy0 = y(origin.prepStartMs);
      const gy1 = Math.max(y(origin.effectEndMs), gy0 + 6);
      ctx.strokeStyle = origin.side === "us" ? p.us : p.enemy;
      ctx.globalAlpha = 0.55;
      ctx.lineWidth = 1.5;
      ctx.setLineDash([3, 3]);
      roundedRect(
        ctx,
        g.bx0 + 0.75,
        gy0 + 0.75,
        g.bx1 - g.bx0 - 1.5,
        gy1 - gy0 - 1.5,
        3,
      );
      ctx.stroke();
      ctx.setLineDash([]);
      ctx.globalAlpha = 1;
      ctx.lineWidth = 1;
    }
  }

  // While dragging, the lifted order's label block (name, status, stamp
  // rows) hides the neighbour label rows it lands on: its plates alone left
  // a neighbour row half covered above or below it. Same geometry
  // as the dragged block below (its window snaps, no easing).
  let liftedRows: { side: string; rows: [number, number] } | null = null;
  if (dragOverride !== null) {
    const d = sorted.find(
      (r) =>
        r.side === dragOverride.side &&
        r.orderId === dragOverride.draggedOrderId,
    );
    if (d) {
      const top = dragOverride.blockY;
      liftedRows = {
        side: d.side,
        rows: [top - 1, top + STAMP_ROW_Y + STAMP_H + 1],
      };
    }
  }

  for (const r of sorted) {
    const key = `${r.side}:${r.orderId}`;
    const isDragged =
      dragOverride !== null &&
      r.side === dragOverride.side &&
      r.orderId === dragOverride.draggedOrderId;
    const isSelected =
      selected !== null &&
      r.side === selected.side &&
      r.orderId === selected.orderId;
    const isNew = !animWindows.has(key);
    // Ease this order's window toward its target; the dragged order snaps.
    const eased = easeAnimWindow(
      key,
      {
        prepStartMs: r.prepStartMs,
        prepEndMs: r.prepEndMs,
        effectEndMs: r.effectEndMs,
        activatedMs: r.activatedElapsedMs,
      },
      alpha,
      isDragged || reduced,
    );
    if (!eased.settled) animating = true;
    const aw = eased.win;
    // A new order (logged after the first frame) grows down from its start.
    if (isNew && primed && !reduced) appearAt.set(key, nowPerf);
    let grow = 1;
    const born = appearAt.get(key);
    if (born !== undefined) {
      const k = (nowPerf - born) / APPEAR_MS;
      if (k >= 1) appearAt.delete(key);
      else {
        grow = easeOutCubic(Math.max(k, 0));
        animating = true;
      }
    }
    const animatedR: ResolvedOrderDto = {
      ...r,
      prepStartMs: aw.prepStartMs,
      prepEndMs: aw.prepEndMs,
      effectEndMs: aw.effectEndMs,
      activatedElapsedMs: aw.activatedMs,
      startDelayed: aw.prepStartMs > aw.activatedMs + 0.5,
    };
    if (isDragged) {
      // Drawn last so it floats on top, with a lift shadow. Its window is
      // already clamped on-screen (see computeDragLayout), so the normal
      // in-bounds `y` is used — the bar never slides off the plot. Its label
      // block keeps the original grab point.
      const top = dragOverride.blockY;
      const place = {
        y: top,
        line: false,
        stampY: Math.max(y(r.prepEndMs) - 5, top + STAMP_ROW_Y),
      };
      const col = cols[r.side];
      drawDragged = () => {
        drawOrder(
          ctx,
          p,
          byId,
          animatedR,
          nowElapsedMs,
          y,
          col,
          t,
          place,
          plotBot,
          { dragged: true },
        );
      };
      continue;
    }
    if (isSelected) {
      const col = cols[r.side];
      drawRing = () =>
        drawSelectionRing(
          ctx,
          p,
          col,
          r.side,
          y(animatedR.prepStartMs),
          y(animatedR.effectEndMs),
        );
    }
    // Bar drawn at eased window; label block (stacked on target positions)
    // shifts by the same pixel delta so the whole block slides together.
    const deltaPx = y(aw.prepStartMs) - y(r.prepStartMs);
    const place = labels.get(key);
    drawOrder(
      ctx,
      p,
      byId,
      animatedR,
      nowElapsedMs,
      y,
      cols[r.side],
      t,
      place && {
        ...place,
        y: place.y + deltaPx,
        stampY: place.stampY + deltaPx,
      },
      (nextTops.get(key) ?? plotBot) + deltaPx,
      {
        selected: isSelected,
        grow,
        hide: liftedRows?.side === r.side ? liftedRows.rows : null,
      },
    );
  }
  // Orders the side has no row for are counted, not dropped.
  ctx.textBaseline = "top";
  for (const { side, y: top, count } of more) {
    const { tx, alignRight } = barGeometry(cols[side], side);
    ctx.textAlign = alignRight ? "right" : "left";
    backedText(
      ctx,
      p,
      `+${count}`,
      tx,
      top + 1,
      alignRight,
      `bold 9px ${p.fontBody}`,
      STAMP_H,
      p.sub,
    );
  }
  primed = true;
  drawRing?.();
  drawDragged?.();

  // The ruler. While an order is dragged or selected, its start (filled) and
  // its activation (outlined; the number the player is actually tuning) stand
  // on it, tracking the eased bar. The live clock is never covered: the
  // others make room for it, and what still collides is left out.
  const picked = dragOverride
    ? dragOverride.moves.find((m) => m.orderId === dragOverride.draggedOrderId)
    : selected &&
      (animWindows.get(`${selected.side}:${selected.orderId}`) ?? null);
  const pickedSide = dragOverride?.side ?? selected?.side;
  const activation = picked ? activationRemainingMs(picked) : null;
  const wants = picked ? [y(picked.prepStartMs)] : [];
  if (activation !== null) wants.push(y(BATTLE_DURATION_MS - activation));
  const chips = placeChips(nowY, wants, h);
  const taken = [chips.now, ...chips.at];
  const free = (at: number, room: number) =>
    taken.every((c) => Math.abs(c - at) >= room);
  if (free(cy, 2 * CHIP_R + 2)) {
    drawRulerChip(
      ctx,
      p,
      cy,
      cx,
      t("order_two_min_mark"),
      p.twoMinBg,
      p.twoMin,
      p.twoMin,
      rulerW - 8,
    );
    taken.push(cy);
  }
  ctx.font = `bold 9.5px ${p.fontTimer}`;
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  ctx.fillStyle = p.axis;
  for (let elapsed = 0; elapsed <= BATTLE_DURATION_MS; elapsed += step) {
    // A label peeking past a chip's edge reads as a second clock.
    const gy = Math.round(y(elapsed)) + 0.5;
    if (elapsed === TWO_MIN_ELAPSED_CUTOFF_MS || !free(gy, 14)) continue;
    ctx.fillText(formatSecondsClock(BATTLE_DURATION_MS - elapsed), cx, gy);
  }
  if (picked) {
    const isUs = pickedSide === "us";
    drawRulerChip(
      ctx,
      p,
      chips.at[0],
      cx,
      formatSecondsClock(BATTLE_DURATION_MS - picked.prepStartMs),
      isUs ? p.usChip : p.enemyChip,
      "#ffffff",
      undefined,
      rulerW - 6,
    );
    if (activation !== null) {
      const accent = isUs ? p.usText : p.enemyText;
      drawRulerChip(
        ctx,
        p,
        chips.at[1],
        cx,
        formatSecondsClock(activation),
        p.panel,
        accent,
        accent,
        rulerW - 6,
      );
    }
  }
  drawRulerChip(
    ctx,
    p,
    chips.now,
    cx,
    formatSecondsClock(BATTLE_DURATION_MS - nowElapsedMs),
    p.now,
    p.nowText,
    undefined,
    rulerW - 6,
  );
  return animating;
}

/** Rounded-rect path (falls back to a plain rect where `roundRect` is
 * missing, e.g. older WebKitGTK). */
function roundedRect(
  ctx: CanvasRenderingContext2D,
  x: number,
  y: number,
  w: number,
  h: number,
  r: number,
): void {
  ctx.beginPath();
  const rr = Math.max(0, Math.min(r, w / 2, h / 2));
  if (typeof ctx.roundRect === "function") ctx.roundRect(x, y, w, h, rr);
  else ctx.rect(x, y, w, h);
}

/** Where a line may break: after each run of spaces (Latin), else after every
 * character (CJK has no spaces and breaks anywhere). No lookbehind: engines
 * before Safari 16.4 cannot parse one, which stops the whole bundle. */
export const breakUnits = (text: string): string[] =>
  text.includes(" ") ? (text.match(/[^ ]+ *| +/g) ?? []) : [...text];

function wrapText(
  ctx: CanvasRenderingContext2D,
  text: string,
  cx: number,
  cy: number,
  maxWidth: number,
  lineHeight: number,
): void {
  const lines: string[] = [];
  let line = "";
  for (const u of breakUnits(text)) {
    if (ctx.measureText(line + u).width > maxWidth && line) {
      lines.push(line.trimEnd());
      line = u;
    } else {
      line += u;
    }
  }
  if (line) lines.push(line.trimEnd());
  ctx.textAlign = "center";
  lines.forEach((l, i) => ctx.fillText(l, cx, cy + i * lineHeight));
}

/** A label with a time in it: in full, and the time alone for a column too
 * narrow for that. An ellipsis in the middle would take the digits. */
type Words = readonly [full: string, time: string];

function statusWords(
  r: ResolvedOrderDto,
  nowElapsedMs: number,
  t: Translate,
): Words | null {
  const words = (label: string, ms: number): Words => {
    const time = formatSecondsClock(ms);
    return [`${label} ${time}`, time];
  };
  if (nowElapsedMs < r.prepStartMs) {
    return words(t("order_queued"), r.prepStartMs - nowElapsedMs);
  }
  const phase = phaseAt(r, nowElapsedMs);
  if (phase === "casting") {
    return words(t("order_casting"), remainingInPhaseMs(r, nowElapsedMs));
  }
  if (phase === "active") {
    return words(t("order_active"), effectRemainingMs(r, nowElapsedMs));
  }
  return null;
}

/** Marks after the status text: prep shortened (a bolt), effect shortened
 * (scissors), ended by the 2:00 rule (a cross and its time). Drawn, as no
 * bundled font has the characters. */
type Badge = "prep" | "effect" | "cap";
const BADGE_PX = 9;
const BADGE_GAP = 2;
const CAP_TEXT = "2:00";

function badgesOf(r: ResolvedOrderDto): Badge[] {
  const badges: Badge[] = [];
  if (r.prepReduced) badges.push("prep");
  if (r.effectReduced) badges.push("effect");
  if (r.twoMinCapped) badges.push("cap");
  return badges;
}

/** Width of the marks at the current font, the gap before each included. */
function badgesWidth(
  ctx: CanvasRenderingContext2D,
  badges: readonly Badge[],
): number {
  return badges.reduce(
    (w, b) =>
      w +
      BADGE_GAP +
      BADGE_PX +
      (b === "cap" ? 1 + ctx.measureText(CAP_TEXT).width : 0),
    0,
  );
}

/** The marks from `x` rightwards, in the current fill colour and font. */
function drawBadges(
  ctx: CanvasRenderingContext2D,
  badges: readonly Badge[],
  x: number,
  top: number,
): void {
  ctx.save();
  ctx.strokeStyle = ctx.fillStyle;
  ctx.lineWidth = 1.2;
  ctx.lineCap = "round";
  ctx.lineJoin = "round";
  ctx.textAlign = "left";
  for (const badge of badges) {
    x += BADGE_GAP;
    const at = (px: number, py: number): [number, number] => [x + px, top + py];
    ctx.beginPath();
    if (badge === "prep") {
      ctx.moveTo(...at(5.6, 0));
      ctx.lineTo(...at(1.6, 5.2));
      ctx.lineTo(...at(4.2, 5.2));
      ctx.lineTo(...at(3.4, 9));
      ctx.lineTo(...at(7.4, 3.8));
      ctx.lineTo(...at(4.8, 3.8));
      ctx.closePath();
      ctx.fill();
    } else if (badge === "effect") {
      ctx.moveTo(...at(3, 6.2));
      ctx.lineTo(...at(7.2, 0.6));
      ctx.moveTo(...at(6, 6.2));
      ctx.lineTo(...at(1.8, 0.6));
      for (const cx of [2, 7]) {
        ctx.moveTo(...at(cx + 1.4, 7.4));
        ctx.arc(...at(cx, 7.4), 1.4, 0, Math.PI * 2);
      }
      ctx.stroke();
    } else {
      ctx.moveTo(...at(1.8, 1.8));
      ctx.lineTo(...at(7.2, 7.2));
      ctx.moveTo(...at(7.2, 1.8));
      ctx.lineTo(...at(1.8, 7.2));
      ctx.stroke();
      ctx.fillText(CAP_TEXT, x + BADGE_PX + 1, top);
      x += 1 + ctx.measureText(CAP_TEXT).width;
    }
    x += BADGE_PX;
  }
  ctx.restore();
}

/** Dashed accent ring around the selected (keyboard-nudge target) order,
 * just outside the bar so it reads distinctly from the solid "running"
 * outline. Drawn in its own pass AFTER every bar — drawn inline with its
 * order, a later touching neighbour's fill painted over the ring's bottom
 * edge and erased it. The accent dashes ride a background-coloured solid
 * underlay: a bare accent dash is invisible where the ring crosses a
 * same-accent neighbour bar (two orders back-to-back). */
function drawSelectionRing(
  ctx: CanvasRenderingContext2D,
  p: TimelineColors,
  col: [number, number],
  side: Side,
  yPs: number,
  yEe: number,
): void {
  const g = barGeometry(col, side);
  const sx = g.bx0 - 3;
  const sy = yPs - 3;
  const sw = g.bx1 - g.bx0 + 6;
  const sh = Math.max(yEe - yPs, 2) + 6;
  ctx.strokeStyle = p.panel;
  ctx.lineWidth = 4;
  roundedRect(ctx, sx, sy, sw, sh, 5);
  ctx.stroke();
  ctx.strokeStyle = side === "us" ? p.us : p.enemy;
  ctx.lineWidth = 2;
  ctx.setLineDash([4, 3]);
  roundedRect(ctx, sx, sy, sw, sh, 5);
  ctx.stroke();
  ctx.setLineDash([]);
  ctx.lineWidth = 1;
}

/** Diagonal hatching over a prepare segment: casting reads as "not active
 * yet" at a glance, in both themes, without relying on the fill colour. */
function hatch(
  ctx: CanvasRenderingContext2D,
  x0: number,
  y0: number,
  w: number,
  h: number,
  color: string,
): void {
  if (h < 3) return;
  ctx.save();
  ctx.beginPath();
  ctx.rect(x0, y0, w, h);
  ctx.clip();
  ctx.strokeStyle = color;
  ctx.globalAlpha = 0.38;
  ctx.lineWidth = 1.25;
  ctx.beginPath();
  for (let d = -w; d < h + w; d += 6) {
    ctx.moveTo(x0, y0 + d);
    ctx.lineTo(x0 + w, y0 + d + w);
  }
  ctx.stroke();
  ctx.restore();
}

function drawOrder(
  ctx: CanvasRenderingContext2D,
  p: TimelineColors,
  byId: Map<number, OrderDefDto>,
  r: ResolvedOrderDto,
  nowElapsedMs: number,
  y: (e: number) => number,
  col: [number, number],
  t: Translate,
  /** None: the side's "+N" row counts this order. */
  place: LabelPlace | undefined,
  nextBlockTop: number,
  {
    dragged: isDragged = false,
    selected = false,
    grow = 1,
    hide = null,
  }: {
    /** Under the pointer: it floats on top, lifted by a shadow. */
    dragged?: boolean;
    selected?: boolean;
    grow?: number;
    hide?: [number, number] | null;
  },
): void {
  const order = byId.get(r.orderId);
  if (!order) return;
  const isUs = r.side === "us";
  const accent = isUs ? p.us : p.enemy;
  const prepFill = isUs ? p.prepUs : p.prepEnemy;
  const phase = phaseAt(r, nowElapsedMs);
  const ended = phase === "ended" && !isDragged;
  const running = !ended && r.prepStartMs <= nowElapsedMs;

  const g = barGeometry(col, r.side);
  const { bx0, bx1, tx, alignRight, textLimit } = g;
  const bw = bx1 - bx0;
  const bcx = (bx0 + bx1) / 2;

  const yAct = y(r.activatedElapsedMs);
  const yPs = y(r.prepStartMs);
  // A growing (newly logged) order reveals top-down: its windows scale
  // from the start by `grow` (0 → 1 over APPEAR_MS).
  const yPe = yPs + (y(Math.min(r.prepEndMs, r.effectEndMs)) - yPs) * grow;
  const yEe = yPs + (y(r.effectEndMs) - yPs) * grow;
  if (grow < 1) ctx.globalAlpha = 0.35 + 0.65 * grow;

  // queued lead-in: dotted line from click time down to the pushed start
  if (r.startDelayed && yPs - yAct > 2) {
    ctx.strokeStyle = p.queued;
    ctx.lineWidth = 1;
    ctx.setLineDash([2, 3]);
    ctx.beginPath();
    ctx.moveTo(bcx, yAct);
    ctx.lineTo(bcx, yPs);
    ctx.stroke();
    ctx.setLineDash([]);
    ctx.beginPath();
    ctx.arc(bcx, yAct, 2.5, 0, Math.PI * 2);
    ctx.stroke();
  }

  // prepare segment (muted + hatched) and effect segment (side accent), one
  // rounded capsule. The dragged bar gets a drop shadow so it
  // reads as lifted above the others it floats over; the shadow rides only
  // the bar fills, not the labels.
  const barTop = yPs;
  const barH = Math.max(yEe - yPs, 2);
  ctx.save();
  if (isDragged) {
    ctx.shadowColor = "rgba(8,12,28,0.45)";
    ctx.shadowBlur = 14;
    ctx.shadowOffsetY = 4;
    ctx.fillStyle = ended ? p.ended : accent;
    roundedRect(ctx, bx0, barTop, bw, barH, 4);
    ctx.fill();
    ctx.shadowColor = "transparent";
  }
  roundedRect(ctx, bx0, barTop, bw, barH, 4);
  ctx.clip();
  if (yPe > yPs + 0.5) {
    ctx.fillStyle = ended ? p.ended : prepFill;
    ctx.fillRect(bx0, yPs, bw, yPe - yPs);
    if (!ended) hatch(ctx, bx0, yPs, bw, yPe - yPs, accent);
  }
  if (yEe > yPe + 0.5) {
    ctx.fillStyle = ended ? p.ended : accent;
    ctx.fillRect(bx0, yPe, bw, yEe - yPe);
  }
  ctx.restore();

  // running order (and the dragged one) gets a crisp ink ring
  if (isDragged || running) {
    ctx.strokeStyle = p.now;
    ctx.lineWidth = 2;
    roundedRect(ctx, bx0 - 1, barTop - 1, bw + 2, barH + 2, 5);
    ctx.stroke();
    ctx.lineWidth = 1;
  }

  // fire marker for instant-apply (persistent) and one-shot modifiers
  if (r.isModifier || r.isPersistent) {
    ctx.fillStyle = ended ? p.ended : accent;
    ctx.strokeStyle = p.panel;
    ctx.lineWidth = 1.5;
    ctx.beginPath();
    ctx.moveTo(bcx - 6, yPe);
    ctx.lineTo(bcx, yPe - 6);
    ctx.lineTo(bcx + 6, yPe);
    ctx.lineTo(bcx, yPe + 6);
    ctx.closePath();
    ctx.fill();
    ctx.stroke();
    ctx.lineWidth = 1;
  }

  // Labels get a panel-coloured backing so the now-line and gridlines
  // passing behind them never collide with the glyphs; each label is
  // clamped to its own column (narrow screens shorten it).
  const room = Math.max(alignRight ? tx - textLimit : textLimit - tx, 24);
  const nameFont = `bold 10.5px ${p.fontJa}`;
  const statusFont = `9.5px ${p.fontBody}`;
  const stampFont = `bold 9px ${p.fontBody}`;
  const endFont = `9px ${p.fontBody}`;
  const name = shortName(order.nameJa, 10);
  const status = ended ? null : statusWords(r, nowElapsedMs, t);
  const badges = ended ? [] : badgesOf(r);
  const stampWords = (key: string, ms: number): Words => {
    const time = formatSecondsClock(ms);
    return [t(key, time), time];
  };
  const activation = activationRemainingMs(r);
  const activationWords =
    !ended && activation !== null && nowElapsedMs < r.prepEndMs
      ? stampWords("order_activates_at", activation)
      : null;
  const endWords = ended
    ? null
    : stampWords("order_ends_at", BATTLE_DURATION_MS - r.effectEndMs);
  const stampInk = isUs ? p.usText : p.enemyText;
  ctx.textAlign = alignRight ? "right" : "left";
  ctx.textBaseline = "top";
  const finish = () => {
    ctx.globalAlpha = 1;
    ctx.textAlign = "center";
    ctx.textBaseline = "middle";
  };
  if (!place) return finish();
  const blockY = place.y;

  if (place.line) {
    // Leader from the marker, then the time it stands for (in the side's
    // colour until the order fires, then its end), then the name.
    const away = alignRight ? -1 : 1;
    const edge = alignRight ? bx0 : bx1;
    // A phone's column gives the leader less, so that names stay readable.
    const at = room < 100 ? edge + away * 14 : tx;
    const lineRoom = room + Math.abs(tx - at);
    ctx.strokeStyle = ended ? p.ended : accent;
    ctx.lineWidth = selected ? 2 : 1;
    ctx.beginPath();
    ctx.moveTo(edge, markerY(r, nowElapsedMs, y));
    ctx.lineTo(at - away * 4, blockY + LINE_H / 2);
    ctx.stroke();
    ctx.lineWidth = 1;
    const time = (activationWords ?? endWords)?.[1];
    let used = 0;
    if (time) {
      ctx.font = stampFont;
      used = ctx.measureText(time).width + 5;
      backedText(
        ctx,
        p,
        time,
        at,
        blockY + 2,
        alignRight,
        stampFont,
        STAMP_H - 1,
        activationWords ? stampInk : p.sub,
        lineRoom,
        null,
        hide,
      );
    }
    backedText(
      ctx,
      p,
      name,
      at + away * used,
      blockY + 1,
      alignRight,
      nameFont,
      LINE_H - 2,
      ended ? p.axis : p.label,
      lineRoom - used,
      null,
      hide,
    );
    return finish();
  }

  // icon in its own column beside the bar
  const img = iconImage(order.id, order.icon);
  if (img) {
    ctx.save();
    if (ended) ctx.globalAlpha *= 0.45;
    roundedRect(ctx, g.ix, blockY, g.icon, g.icon, 6);
    ctx.clip();
    ctx.drawImage(img, g.ix, blockY, g.icon, g.icon);
    ctx.restore();
  }

  // The lifted (dragged) order floats over its neighbours' label blocks:
  // each of its rows sits on a plate as wide as its widest row (never over
  // its own icon), so no neighbour glyph shows between its own.
  let plate: [number, number] | null = null;
  if (isDragged) {
    let widest = 0;
    for (const [words, font] of [
      [name, nameFont],
      [status, statusFont],
      [activationWords, stampFont],
      [endWords, endFont],
    ] as const) {
      if (!words) continue;
      ctx.font = font;
      widest = Math.max(
        widest,
        labelWidth(ctx, words, room, words === status ? badges : []).width,
      );
    }
    plate = alignRight ? [tx - widest - 3, tx + 3] : [tx - 3, tx + widest + 3];
  }
  backedText(
    ctx,
    p,
    name,
    tx,
    blockY + 1,
    alignRight,
    nameFont,
    13,
    ended ? p.axis : p.label,
    room,
    plate,
    hide,
  );
  if (!ended) {
    if (status) {
      backedText(
        ctx,
        p,
        status,
        tx,
        blockY + 14,
        alignRight,
        statusFont,
        12,
        phase === "casting" || phase === "active" ? p.label : p.sub,
        room,
        plate,
        hide,
        badges,
      );
    }
    // Activation stamp at the prep→effect boundary — the battle-clock
    // moment the order actually fires, the number players micro-adjust
    // against. Shown until it fires; `activationRemainingMs` owns the
    // never-fires edge cases (no prep window / 2:00 cap mid-prepare).
    let activationBottom = blockY + BLOCK_H;
    if (activationWords) {
      // On the boundary; where the prep segment is too short or the edge
      // too near, tucked in as the third text row (`placeLabels`).
      const ty = place.stampY;
      backedText(
        ctx,
        p,
        activationWords,
        tx,
        ty,
        alignRight,
        stampFont,
        11,
        stampInk,
        room,
        plate,
        hide,
      );
      activationBottom = ty + STAMP_H;
    }
    // when it ends - battle-clock remaining stamp above the bar end,
    // tucked below the label block when stacking left no room there.
    const endY = endStampY(r, blockY, activationBottom, y, nextBlockTop);
    if (endY !== null && endWords) {
      backedText(
        ctx,
        p,
        endWords,
        tx,
        endY,
        alignRight,
        endFont,
        11,
        p.sub,
        room,
        plate,
        hide,
      );
    }
  }
  finish();
}

/** `text` shortened with an ellipsis to fit `maxWidth` at the current font. */
function fitText(
  ctx: CanvasRenderingContext2D,
  text: string,
  maxWidth: number,
): string {
  if (ctx.measureText(text).width <= maxWidth) return text;
  const chars = [...text];
  let lo = 0;
  let hi = chars.length;
  while (lo < hi) {
    const mid = Math.ceil((lo + hi) / 2);
    if (ctx.measureText(chars.slice(0, mid).join("") + "…").width <= maxWidth)
      lo = mid;
    else hi = mid - 1;
  }
  return chars.slice(0, lo).join("") + "…";
}

/** A label row as it fits: the shortened text, and its width with its marks.
 * A time is never cut: it stands alone where its words have no room. */
function labelWidth(
  ctx: CanvasRenderingContext2D,
  words: string | Words,
  maxWidth: number,
  badges: readonly Badge[],
): { shown: string; marks: number; width: number } {
  const marks = badgesWidth(ctx, badges);
  const room = maxWidth - marks;
  const shown =
    typeof words === "string"
      ? fitText(ctx, words, room)
      : words[ctx.measureText(words[0]).width <= room ? 0 : 1];
  return { shown, marks, width: ctx.measureText(shown).width + marks };
}

/** Top-baseline text over a rounded panel-coloured backing (keeps labels
 * readable when the now-line / gridlines pass behind them). `plate` gives
 * the backing a fixed x-range (the lifted, dragged order's widest row). */
function backedText(
  ctx: CanvasRenderingContext2D,
  p: TimelineColors,
  words: string | Words,
  tx: number,
  ty: number,
  alignRight: boolean,
  font: string,
  lineHeight: number,
  color: string,
  maxWidth = Infinity,
  plate: [number, number] | null = null,
  hide: [number, number] | null = null,
  badges: readonly Badge[] = [],
): void {
  if (hide && ty + lineHeight + 1 > hide[0] && ty - 1 < hide[1]) return;
  ctx.font = font;
  const { shown, marks, width: w } = labelWidth(ctx, words, maxWidth, badges);
  const x0 = alignRight ? tx - w : tx;
  ctx.fillStyle = p.panel;
  if (plate)
    ctx.fillRect(plate[0], ty - 1, plate[1] - plate[0], lineHeight + 2);
  else {
    roundedRect(ctx, x0 - 3, ty - 1, w + 6, lineHeight + 2, 3);
    ctx.fill();
  }
  ctx.fillStyle = color;
  ctx.fillText(shown, alignRight ? tx - marks : tx, ty);
  if (badges.length) drawBadges(ctx, badges, x0 + w - marks, ty);
}

function drawNowLine(
  ctx: CanvasRenderingContext2D,
  p: TimelineColors,
  ny: number,
  cols: Record<Side, [number, number]>,
): void {
  ctx.strokeStyle = p.now;
  ctx.lineWidth = 2;
  for (const [x0, x1] of Object.values(cols)) {
    ctx.beginPath();
    ctx.moveTo(x0, ny);
    ctx.lineTo(x1, ny);
    ctx.stroke();
  }
  ctx.lineWidth = 1;
}

function drawRulerChip(
  ctx: CanvasRenderingContext2D,
  p: TimelineColors,
  ny: number,
  cx: number,
  label: string,
  fill: string,
  textColor?: string,
  stroke?: string,
  width = 48,
): void {
  const r = CHIP_R;
  ctx.fillStyle = fill;
  roundedRect(ctx, cx - width / 2, ny - r, width, r * 2, r);
  ctx.fill();
  if (stroke) {
    ctx.strokeStyle = stroke;
    ctx.lineWidth = 1.5;
    ctx.stroke();
    ctx.lineWidth = 1;
  }
  ctx.fillStyle = textColor ?? p.nowText;
  ctx.font = `bold 10px ${p.fontTimer}`;
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  ctx.fillText(label, cx, ny + 0.5);
}
