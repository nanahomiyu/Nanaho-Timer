/** Drag-to-reorder: the preview, the drop and the 1 s nudges share this. */
import { orderTiming, orderWindow } from "./resolve";
import {
  BATTLE_DURATION_MS,
  type OrderDefDto,
  type ResolvedOrderDto,
  type Side,
} from "./types";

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
  blockY: number;
  /** The dragged order's candidate start, for the ruler chip. */
  draggedActivatedMs: number;
  /** Per-order new windows for the live preview: the dragged order (floating
   *  at the cursor) plus any same-side neighbour the reorder repositioned. */
  moves: DragMove[];
}

/** Where a side's orders go: `starts` per input index, and the input indices
 * in casting order, which equal starts alone do not tell. */
export interface Placement {
  starts: number[];
  order: number[];
}

/** Reorder a side's
 * queue by dragging one order. `windows` is the side's `[start, length]`
 * pairs in casting order. Never overlaps (one order per side). `lengthAt`
 * gives an order's length at another start: the 2:00 rule and the end of the
 * battle clip it by position, so a clipped order grows back when it moves up.
 *
 * Two regimes: a **free drop** (no overlap) leaves the dragged order exactly
 * at `anchor` and touches nothing else; an **overlap** is a true swap - the
 * dragged order and the crossed neighbours **swap places** inside the span
 * they already occupied, keeping their gaps in the old sequence, so orders of
 * different lengths never overlap and every gap between unrelated orders is
 * preserved. Only the swapped chain moves; orders that did not cross stay
 * exactly where they were. The new order comes from a half-overlap
 * leading-edge rule: the dragged order rises above a neighbour only once its
 * top edge passes that neighbour's centre, and sinks below only once its
 * bottom edge passes it. A drag covering less than half a neighbour **docks
 * flush against** the most-overlapped neighbour instead (still below an
 * originally-above neighbour → starts at its end; still above an
 * originally-below neighbour → ends at its start; only the dragged order
 * moves), and snaps back only when no overlapped neighbour admits an
 * in-bounds, collision-free dock. A chain whose orders grew back pushes the
 * orders under it down only as far as it needs. */
export function placeOrders(
  windows: [number, number][],
  draggedIndex: number,
  anchor: number,
  lengthAt: (index: number, start: number) => number = (i) => windows[i][1],
): Placement {
  const starts = windows.map((w) => w[0]);
  const lengths = windows.map((w) => w[1]);
  const n = windows.length;
  const lenX = lengthAt(draggedIndex, anchor);
  const out = starts.slice();
  // The dragged order alone went to `start`. An order with no length goes
  // before one that starts with it, or it would wait for that one's end.
  const alone = (start: number): Placement => {
    out[draggedIndex] = start;
    const length = (i: number) =>
      i === draggedIndex ? lengthAt(i, start) : lengths[i];
    const order = windows
      .map((_, i) => i)
      .sort(
        (a, b) =>
          out[a] - out[b] ||
          Number(length(a) > 0) - Number(length(b) > 0) ||
          a - b,
      );
    return { starts: out, order };
  };

  // Free drop: nothing overlaps the dragged order at `anchor` → it stays put.
  const dragEnd = anchor + lenX;
  const overlaps = windows.some(
    ([s, l], i) => i !== draggedIndex && s < dragEnd && anchor < s + l,
  );
  if (!overlaps) return alone(anchor);

  // Reorder: rank the neighbours by the half-overlap leading-edge rule.
  const top2 = 2 * anchor; // doubled top edge of the dragged order
  const bottom2 = 2 * dragEnd; // doubled bottom edge
  const before: number[] = [];
  const after: number[] = [];
  for (let i = 0; i < n; i++) {
    if (i === draggedIndex) continue;
    const center2 = 2 * starts[i] + lengths[i]; // doubled centre of neighbour i
    if (i < draggedIndex) {
      (top2 < center2 ? after : before).push(i);
    } else {
      (bottom2 > center2 ? before : after).push(i);
    }
  }

  // Split into orders that actually changed relative position vs. the dragged
  // order (the "swapped chain") and those that stayed put. Only the chain
  // rotates; unrelated orders keep their original starts so gaps between them
  // are preserved.
  const changedBefore = before.filter((i) => i > draggedIndex); // was below → now above
  const changedAfter = after.filter((i) => i < draggedIndex); // was above → now below

  if (changedBefore.length === 0 && changedAfter.length === 0) {
    // Overlap but no neighbour crossed (less than half) → dock flush against
    // the most-overlapped neighbour on the side the ordering already
    // dictates. Only the dragged order moves; if no overlapped neighbour
    // admits an in-bounds, collision-free dock, snap back.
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
        i < draggedIndex
          ? starts[i] + lengths[i]
          : starts[i] - lengthAt(draggedIndex, 0); // clipped nowhere above i
      if (docked < 0 || docked > BATTLE_DURATION_MS) continue;
      const dockedEnd = docked + lengthAt(draggedIndex, docked);
      const collides = windows.some(
        ([s, l], j) => j !== draggedIndex && s < dockedEnd && docked < s + l,
      );
      if (!collides) return alone(docked);
    }
    return { starts: out, order: windows.map((_, i) => i) };
  }

  // The chain is the dragged order + all crossed neighbours, ordered top to
  // bottom in the new layout. They are contiguous in the old order, so the
  // chain is re-laid inside its own old span: from its first start, each
  // member in the new order, followed by the old gaps in their old sequence.
  // Handing out the old starts instead overlapped orders of different
  // lengths and shoved a bystander.
  const chain = [...changedBefore, draggedIndex, ...changedAfter];
  const old = chain.slice().sort((a, b) => a - b);
  let t = starts[old[0]];
  for (let k = 0; k < chain.length; k++) {
    out[chain[k]] = t;
    const gap =
      k + 1 < old.length
        ? starts[old[k + 1]] - (starts[old[k]] + lengths[old[k]])
        : 0;
    const end = t + lengthAt(chain[k], t);
    // A chain that grew gives up its gaps before the battle's end does.
    t = Math.min(end + gap, Math.max(end, BATTLE_DURATION_MS));
  }
  const order = [...before, draggedIndex, ...after];
  for (const i of order.slice(order.indexOf(chain[chain.length - 1]) + 1)) {
    if (starts[i] >= t) break;
    out[i] = t;
    t += lengthAt(i, t);
  }
  return { starts: out, order };
}

