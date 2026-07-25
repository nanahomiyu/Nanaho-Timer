/**
 * Vertical mirrored timeline — canvas port of the legacy
 * `_VerticalTimeline`. Time flows top (battle start, 15:00 remaining) to
 * bottom (0:00) around a central remaining-time ruler; 自軍 bars on the
 * left, 敵軍 on the right; a bright "now" line sweeps down across both.
 *
 * Layout per side, mirrored around the ruler: [text][icon column][bar].
 * The icon lives in its own column beside the duration bar (not on top
 * of it), and the text block stacks with collision avoidance so short
 * orders never overlap their neighbour's labels.
 *
 * Bars are draggable (1 s snap) — geometry is factored so the window's
 * pointer handlers hit-test against exactly what was drawn, and a drag
 * override shifts the dragged order's windows before drawing.
 *
 * Drawn imperatively inside the window's rAF loop; colours come from the
 * `--tl-*` design tokens so the theme toggle re-skins the canvas on the
 * next frame.
 */

import type { OrderDefDto, ResolvedOrderDto, Side } from "../lib/bridge";
import { formatSecondsClock } from "../lib/timer";
import type { Translate } from "../lib/i18n";
import {
  BATTLE_DURATION_MS,
  TWO_MIN_ELAPSED_CUTOFF_MS,
  activationRemainingMs,
  iconUrl,
  phaseAt,
  remainingInPhaseMs,
  effectRemainingMs,
  shortName,
} from "./ordersModel";

const BAR_ICON = 30;
const ICON_GAP = 4;

/** New windows for one order during a live drag (rigid shift). */
export interface DragMove {
  orderId: number;
  activatedMs: number;
  prepStartMs: number;
  prepEndMs: number;
  effectEndMs: number;
}

export interface DragOverride {
  side: Side;
  /** The order under the pointer (gets the bright "grabbed" outline). */
  draggedOrderId: number;
  /** The dragged order's candidate start, for the ruler chip. */
  draggedActivatedMs: number;
  /** Per-order new windows for the live preview: the dragged order (floating
   *  at the cursor) plus any same-side neighbour the reorder repositioned. */
  moves: DragMove[];
}

export interface TimelineHit {
  side: Side;
  orderId: number;
  /** Pointer's battle-elapsed ms minus the bar's prepStart at grab time. */
  grabOffsetMs: number;
}

interface TimelineColors {
  bg: string;
  panel: string;
  ruler: string;
  grid: string;
  axis: string;
  now: string;
  nowText: string;
  twoMin: string;
  empty: string;
  label: string;
  sub: string;
  prepUs: string;
  prepEnemy: string;
  ended: string;
  queued: string;
  us: string;
  enemy: string;
  fontBody: string;
}

let colorCache: TimelineColors | null = null;
let observedTheme = "";

function readColors(): TimelineColors {
  const theme = document.documentElement.dataset.theme ?? "";
  if (colorCache && theme === observedTheme) return colorCache;
  const style = getComputedStyle(document.documentElement);
  const v = (name: string) => style.getPropertyValue(name).trim();
  observedTheme = theme;
  colorCache = {
    bg: v("--tl-bg"),
    panel: v("--tl-panel"),
    ruler: v("--tl-ruler"),
    grid: v("--tl-grid"),
    axis: v("--tl-axis"),
    now: v("--tl-now"),
    nowText: v("--tl-now-text"),
    twoMin: v("--tl-two-min"),
    empty: v("--tl-empty"),
    label: v("--tl-label"),
    sub: v("--tl-sub"),
    prepUs: v("--tl-prep-us"),
    prepEnemy: v("--tl-prep-enemy"),
    ended: v("--tl-ended"),
    queued: v("--tl-queued"),
    us: v("--us"),
    enemy: v("--enemy"),
    fontBody: v("--font-body") || "Segoe UI, sans-serif",
  };
  return colorCache;
}

const iconImages = new Map<number, HTMLImageElement>();

function iconImage(orderId: number, icon: string): HTMLImageElement | null {
  let img = iconImages.get(orderId);
  if (!img) {
    img = new Image();
    img.src = iconUrl(icon);
    iconImages.set(orderId, img);
  }
  return img.complete && img.naturalWidth > 0 ? img : null;
}

/* -- geometry (shared by draw + hit test + drag math) -------------------- */

interface Layout {
  plotTop: number;
  plotBot: number;
  span: number;
  cx: number;
  cols: Record<Side, [number, number]>;
  y: (elapsed: number) => number;
  elapsedAt: (py: number) => number;
}

function computeLayout(w: number, h: number): Layout {
  const top = 30;
  const bottom = 14;
  const rulerW = 58;
  const cx = w / 2;
  const rx0 = cx - rulerW / 2;
  const rx1 = cx + rulerW / 2;
  const cols: Record<Side, [number, number]> = {
    us: [10, rx0 - 6],
    enemy: [rx1 + 6, w - 10],
  };
  const plotTop = top;
  const plotBot = h - bottom;
  const span = plotBot - plotTop;
  return {
    plotTop,
    plotBot,
    span,
    cx,
    cols,
    y: (elapsed: number) =>
      plotTop +
      (Math.min(Math.max(elapsed, 0), BATTLE_DURATION_MS) /
        BATTLE_DURATION_MS) *
        span,
    elapsedAt: (py: number) =>
      Math.min(
        Math.max(((py - plotTop) / Math.max(span, 1)) * BATTLE_DURATION_MS, 0),
        BATTLE_DURATION_MS,
      ),
  };
}

