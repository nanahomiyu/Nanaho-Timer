/** What an activation set shows: the one path from logged orders to a view. */
import type { OrderDef } from "./catalog";
import {
  blockedOrderIds,
  resolveOrders,
  type ActiveOrder,
  type ResolvedOrder,
} from "./resolve";
import { SIDES, type OrdersState, type Side } from "./types";

export function sortedBlocked(
  resolved: ResolvedOrder[],
  side: Side,
  catalog: OrderDef[],
): number[] {
  return [...blockedOrderIds(resolved, side, catalog)].sort((a, b) => a - b);
}

/** The order row reference stays behind: a state is plain data. */
function resolvedDto(r: ResolvedOrder) {
  const { order: _order, ...dto } = r;
  return dto;
}

export function projectOrders(
  active: ActiveOrder[],
  catalog: OrderDef[],
  byId: ReadonlyMap<number, OrderDef>,
): Pick<OrdersState, "resolved" | "active" | "blocked"> {
  const resolved = resolveOrders(active, byId);
  const blocked = Object.fromEntries(
    SIDES.map((side) => [side, sortedBlocked(resolved, side, catalog)]),
  ) as Record<Side, number[]>;
  return {
    resolved: resolved.map(resolvedDto),
    active: active.map((a) => [a.side, a.orderId]),
    blocked,
  };
}
