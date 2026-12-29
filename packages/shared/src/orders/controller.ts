/**
 * The session behind a window, over whatever host the window runs in.
 *
 * Every action reads the host's clock and schedule at the gesture, then
 * applies in gesture order. Subscribers get the accepted state at once; the
 * prefs are written after it, newest first: one write at a time, or with
 * `immediateSave` each at once. The running match itself goes to the host too,
 * as text it does not read, so a page that comes back goes on with it.
 */
import { normalizePrefs, rebasePrefs, samePrefs } from "./prefs";
import { OrdersSession, type OrderAction } from "./session";
import type {
  OrderDefDto,
  OrderLayout,
  OrderPrefs,
  OrderStamp,
  OrderTrackerState,
  Side,
} from "./types";

export interface OrdersHost {
  /** The raw catalogue rows, the stored prefs, and the match last kept. */
  context(): Promise<{ catalog: unknown; prefs: unknown; match?: unknown }>;
  stamp(): Promise<OrderStamp>;
  /** `seq` comes with `immediateSave` only and grows with every call: writes
   * overlap then, and the host keeps the highest. */
  savePrefs(prefs: OrderPrefs, seq?: number): Promise<unknown>;
  /** Keep this match in place of the last one, or none, until the app ends.
   * `seq` grows with every call, and the highest wins. */
  keepMatch(match: string | null, seq: number): Promise<unknown>;
}

export interface OrdersOptions {
  /** Hand every edit over as it is made, also while the host still writes an
   * earlier one. For a host that orders them by `seq` and whose window can
   * close without giving the page another turn. */
  immediateSave?: boolean;
}

/** At the exact end the host can still answer with the battle that ended. */
const NEW_MATCH_RETRY_MS = 250;
const NEW_MATCH_TRIES = 8;

export class OrdersController {
  private readonly host: OrdersHost;
  private readonly immediateSave: boolean;
  private seq = 0;
  /** What the host keeps of the match, as far as this page knows. */
  private kept: unknown = null;
  private keptSeq = 0;
  private session: OrdersSession | null = null;
  private opening: Promise<OrdersSession> | null = null;
  private queue: Promise<unknown> = Promise.resolve();
  private refreshing: Promise<void> | null = null;
  private readonly listeners = new Set<(state: OrderTrackerState) => void>();
  /** The prefs the host holds, as far as this page knows. */
  private stored: OrderPrefs = normalizePrefs(null);
  private unsaved: OrderPrefs | null = null;
  private writing: OrderPrefs | null = null;
  /** Prefs that arrived while the session was still opening. */
  private arrived: OrderPrefs | null = null;
  private saving = false;

  constructor(host: OrdersHost, { immediateSave = false }: OrdersOptions = {}) {
    this.host = host;
    this.immediateSave = immediateSave;
  }

  /** Open the session, or return to it with its match brought up to date. */
  async open(): Promise<{ catalog: OrderDefDto[]; state: OrderTrackerState }> {
    const existing = this.session;
    const session = existing ?? (await this.start());
    if (existing) await this.refresh();
    return {
      catalog: session.catalogPayload(),
      state: session.statePayload(),
    };
  }

  subscribe(listener: (state: OrderTrackerState) => void): () => void {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }

  /** Read the clock and the schedule again (boundary change, tick, resume).
   * Calls made before a queued reading starts share it. */
  refresh(): Promise<void> {
    if (this.refreshing) return this.refreshing;
    const run: Promise<void> = this.enqueue(async (session) => {
      this.refreshing = null;
      if (session.observe(await this.host.stamp())) this.publish(session);
    }).finally(() => {
      if (this.refreshing === run) this.refreshing = null;
    });
    this.refreshing = run;
    return run;
  }

  /** Apply an action to the match the caller was looking at. */
  act(action: OrderAction, epoch: number): Promise<boolean> {
    const stamp = this.host.stamp();
    // The queue reports a failed reading; it must not also go unhandled.
    stamp.catch(() => undefined);
    return this.enqueue(async (session) => {
      const before = session.epoch;
      const reading = await stamp;
      const changed = session.observe(reading);
      const ok = session.apply(action, reading, epoch);
      if (ok || changed || before !== session.epoch) this.publish(session);
      return ok;
    });
  }

  newMatch(epoch: number): Promise<boolean> {
    return this.enqueue(async (session) => {
      for (let i = 0; i < NEW_MATCH_TRIES; i++) {
        if (i > 0) await new Promise((r) => setTimeout(r, NEW_MATCH_RETRY_MS));
        const stamp = await this.host.stamp();
        const changed = session.observe(stamp);
        // A later battle already took over: that is the new match.
        const started = session.epoch !== epoch || session.newMatch(stamp);
        if (started || changed) this.publish(session);
        if (started) return true;
      }
      return false;
    });
  }

