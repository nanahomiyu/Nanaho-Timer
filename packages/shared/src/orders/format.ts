import { BATTLE_DURATION_MS } from "./types";

/** Non-negative milliseconds as `M:SS`. */
export function formatSecondsClock(ms: number): string {
  const total = Math.floor(Math.max(ms, 0) / 1000);
  return `${Math.floor(total / 60)}:${String(total % 60).padStart(2, "0")}`;
}

/** The battle clock (remaining, `M:SS`) at a battle-elapsed instant. */
export function battleClockAt(elapsedMs: number): string {
  return formatSecondsClock(BATTLE_DURATION_MS - elapsedMs);
}

export function shortName(name: string, limit = 8): string {
  return name.length <= limit ? name : name.slice(0, limit - 1) + "…";
}

export function wikiUrl(orderId: number): string {
  return `https://allbdb.com/order_${orderId}/`;
}
