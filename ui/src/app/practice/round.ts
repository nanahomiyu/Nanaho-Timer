import { AID, CFG } from "../../lib/customization";
import {
  EV,
  EVENT,
  practiceCore,
  RECO_LEN,
  ST,
} from "../../lib/practice/practiceCore";
import type { RoundClock } from "./roundClock";
import type { Preferences, RecordRow } from "./store";

export interface Result {
  row: RecordRow;
  histogram: Float64Array;
  advice: Float64Array[];
}

export interface Config {
  seed: number;
  prefs: Preferences;
  rhythm: Int32Array;
  calibration: number;
  /** Raw disciplined UTC at the round's T0, including its fractional ms.
   * Used only to anchor the display's virtual battle to real wall time. */
  start: number;
  /** The round's calls, taps, wakes, pictures and displayed digits all tick
   * from this monotonic clock, so a mid-round NTP step cannot move them and
   * a pause stops them all. */
  clock: RoundClock;
}

/** Elapsed ms of the round, snapped down. */
export function elapsed(config: Config) {
  return Math.floor(config.clock.now());
}

/** The round's own calibrated display clock (ms, fractional), pinned to
 * monotonic time from T0. Keeps digits, the frame grid, manual calibration
 * and rhythm cues immune to mid-round NTP steps or slews. */
export function roundDisplayNow(config: Config) {
  return config.start + config.clock.now() + config.calibration;
}

/** Practice has a rolling battle start. Resolve it at the digit grid's render
 * instant (and independently, at the cue planner's display instant). */
export function battleStart(start: number, r0: number) {
  const origin = Math.floor(start);
  return (renderMs: number) =>
    origin + practiceCore.practiceBattleStartElapsed(r0, renderMs - origin);
}

/** Only the core advances the hand, deadlines and report.
 * A late wake catches up at the scheduled instants so it never backdates
 * a pending input to the time at which the browser delivered it. */
export class Round {
  private readonly session;
  readonly r0: number;
  nextWake = 0;
  finished = false;

  constructor(
    readonly config: Config,
    private readonly emit: (
      event: Float64Array,
      at: number,
      inputSlot?: number,
    ) => void,
  ) {
    const { seed, prefs, rhythm } = config;
    this.session = new practiceCore.PracticeSession(
      seed,
      prefs.minutes,
      prefs.cooldown,
      rhythm[CFG.window_start_cs],
      rhythm[CFG.window_end_cs],
    );
    this.r0 = this.state()[ST.r0];
  }

  state() {
    return this.session.state();
  }
  report() {
    return this.session.report();
  }
  free() {
    this.session.free();
  }

  private drain(at: number) {
    for (;;) {
      const event = this.session.poll(at);
      switch (event[EV.kind]) {
        case EVENT.idle:
          this.nextWake = event[EV.wake];
          return;
        case EVENT.finished:
          this.finished = true;
          this.nextWake = Infinity;
          this.emit(event, at);
          return;
        default:
          this.emit(event, at);
      }
    }
  }

  pump(now: number) {
    while (this.nextWake <= now && !this.finished) this.drain(this.nextWake);
  }

  tap(slot: number, at: number) {
    if (this.finished) return;
    let event = this.session.tap(slot, at);
    while (event[EV.kind] === EVENT.behind) {
      this.drain(at);
      if (this.finished) return;
      event = this.session.tap(slot, at);
    }
    // Locked carries no EV.slot. Keep the original button for its feedback.
    this.emit(event, at, slot);
    // Poll after every started tap (strays update unlock and can finish the round immediately).
    if (event[EV.kind] !== EVENT.notStarted) this.drain(at);
  }

  result(): Result {
    const { prefs, rhythm, calibration } = this.config;
    const report = this.report();
    const flat = practiceCore.practiceRecommend(
      report,
      calibration,
      (rhythm[CFG.aids] & AID.HIGHWAY) !== 0,
      rhythm[CFG.highway_approach_ms],
      prefs.effects,
    );
    const advice = [];
    for (let i = 0; i < flat.length; i += RECO_LEN)
      advice.push(flat.subarray(i, i + RECO_LEN));
    return {
      row: {
        at: Date.now(),
        min: prefs.minutes,
        fx: prefs.effects,
        cd: prefs.cooldown,
        ws: rhythm[CFG.window_start_cs],
        we: rhythm[CFG.window_end_cs],
        cal: calibration,
        r: Array.from(report),
      },
      histogram: this.session.histogram(),
      advice,
    };
  }
}