interface BarGeometry {
  bx0: number;
  bx1: number;
  ix: number; // icon column left edge
  tx: number; // text anchor
  alignRight: boolean;
}

function barGeometry(col: [number, number], side: Side): BarGeometry {
  const [x0, x1] = col;
  const barW = Math.min(44, (x1 - x0) * 0.26);
  if (side === "us") {
    const bx1 = x1;
    const bx0 = x1 - barW;
    const ix = bx0 - ICON_GAP - BAR_ICON;
    return { bx0, bx1, ix, tx: ix - 6, alignRight: true };
  }
  const bx0 = x0;
  const bx1 = x0 + barW;
  const ix = bx1 + ICON_GAP;
  return { bx0, bx1, ix, tx: ix + BAR_ICON + 6, alignRight: false };
}

/** Stacked icon+label block per order: a short order's whole block
 * (icon in its own column + name + status) starts below the previous
 * order's block instead of overlapping it. Shared by draw + hit test. */
const BLOCK_H = 30; // the icon dominates the block height
/** Fallback y (from block top) for the activation stamp when the prep→
 * effect boundary is higher than the text rows: directly under the name
 * (13) + status (12) rows, a compact third line beside the 30px icon. */
const STAMP_ROW_Y = 26;

/**
 * Y of the "ends at" stamp, or null when it cannot be shown.
 *
 * Null when the order has no timed effect window (persistent / 2:00 cap
 * landing mid-prepare - `effect_end <= prep_end`, nothing meaningful ends).
 *
 * The stamp normally sits just above the bar end. Block stacking can push a
 * label block past that point - a run of short or persistent orders overhangs
 * its own bar by the full 30 px block height - so the stamp tucks in directly
 * below the block instead. It is the battle-clock moment players plan the
 * next order against, so it must not drop out just because its own bar is
 * short: that reads as one side of the timeline carrying an end time while
 * the other side's identical-looking order carries none.
 *
 * It stays opportunistic. `stackBlocks` never reserves a row for it, and it
 * is drawn only where it fits above `nextBlockTop` (the next same-side block,
 * or the plot bottom). An order's own name / status / activation rows outrank
 * the previous order's end stamp, so the stamp yields rather than displacing
 * them - reserving space for it would push the bottom order's own activation
 * stamp off the plot.
 */
function endStampY(
  r: ResolvedOrderDto,
  blockY: number,
  activationBottom: number,
  y: (e: number) => number,
  nextBlockTop: number,
): number | null {
  if (r.effectEndMs <= r.prepEndMs) return null;
  const floor = Math.max(blockY + BLOCK_H + 4, activationBottom + 4);
  const ty = Math.max(y(r.effectEndMs) - 13, floor);
  return ty + 11 <= nextBlockTop ? ty : null;
}

function stackBlocks(
  sorted: ResolvedOrderDto[],
  y: (e: number) => number,
  nowElapsedMs: number,
): Map<string, number> {
  const bottoms: Record<Side, number> = {
    us: Number.NEGATIVE_INFINITY,
    enemy: Number.NEGATIVE_INFINITY,
  };
  const map = new Map<string, number>();
  for (const r of sorted) {
    const blockY = Math.max(y(r.prepStartMs) + 1, bottoms[r.side] + 4);
    map.set(`${r.side}:${r.orderId}`, blockY);
    let bottom = blockY + BLOCK_H;
    // The activation stamp can render below the icon block — on the prep→
    // effect boundary, or as a compact third text row when the boundary is
    // higher (see drawOrder). Reserve its row too, with the same position
    // and visibility predicate the draw uses, or a tightly-stacked next
    // order's name/status lands on top of the stamp.
    if (activationRemainingMs(r) !== null && nowElapsedMs < r.prepEndMs) {
      const stampY = Math.max(
        y(Math.min(r.prepEndMs, r.effectEndMs)) - 5,
        blockY + STAMP_ROW_Y,
      );
      bottom = Math.max(bottom, stampY + 11);
    }
    bottoms[r.side] = bottom;
  }
  return map;
}

/** Apply the in-flight drag's per-order windows for the live preview.
 * The dragged order — and any same-side neighbour the drag swapped past —
 * are replaced with their candidate windows; everything else is untouched. */
export function applyDragOverride(
  resolved: ResolvedOrderDto[],
  override: DragOverride | null,
): ResolvedOrderDto[] {
  if (!override) return resolved;
  const byId = new Map(override.moves.map((m) => [m.orderId, m]));
  return resolved.map((r) => {
    if (r.side !== override.side) return r;
    const m = byId.get(r.orderId);
    if (!m) return r;
    return {
      ...r,
      activatedElapsedMs: m.activatedMs,
      prepStartMs: m.prepStartMs,
      prepEndMs: m.prepEndMs,
      effectEndMs: m.effectEndMs,
      startDelayed: m.prepStartMs > m.activatedMs,
    };
  });
}

/** Hit-test a pointer position against the drawn bars + icons.
 * `nowElapsedMs` must be the same clock the draw loop uses — the block
 * stacking reserves the activation-stamp row only while the stamp is
 * visible, so the icon rects shift with it. */
