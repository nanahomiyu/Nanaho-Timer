/**
 * DOM input normally shares performance.now()'s origin. Some WebKit
 * mouse events instead use a separate monotonic origin, even on a page
 * whose keys and touch events use the correct one. Sample that origin on
 * earlier pointer crossings and setup presses. The smallest delivery lag
 * gives the closest pair. A faster press can refine a known pair.
 */
export class InputClock {
  private offset = 0;

  observe(stamp: number) {
    const difference = stamp - performance.now();
    if (stamp < performance.timeOrigin && difference > this.offset)
      this.offset = difference;
  }

  monotonic(stamp: number): number | null {
    const now = performance.now();
    if (stamp <= now) return stamp;
    if (stamp >= performance.timeOrigin) {
      const local = stamp - performance.timeOrigin;
      return local <= now + 1 ? local : null;
    }
    // Never anchor an unknown clock on a judged event: before the first
    // pairing sample, score the press at delivery (a few ms late) rather than
    // lose it. Once paired, an instant in the future means this delivery was
    // faster than the best sample so far. A slower delivery still keeps its
    // original timestamp.
    if (!this.offset) return now;
    this.offset = Math.max(this.offset, stamp - now);
    return stamp - this.offset;
  }
}
