/**
 * Order resolution: a pure function of the activation set, so undo is
 * re-resolving the smaller set. The game rules (docs/order-tracker.md):
 *
 * * one order per side at a time: prepare and effect both hold the slot, and
 *   an order logged while it is busy waits for it (`startDelayed`)
 * * 準備時間短縮 sets the next same-side order's prepare to 5 s
 * * 効果時間短縮 sets the effect of the next enemy order with a timed effect
 *   to 60 s, once the modifier has fired
 * * the `ends_at_two_min` family ends at elapsed 780 000 ms, even mid-prepare
 *   (`effectEnd < prepEnd`), so a phase check asks for ended before casting
 * * an effect type is usable once per match per side, whenever it ended
 */
import type { OrderDef } from "./catalog";
import {
  BATTLE_DURATION_MS,
  TWO_MIN_ELAPSED_CUTOFF_MS,
  opponent,
  type ResolvedOrderDto,
  type Side,
} from "./types";

export const PREP_OVERRIDE_MS = 5_000;
export const ENEMY_EFFECT_OVERRIDE_MS = 60_000;

/** Explicit exclusions that the catalogue's effect types cannot express.
 * 等価契約 (3080, 全属性効果増加) ⇄ 陰陽二律 (3038, [光闇]属性効果増加). */
const ONCE_PER_MATCH_EXCLUSIVE_GROUPS: ReadonlyArray<ReadonlySet<number>> = [
  new Set([3080, 3038]),
];

export interface ActiveOrder {
  orderId: number;
  side: Side;
  activatedElapsedMs: number;
  seq: number;
}

/** A resolved activation: the `ResolvedOrderDto` fields plus the def
 * reference `blockedOrderIds` needs. */
export interface ResolvedOrder extends ResolvedOrderDto {
  order: OrderDef;
}

/** What an order's window depends on besides its start. */
export interface OrderTiming {
  prepMs: number;
  /** 0 for an order that is over when it fires. */
  effectMs: number;
  endsAtTwoMin: boolean;
}

/** The window of an order that starts at `prepStartMs`: how much of it the
 * battle's end and the 2:00 rule leave depends on where it starts. */
export function orderWindow(
  prepStartMs: number,
  { prepMs, effectMs, endsAtTwoMin }: OrderTiming,
) {
  const prepEndMs = Math.min(prepStartMs + prepMs, BATTLE_DURATION_MS);
  const effectEndMs = Math.min(prepEndMs + effectMs, BATTLE_DURATION_MS);
  const twoMinCapped = endsAtTwoMin && effectEndMs > TWO_MIN_ELAPSED_CUTOFF_MS;
  return {
    prepStartMs,
    prepEndMs,
    // Self-ends at the cutoff - even mid-prepare (effectEnd < prepEnd).
    effectEndMs: twoMinCapped
      ? Math.max(TWO_MIN_ELAPSED_CUTOFF_MS, prepStartMs)
      : effectEndMs,
    twoMinCapped,
  };
}

/** The timing of an order, with the modifiers that landed on it. */
export function orderTiming(
  order: Pick<
    OrderDef,
    "prepareS" | "effectS" | "isModifier" | "isPersistent" | "endsAtTwoMin"
  >,
  reduced: Pick<ResolvedOrderDto, "prepReduced" | "effectReduced">,
): OrderTiming {
  const instant = order.isModifier || order.isPersistent;
  const effectMs = reduced.effectReduced
    ? ENEMY_EFFECT_OVERRIDE_MS
    : order.effectS * 1000;
  return {
    prepMs: reduced.prepReduced ? PREP_OVERRIDE_MS : order.prepareS * 1000,
    effectMs: instant ? 0 : effectMs,
    endsAtTwoMin: order.endsAtTwoMin,
  };
}

/** Each side casts its orders in (activatedElapsedMs, seq) order. The sides
 * are walked together in the order the casts really start, after any wait for
 * the slot: a one-shot modifier must have fired (or not) by the time the
 * order it could land on is resolved. The returned list preserves the
 * caller's ordering (unknown ids skipped). */