export function hitTestTimeline(
  canvas: HTMLCanvasElement,
  resolved: ResolvedOrderDto[],
  px: number,
  py: number,
  nowElapsedMs: number,
): TimelineHit | null {
  const L = computeLayout(canvas.clientWidth, canvas.clientHeight);
  // Iterate topmost-last like the draw order so overlapping rects (rare)
  // resolve to the most recently drawn bar.
  const sorted = [...resolved].sort(
    (a, b) => a.prepStartMs - b.prepStartMs || a.seq - b.seq,
  );
  const blocks = stackBlocks(sorted, L.y, nowElapsedMs);
  for (let i = sorted.length - 1; i >= 0; i--) {
    const r = sorted[i];
    const g = barGeometry(L.cols[r.side], r.side);
    const yTop = L.y(r.prepStartMs);
    const yBot = Math.max(L.y(r.effectEndMs), yTop + 10);
    const blockY = blocks.get(`${r.side}:${r.orderId}`) ?? yTop;
    const inBar = px >= g.bx0 && px <= g.bx1;
    const inIcon =
      px >= g.ix &&
      px <= g.ix + BAR_ICON &&
      py >= blockY &&
      py <= blockY + BAR_ICON;
    if ((inBar && py >= yTop - 2 && py <= yBot + 2) || inIcon) {
      return {
        side: r.side,
        orderId: r.orderId,
        grabOffsetMs: L.elapsedAt(py) - r.prepStartMs,
      };
    }
  }
  return null;
}

/** Battle-elapsed ms under a canvas-local y, **un-clamped**. The pointer
 * handler clamps the result to `[0, BATTLE]`; leaving the raw conversion
 * un-clamped here just means dragging above the plot maps cleanly to 0. */
export function rawElapsedAtCanvasY(
  canvas: HTMLCanvasElement,
  py: number,
): number {
  const L = computeLayout(canvas.clientWidth, canvas.clientHeight);
  return ((py - L.plotTop) / Math.max(L.span, 1)) * BATTLE_DURATION_MS;
}

/** Mirror of `_layout_anchored` in `orders_service.py`: reorder a side's
 * queue by dragging one order. `windows` is the side's `[start, length]`
 * pairs sorted by start; returns the new start for every order in the same
 * order. Never overlaps (one order per side).
 *
 * Two regimes: a **free drop** (no overlap) leaves the dragged order exactly
 * at `anchor` and touches nothing else; an **overlap** is a true swap — the
 * dragged order and the crossed neighbours **rotate positions** (each takes
 * the next one's original start), preserving every gap between unrelated
 * orders. Only the swapped chain moves; orders that did not cross stay
 * exactly where they were. The new order comes from a half-overlap
 * leading-edge rule: the dragged order rises above a neighbour only once its
 * top edge passes that neighbour's centre, and sinks below only once its
 * bottom edge passes it. A drag covering less than half a neighbour **docks
 * flush against** the most-overlapped neighbour instead (still below an
 * originally-above neighbour → starts at its end; still above an
 * originally-below neighbour → ends at its start; only the dragged order
 * moves), and snaps back only when no overlapped neighbour admits an
 * in-bounds, collision-free dock. */
export function layoutAnchored(
  windows: [number, number][],
  draggedIndex: number,
  anchor: number,
): number[] {
  const starts = windows.map((w) => w[0]);
  const lengths = windows.map((w) => w[1]);
  const n = windows.length;
  const lenX = lengths[draggedIndex];
  const out = starts.slice();

  // Free drop: nothing overlaps the dragged order at `anchor` → it stays put.
  const dragEnd = anchor + lenX;
  const overlaps = windows.some(
    ([s, l], i) => i !== draggedIndex && s < dragEnd && anchor < s + l,
  );
  if (!overlaps) {
    out[draggedIndex] = anchor;
    return out;
  }

  // Reorder: rank the neighbours by the half-overlap leading-edge rule.
  const orig = starts[draggedIndex];
  const top2 = 2 * anchor; // doubled top edge of the dragged order
  const bottom2 = 2 * dragEnd; // doubled bottom edge
  const before: number[] = [];
  const after: number[] = [];
  for (let i = 0; i < n; i++) {
    if (i === draggedIndex) continue;
    const center2 = 2 * starts[i] + lengths[i]; // doubled centre of neighbour i
    if (starts[i] < orig) {
      (top2 < center2 ? after : before).push(i);
    } else {
      (bottom2 > center2 ? before : after).push(i);
    }
  }
  before.sort((a, b) => starts[a] - starts[b]);
  after.sort((a, b) => starts[a] - starts[b]);

  // Split into orders that actually changed relative position vs. the dragged
  // order (the "swapped chain") and those that stayed put. Only the chain
  // rotates; unrelated orders keep their original starts so gaps between them
  // are preserved.
  const changedBefore = before.filter((i) => starts[i] >= orig); // was below → now above
  const changedAfter = after.filter((i) => starts[i] < orig); // was above → now below

  if (changedBefore.length === 0 && changedAfter.length === 0) {
    // Overlap but no neighbour crossed (less than half) → dock flush against
    // the most-overlapped neighbour on the side the ordering already
    // dictates. Only the dragged order moves; if no overlapped neighbour
    // admits an in-bounds, collision-free dock, snap back. Mirrors
    // `_layout_anchored` in orders_service.py exactly.
    const overlapped = [];
    for (let i = 0; i < n; i++) {
      if (i === draggedIndex) continue;
      if (starts[i] < dragEnd && anchor < starts[i] + lengths[i]) {
        overlapped.push(i);
      }
    }
    overlapped.sort((a, b) => {
      const overlapA =
        Math.min(dragEnd, starts[a] + lengths[a]) - Math.max(anchor, starts[a]);
      const overlapB =
        Math.min(dragEnd, starts[b] + lengths[b]) - Math.max(anchor, starts[b]);
      return overlapB - overlapA || starts[a] - starts[b];
    });
    for (const i of overlapped) {
      const docked =
        starts[i] < orig ? starts[i] + lengths[i] : starts[i] - lenX;
      if (docked < 0 || docked > BATTLE_DURATION_MS) continue;
      const dockedEnd = docked + lenX;
      const collides = windows.some(
        ([s, l], j) => j !== draggedIndex && s < dockedEnd && docked < s + l,
      );
      if (!collides) {
        out[draggedIndex] = docked;
        return out;
      }
    }
    return out;
  }

  // The chain is the dragged order + all crossed neighbours, ordered top to
  // bottom in the new layout. Their original starts, sorted ascending, are
  // reassigned by new-layout rank — a rotation that preserves the gap
  // structure within the chain and leaves unrelated orders untouched.
  const chain = [...changedBefore, draggedIndex, ...changedAfter];
  const chainStarts = chain.map((i) => starts[i]).sort((a, b) => a - b);
  for (let k = 0; k < chain.length; k++) {
    out[chain[k]] = chainStarts[k];
  }
  return out;
}

