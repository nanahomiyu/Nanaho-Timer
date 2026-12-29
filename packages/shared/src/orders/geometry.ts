/** Timeline geometry in CSS pixels: drawing and pointer handling share it. */
import { activationRemainingMs } from "./status";
import { BATTLE_DURATION_MS, type ResolvedOrderDto, type Side } from "./types";

const ICON_GAP = 4;

/** Only the drawn surface's dimensions matter for layout. */
export interface TimelineBox {
  clientWidth: number;
  clientHeight: number;
}

// One CSS pixel can be several seconds on a compact timeline. A press
// selects immediately, but cannot reposition an order inside this radius.
export const DRAG_THRESHOLD_PX = 4;

export interface TimelineHit {
  side: Side;
  orderId: number;
  grabY: number;
  prepStartMs: number;
  iconGrabPx: number | null;
}

export interface TimelineLayout {
  plotTop: number;
  plotBot: number;
  span: number;
  cx: number;
  rulerW: number;
  cols: Record<Side, [number, number]>;
  y: (elapsed: number) => number;
}

/** Below this canvas width (phones) the ruler, bars and icons shrink so
 * the label column keeps room for a readable order name. */
const COMPACT_WIDTH = 520;

export function computeLayout(w: number, h: number): TimelineLayout {
  const top = 30;
  const bottom = 14;
  const rulerW = w < COMPACT_WIDTH ? 46 : 58;
  const cx = w / 2;
  const rx0 = cx - rulerW / 2;
  const rx1 = cx + rulerW / 2;
  const cols: Record<Side, [number, number]> = {
    us: [8, rx0 - 6],
    enemy: [rx1 + 6, w - 8],
  };
  const plotTop = top;
  const plotBot = h - bottom;
  const span = plotBot - plotTop;
  return {
    plotTop,
    plotBot,
    span,
    cx,
    rulerW,
    cols,
    y: (elapsed: number) =>
      plotTop +
      (Math.min(Math.max(elapsed, 0), BATTLE_DURATION_MS) /
        BATTLE_DURATION_MS) *
        span,
  };
}

export interface BarGeometry {
  bx0: number;
  bx1: number;
  ix: number; // icon column left edge
  icon: number; // icon edge length
  tx: number; // text anchor
  /** The far edge of the label column (text must stay on the near side). */
  textLimit: number;
  alignRight: boolean;
}

export function barGeometry(col: [number, number], side: Side): BarGeometry {
  const [x0, x1] = col;
  const colW = x1 - x0;
  const compact = colW < 200;
  const icon = compact ? 24 : 30;
  const barW = compact ? Math.min(22, colW * 0.18) : Math.min(44, colW * 0.26);
  if (side === "us") {
    const bx1 = x1;
    const bx0 = x1 - barW;
    const ix = bx0 - ICON_GAP - icon;
    return {
      bx0,
      bx1,
      ix,
      icon,
      tx: ix - 6,
      textLimit: x0 + 2,
      alignRight: true,
    };
  }
  const bx0 = x0;
  const bx1 = x0 + barW;
  const ix = bx1 + ICON_GAP;
  return {
    bx0,
    bx1,
    ix,
    icon,
    tx: ix + icon + 6,
    textLimit: x1 - 2,
    alignRight: false,
  };
}

/** An order's label is a block (icon, name, status, activation stamp) at its
 * bar, or one line (time and name) that a leader ties to its marker. */
export const BLOCK_H = 30; // the icon dominates the block height
/** Fallback y (from block top) for the activation stamp when the prep→
 * effect boundary is higher than the text rows: directly under the name
 * (13) + status (12) rows, a compact third line beside the 30px icon. */
export const STAMP_ROW_Y = 26;
export const STAMP_H = 11;
export const LINE_H = 13;
/** Labels may use this much of the margin under the plot. */
const LABEL_MARGIN = 10;
/** How far a block may stand from its bar and still be read as its own: one
 * neighbour's height. */
