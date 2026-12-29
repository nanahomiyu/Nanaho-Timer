/**
 * A notice reserves its height in pixels at the page's top edge.
 * Whatever begins at the top (the page itself, the tracker's small clock, the
 * floating timer's default place) begins under it: styles read `--top-edge`,
 * code `topEdge` / `useTopEdge`. Zero in every host without such a notice.
 */
import { useSyncExternalStore } from "react";

let edge = 0;
const listeners = new Set<() => void>();

export function setTopEdge(px: number): void {
  if (px === edge) return;
  edge = px;
  const { style } = document.documentElement;
  // Before the listeners: they measure the page as it now is.
  if (px) style.setProperty("--top-edge", `${px}px`);
  else style.removeProperty("--top-edge");
  for (const listener of listeners) listener();
}

export const topEdge = (): number => edge;

export const onTopEdge = (listener: () => void): (() => void) => {
  listeners.add(listener);
  return () => void listeners.delete(listener);
};

export const useTopEdge = (): number =>
  useSyncExternalStore(onTopEdge, topEdge);
