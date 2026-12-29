/** Reading resolved orders at a battle instant. */
import {
  BATTLE_DURATION_MS,
  type OrderDefDto,
  type ResolvedOrderDto,
  type Side,
} from "./types";

export type OrderPhase = "casting" | "active" | "ended";

/** ENDED must be checked before
 * CASTING (the 2:00 cap can land mid-prepare: effectEnd < prepEnd). */
export function phaseAt(r: ResolvedOrderDto, nowElapsedMs: number): OrderPhase {
  if (nowElapsedMs >= r.effectEndMs) return "ended";
  if (nowElapsedMs < r.prepEndMs) return "casting";
  return "active";
}

export function remainingInPhaseMs(
  r: ResolvedOrderDto,
  nowElapsedMs: number,
): number {
  const phase = phaseAt(r, nowElapsedMs);
  if (phase === "casting") {
    return Math.max(Math.min(r.prepEndMs, r.effectEndMs) - nowElapsedMs, 0);
  }
  if (phase === "active") return Math.max(r.effectEndMs - nowElapsedMs, 0);
  return 0;
}

export function effectRemainingMs(
  r: ResolvedOrderDto,
  nowElapsedMs: number,
): number {
  return Math.max(r.effectEndMs - nowElapsedMs, 0);
}

/** Battle-clock remaining ms at the moment an order actually fires
 * (prep end), or null when it never does: no prepare window, or the
 * 2:00 cap landing mid-prepare (effectEnd < prepEnd - the order ends
 * without firing). Single home for the guard so every surface that
 * shows the activation reading (bar stamp, ruler chips, status cards)
 * agrees on the edge cases. */
export function activationRemainingMs(w: {
  prepStartMs: number;
  prepEndMs: number;
  effectEndMs: number;
}): number | null {
  if (w.prepEndMs <= w.prepStartMs) return null;
  if (w.prepEndMs > w.effectEndMs) return null;
  return BATTLE_DURATION_MS - w.prepEndMs;
}

/** The order holding a side's slot, and the next one queued for it. */
export function sideStatus(
  resolved: readonly ResolvedOrderDto[],
  side: Side,
  nowElapsedMs: number,
): { current: ResolvedOrderDto | null; upcoming: ResolvedOrderDto | null } {
  let current: ResolvedOrderDto | null = null;
  let upcoming: ResolvedOrderDto | null = null;
  const sorted = [...resolved].sort(
    (a, b) => a.prepStartMs - b.prepStartMs || a.seq - b.seq,
  );
  for (const r of sorted) {
    if (r.side !== side) continue;
    if (r.prepStartMs <= nowElapsedMs && nowElapsedMs < r.effectEndMs) {
      current = r;
    } else if (r.prepStartMs > nowElapsedMs && upcoming === null) {
      upcoming = r;
    }
  }
  return { current, upcoming };
}

/** The pending one-shot modifiers each side benefits from at `elapsed`:
 * from the modifier's prep end until the order `resolveOrders` gave it to is
 * cast. */
export function modifierIndicators(
  resolved: readonly ResolvedOrderDto[],
  byId: ReadonlyMap<number, OrderDefDto>,
  elapsed: number,
): Record<Side, { icon: string; name: string }[]> {
  const out: Record<Side, { icon: string; name: string }[]> = {
    us: [],
    enemy: [],
  };
  const cast = [...resolved].sort(
    (a, b) => a.prepStartMs - b.prepStartMs || a.seq - b.seq,
  );
  for (const r of cast) {
    const def = byId.get(r.orderId);
    if (!def || (!def.shortensPrep && !def.shortensEnemyEffect)) continue;
    const benefitSide: Side = def.shortensPrep
      ? r.side
      : r.side === "us"
        ? "enemy"
        : "us";
    // Rows that did not come from resolveOrders do not say: theirs is the
    // first order cast after the fire that the modifier can land on
    // (効果時間短縮 needs a timed effect).
    const consumer =
      cast.find((o) => o.tookModifiers?.includes(r.seq)) ??
      cast.find(
        (o) =>
          o !== r &&
          o.side === benefitSide &&
          o.prepStartMs >= r.prepEndMs &&
          (def.shortensPrep || (byId.get(o.orderId)?.effectS ?? 0) > 0),
      );
    const visibleFrom = r.prepEndMs; // the modifier fires at prep end
    const visibleUntil = consumer
      ? consumer.prepStartMs
      : Number.POSITIVE_INFINITY;
    if (elapsed >= visibleFrom && elapsed < visibleUntil) {
      out[benefitSide].push({
        icon: def.shortensPrep ? "TacticsIconM082.png" : "TacticsIconM121.png",
        name: def.nameJa,
      });
    }
  }
  return out;
}
