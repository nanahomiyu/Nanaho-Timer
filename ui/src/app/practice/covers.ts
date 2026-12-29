/**
 * Whether practice covers the whole page. Its ground is opaque from the first
 * frame to the last, fades included, so the browser's in-page timer rests
 * under it and is live again in the very frame practice is gone.
 */
import { useSyncExternalStore } from "react";

let covered = false;
const listeners = new Set<() => void>();
const subscribe = (fn: () => void) => {
  listeners.add(fn);
  return () => void listeners.delete(fn);
};

export function coverPage(next: boolean): void {
  if (next === covered) return;
  covered = next;
  for (const fn of listeners) fn();
}
export const usePageCovered = () =>
  useSyncExternalStore(subscribe, () => covered);