  setLayout(layout: OrderLayout): void {
    if (this.session?.setLayout(layout)) this.publish(this.session);
  }

  setDeck(side: Side, orderId: number, add: boolean): void {
    if (!this.session) return;
    this.session.setDeck(side, orderId, add);
    this.publish(this.session);
  }

  /** Take prefs another tab or window stored, or the merged result of our
   * own commit (`committed = true`). The match, its history and the open
   * palettes' ranking stay, and nothing is written back; a local edit still
   * on its way to the host is kept on top. */
  syncExternalPrefs(prefs: unknown, committed = false): void {
    const remote = normalizePrefs(prefs);
    const { session, writing } = this;
    if (!session) {
      if (this.opening) this.arrived = remote;
      return;
    }
    const local = committed ? this.unsaved : (this.unsaved ?? writing);
    // Once our in-flight write committed, only newer edits queued after it
    // remain to be rebased; otherwise the answer to our own write already has
    // what was written.
    const base = committed
      ? (writing ?? this.stored)
      : writing && samePrefs(writing, remote)
        ? writing
        : this.stored;
    const next = local ? rebasePrefs(base, local, remote) : remote;
    this.stored = remote;
    this.writing = null;
    this.unsaved = samePrefs(next, remote) ? null : next;
    if (samePrefs(next, session.prefsPayload())) return;
    session.adoptPrefs(next);
    this.emit(session);
  }

  private start(): Promise<OrdersSession> {
    this.opening ??= Promise.all([this.host.context(), this.host.stamp()])
      .then(([{ catalog, prefs, match = null }, stamp]) => {
        this.stored = this.arrived ?? normalizePrefs(prefs);
        const session = new OrdersSession(
          catalog,
          this.stored,
          stamp,
          (p) => {
            this.unsaved = p;
          },
          match,
        );
        this.session = session;
        this.kept = match;
        this.keepMatch(session);
        return session;
      })
      .finally(() => {
        this.opening = null;
        this.arrived = null;
      });
    return this.opening;
  }

  private enqueue<T>(work: (session: OrdersSession) => Promise<T>): Promise<T> {
    const run = this.queue.then(async () =>
      work(this.session ?? (await this.start())),
    );
    this.queue = run.catch(() => undefined);
    return run;
  }

  private publish(session: OrdersSession): void {
    this.emit(session);
    // The host has the edit before anything can close the window. Refused, it
    // waits in `unsaved` for the next change, like a queued one.
    if (this.immediateSave) this.flush();
    else void this.savePrefs();
    this.keepMatch(session);
  }

  private keepMatch(session: OrdersSession): void {
    const match = session.keep();
    if (match === this.kept) return;
    this.kept = match;
    this.host.keepMatch(match, ++this.keptSeq).catch((err: unknown) => {
      console.error("the running match was not kept", err);
      // Sent again with the next change, whatever that is.
      if (this.kept === match) this.kept = undefined;
    });
  }

  private emit(session: OrdersSession): void {
    const state = session.statePayload();
    for (const listener of this.listeners) listener(state);
  }

  /** Hand over what waits without regard to a write in flight. For a page
   * that is going away, where that one may never be answered. */
  flush(): void {
    const prefs = this.unsaved;
    if (!prefs) return;
    this.unsaved = null;
    this.writing = prefs;
    void this.write(prefs);
  }

  /** Whether the host took them; if not they wait for the next change. */
  private async write(prefs: OrderPrefs): Promise<boolean> {
    try {
      await (this.immediateSave
        ? this.host.savePrefs(prefs, ++this.seq)
        : this.host.savePrefs(prefs));
      // Prefs that arrived meanwhile are newer than what was written.
      if (this.writing === prefs) this.stored = prefs;
      return true;
    } catch (err) {
      console.error("order tracker prefs were not saved", err);
      // A newer value already waiting takes their place.
      if (this.writing === prefs) this.unsaved ??= prefs;
      return false;
    } finally {
      if (this.writing === prefs) this.writing = null;
    }
  }

  private async savePrefs(): Promise<void> {
    if (this.saving) return;
    this.saving = true;
    while (this.unsaved) {
      const prefs = this.unsaved;
      this.unsaved = null;
      this.writing = prefs;
      // Refused: an edit made since is worth asking again for, the same
      // prefs are not.
      if (!(await this.write(prefs)) && this.unsaved === prefs) break;
    }
    this.saving = false;
  }
}