/** Compute the live drag preview for the dragged order at `rawStart`
 * (1 s-snapped). Mirrors `OrdersService.move` so the user sees the result of
 * releasing, live, while dragging:
 *
 * * The dragged bar **floats at the raw cursor position** (clamped to
 *   `[0, BATTLE]` so its whole bar stays on-screen) — it is drawn last, on
 *   top, so you literally drag it over the order you are swapping with.
 * * The other same-side orders sit at their **reordered** slots
 *   (`layoutAnchored`): a free drop moves nothing else; an overlap true-swaps
 *   the neighbour into place (it eases there live). On release Python
 *   recomputes the authoritative layout and the dragged bar eases into its
 *   final slot.
 *
 * Lengths come from the current resolved DTO; if a one-shot modifier
 * (準備時間短縮 / 効果時間短縮) changes which order it boosts, the projected
 * lengths can differ slightly from Python's from-scratch `resolve_orders`
 * and the bar snaps to its true size on release — Python stays authoritative.
 *
 * Returns null when the order isn't on this side. */
export function computeDragLayout(
  resolved: ResolvedOrderDto[],
  side: Side,
  orderId: number,
  rawStart: number,
): { draggedActivatedMs: number; moves: DragMove[] } | null {
  const sameSide = resolved
    .filter((r) => r.side === side)
    .sort((a, b) => a.prepStartMs - b.prepStartMs || a.seq - b.seq);
  const index = sameSide.findIndex((r) => r.orderId === orderId);
  if (index === -1) return null;
  const windows = sameSide.map(
    (r) => [r.prepStartMs, r.effectEndMs - r.prepStartMs] as [number, number],
  );
  // An order is valid anywhere prep-start ≥ 0 — clamp only to [0, BATTLE] so
  // it can be dropped near battle end (effect runs off the end) and reach the
  // bottom order. The label block stays on-screen even when the bar is short.
  const anchor = Math.min(Math.max(rawStart, 0), BATTLE_DURATION_MS);
  const newStarts = layoutAnchored(windows, index, anchor);
  const moves: DragMove[] = sameSide.map((r, i) => {
    // The dragged bar floats at the raw anchor (tracks the cursor, drawn on
    // top); neighbours sit at their reordered slots. Python repositions the
    // dragged order into its real slot on release.
    const start = i === index ? anchor : newStarts[i];
    const prepLen = r.prepEndMs - r.prepStartMs;
    const totalLen = r.effectEndMs - r.prepStartMs;
    return {
      orderId: r.orderId,
      activatedMs: start,
      prepStartMs: start,
      prepEndMs: Math.min(start + prepLen, BATTLE_DURATION_MS),
      effectEndMs: Math.min(start + totalLen, BATTLE_DURATION_MS),
    };
  });
  return { draggedActivatedMs: anchor, moves };
}

/* -- swap / nudge easing -------------------------------------------------- */

interface AnimWin {
  prepStartMs: number;
  prepEndMs: number;
  effectEndMs: number;
  activatedMs: number;
}

// Per-order eased window, keyed `side:orderId`. Bars slide toward their
// target windows so a full-cross swap or an arrow-key nudge re-pack
// animates instead of jumping. The order under the pointer is exempt — it
// must track the cursor 1:1, so it snaps to its target every frame.
const animWindows = new Map<string, AnimWin>();
let animLastTs = 0;
// Exponential-smoothing time constant — ~70 ms reads as a quick, deliberate
// slide at 60 fps without feeling laggy.
const ANIM_TAU_MS = 70;
const ANIM_SNAP_MS = 1; // settle within 1 ms of target (kills idle churn)

function easeAnimWindow(
  key: string,
  target: AnimWin,
  alpha: number,
  snap: boolean,
): AnimWin {
  const prev = animWindows.get(key);
  if (!prev || snap) {
    animWindows.set(key, target);
    return target;
  }
  const lerp = (a: number, b: number) =>
    Math.abs(b - a) <= ANIM_SNAP_MS ? b : a + (b - a) * alpha;
  const next: AnimWin = {
    prepStartMs: lerp(prev.prepStartMs, target.prepStartMs),
    prepEndMs: lerp(prev.prepEndMs, target.prepEndMs),
    effectEndMs: lerp(prev.effectEndMs, target.effectEndMs),
    activatedMs: lerp(prev.activatedMs, target.activatedMs),
  };
  animWindows.set(key, next);
  return next;
}