/** `placeOrders` for orders of fixed lengths: the new starts. */
export function layoutAnchored(
  windows: [number, number][],
  draggedIndex: number,
  anchor: number,
): number[] {
  return placeOrders(windows, draggedIndex, anchor).starts;
}

/** Compute the live drag preview for the dragged order at `rawStart`
 * (1 s-snapped). The user sees the result of
 * releasing, live, while dragging:
 *
 * * The dragged bar **floats at the raw cursor position** (clamped to
 *   `[0, BATTLE]` so its whole bar stays on-screen) - it is drawn last, on
 *   top, so you literally drag it over the order you are swapping with.
 * * The other same-side orders sit at their **reordered** slots
 *   (`placeOrders`): a free drop moves nothing else; an overlap true-swaps
 *   the neighbour into place (it eases there live). On release the
 *   log re-resolves the match and the dragged bar eases into its final slot.
 *
 * With the catalogue (`byId`) every length is the one the order has at its
 * new position, as on release; without it the bars are rigid. If a one-shot
 * modifier (準備時間短縮 / 効果時間短縮) changes which order it boosts, the
 * projected lengths can differ slightly from a full `resolveOrders`, and the
 * bar snaps to its true size on release.
 *
 * Returns null when the order isn't on this side. */
export function computeDragLayout(
  resolved: ResolvedOrderDto[],
  side: Side,
  orderId: number,
  rawStart: number,
  byId?: ReadonlyMap<number, OrderDefDto>,
): { draggedActivatedMs: number; moves: DragMove[] } | null {
  const sameSide = resolved
    .filter((r) => r.side === side)
    .sort((a, b) => a.prepStartMs - b.prepStartMs || a.seq - b.seq);
  const index = sameSide.findIndex((r) => r.orderId === orderId);
  if (index === -1) return null;
  const windows = sameSide.map(
    (r) => [r.prepStartMs, r.effectEndMs - r.prepStartMs] as [number, number],
  );
  // An order is valid anywhere prep-start ≥ 0 - clamp only to [0, BATTLE] so
  // it can be dropped near battle end (effect runs off the end) and reach the
  // bottom order. The label block stays on-screen even when the bar is short.
  const anchor = Math.min(Math.max(rawStart, 0), BATTLE_DURATION_MS);
  const windowAt = (i: number, start: number) => {
    const r = sameSide[i];
    const def = byId?.get(r.orderId);
    if (def) return orderWindow(start, orderTiming(def, r));
    const end = (ms: number) =>
      Math.min(start + ms - r.prepStartMs, BATTLE_DURATION_MS);
    return { prepEndMs: end(r.prepEndMs), effectEndMs: end(r.effectEndMs) };
  };
  const { starts: newStarts } = placeOrders(
    windows,
    index,
    anchor,
    byId && ((i, start) => windowAt(i, start).effectEndMs - start),
  );
  const moves: DragMove[] = sameSide.map((r, i) => {
    // The dragged bar floats at the raw anchor (tracks the cursor, drawn on
    // top); neighbours sit at their reordered slots. The drop puts the
    // dragged order into its real slot.
    const start = i === index ? anchor : newStarts[i];
    const { prepEndMs, effectEndMs } = windowAt(i, start);
    return {
      orderId: r.orderId,
      activatedMs: start,
      prepStartMs: start,
      prepEndMs,
      effectEndMs,
    };
  });
  return { draggedActivatedMs: anchor, moves };
}

/** Apply the in-flight drag's per-order windows for the live preview.
 * The dragged order - and any same-side neighbour the drag swapped past -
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
