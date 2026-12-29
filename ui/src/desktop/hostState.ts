/** What only the desktop host reports about itself: null under any other host,
 * where the controls that need it are not drawn. */
import { useSyncExternalStore } from "react";

export interface HostState {
  overlayLocked: boolean;
  overlayLockAvailable: boolean;
  /** Whether the host can put the overlay somewhere. */
  overlayPlaceAvailable: boolean;
  /** This session's settings are not being written. */
  settingsUnsaved: boolean;
}

let state: HostState | null = null;
const listeners = new Set<() => void>();

export function setHostState(next: HostState | null): void {
  state = next;
  for (const listener of listeners) listener();
}

export function patchHostState(change: Partial<HostState>): void {
  if (!state) return;
  const next = { ...state, ...change };
  if (
    next.overlayLocked !== state.overlayLocked ||
    next.overlayLockAvailable !== state.overlayLockAvailable ||
    next.overlayPlaceAvailable !== state.overlayPlaceAvailable ||
    next.settingsUnsaved !== state.settingsUnsaved
  )
    setHostState(next);
}

export function useHostState(): HostState | null {
  return useSyncExternalStore(
    (listener) => {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
    () => state,
  );
}
