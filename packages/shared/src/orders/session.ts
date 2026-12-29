/** The tracker's session: the log of the match on screen, and its life. */
import { HISTORY_LIMIT, OrderLog } from "./log";
import { matchElapsedMs, observeMatch, startNewMatch } from "./match";
import { keepMatch, readKeptMatch } from "./snapshot";
import type {
  OrderDefDto,
  OrderMatch,
  OrderPrefs,
  OrderStamp,
  OrderTrackerState,
  Side,
} from "./types";

export type OrderAction =
  | { type: "activate" | "remove"; side: Side; orderId: number }
  | { type: "move"; side: Side; orderId: number; elapsedMs: number }
  | { type: "nudge"; side: Side; orderId: number; deltaMs: number }
  | { type: "undo" | "redo" | "clear" };

export class OrdersSession {
  private readonly log: OrderLog;
  private match: OrderMatch;

  constructor(
    catalogJson: unknown,
    initialPrefs: unknown,
    stamp: OrderStamp,
    onPrefsChanged: (prefs: OrderPrefs) => void,
    keptMatch: unknown = null,
  ) {
    this.log = new OrderLog(catalogJson, initialPrefs, onPrefsChanged);
    const { log } = this;
    const kept = readKeptMatch(
      keptMatch,
      stamp,
      (id) => log.knows(id),
      HISTORY_LIMIT,
    );
    if (kept) log.adoptLog(kept.log);
    this.match = observeMatch(kept?.match ?? null, stamp, log.touched);
  }

  get epoch(): number {
    return this.match.epoch;
  }

  /** The match for the host to keep, or null while there is nothing to come
   * back to: nothing logged, or its battle over. */
  keep(): string | null {
    const { match, log } = this;
    if (match.phase === "ended" || !log.touched) return null;
    return keepMatch({ match, log: log.kept() });
  }

  catalogPayload(): OrderDefDto[] {
    return this.log.catalogPayload();
  }

  /** Take one authoritative reading; true when the match changed. */
  observe(stamp: OrderStamp): boolean {
    const before = this.match;
    this.adopt(observeMatch(before, stamp, this.log.touched));
    return JSON.stringify(before) !== JSON.stringify(this.match);
  }

  newMatch(stamp: OrderStamp): boolean {
    const next = startNewMatch(this.match, stamp);
    if (next) this.adopt(next);
    return next !== null;
  }

  /** Apply one action to the live match. The stamp is read first, so an
   * action at or past the end finds the match ended and changes nothing.
   * While the match waits for the time only what takes its time from the clock
   * is refused: every other action works on times already in the battle. */
  apply(action: OrderAction, stamp: OrderStamp, epoch: number): boolean {
    this.observe(stamp);
    if (epoch !== this.match.epoch || this.match.phase === "ended")
      return false;
    switch (action.type) {
      case "activate":
        if (this.match.waiting) return false;
        return this.log.activate(
          action.side,
          action.orderId,
          matchElapsedMs(this.match, stamp.rawUtcMs),
        );
      case "remove":
        return this.log.remove(action.side, action.orderId);
      case "move":
        return this.log.move(action.side, action.orderId, action.elapsedMs);
      case "nudge":
        return this.log.nudge(action.side, action.orderId, action.deltaMs);
      case "undo":
        return this.log.undo();
      case "redo":
        return this.log.redo();
      case "clear":
        return this.log.clearAll();
    }
  }

  setLayout(layout: unknown): boolean {
    return this.log.setLayout(layout);
  }

  setDeck(side: Side, orderId: number, add: boolean): void {
    this.log.setDeck(side, orderId, add);
  }

  /** Prefs another writer stored: the match and its history stay. */
  adoptPrefs(prefs: OrderPrefs): void {
    this.log.adoptPrefs(prefs);
  }

  prefsPayload(): OrderPrefs {
    return this.log.prefsPayload();
  }

  statePayload(): OrderTrackerState {
    const state = this.log.statePayload();
    const live = this.match.phase === "live";
    return {
      ...state,
      canUndo: live && state.canUndo,
      canRedo: live && state.canRedo,
      match: { ...this.match },
    };
  }

  private adopt(match: OrderMatch): void {
    if (match.epoch !== this.match.epoch) this.log.reset();
    this.match = match;
  }
}
