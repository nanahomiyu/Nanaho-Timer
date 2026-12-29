/**
 * The logged orders of one match, their undo history, and the prefs.
 *
 * * `activate` always enqueues at the end of the side's queue, after any
 *   order dragged into the future
 * * `move` snaps to 1 s, `nudge` keeps the order's part of a second; both
 *   clamp to `[0, BATTLE]` and go through the shared `placeOrders`
 * * resolution is pure, so a snapshot of the activation set restores the
 *   whole timeline
 */
import { indexById, orderDefDto, parseCatalog, type OrderDef } from "./catalog";
import { placeOrders } from "./layout";
import {
  copyPrefs,
  normalizePrefs,
  ORDER_IDS_MAX,
  RECENT_LIMIT,
} from "./prefs";
import { projectOrders } from "./projection";
import type { KeptLog, LogStep } from "./snapshot";
import {
  blockedOrderIds,
  orderTiming,
  orderWindow,
  resolveOrders,
  type ActiveOrder,
  type ResolvedOrder,
} from "./resolve";
import {
  BATTLE_DURATION_MS,
  type OrderDefDto,
  type OrderPrefs,
  type OrdersState,
  type Side,
} from "./types";

export const HISTORY_LIMIT = 200;

export class OrderLog {
  readonly catalog: OrderDef[];
  private readonly byId: Map<number, OrderDef>;
  private prefs: OrderPrefs;
  private readonly onPrefsChanged: (prefs: OrderPrefs) => void;
  private active = new Map<string, ActiveOrder>();
  private seq = 0;
  private undoStack: LogStep[] = [];
  private redoStack: LogStep[] = [];

  constructor(
    catalogJson: unknown,
    initialPrefs: unknown,
    onPrefsChanged: (prefs: OrderPrefs) => void,
  ) {
    this.catalog = parseCatalog(catalogJson);
    this.byId = indexById(this.catalog);
    this.prefs = normalizePrefs(initialPrefs);
    this.onPrefsChanged = onPrefsChanged;
  }

  /** Orders logged, or a history that can bring some back. */
  get touched(): boolean {
    return (
      this.active.size > 0 ||
      this.undoStack.length > 0 ||
      this.redoStack.length > 0
    );
  }

  catalogPayload(): OrderDefDto[] {
    return this.catalog.map(orderDefDto);
  }

  prefsPayload(): OrderPrefs {
    return copyPrefs(this.prefs);
  }

  /** Take prefs that are already stored (no save). */
  adoptPrefs(prefs: OrderPrefs): void {
    this.prefs = copyPrefs(prefs);
  }

  setLayout(layout: unknown): boolean {
    if (layout !== "tiles" && layout !== "list") return false;
    this.prefs.layout = layout;
    this.savePrefs();
    return true;
  }

  setDeck(side: Side, orderId: number, add: boolean): void {
    if (!this.byId.has(orderId)) return;
    const { deck } = this.prefs[side];
    const at = deck.indexOf(orderId);
    if (add === at >= 0) return;
    if (add) {
      deck.push(orderId);
      // Full of ids only a damaged file can hold.
      if (deck.length > ORDER_IDS_MAX) deck.shift();
    } else deck.splice(at, 1);
    this.savePrefs();
  }

  activate(side: Side, orderId: number, elapsedMs: number): boolean {
    const key = `${side}:${orderId}`;
    if (!this.byId.has(orderId) || this.active.has(key)) return false;
    const resolved = this.resolved();
    if (blockedOrderIds(resolved, side, this.catalog).has(orderId))
      return false;
    const busyUntil = Math.max(
      0,
      ...resolved.filter((r) => r.side === side).map((r) => r.effectEndMs),
    );
    this.checkpoint();
    this.active.set(key, {
      orderId,
      side,
      activatedElapsedMs: Math.min(
        Math.max(Math.trunc(elapsedMs), busyUntil),
        BATTLE_DURATION_MS,
      ),
      seq: this.seq,
    });
    this.seq += 1;
    const others = this.prefs[side].recent.filter((id) => id !== orderId);
    this.prefs[side].recent = [orderId, ...others].slice(0, RECENT_LIMIT);
    this.savePrefs();
    return true;
  }