const REACH = 45;
/** The part of a line, from its text edge, that grabs the order: its time. */
const LINE_GRAB = 34;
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
 * It stays opportunistic. `placeLabels` never reserves a row for it, and it
 * is drawn only where it fits above `nextBlockTop` (the next same-side block,
 * or the plot bottom). An order's own name / status / activation rows outrank
 * the previous order's end stamp, so the stamp yields rather than displacing
 * them - reserving space for it would push the bottom order's own activation
 * stamp off its boundary.
 */
export function endStampY(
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

export interface LabelPlace {
  /** Top of the label. */
  y: number;
  line: boolean;
  /** Top of a block's activation stamp. */
  stampY: number;
}

export interface LabelPlaces {
  /** By `side:orderId`. An order without a place is counted in `more`. */
  at: Map<string, LabelPlace>;
  more: { side: Side; y: number; count: number }[];
}

/** Where a line's leader starts: the moment its time names. It fires, then it
 * ends; an ended order keeps the place where it fired. */
export function markerY(
  r: ResolvedOrderDto,
  nowElapsedMs: number,
  y: (e: number) => number,
): number {
  const active = nowElapsedMs >= r.prepEndMs && nowElapsedMs < r.effectEndMs;
  return y(active ? r.effectEndMs : Math.min(r.prepEndMs, r.effectEndMs));
}

/** The labels of both sides, none over another and all inside the canvas.
 *
 * One rule: a label stands at its bar; a crowd pushes it along (down, and back
 * up from the bottom edge); where that takes a block out of its bar's reach,
 * it becomes a line with a leader, and so do the blocks the leader would
 * cross. More lines than the side has rows: a "+N" row stands for the ended
 * ones first, then for the last ones.
 * Shared by draw and hit test. */
export function placeLabels(
  sorted: ResolvedOrderDto[],
  layout: TimelineLayout,
  nowElapsedMs: number,
): LabelPlaces {
  const out: LabelPlaces = { at: new Map(), more: [] };
  for (const side of ["us", "enemy"] as const)
    placeSide(
      sorted.filter((r) => r.side === side),
      side,
      layout,
      nowElapsedMs,
      out,
    );
  return out;
}

function placeSide(
  orders: ResolvedOrderDto[],
  side: Side,
  { y, plotTop, plotBot }: TimelineLayout,
  nowElapsedMs: number,
  out: LabelPlaces,
): void {
  const n = orders.length;
  if (!n) return;
  const lo = plotTop + 1;
  const hi = plotBot + LABEL_MARGIN;
  const key = (i: number) => `${side}:${orders[i].orderId}`;
  const line = orders.map(() => false);
  const barTop = orders.map((r) => y(r.prepStartMs) + 1);
  // The stamp's own place, on the prep→effect boundary, while it shows.
  const stamp = orders.map((r) =>
    activationRemainingMs(r) !== null && nowElapsedMs < r.prepEndMs
      ? y(r.prepEndMs) - 5
      : null,
  );
  const stampAt = (i: number, top: number) =>
    Math.max(stamp[i] ?? 0, top + STAMP_ROW_Y);
  const height = (i: number) =>
    line[i] ? LINE_H : stamp[i] === null ? BLOCK_H : STAMP_ROW_Y + STAMP_H;
  // Down to the stamp on its boundary, where there is room for it.
  const bottom = (i: number, top: number) =>
    line[i] || stamp[i] === null
      ? top + height(i)
      : Math.max(top + BLOCK_H, stampAt(i, top) + STAMP_H);
  const gap = (i: number) => (line[i - 1] && line[i] ? 1 : 2);

  const top: number[] = [];
  const settle = () => {
    for (let i = 0; i < n; i++) {
      const want = line[i]
        ? markerY(orders[i], nowElapsedMs, y) - LINE_H / 2
        : barTop[i];
      const above = i
        ? bottom(i - 1, top[i - 1]) + (line[i - 1] && line[i] ? 1 : 4)
        : lo;
      top[i] = Math.max(want, above, lo);
    }
    for (let i = n - 1, below = hi; i >= 0; i--) {
      top[i] = Math.min(top[i], below - height(i));
      below = top[i] - (i ? gap(i) : 0);
    }
    for (let i = 0, above = lo; i < n; i++) {
      top[i] = Math.max(top[i], above);
      above = top[i] + height(i) + (i + 1 < n ? gap(i + 1) : 0);
    }
  };

  // A block out of its bar's reach.
  const far = (i: number) =>
    top[i] < barTop[i] - REACH ||
    top[i] > Math.max(barTop[i], y(orders[i].effectEndMs) - BLOCK_H) + REACH;
  // A block a line's leader would run over.
  const crossed = (i: number) =>
    line.some((l, k) => {
      if (!l) return false;
      const from = markerY(orders[k], nowElapsedMs, y);
      const to = top[k] + LINE_H / 2;
      return (
        Math.min(from, to) < top[i] + BLOCK_H && Math.max(from, to) > top[i]
      );
    });
  settle();
  for (;;) {
    let next = line.findIndex((l, i) => !l && far(i));
    if (next < 0) next = line.findIndex((l, i) => !l && crossed(i));
    if (next >= 0) line[next] = true;
    else if (top[n - 1] + height(n - 1) <= hi + 0.5 || line.every(Boolean))
      break;
    else line.fill(true);
    settle();
  }

  let from = 0;
  let to = n;
  const rows = Math.floor((hi - lo + 1) / (LINE_H + 1));
  if (n > rows && line.every(Boolean)) {
    const ended = orders.filter((r) => nowElapsedMs >= r.effectEndMs).length;
    from = Math.min(ended, n - rows + 1);
    if (n - from > rows - (from ? 1 : 0)) to = from + rows - (from ? 2 : 1);
    const row = (k: number) => lo + k * (LINE_H + 1);
    if (from) out.more.push({ side, y: row(0), count: from });
    for (let i = from; i < to; i++) top[i] = row(i - from + (from ? 1 : 0));
    if (to < n)
      out.more.push({
        side,
        y: row(to - from + (from ? 1 : 0)),
        count: n - to,
      });
  }
  for (let i = from; i < to; i++) {
    const below = i + 1 < n ? top[i + 1] - gap(i + 1) : hi;
    const tucked = top[i] + STAMP_ROW_Y;
    out.at.set(key(i), {
      y: top[i],
      line: line[i],
      stampY: Math.max(tucked, Math.min(stampAt(i, top[i]), below - STAMP_H)),
    });
  }
}

/** Half a ruler chip, and the step between two of them. */
export const CHIP_R = 9;
const CHIP_STEP = 20;

/** The ruler's chips: the live clock at the now line, the others (top to
 * bottom) as near to their own times as they get without touching it, one
 * another or the canvas edge. */
export function placeChips(
  nowY: number,
  wants: number[],
  canvasH: number,
): { now: number; at: number[] } {
  const lo = CHIP_R + 1;
  const hi = canvasH - CHIP_R - 1;
  const now = Math.min(Math.max(nowY, lo), hi);
  const n = wants.length;
  // The first `above` chips stand over the live clock.
  let above = wants.filter((w) => w <= now).length;
  while (above < n && now + CHIP_STEP * (n - above) > hi) above++;
  while (above > 0 && now - CHIP_STEP * above < lo) above--;
  const at = wants.slice();
  const pack = (from: number, to: number, min: number, max: number) => {
    for (let i = from; i < to; i++)
      at[i] = Math.max(at[i], i > from ? at[i - 1] + CHIP_STEP : min);
    for (let i = to - 1; i >= from; i--)
      at[i] = Math.min(at[i], i < to - 1 ? at[i + 1] - CHIP_STEP : max);
  };
  pack(0, above, lo, now - CHIP_STEP);
  pack(above, n, now + CHIP_STEP, hi);
  return { now, at };
}

/** Hit-test a pointer position against the drawn bars + icons.
 * `nowElapsedMs` must be the same clock the draw loop uses - the block
 * stacking reserves the activation-stamp row only while the stamp is
 * visible, so the icon rects shift with it. */
export function hitTestTimeline(
  box: TimelineBox,
  resolved: ResolvedOrderDto[],
  px: number,
  py: number,
  nowElapsedMs: number,
): TimelineHit | null {
  const L = computeLayout(box.clientWidth, box.clientHeight);
  // Iterate topmost-last like the draw order so overlapping rects (rare)
  // resolve to the most recently drawn bar.
  const sorted = [...resolved].sort(
    (a, b) => a.prepStartMs - b.prepStartMs || a.seq - b.seq,
  );
  const labels = placeLabels(sorted, L, nowElapsedMs).at;
  for (let i = sorted.length - 1; i >= 0; i--) {
    const r = sorted[i];
    const g = barGeometry(L.cols[r.side], r.side);
    const yTop = L.y(r.prepStartMs);
    const yBot = Math.max(L.y(r.effectEndMs), yTop + 10);
    const label = labels.get(`${r.side}:${r.orderId}`);
    const inBar = px >= g.bx0 && px <= g.bx1;
    // A line has no icon: the end of its leader and its time take the press.
    const grab = label?.line ? g.icon + 6 + LINE_GRAB : g.icon;
    const x0 = g.alignRight ? g.ix + g.icon - grab : g.ix;
    const inIcon =
      label !== undefined &&
      px >= x0 &&
      px <= x0 + grab &&
      py >= label.y &&
      py <= label.y + (label.line ? LINE_H : g.icon);
    if ((inBar && py >= yTop - 2 && py <= yBot + 2) || inIcon) {
      return {
        side: r.side,
        orderId: r.orderId,
        grabY: py,
        prepStartMs: r.prepStartMs,
        iconGrabPx: inIcon ? py - label.y : null,
      };
    }
  }
  return null;
}

/** Keep the icon under the pointer independently of the bar. Absorb the
 * grab distance quadratically on the way down: unit slope at pickup, zero
 * remaining offset at the last plot pixel, even for a deep stack. */
export function dragAtCanvasY(
  box: TimelineBox,
  hit: TimelineHit,
  py: number,
): { rawStart: number; blockY: number } {
  const L = computeLayout(box.clientWidth, box.clientHeight);
  const dy = py - hit.grabY;
  let travel = dy;
  if (hit.iconGrabPx !== null && dy > 0) {
    const progress = Math.min(1, dy / Math.max(1, L.plotBot - hit.grabY));
    travel += Math.max(0, hit.grabY - L.y(hit.prepStartMs)) * progress ** 2;
  }
  const start =
    hit.prepStartMs + (travel * BATTLE_DURATION_MS) / Math.max(1, L.span);
  const rawStart = Math.min(
    BATTLE_DURATION_MS,
    Math.max(0, Math.round(start / 1000) * 1000),
  );
  const top = hit.iconGrabPx === null ? L.y(rawStart) + 1 : py - hit.iconGrabPx;
  // A low label can already extend into the canvas margin. Preserve that
  // much room on lift, as far as a block's rows stay on the canvas.
  const limit = L.plotBot - BLOCK_H;
  const lowest = L.plotBot + LABEL_MARGIN - STAMP_ROW_Y - STAMP_H;
  const bottom =
    hit.iconGrabPx === null
      ? limit
      : Math.max(limit, Math.min(lowest, hit.grabY - hit.iconGrabPx));
  return { rawStart, blockY: Math.min(Math.max(top, L.plotTop + 1), bottom) };
}
