/**
 * The size under the slider's thumb. The setting itself follows a drag late:
 * its previews are throttled and come back from the host. The preview stage
 * reads this instead, so it moves in the same frame as the thumb.
 */
import { useSyncExternalStore } from "react";

let draft: number | null = null;
const listeners = new Set<() => void>();

/** A slider's unsaved percentage; null once the setting has caught up. */
export function setShownScale(next: number | null): void {
  if (next === draft) return;
  draft = next;
  for (const fn of listeners) fn();
}

const subscribe = (fn: () => void) => {
  listeners.add(fn);
  return () => {
    listeners.delete(fn);
  };
};

export function useShownScale(setting: number): number {
  return useSyncExternalStore(subscribe, () => draft) ?? setting;
}
