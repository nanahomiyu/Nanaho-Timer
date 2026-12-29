/**
 * Typed wrapper over the desktop host API plus its push channel.
 *
 * The host pushes events via `window.__nanaho.dispatch({event, payload})`;
 * components subscribe through `onPush`. Bridge calls resolve once the
 * injected `window.pywebview.api` methods are actually callable (see
 * `api()` for the readiness race this guards against).
 */

import type { HostApi, PushEvents } from "@nanaho/shared/contracts";

export type {
  Bootstrap,
  OrderDefDto,
  OrderLayout,
  OrdersBootstrap,
  OrdersState,
  PracticePatch,
  PracticePatchAck,
  PracticeRecords,
  PreviewField,
  PushEvents,
  ResolvedOrderDto,
  SettingsSnapshot,
  Side,
  SidePrefs,
  SizeKey,
  SyncRegion,
  SyncStatus,
  ThemeKey,
} from "@nanaho/shared/contracts";

declare global {
  interface Window {
    pywebview?: { api: HostApi };
    __nanaho?: { dispatch(message: { event: string; payload: unknown }): void };
  }
}

let readyPromise: Promise<HostApi> | null = null;

// A host can install `window.pywebview.api` before it attaches the
// methods (see desktop/tauriBridge.ts). Wait for a callable method so
// a one-shot bootstrap cannot miss the schedule and leave the overlay
// frozen at 00:00:00.
const API_READY_POLL_MS = 20;

function apiIsReady(): boolean {
  return (
    typeof window !== "undefined" &&
    typeof window.pywebview?.api?.get_clock_utc_ms === "function"
  );
}

/** Resolves once the host adapter's `window.pywebview.api` methods are callable. */
export function api(): Promise<HostApi> {
  if (readyPromise) return readyPromise;
  readyPromise = new Promise((resolve) => {
    if (apiIsReady()) {
      resolve(window.pywebview!.api);
      return;
    }
    const poll = window.setInterval(() => {
      if (typeof window === "undefined") {
        clearInterval(poll);
        return;
      }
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

/** Subscribe to a host push event. Returns an unsubscribe function. */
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
