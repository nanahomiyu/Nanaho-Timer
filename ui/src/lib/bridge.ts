/**
 * Typed wrapper over the pywebview JS API plus the Python push channel.
 *
 * Python pushes events via `window.__nanaho.dispatch({event, payload})`;
 * components subscribe through `onPush`. Bridge calls resolve once the
 * injected `window.pywebview.api` methods are actually callable (see
 * `api()` for the readiness race this guards against).
 */

import type { Boundaries } from "./timer";

export type Side = "us" | "enemy";
export type ThemeKey = "light" | "dark" | "system";
export type SizeKey = "Small" | "Medium" | "Large";

export interface SettingsSnapshot {
  battle_time: string;
  overlay_size: SizeKey;
  overlay_scale: number;
  locale: string;
  theme: ThemeKey;
  advanced_mode_enabled: boolean;
  offsets_ms: number[];
  calibration_ms: number;
  overlay_fps: number;
  show_ms: boolean;
  sync_region: SyncRegion;
  order_tracker: unknown;
}

export type SyncRegion =
  | "detect"
  | "cn"
  | "hk"
  | "mo"
  | "jp"
  | "tw"
  | "my"
  | "au"
  | "us"
  | "global";

export interface SyncStatus {
  state: "UNSYNCED" | "HOLDOVER" | "GREEN" | "YELLOW" | "RED";
  uncertaintyMs: number;
  lastGoodSyncAgeMs: number;
  acceptedServers: string[];
  providerFamily: string;
  kind: "auto" | "manual" | "manual-failed";
}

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
}

export interface SidePrefs {
  deck: number[];
  recent: number[];
}

export interface OrdersState {
  resolved: ResolvedOrderDto[];
  active: [Side, number][];
  blocked: Record<Side, number[]>;
  prefs: Record<Side, SidePrefs>;
  canUndo: boolean;
  canRedo: boolean;
}

export interface Bootstrap {
  settings: SettingsSnapshot;
  sync: SyncStatus;
  boundaries: Boundaries;
  overlayActive: boolean;
  overlayPinned: boolean;
}

export interface OrdersBootstrap {
  catalog: OrderDefDto[];
  state: OrdersState;
  boundaries: Boundaries;
  settings: SettingsSnapshot;
}

interface PywebviewApi {
  ping(): Promise<number>;
  get_clock_utc_ms(): Promise<number>;
  get_bootstrap(): Promise<Bootstrap>;
  get_boundaries(): Promise<Boundaries>;
  set_battle_time(v: string): Promise<{ ok: boolean; battleTime?: string }>;
  set_locale(v: string): Promise<{ ok: boolean }>;
  set_theme(v: ThemeKey): Promise<{ ok: boolean }>;
  set_overlay_scale(
    v: number,
    commit: boolean,
  ): Promise<{ ok: boolean; scale?: number }>;
  set_sync_region(v: SyncRegion): Promise<{ ok: boolean }>;
  set_advanced_mode(v: boolean): Promise<{ ok: boolean }>;
  set_offsets(v: number[]): Promise<{ ok: boolean }>;
  set_calibration(
    v: number,
    commit: boolean,
  ): Promise<{ ok: boolean; calibrationMs?: number }>;
  set_overlay_fps(v: number): Promise<{ ok: boolean; overlayFps?: number }>;
  set_show_ms(v: boolean): Promise<{ ok: boolean; showMs?: boolean }>;
  resync(): Promise<{ ok: boolean }>;
  start_overlay(): Promise<{ ok: boolean }>;
  stop_overlay(): Promise<{ ok: boolean }>;
  open_order_tracker(): Promise<{ ok: boolean }>;
  overlay_set_pinned(v: boolean): Promise<{ ok: boolean }>;
  open_overlay_menu(): Promise<{ ok: boolean }>;
  close_overlay_menu(): Promise<{ ok: boolean }>;
  resize_overlay_menu(height: number): Promise<{ ok: boolean }>;
  exit_app(): Promise<{ ok: boolean }>;
  orders_bootstrap(): Promise<OrdersBootstrap>;
  order_activate(side: Side, id: number): Promise<{ ok: boolean }>;
  order_remove(side: Side, id: number): Promise<{ ok: boolean }>;
  order_move(
    side: Side,
    id: number,
    elapsedMs: number,
  ): Promise<{ ok: boolean }>;
  order_undo(): Promise<{ ok: boolean }>;
  order_redo(): Promise<{ ok: boolean }>;
  order_clear_all(): Promise<{ ok: boolean }>;
  order_set_deck(
    side: Side,
    id: number,
    add: boolean,
  ): Promise<{ ok: boolean }>;
  open_external(url: string): Promise<{ ok: boolean }>;
}

declare global {
  interface Window {
    pywebview?: { api: PywebviewApi };
    __nanaho?: { dispatch(message: { event: string; payload: unknown }): void };
  }
}

let readyPromise: Promise<PywebviewApi> | null = null;

// pywebview can make `window.pywebview.api` truthy (and even fire
// `pywebviewready`) a few ms before it finishes attaching the bridge
// methods to it. Resolving on mere object presence let a one-shot caller
// (e.g. the bootstrap pull) fire `api.get_bootstrap()` in that gap and
// throw "get_bootstrap is not a function" — the boundaries then never
// loaded and the overlay froze at 00:00:00. Gate readiness on a known
// method actually being callable so no caller can lose that race.
const API_READY_POLL_MS = 20;

function apiIsReady(): boolean {
  return typeof window.pywebview?.api?.get_clock_utc_ms === "function";
}

/** Resolves once pywebview's `window.pywebview.api` methods are callable. */
export function api(): Promise<PywebviewApi> {
  if (readyPromise) return readyPromise;
  readyPromise = new Promise((resolve) => {
    if (apiIsReady()) {
      resolve(window.pywebview!.api);
      return;
    }
    const poll = window.setInterval(() => {
      if (apiIsReady()) {
        window.clearInterval(poll);
        resolve(window.pywebview!.api);
      }
    }, API_READY_POLL_MS);
    // `pywebviewready` is the common case; the poll is the safety net for
    // the method-attachment gap (and for the event having already fired).
    window.addEventListener(
      "pywebviewready",
      () => {
        if (apiIsReady()) {
          window.clearInterval(poll);
          resolve(window.pywebview!.api);
        }
      },
      { once: true },
    );
  });
  return readyPromise;
}

export interface PushEvents {
  syncStatus: SyncStatus;
  settingsChanged: SettingsSnapshot;
  boundariesChanged: Boundaries;
  ordersState: OrdersState;
  overlayStateChanged: { active: boolean };
}

type Handler<E extends keyof PushEvents> = (payload: PushEvents[E]) => void;

const handlers = new Map<string, Set<(payload: unknown) => void>>();

window.__nanaho = {
  dispatch(message) {
    const set = handlers.get(message.event);
    if (!set) return;
    for (const fn of set) {
      try {
        fn(message.payload);
      } catch (err) {
        console.error(`push handler for ${message.event} failed`, err);
      }
    }
  },
};

/** Subscribe to a Python push event. Returns an unsubscribe function. */
export function onPush<E extends keyof PushEvents>(
  event: E,
  handler: Handler<E>,
): () => void {
  let set = handlers.get(event);
  if (!set) {
    set = new Set();
    handlers.set(event, set);
  }
  const fn = handler as (payload: unknown) => void;
  set.add(fn);
  return () => set!.delete(fn);
}
