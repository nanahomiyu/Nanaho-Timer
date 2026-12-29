/** A recorded match, replayed read-only through the tracker's own rules. */
import { indexById, parseCatalog, type OrderDef } from "./catalog";
import { resolveOrders, type ActiveOrder, type ResolvedOrder } from "./resolve";
import type { Side } from "./types";

export interface RecordedClick {
  side: string;
  orderId: number;
  atMs: number;
}

export interface Replay {
  catalog: OrderDef[];
  byId: Map<number, OrderDef>;
  /** The clicks in time order; `seq` is the index. */
  clicks: ActiveOrder[];
  /** `prefixes[k]`: the timeline once the first k clicks are logged. */
  prefixes: ResolvedOrder[][];
}

function isSide(v: string): v is Side {
  return v === "us" || v === "enemy";
}

export function replayMatch(
  catalogRows: unknown,
  match: readonly RecordedClick[],
): Replay {
  const catalog = parseCatalog(catalogRows);
  const byId = indexById(catalog);
  const clicks = [...match]
    .sort((a, b) => a.atMs - b.atMs)
    .map(({ side, orderId, atMs }, seq): ActiveOrder => {
      if (!isSide(side))
        throw new Error(`recorded match: unknown side ${side}`);
      if (!byId.has(orderId))
        throw new Error(
          `recorded match: order ${orderId} is not in the catalogue`,
        );
      return { orderId, side, activatedElapsedMs: atMs, seq };
    });
  const prefixes = Array.from({ length: clicks.length + 1 }, (_, k) =>
    resolveOrders(clicks.slice(0, k), byId),
  );
  return { catalog, byId, clicks, prefixes };
}

/** How many clicks are logged at an elapsed time (one exactly there is). */
export function loggedCount(clicks: readonly ActiveOrder[], elapsedMs: number) {
  const next = clicks.findIndex((c) => c.activatedElapsedMs > elapsedMs);
  return next === -1 ? clicks.length : next;
}
