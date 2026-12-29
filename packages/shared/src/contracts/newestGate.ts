/**
 * Newest-wins gate for numbered host state. The desktop host numbers what
 * it publishes when it captures it: the overlay state (`seq`, read together
 * with its window registry), the settings snapshot and the battle schedule
 * (`revision`, taken under the lock their mutations hold). Each bridge call
 * pushes from its own worker thread, so pushes, the bootstrap answer and the
 * rollover pull can arrive out of order: a Start push delivered after the
 * Stop that followed it would leave "Stop" showing with no overlay, an older
 * schedule would count toward the wrong battle. Only a newer number is
 * applied; a state without one (the browser app) always is.
 */
export interface NewestGate {
  /** Whether a state numbered `seq` should be applied. */
  accept(seq: number | undefined): boolean;
}

export function newestGate(): NewestGate {
  let newest = -Infinity;
  return {
    accept(seq) {
      if (typeof seq !== "number" || !Number.isFinite(seq)) return true;
      if (seq <= newest) return false;
      newest = seq;
      return true;
    },
  };
}