  remove(side: Side, orderId: number): boolean {
    const key = `${side}:${orderId}`;
    if (!this.active.has(key)) return false;
    this.checkpoint();
    this.active.delete(key);
    return true;
  }

  move(side: Side, orderId: number, newElapsedMs: number): boolean {
    if (!Number.isFinite(newElapsedMs)) return false;
    return this.place(side, orderId, Math.round(newElapsedMs / 1000) * 1000);
  }

  private place(side: Side, orderId: number, startMs: number): boolean {
    const sameSide = this.resolved()
      .filter((r) => r.side === side)
      .sort((a, b) => a.prepStartMs - b.prepStartMs || a.seq - b.seq);
    const index = sameSide.findIndex((r) => r.orderId === orderId);
    if (index === -1) return false;
    const windows = sameSide.map(
      (r) => [r.prepStartMs, r.effectEndMs - r.prepStartMs] as [number, number],
    );
    const anchor = Math.min(Math.max(startMs, 0), BATTLE_DURATION_MS);
    const timings = sameSide.map((r) => orderTiming(r.order, r));
    const { starts, order } = placeOrders(
      windows,
      index,
      anchor,
      (i, start) => orderWindow(start, timings[i]).effectEndMs - start,
    );
    // The sequence follows the new order: it decides between equal starts
    // (an order the 2:00 rule leaves no time shares its start with the next).
    const seqs = sameSide.map((r) => r.seq).sort((a, b) => a - b);
    const seqOf = new Map(order.map((i, k) => [i, seqs[k]]));
    if (
      sameSide.every(
        (r, i) => r.activatedElapsedMs === starts[i] && r.seq === seqOf.get(i),
      )
    )
      return false;
    this.checkpoint();
    sameSide.forEach((r, i) => {
      this.active.set(`${side}:${r.orderId}`, {
        orderId: r.orderId,
        side,
        activatedElapsedMs: starts[i],
        seq: seqOf.get(i) ?? r.seq,
      });
    });
    return true;
  }

  /** Move by exactly `deltaMs` from where the order starts now: snapped to
   * whole seconds, the first 1 s step moved a logged order by 0.5 to 1.5 s. */
  nudge(side: Side, orderId: number, deltaMs: number): boolean {
    const r = this.resolved().find(
      (o) => o.side === side && o.orderId === orderId,
    );
    return (
      r !== undefined && this.place(side, orderId, r.prepStartMs + deltaMs)
    );
  }

  clearAll(): boolean {
    if (this.active.size === 0) return false;
    this.checkpoint();
    this.active.clear();
    return true;
  }

  undo(): boolean {
    return this.restore(this.undoStack, this.redoStack);
  }

  redo(): boolean {
    return this.restore(this.redoStack, this.undoStack);
  }

  /** A new match: orders, sequence and both histories go, the prefs stay. */
  reset(): void {
    this.active = new Map();
    this.seq = 0;
    this.undoStack = [];
    this.redoStack = [];
  }

  knows(orderId: number): boolean {
    return this.byId.has(orderId);
  }

  /** The whole log, to be read at once: it is not a copy. */
  kept(): KeptLog {
    const { active, seq, undoStack: undo, redoStack: redo } = this;
    return { now: [active, seq], undo, redo };
  }

  adoptLog({ now, undo, redo }: KeptLog): void {
    [this.active, this.seq] = now;
    this.undoStack = undo;
    this.redoStack = redo;
  }

  statePayload(): OrdersState {
    return {
      ...projectOrders([...this.active.values()], this.catalog, this.byId),
      prefs: this.prefsPayload(),
      canUndo: this.undoStack.length > 0,
      canRedo: this.redoStack.length > 0,
    };
  }

  private resolved(): ResolvedOrder[] {
    return resolveOrders([...this.active.values()], this.byId);
  }

  private checkpoint(): void {
    this.undoStack.push([new Map(this.active), this.seq]);
    if (this.undoStack.length > HISTORY_LIMIT) this.undoStack.shift();
    this.redoStack = [];
  }

  private restore(from: LogStep[], to: LogStep[]): boolean {
    const snapshot = from.pop();
    if (!snapshot) return false;
    to.push([new Map(this.active), this.seq]);
    [this.active, this.seq] = snapshot;
    return true;
  }

  private savePrefs(): void {
    this.onPrefsChanged(this.prefsPayload());
  }
}