/* -- drawing -------------------------------------------------------------- */

export function drawTimeline(
  canvas: HTMLCanvasElement,
  byId: Map<number, OrderDefDto>,
  resolved: ResolvedOrderDto[],
  nowElapsedMs: number,
  t: Translate,
  dragOverride: DragOverride | null = null,
  selected: { side: Side; orderId: number } | null = null,
): void {
  // Supersample the backing store to at least 2× CSS pixels. At a
  // scaled display (e.g. a 2K monitor at 150 %) `devicePixelRatio` is
  // already ≥ 1.5 and the small canvas text reads crisp; at 1080p / 100 %
  // `devicePixelRatio` is 1, so a 1:1 backing store renders the 9–11 px
  // labels (dense CJK order names especially) thin and rough — the
  // reported "blurry on 1080p" look. Rendering into a ≥ 2× buffer and
  // letting the browser downscale to the CSS box gives the same crispness
  // at every monitor density. Layout/hit-test math stays in CSS px (the
  // transform scales drawing to the backing store).
  const renderScale = Math.max(window.devicePixelRatio || 1, 2);
  const w = canvas.clientWidth;
  const h = canvas.clientHeight;
  if (w < 160 || h < 160) return;
  if (
    canvas.width !== Math.round(w * renderScale) ||
    canvas.height !== Math.round(h * renderScale)
  ) {
    canvas.width = Math.round(w * renderScale);
    canvas.height = Math.round(h * renderScale);
  }
  const ctx = canvas.getContext("2d");
  if (!ctx) return;
  ctx.setTransform(renderScale, 0, 0, renderScale, 0, 0);
  const p = readColors();
  const L = computeLayout(w, h);

  ctx.fillStyle = p.bg;
  ctx.fillRect(0, 0, w, h);

  const { plotTop, plotBot, span, cx, cols, y } = L;
  const rulerW = 58;

  for (const [x0, x1] of Object.values(cols)) {
    ctx.fillStyle = p.panel;
    ctx.fillRect(x0, plotTop, x1 - x0, span);
  }
  ctx.fillStyle = p.ruler;
  ctx.fillRect(cx - rulerW / 2, plotTop, rulerW, span);

  // column headers
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  ctx.font = `bold 11px ${p.fontBody}`;
  ctx.fillStyle = p.us;
  ctx.fillText(t("order_side_us"), (cols.us[0] + cols.us[1]) / 2, plotTop / 2);
  ctx.fillStyle = p.enemy;
  ctx.fillText(
    t("order_side_enemy"),
    (cols.enemy[0] + cols.enemy[1]) / 2,
    plotTop / 2,
  );

  // gridlines + remaining-time labels
  const step = span / 15 >= 26 ? 60_000 : 180_000;
  ctx.font = `9px ${p.fontBody}`;
  for (let elapsed = 0; elapsed <= BATTLE_DURATION_MS; elapsed += step) {
    if (elapsed === TWO_MIN_ELAPSED_CUTOFF_MS) continue;
    const gy = y(elapsed);
    ctx.strokeStyle = p.grid;
    ctx.lineWidth = 1;
    for (const [x0, x1] of Object.values(cols)) {
      ctx.beginPath();
      ctx.moveTo(x0, gy + 0.5);
      ctx.lineTo(x1, gy + 0.5);
      ctx.stroke();
    }
    ctx.fillStyle = p.axis;
    ctx.fillText(formatSecondsClock(BATTLE_DURATION_MS - elapsed), cx, gy);
  }

  // 2:00-remaining cutoff
  const cy = y(TWO_MIN_ELAPSED_CUTOFF_MS);
  ctx.strokeStyle = p.twoMin;
  ctx.lineWidth = 2;
  ctx.setLineDash([4, 3]);
  for (const [x0, x1] of Object.values(cols)) {
    ctx.beginPath();
    ctx.moveTo(x0, cy);
    ctx.lineTo(x1, cy);
    ctx.stroke();
  }
  ctx.setLineDash([]);
  ctx.fillStyle = p.twoMin;
  ctx.font = `bold 9px ${p.fontBody}`;
  ctx.fillText(t("order_two_min_mark"), cx, cy);

  if (!resolved.length) {
    ctx.fillStyle = p.empty;
    ctx.font = `11px ${p.fontBody}`;
    wrapText(
      ctx,
      t("order_no_active"),
      cx,
      (plotTop + plotBot) / 2 - 30,
      w - 60,
      16,
    );
  }

  const display = applyDragOverride(resolved, dragOverride);
  // Stable iteration & label-stacking order from the TARGET positions, so
  // a swap-in-progress never reorders the stack mid-slide; the bars
  // themselves are drawn at their eased (animated) positions below.
  const sorted = [...display].sort(
    (a, b) => a.prepStartMs - b.prepStartMs || a.seq - b.seq,
  );
  const blocks = stackBlocks(sorted, y, nowElapsedMs);

  // Advance the per-order easing once per frame (frame-rate independent).
  const nowPerf = performance.now();
  const dt = animLastTs ? Math.min(nowPerf - animLastTs, 64) : 16;
  animLastTs = nowPerf;
  const alpha = 1 - Math.exp(-dt / ANIM_TAU_MS);
  const liveKeys = new Set(display.map((r) => `${r.side}:${r.orderId}`));
  for (const k of [...animWindows.keys()])
    if (!liveKeys.has(k)) animWindows.delete(k);

  // The "now" line goes UNDER the order content (bars / icons / labels)
  // so it never obscures them; only the small ruler chip sits on top.
  drawNowLine(ctx, p, y(nowElapsedMs), cols);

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
        nextTops.set(prev, blocks.get(key) ?? plotBot);
      }
      prevKey[r.side] = key;
    }
    for (const key of Object.values(prevKey)) {
      if (key !== null) nextTops.set(key, plotBot);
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
    // Ease this order's window toward its target; the dragged order snaps.
    const aw = easeAnimWindow(
      key,
      {
        prepStartMs: r.prepStartMs,
        prepEndMs: r.prepEndMs,
        effectEndMs: r.effectEndMs,
        activatedMs: r.activatedElapsedMs,
      },
      alpha,
      isDragged,
    );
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
      // block tracks the bar rather than the stacked layout.
      const draggedBlockY = Math.min(
        Math.max(y(aw.prepStartMs) + 1, plotTop + 1),
        plotBot - BLOCK_H,
      );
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
          draggedBlockY,
          plotBot,
          true,
          true,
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
    drawOrder(
      ctx,
      p,
      byId,
      animatedR,
      nowElapsedMs,
      y,
      cols[r.side],
      t,
      (blocks.get(key) ?? y(r.prepStartMs) + 1) + deltaPx,
      (nextTops.get(key) ?? plotBot) + deltaPx,
      false,
    );
  }
  drawRing?.();
  drawDragged?.();

  drawNowChip(ctx, p, y(nowElapsedMs), cx, nowElapsedMs);

  // While dragging, show the target time on the ruler at the bar start
  // (remaining-clock units, matching the gridline labels) plus an outlined
  // chip at the prep→effect boundary with the activation time — the number
  // the player is actually tuning.
  if (dragOverride) {
    const dy = y(dragOverride.draggedActivatedMs);
    const accent = dragOverride.side === "us" ? p.us : p.enemy;
    drawRulerChip(
      ctx,
      p,
      dy,
      cx,
      formatSecondsClock(BATTLE_DURATION_MS - dragOverride.draggedActivatedMs),
      accent,
      "#fff", // the side accents are mid-tone in both themes
    );
    const dragged = dragOverride.moves.find(
      (m) => m.orderId === dragOverride.draggedOrderId,
    );
    const dragActivation = dragged ? activationRemainingMs(dragged) : null;
    if (dragActivation !== null) {
      drawActivationChip(ctx, p, y, dy, cx, dragActivation, accent);
    }
  } else if (selected) {
    // Not dragging but an order is selected — show its start time on the
    // ruler so an arrow-key ±1 s nudge reads the new time, just like a
    // drag. Tracks the eased bar position so the chip slides with it.
    const sel = display.find(
      (r) => r.side === selected.side && r.orderId === selected.orderId,
    );
    if (sel) {
      const aw = animWindows.get(`${sel.side}:${sel.orderId}`);
      const startMs = aw ? aw.prepStartMs : sel.prepStartMs;
      const accent = selected.side === "us" ? p.us : p.enemy;
      drawRulerChip(
        ctx,
        p,
        y(startMs),
        cx,
        formatSecondsClock(BATTLE_DURATION_MS - startMs),
        accent,
        "#fff",
      );
      const selActivation = activationRemainingMs({
        prepStartMs: startMs,
        prepEndMs: aw ? aw.prepEndMs : sel.prepEndMs,
        effectEndMs: aw ? aw.effectEndMs : sel.effectEndMs,
      });
      if (selActivation !== null) {
        drawActivationChip(ctx, p, y, y(startMs), cx, selActivation, accent);
      }
    }
  }
}

