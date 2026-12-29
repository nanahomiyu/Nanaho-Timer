/** Order-tracker wire types: what a host stores and what a window renders. */

export type Side = "us" | "enemy";
export const SIDES: readonly Side[] = ["us", "enemy"];

export function opponent(side: Side): Side {
  return side === "us" ? "enemy" : "us";
}

export const BATTLE_DURATION_MS = 900_000;
export const PREP_DURATION_MS = 180_000;
/** The `ends_at_two_min` family self-ends here (2:00 remaining). */
export const TWO_MIN_ELAPSED_CUTOFF_MS = 780_000;

export interface OrderDefDto {
  id: number;
  nameJa: string;
  icon: string;
  effectJa: string;
  prepareS: number;
  effectS: number;
  cost: number;
  rarity: string;
  category: string;
  categoryCode: string;
  isModifier: boolean;
  isPersistent: boolean;
  endsAtTwoMin: boolean;
  effectType: string;
  shortensPrep: boolean;
  shortensEnemyEffect: boolean;
}

export interface ResolvedOrderDto {
  orderId: number;
  side: Side;
  seq: number;
  activatedElapsedMs: number;
  prepStartMs: number;
  prepEndMs: number;
  effectEndMs: number;
  isPersistent: boolean;
  isModifier: boolean;
  prepReduced: boolean;
  effectReduced: boolean;
  twoMinCapped: boolean;
  startDelayed: boolean;
  /** The `seq` of each one-shot modifier this order used up, set by
   * `resolveOrders` (even when there was nothing to shorten). */
  tookModifiers?: number[];
}

export type OrderLayout = "tiles" | "list";

export interface SidePrefs {
  deck: number[];
  recent: number[];
}

export type OrderPrefs = Record<Side, SidePrefs> & { layout: OrderLayout };

/** The logged orders, resolved, with what the palettes need. */
export interface OrdersState {
  resolved: ResolvedOrderDto[];
  active: [Side, number][];
  blocked: Record<Side, number[]>;
  prefs: OrderPrefs;
  canUndo: boolean;
  canRedo: boolean;
}

/** The part of a host's battle schedule the tracker binds a match to. */
export interface MatchSchedule {
  prepStartUtcMs: number;
  battleStartUtcMs: number;
  battleEndUtcMs: number;
}

/** One authoritative reading: raw UTC (no display calibration) and the
 * schedule the host has at that instant, taken together. */
export interface OrderStamp {
  rawUtcMs: number;
  /** False while no server has confirmed the clock (a browser that just
   * loaded, or whose device clock jumped): it ends no match, and outside
   * the match's battle it times no order. A host whose clock lives outside the page leaves it out. */
  synced?: boolean;
  schedule: MatchSchedule;
}

/** The match the log belongs to. */
export interface OrderMatch {
  /** Goes up with every new match; work started under an older one is stale. */
  epoch: number;
  /** `ended` latches at 0:00: only a new match leaves it. */
  phase: "live" | "ended";
  /** The battle was seen running, so its end is worth keeping on screen. */
  seen: boolean;
  /** The clock is unconfirmed and reads outside this battle: nothing can be
   * timed by it, and it does not say that the battle is over. */
  waiting: boolean;
  schedule: MatchSchedule;
  /** The host moved on to another battle while this one still holds orders. */
  next: MatchSchedule | null;
}

export interface OrderTrackerState extends OrdersState {
  match: OrderMatch;
}