export function resolveOrders(
  activeOrders: ActiveOrder[],
  byId: ReadonlyMap<number, OrderDef>,
): ResolvedOrder[] {
  const queued = [...activeOrders].sort(
    (a, b) => a.activatedElapsedMs - b.activatedElapsedMs || a.seq - b.seq,
  );
  // The modifiers waiting for a side's next order.
  const pendingPrep: Record<Side, ResolvedOrder | null> = {
    us: null,
    enemy: null,
  };
  const pendingEffect: Record<Side, ResolvedOrder | null> = {
    us: null,
    enemy: null,
  };
  const busyUntil: Record<Side, number> = { us: 0, enemy: 0 };
  const bySeq = new Map<number, ResolvedOrder>();

  const startOf = (a: ActiveOrder) =>
    Math.min(
      Math.max(a.activatedElapsedMs, busyUntil[a.side]),
      BATTLE_DURATION_MS,
    );

  while (queued.length > 0) {
    // The next cast of either side. `queued` is in request order, so the
    // first of two equal starts is also the earlier request.
    let at = 0;
    const rival = queued.findIndex((a) => a.side !== queued[0].side);
    if (rival > 0 && startOf(queued[rival]) < startOf(queued[0])) at = rival;
    const [a] = queued.splice(at, 1);
    const order = byId.get(a.orderId);
    if (!order) continue; // stale id from a catalogue change - skip, never throw
    const prepStart = startOf(a);
    let prepReduced = false;
    let effectReduced = false;
    const tookModifiers: number[] = [];

    const prepModifier = pendingPrep[a.side];
    if (prepModifier) {
      pendingPrep[a.side] = null;
      tookModifiers.push(prepModifier.seq);
      prepReduced = order.prepareS * 1000 > PREP_OVERRIDE_MS;
    }

    // 効果時間短縮 lands once its modifier has fired (an order cast before
    // keeps its effect) and only on orders WITH a timed effect window; a
    // 0-effect order passes through and the override stays armed.
    const effectModifier = pendingEffect[a.side];
    if (
      effectModifier &&
      prepStart >= effectModifier.prepEndMs &&
      order.effectS > 0
    ) {
      pendingEffect[a.side] = null;
      tookModifiers.push(effectModifier.seq);
      effectReduced = order.effectS * 1000 > ENEMY_EFFECT_OVERRIDE_MS;
    }

    const window = orderWindow(
      prepStart,
      orderTiming(order, { prepReduced, effectReduced }),
    );
    busyUntil[a.side] = Math.max(busyUntil[a.side], window.effectEndMs);

    const resolved: ResolvedOrder = {
      orderId: order.id,
      side: a.side,
      seq: a.seq,
      activatedElapsedMs: a.activatedElapsedMs,
      ...window,
      isPersistent: order.isPersistent,
      isModifier: order.isModifier,
      prepReduced,
      effectReduced,
      startDelayed: prepStart > a.activatedElapsedMs,
      ...(tookModifiers.length > 0 && { tookModifiers }),
      order,
    };
    bySeq.set(a.seq, resolved);

    if (order.shortensPrep) pendingPrep[a.side] = resolved;
    if (order.shortensEnemyEffect) pendingEffect[opponent(a.side)] = resolved;
  }

  const out: ResolvedOrder[] = [];
  for (const a of activeOrders) {
    const r = bySeq.get(a.seq);
    if (r) out.push(r);
  }
  return out;
}

function setsEqual(a: ReadonlySet<string>, b: ReadonlySet<string>): boolean {
  if (a.size !== b.size) return false;
  for (const x of a) if (!b.has(x)) return false;
  return true;
}

function setsIntersect(
  a: ReadonlySet<string>,
  b: ReadonlySet<string>,
): boolean {
  for (const x of a) if (b.has(x)) return true;
  return false;
}

/** Whether a side can use only one of two orders per match. Never true for an order and
 * itself; a `[火水]`/全属性 bracket has empty `conflictAttrs` and a
 * distinct effect type, so it never blocks a single of a shared attribute. */
export function ordersMutuallyExclusive(a: OrderDef, b: OrderDef): boolean {
  if (a.id === b.id) return false;
  if (a.effectType && a.effectType === b.effectType) return true;
  if (a.boostsAttrs.size > 0 && setsEqual(a.boostsAttrs, b.boostsAttrs))
    return true;
  if (setsIntersect(a.conflictAttrs, b.conflictAttrs)) return true;
  return ONCE_PER_MATCH_EXCLUSIVE_GROUPS.some(
    (group) => group.has(a.id) && group.has(b.id),
  );
}

/** The orders a side can no longer use: once-per-match, per side, NOT
 * time-windowed - "used" is any same-side activation regardless of phase. */
export function blockedOrderIds(
  resolved: ResolvedOrder[],
  side: Side,
  catalog: OrderDef[],
): Set<number> {
  const used = resolved.filter((r) => r.side === side).map((r) => r.order);
  const out = new Set<number>();
  if (used.length === 0) return out;
  for (const o of catalog) {
    if (used.some((u) => ordersMutuallyExclusive(o, u))) out.add(o.id);
  }
  return out;
}