function wrapText(
  ctx: CanvasRenderingContext2D,
  text: string,
  cx: number,
  cy: number,
  maxWidth: number,
  lineHeight: number,
): void {
  const chars = [...text];
  const lines: string[] = [];
  let line = "";
  for (const ch of chars) {
    if (ctx.measureText(line + ch).width > maxWidth && line) {
      lines.push(line);
      line = ch;
    } else {
      line += ch;
    }
  }
  if (line) lines.push(line);
  lines.forEach((l, i) => ctx.fillText(l, cx, cy + i * lineHeight));
}

function statusText(
  r: ResolvedOrderDto,
  nowElapsedMs: number,
  t: Translate,
): string {
  const badges: string[] = [];
  if (r.prepReduced) badges.push("⚡");
  if (r.effectReduced) badges.push("✂");
  if (r.twoMinCapped) badges.push("✕2:00");
  const suffix = badges.length ? " " + badges.join("") : "";
  if (nowElapsedMs < r.prepStartMs) {
    return `${t("order_queued")} ${formatSecondsClock(r.prepStartMs - nowElapsedMs)}${suffix}`;
  }
  const phase = phaseAt(r, nowElapsedMs);
  if (phase === "casting") {
    return `${t("order_casting")} ${formatSecondsClock(remainingInPhaseMs(r, nowElapsedMs))}${suffix}`;
  }
  if (phase === "active") {
    return `${t("order_active")} ${formatSecondsClock(effectRemainingMs(r, nowElapsedMs))}${suffix}`;
  }
  return `${t("order_ended")}${suffix}`;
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
  const sx = g.bx0 - 2;
  const sy = yPs - 2;
  const sw = g.bx1 - g.bx0 + 4;
  const sh = Math.max(yEe - yPs, 2) + 4;
  ctx.strokeStyle = p.bg;
  ctx.lineWidth = 4;
  ctx.strokeRect(sx, sy, sw, sh);
  ctx.strokeStyle = side === "us" ? p.us : p.enemy;
  ctx.lineWidth = 2;
  ctx.setLineDash([4, 3]);
  ctx.strokeRect(sx, sy, sw, sh);
  ctx.setLineDash([]);
  ctx.lineWidth = 1;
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
  blockY: number,
  nextBlockTop: number,
  isDragged: boolean,
  elevated = false,
): void {
  const order = byId.get(r.orderId);
  if (!order) return;
  const isUs = r.side === "us";
  const accent = isUs ? p.us : p.enemy;
  const prepFill = isUs ? p.prepUs : p.prepEnemy;
  const phase = phaseAt(r, nowElapsedMs);
  const ended = phase === "ended" && !isDragged;

  const g = barGeometry(col, r.side);
  const { bx0, bx1, tx, alignRight } = g;
  const bcx = (bx0 + bx1) / 2;

  const yAct = y(r.activatedElapsedMs);
  const yPs = y(r.prepStartMs);
  const yPe = y(Math.min(r.prepEndMs, r.effectEndMs));
  const yEe = y(r.effectEndMs);

  // queued lead-in: dotted line from click time down to the pushed start
  if (r.startDelayed && yPs - yAct > 2) {
    ctx.strokeStyle = p.queued;
    ctx.setLineDash([2, 3]);
    ctx.beginPath();
    ctx.moveTo(bcx, yAct);
    ctx.lineTo(bcx, yPs);
    ctx.stroke();
    ctx.setLineDash([]);
    ctx.beginPath();
    ctx.arc(bcx, yAct, 3, 0, Math.PI * 2);
    ctx.stroke();
  }

  // prepare segment (muted) + effect segment (accent). An elevated (dragged)
  // bar gets a drop shadow so it reads as lifted above the others it floats
  // over; the shadow rides only the bar fills, not the labels.
  if (elevated) {
    ctx.save();
    ctx.shadowColor = "rgba(0,0,0,0.5)";
    ctx.shadowBlur = 10;
    ctx.shadowOffsetY = 3;
  }
  if (yPe > yPs + 0.5) {
    ctx.fillStyle = ended ? p.ended : prepFill;
    ctx.fillRect(bx0, yPs, bx1 - bx0, yPe - yPs);
  }
  if (yEe > yPe + 0.5) {
    ctx.fillStyle = ended ? p.ended : accent;
    ctx.fillRect(bx0, yPe, bx1 - bx0, yEe - yPe);
  }
  if (elevated) ctx.restore();

  // running order gets a bright outline; the dragged order always does
  if (
    isDragged ||
    (!ended && r.prepStartMs <= nowElapsedMs && phase !== "ended")
  ) {
    ctx.strokeStyle = p.now;
    ctx.lineWidth = 2;
    ctx.strokeRect(bx0, yPs, bx1 - bx0, Math.max(yEe - yPs, 2));
    ctx.lineWidth = 1;
  }

  // fire marker for instant-apply (persistent) and one-shot modifiers
  if (r.isModifier || r.isPersistent) {
    ctx.fillStyle = ended ? p.ended : accent;
    ctx.beginPath();
    ctx.moveTo(bcx - 6, yPe);
    ctx.lineTo(bcx, yPe - 5);
    ctx.lineTo(bcx + 6, yPe);
    ctx.lineTo(bcx, yPe + 5);
    ctx.closePath();
    ctx.fill();
  }

  // icon in its own column beside the bar, stacked with the text block
  // (collision-avoided: a short order's whole block shifts down past the
  // previous order's block, keeping the activation order readable)
  const img = iconImage(order.id, order.icon);
  if (img) {
    ctx.save();
    if (ended) ctx.globalAlpha = 0.45;
    ctx.drawImage(img, g.ix, blockY, BAR_ICON, BAR_ICON);
    ctx.restore();
  }

  // Labels get a panel-coloured backing rect so the (white) now-line and
  // gridlines passing behind them never collide with the glyphs.
  ctx.textAlign = alignRight ? "right" : "left";
  ctx.textBaseline = "top";
  backedText(
    ctx,
    p,
    shortName(order.nameJa, 10),
    tx,
    blockY + 1,
    alignRight,
    `bold 10.5px ${p.fontBody}`,
    13,
    ended ? p.axis : p.label,
  );
  if (!ended) {
    const status = statusText(r, nowElapsedMs, t);
    if (status) {
      backedText(
        ctx,
        p,
        status,
        tx,
        blockY + 14,
        alignRight,
        `9.5px ${p.fontBody}`,
        12,
        phase === "casting" || phase === "active" ? p.now : p.sub,
      );
    }
    // Activation stamp at the prep→effect boundary — the battle-clock
    // moment the order actually fires, the number players micro-adjust
    // against. Shown until it fires; `activationRemainingMs` owns the
    // never-fires edge cases (no prep window / 2:00 cap mid-prepare).
    let activationBottom = blockY + BLOCK_H;
    const activation = activationRemainingMs(r);
    if (activation !== null && nowElapsedMs < r.prepEndMs) {
      // Sit on the boundary; when the prep segment is too short to reach
      // it, tuck in as the third text row (name 13 + status 12) instead —
      // NOT below the icon block, which read as a detached, air-padded
      // line and cost every stacked order the extra row of height.
      const ty = Math.max(yPe - 5, blockY + STAMP_ROW_Y);
      backedText(
        ctx,
        p,
        t("order_activates_at", formatSecondsClock(activation)),
        tx,
        ty,
        alignRight,
        `bold 9px ${p.fontBody}`,
        11,
        accent,
      );
      activationBottom = ty + 11;
    }
    // when it ends - battle-clock remaining stamp above the bar end,
    // tucked below the label block when stacking left no room there.
    const endY = endStampY(r, blockY, activationBottom, y, nextBlockTop);
    if (endY !== null) {
      backedText(
        ctx,
        p,
        t(
          "order_ends_at",
          formatSecondsClock(BATTLE_DURATION_MS - r.effectEndMs),
        ),
        tx,
        endY,
        alignRight,
        `9px ${p.fontBody}`,
        11,
        p.sub,
      );
    }
  }
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
}

