/**
 * The one clock of a practice round: monotonic ms since its T0 without the
 * time it stood still (the HOME box, the landscape message). Everything of a
 * round reads it, input stamps too, and everything that wakes up for the
 * round does so through `loop`, so a pause needs no check anywhere else.
 */
export interface Loop {
  /** A step now, also while the round stands still (it draws, and no further
   * one follows until the round goes on). */
  wake(): void;
  stop(): void;
}

export class RoundClock {
  private stoppedAt: number | null = null;
  private left = 0;
  private readonly pauses: { from: number; to: number }[] = [];
  private readonly loops = new Set<{ rest(): void; wake(): void }>();

  /** `startMonoMs`: `performance.now()` at the round's T0. */
  constructor(private readonly startMonoMs: number) {}

  get still(): boolean {
    return this.stoppedAt !== null;
  }

  /** The round's time now, fractional. */
  now(): number {
    const mono = this.stoppedAt ?? performance.now();
    return mono - this.startMonoMs - this.left;
  }

  /** The round's time at an input's own monotonic stamp; null for one made
   * while the round stood still, whenever it is delivered. */
  at(stamp: number): number | null {
    if (this.stoppedAt !== null && stamp > this.stoppedAt) return null;
    let left = 0;
    for (const { from, to } of this.pauses) {
      if (stamp <= from) break;
      if (stamp < to) return null;
      left += to - from;
    }
    return stamp - this.startMonoMs - left;
  }

  pause(): void {
    if (this.stoppedAt !== null) return;
    this.stoppedAt = performance.now();
    for (const loop of this.loops) loop.rest();
  }

  resume(): void {
    if (this.stoppedAt === null) return;
    const pause = { from: this.stoppedAt, to: performance.now() };
    this.pauses.push(pause);
    this.left += pause.to - pause.from;
    this.stoppedAt = null;
    for (const loop of [...this.loops]) loop.wake();
  }

  /** `step` returns the ms to its next call: 0 for the next frame, null for
   * none before `wake`. The first call is a `wake` or the end of a pause. */
  loop(step: () => number | null): Loop {
    let timer = 0;
    let frame = 0;
    const rest = () => {
      window.clearTimeout(timer);
      cancelAnimationFrame(frame);
      timer = frame = 0;
    };
    const wake = () => {
      rest();
      const wait = step();
      // The step itself may have stopped the loop or the round.
      if (wait === null || this.still || !this.loops.has(handle)) return;
      if (wait > 0) timer = window.setTimeout(wake, wait);
      else frame = requestAnimationFrame(wake);
    };
    const handle = { rest, wake };
    this.loops.add(handle);
    return {
      wake,
      stop: () => {
        rest();
        this.loops.delete(handle);
      },
    };
  }
}
