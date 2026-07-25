/**
 * TS mirrors of the pure query helpers in `core/orders.py` that the
 * render loop needs per frame. Resolution itself (modifier overrides,
 * busy-slot queueing, blocked sets) stays in Python — these only
 * classify already-resolved millisecond boundaries.
 */

import type { ResolvedOrderDto, Side } from "../lib/bridge";

export const BATTLE_DURATION_MS = 900_000;
export const TWO_MIN_ELAPSED_CUTOFF_MS = 780_000;

export type OrderPhase = "casting" | "active" | "ended";

/** Mirror of `ResolvedOrder.phase_at` — ENDED must be checked before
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
 * 2:00 cap landing mid-prepare (effectEnd < prepEnd — the order ends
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

/** Mirror of `core.orders.side_status`. */
export function sideStatus(
  resolved: ResolvedOrderDto[],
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

export function shortName(name: string, limit = 8): string {
  return name.length <= limit ? name : name.slice(0, limit - 1) + "…";
}

export function wikiUrl(orderId: number): string {
  return `https://allbdb.com/order_${orderId}/`;
}

export function iconUrl(icon: string): string {
  // Resolve against the BUILD base, not the page URL, so the icons load
  // regardless of how the hosting page URL is spelled. BASE_URL is "./"
  // here, keeping the packaged app's relative layout.
  return `${import.meta.env.BASE_URL}orders/${icon}`;
}