/** Top-baseline text over a panel-coloured backing rect (keeps labels
 * readable when the now-line / gridlines pass behind them). */
function backedText(
  ctx: CanvasRenderingContext2D,
  p: TimelineColors,
  text: string,
  tx: number,
  ty: number,
  alignRight: boolean,
  font: string,
  lineHeight: number,
  color: string,
): void {
  ctx.font = font;
  const w = ctx.measureText(text).width;
  const x0 = alignRight ? tx - w : tx;
  ctx.fillStyle = p.panel;
  ctx.fillRect(x0 - 3, ty - 1, w + 6, lineHeight + 2);
  ctx.fillStyle = color;
  ctx.fillText(text, tx, ty);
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

function drawNowChip(
  ctx: CanvasRenderingContext2D,
  p: TimelineColors,
  ny: number,
  cx: number,
  nowElapsedMs: number,
): void {
  const label = formatSecondsClock(
    BATTLE_DURATION_MS -
      Math.min(Math.max(nowElapsedMs, 0), BATTLE_DURATION_MS),
  );
  drawRulerChip(ctx, p, ny, cx, label, p.now);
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
): void {
  ctx.fillStyle = fill;
  const chipW = 48;
  const r = 9;
  ctx.beginPath();
  ctx.roundRect(cx - chipW / 2, ny - r, chipW, r * 2, r);
  ctx.fill();
  if (stroke) {
    ctx.strokeStyle = stroke;
    ctx.lineWidth = 1.5;
    ctx.stroke();
    ctx.lineWidth = 1;
  }
  ctx.fillStyle = textColor ?? p.nowText;
  ctx.font = `bold 9px ${p.fontBody}`;
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  ctx.fillText(label, cx, ny);
}

/** Outlined companion to `drawRulerChip`: the activation (prep-end) time of
 * the dragged/selected order (battle-clock remaining ms from
 * `activationRemainingMs`). Panel-filled with an accent ring so it reads
 * as derived from the filled start chip; stacks below the start chip when
 * the prep segment is too short for both to sit on their own boundaries. */
function drawActivationChip(
  ctx: CanvasRenderingContext2D,
  p: TimelineColors,
  y: (e: number) => number,
  startChipY: number,
  cx: number,
  activationRemMs: number,
  accent: string,
): void {
  const ny = Math.max(y(BATTLE_DURATION_MS - activationRemMs), startChipY + 20);
  drawRulerChip(
    ctx,
    p,
    ny,
    cx,
    formatSecondsClock(activationRemMs),
    p.panel,
    accent,
    accent,
  );
}

export function TimelineCanvas(props: {
  canvasRef: React.RefObject<HTMLCanvasElement | null>;
  onPointerDown?: (e: React.PointerEvent<HTMLCanvasElement>) => void;
  onPointerMove?: (e: React.PointerEvent<HTMLCanvasElement>) => void;
  onPointerUp?: (e: React.PointerEvent<HTMLCanvasElement>) => void;
}) {
  // Canvas backing-store size follows the layout box; the draw loop
  // re-checks per frame, so a window resize self-heals. The canvas is
  // absolutely positioned so it can never contribute to its wrapper's
  // height: in an unconstrained (auto-height) ancestor chain, an in-flow
  // canvas whose attributes track clientHeight grows the layout it is
  // measured against - a runaway stretch-until-blank feedback loop
  // whenever the host page scrolls instead of locking the viewport.
  return (
    <div
      style={{
        flex: 1,
        minHeight: 0,
        position: "relative",
        borderRadius: "var(--radius-md)",
        overflow: "hidden",
        border: "1px solid var(--border)",
      }}
    >
      <canvas
        ref={props.canvasRef}
        style={{
          position: "absolute",
          inset: 0,
          width: "100%",
          height: "100%",
          display: "block",
          // Default touch behaviour on purpose (NOT touch-action: none,
          // which swallowed every touch and made the page impossible to
          // scroll or zoom from a canvas that fills most of a phone
          // screen). Touches behave exactly like the rest of the page -
          // scroll any direction, pinch to zoom; the owner's non-passive
          // touchstart handler claims the gesture only when a single
          // finger lands on an order bar, which keeps drag-to-reorder.
          touchAction: "auto",
        }}
        onPointerDown={props.onPointerDown}
        onPointerMove={props.onPointerMove}
        onPointerUp={props.onPointerUp}
        onPointerCancel={props.onPointerUp}
      />
    </div>
  );
}
