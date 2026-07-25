/**
 * Legion Match order tracker — feature parity with the legacy
 * `OrderTrackerWindow`: two side palettes (deck + searchable catalogue),
 * per-side live status cards, the mirrored vertical timeline, blocked
 * (使用不可) tile dimming, cancel-confirm modal, clear-all, deck
 * management via right-click, and Japanese order names on every locale.
 *
 * Live rendering: a rAF loop draws the canvas + header clock; React
 * state ticks at 10 Hz for the status cards; palettes restyle only when
 * the pushed state changes (activation / undo / deck edit).
 */

import { useEffect, useMemo, useRef, useState } from "react";
import { ContextMenu } from "../components/ContextMenu";
import { Modal } from "../components/Modal";
import {
  api,
  onPush,
  type OrderDefDto,
  type OrdersState,
  type ResolvedOrderDto,
  type Side,
} from "../lib/bridge";
import { utcNowMs } from "../lib/clock";
import type { Translate } from "../lib/i18n";
import {
  formatSecondsClock,
  snapUtcMsToCentisecond,
  type Boundaries,
} from "../lib/timer";
import { useAppCore } from "../lib/useAppCore";
import {
  BATTLE_DURATION_MS,
  activationRemainingMs,
  effectRemainingMs,
  iconUrl,
  phaseAt,
  remainingInPhaseMs,
  shortName,
  sideStatus,
  wikiUrl,
} from "./ordersModel";
import {
  TimelineCanvas,
  drawTimeline,
  computeDragLayout,
  rawElapsedAtCanvasY,
  hitTestTimeline,
  type DragOverride,
} from "./Timeline";

/** Pending one-shot modifier cues for the status cards: 戦術加速の陣
 * (prep cut, same side) and 定めの時辰儀 (enemy effect cut, opposite
 * side) show a small icon on the benefiting side's card from the moment
 * their preparation completes until the next order on that side
 * consumes the effect. */
function modifierIndicators(
  resolved: ResolvedOrderDto[],
  byId: Map<number, OrderDefDto>,
  elapsed: number,
): Record<Side, { icon: string; name: string }[]> {
  const out: Record<Side, { icon: string; name: string }[]> = {
    us: [],
    enemy: [],
  };
  const sorted = [...resolved].sort(
    (a, b) => a.activatedElapsedMs - b.activatedElapsedMs || a.seq - b.seq,
  );
  for (let i = 0; i < sorted.length; i++) {
    const r = sorted[i];
    const def = byId.get(r.orderId);
    if (!def || (!def.shortensPrep && !def.shortensEnemyEffect)) continue;
    const benefitSide: Side = def.shortensPrep
      ? r.side
      : r.side === "us"
        ? "enemy"
        : "us";
    // 準備時間短縮 is consumed by ANY next order on the side; 効果時間短縮
    // only by one with a timed effect window (効果時間 > 0) — a 0-effect
    // order passes through without consuming it (mirrors resolve_orders).
    const consumer = sorted
      .slice(i + 1)
      .find(
        (o) =>
          o.side === benefitSide &&
          (def.shortensPrep || (byId.get(o.orderId)?.effectS ?? 0) > 0),
      );
    const visibleFrom = r.prepEndMs; // the modifier fires at prep end
    const visibleUntil = consumer
      ? consumer.prepStartMs
      : Number.POSITIVE_INFINITY;
    if (elapsed >= visibleFrom && elapsed < visibleUntil) {
      out[benefitSide].push({
        icon: def.shortensPrep ? "TacticsIconM082.png" : "TacticsIconM121.png",
        name: def.nameJa,
      });
    }
  }
  return out;
}

function elapsedFrom(boundaries: Boundaries, nowUtc: number): number {
  const elapsed = Math.floor(nowUtc - boundaries.battleStartUtcMs);
  return Math.min(Math.max(elapsed, 0), BATTLE_DURATION_MS);
}

function phaseHeader(
  boundaries: Boundaries,
  nowUtc: number,
): { key: string; remaining: number } {
  if (nowUtc < boundaries.prepStartUtcMs) {
    return {
      key: "order_phase_waiting",
      remaining: boundaries.prepStartUtcMs - nowUtc,
    };
  }
  if (nowUtc < boundaries.battleStartUtcMs) {
    return {
      key: "order_phase_prep",
      remaining: boundaries.battleStartUtcMs - nowUtc,
    };
  }
  if (nowUtc < boundaries.battleEndUtcMs) {
    return {
      key: "order_phase_battle",
      remaining: boundaries.battleEndUtcMs - nowUtc,
    };
  }
  return { key: "order_phase_ended", remaining: 0 };
}

const SIDES: Side[] = ["us", "enemy"];

export function OrdersWindow() {
  const core = useAppCore();
  const { boundaries, t } = core;

  const [catalog, setCatalog] = useState<OrderDefDto[]>([]);
  const [state, setState] = useState<OrdersState | null>(null);
  const [elapsed, setElapsed] = useState(0);
  const [confirm, setConfirm] = useState<{
    side: Side;
    order: OrderDefDto;
  } | null>(null);
  const [confirmClear, setConfirmClear] = useState(false);
  // Recency snapshot taken at window open — the palette sort order must
  // NOT change under the user's cursor mid-battle (legacy invariant);
  // activations update recents for the *next* open only.
  const [recentSnapshot, setRecentSnapshot] = useState<Record<Side, number[]>>({
    us: [],
    enemy: [],
  });

  const byId = useMemo(() => new Map(catalog.map((o) => [o.id, o])), [catalog]);
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const clockRef = useRef<HTMLDivElement>(null);
  const stateRef = useRef<OrdersState | null>(null);
  stateRef.current = state;
  // Pointer/touch handlers hit-test against the same battle clock the draw
  // loop stacked the label blocks with (the stacking reserves the
  // activation-stamp row only while the stamp is visible).
  const elapsedRef = useRef(0);
  elapsedRef.current = elapsed;
  const boundariesRef = useRef<Boundaries | null>(null);
  boundariesRef.current = boundaries;
  const tRef = useRef<Translate>(t);
  tRef.current = t;
  const byIdRef = useRef(byId);
  byIdRef.current = byId;

  useEffect(() => {
    let cancelled = false;
    let retryTimer: number | undefined;
    // A failed bootstrap (e.g. the catalogue not being readable yet) must
    // not strand the "loading" state forever - retry with a short delay.
    const load = () => {
      void api()
        .then(async (bridge) => {
          const boot = await bridge.orders_bootstrap();
          if (cancelled) return;
          setCatalog(boot.catalog);
          setState(boot.state);
          setRecentSnapshot({
            us: boot.state.prefs.us.recent,
            enemy: boot.state.prefs.enemy.recent,
          });
        })
        .catch(() => {
          if (!cancelled) retryTimer = window.setTimeout(load, 2_000);
        });
    };
    load();
    const off = onPush("ordersState", (s) => {
      // Make the rAF draw loop see the authoritative state THIS frame
      // (synchronously, before React's async re-render commits it). This is
      // what kills the drag "shadow" flash: with the override still set, the
      // worst frame the loop can draw is (new state + preview≈new) which
      // looks correct — never (stale state + no override), which drew the
      // order back at its original spot for a frame. The preview is then
      // dropped on the move's promise (see onCanvasPointerUp).
      stateRef.current = s;
      setState(s);
    });
    return () => {
      cancelled = true;
      if (retryTimer !== undefined) window.clearTimeout(retryTimer);
      off();
    };
  }, []);

  // Drag state lives in refs: the rAF loop consumes the override without
  // any React re-render per pointer move.
  const dragRef = useRef<{
    side: Side;
    orderId: number;
    grabOffsetMs: number;
    rawStart: number;
    moved: boolean;
  } | null>(null);
  const dragOverrideRef = useRef<DragOverride | null>(null);
  // Selected timeline order (for the keyboard ±1 s fine-nudge). The drag
  // is pixel-limited (≈1–2 s/px depending on the window height), so the
  // arrow keys are the path to exact 1-second placement on any monitor.
  const [selected, setSelected] = useState<{
    side: Side;
    orderId: number;
  } | null>(null);
  const selectedRef = useRef(selected);
  selectedRef.current = selected;

  // rAF: canvas + header clock (direct DOM writes, no React re-render).
  useEffect(() => {
    let raf = 0;
    const tick = () => {
      raf = requestAnimationFrame(tick);
      const now = utcNowMs();
      const b = boundariesRef.current;
      const s = stateRef.current;
      if (now === null || !b) return;
      const snapped = snapUtcMsToCentisecond(now);
      const header = phaseHeader(b, snapped);
      if (clockRef.current) {
        clockRef.current.textContent = `${tRef.current(header.key)}  ${formatSecondsClock(header.remaining)}`;
      }
      if (canvasRef.current && s) {
        drawTimeline(
          canvasRef.current,
          byIdRef.current,
          s.resolved,
          elapsedFrom(b, snapped),
          tRef.current,
          dragOverrideRef.current,
          selectedRef.current,
        );
      }
    };
    raf = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(raf);
  }, []);

  // Undo / redo keyboard shortcuts (no confirm — they are their own undo).
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (!e.ctrlKey || e.target instanceof HTMLInputElement) return;
      const key = e.key.toLowerCase();
      if (key === "z" && !e.shiftKey) {
        e.preventDefault();
        void api().then((b) => b.order_undo());
      } else if (key === "y" || (key === "z" && e.shiftKey)) {
        e.preventDefault();
        void api().then((b) => b.order_redo());
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);

  // Arrow-key fine-nudge for the selected order — ±1 s, the exact
  // precision a pixel-limited drag can't guarantee. ↑ = earlier (toward
  // battle start), ↓ = later. Python clamps to the no-overlap band, so a
  // 1 s nudge against a back-to-back neighbour is a harmless no-op.
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      // Don't hijack arrows while a form control is focused — the palette
      // has a search <input> and a category <select> that own ↑/↓.
      const target = e.target;
      if (
        target instanceof HTMLInputElement ||
        target instanceof HTMLSelectElement ||
        target instanceof HTMLTextAreaElement
      )
        return;
      if (e.key !== "ArrowUp" && e.key !== "ArrowDown") return;
      const sel = selectedRef.current;
      const s = stateRef.current;
      if (!sel || !s) return;
      const r = s.resolved.find(
        (x) => x.side === sel.side && x.orderId === sel.orderId,
      );
      if (!r) return;
      e.preventDefault();
      const delta = e.key === "ArrowUp" ? -1000 : 1000;
      void api().then((b) =>
        b.order_move(sel.side, sel.orderId, r.prepStartMs + delta),
      );
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);

  // Drop the selection when its order leaves the set (removed / cleared /
  // undone) so the dashed ring and nudge never target a ghost.
  useEffect(() => {
    if (!selected || !state) return;
    const stillActive = state.active.some(
      ([s, id]) => s === selected.side && id === selected.orderId,
    );
    if (!stillActive) setSelected(null);
  }, [state, selected]);

  const canvasPoint = (e: React.PointerEvent<HTMLCanvasElement>) => {
    const rect = e.currentTarget.getBoundingClientRect();
    return { px: e.clientX - rect.left, py: e.clientY - rect.top };
  };

  // Touch: the canvas keeps default touch-action so touches scroll and
  // zoom like anywhere else on the page, but touch-action cannot switch
  // mid-gesture — so this non-passive touchstart claims the gesture
  // (preventDefault stops the browser pan) only when a single finger
  // lands on an order bar, keeping drag-to-reorder. Everywhere else the
  // swipe scrolls normally.
  const timelineMounted = state !== null;
  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const onTouchStart = (e: TouchEvent) => {
      const s = stateRef.current;
      if (!s || e.touches.length !== 1) return;
      const rect = canvas.getBoundingClientRect();
      const t = e.touches[0];
      const hit = hitTestTimeline(
        canvas,
        s.resolved,
        t.clientX - rect.left,
        t.clientY - rect.top,
        elapsedRef.current,
      );
      if (hit) e.preventDefault();
    };
    canvas.addEventListener("touchstart", onTouchStart, { passive: false });
    return () => canvas.removeEventListener("touchstart", onTouchStart);
  }, [timelineMounted]);

  const onCanvasPointerDown = (e: React.PointerEvent<HTMLCanvasElement>) => {
    const s = stateRef.current;
    const canvas = e.currentTarget;
    if (!s) return;
    const { px, py } = canvasPoint(e);
    const hit = hitTestTimeline(canvas, s.resolved, px, py, elapsedRef.current);
    if (!hit) {
      setSelected(null);
      return;
    }
    try {
      canvas.setPointerCapture(e.pointerId);
    } catch {
      // Synthetic events (tests) and torn-down pointers have no active
      // pointerId — the drag still works, just without capture.
    }
    dragRef.current = {
      side: hit.side,
      orderId: hit.orderId,
      grabOffsetMs: hit.grabOffsetMs,
      rawStart: 0,
      moved: false,
    };
    // Grabbing also selects, so the arrow-key fine-nudge targets it.
    setSelected({ side: hit.side, orderId: hit.orderId });
    canvas.style.cursor = "grabbing";
  };

  const onCanvasPointerMove = (e: React.PointerEvent<HTMLCanvasElement>) => {
    const s = stateRef.current;
    const canvas = e.currentTarget;
    if (!s) return;
    const { px, py } = canvasPoint(e);
    const drag = dragRef.current;
    if (!drag) {
      canvas.style.cursor = hitTestTimeline(
        canvas,
        s.resolved,
        px,
        py,
        elapsedRef.current,
      )
        ? "grab"
        : "default";
      return;
    }
    // Pointer elapsed → bar start (subtract the grab offset), 1 s snap,
    // clamped to [0, BATTLE]. Dragging above the plot lands at 0 (which
    // swaps past the top order) and below at BATTLE — both edges reachable,
    // no boundary floating. computeDragLayout mirrors OrdersService.move;
    // Python re-derives the authoritative result on release.
    const pointerElapsed = rawElapsedAtCanvasY(canvas, py);
    const rawStart = Math.min(
      Math.max(
        Math.round((pointerElapsed - drag.grabOffsetMs) / 1000) * 1000,
        0,
      ),
      BATTLE_DURATION_MS,
    );
    const layout = computeDragLayout(
      s.resolved,
      drag.side,
      drag.orderId,
      rawStart,
    );
    if (!layout) return;
    drag.rawStart = rawStart;
    drag.moved = true;
    dragOverrideRef.current = {
      side: drag.side,
      draggedOrderId: drag.orderId,
      draggedActivatedMs: layout.draggedActivatedMs,
      moves: layout.moves,
    };
  };

  const onCanvasPointerUp = (e: React.PointerEvent<HTMLCanvasElement>) => {
    const canvas = e.currentTarget;
    const drag = dragRef.current;
    dragRef.current = null;
    canvas.style.cursor = "default";
    const override = dragOverrideRef.current;
    if (!drag || !drag.moved || !override) {
      dragOverrideRef.current = null;
      return;
    }
    // Drop the preview once the move settles. On success the ordersState
    // push has already pointed stateRef at the authoritative truth (which
    // matches the preview), so clearing here lands on (new state, no
    // override) with no flash; on rejection the position is unchanged, so
    // reverting to it is invisible too. The raw drag target goes to Python,
    // which decides swap vs. clamp itself.
    void api()
      .then((b) => b.order_move(drag.side, drag.orderId, drag.rawStart))
      .finally(() => {
        dragOverrideRef.current = null;
      });
  };

  // 10 Hz React tick for the status cards.
  useEffect(() => {
    const id = window.setInterval(() => {
      const now = utcNowMs();
      const b = boundariesRef.current;
      if (now === null || !b) return;
      setElapsed(elapsedFrom(b, snapUtcMsToCentisecond(now)));
    }, 100);
    return () => window.clearInterval(id);
  }, []);

  const onTileClick = (side: Side, order: OrderDefDto) => {
    if (!state) return;
    const isActive = state.active.some(
      ([s, id]) => s === side && id === order.id,
    );
    if (isActive) {
      // Cancelling an active order requires confirmation — its
      // clicked-at time is unrecoverable (legacy modal invariant).
      setConfirm({ side, order });
      return;
    }
    if (state.blocked[side].includes(order.id)) return;
    void api().then((b) => b.order_activate(side, order.id));
  };

  if (!state) {
    // Bootstrap in flight — name the state instead of a blank window.
    return (
      <div
        style={{
          display: "grid",
          placeItems: "center",
          height: "100%",
          color: "var(--text-muted)",
          fontSize: 13,
        }}
      >
        {t("order_loading")}
      </div>
    );
  }

  const indicators = modifierIndicators(state.resolved, byId, elapsed);

  return (
    // The class names are stable layout hooks; this bundle ships no rules
    // for them.
    <div
      className="orders-root"
      style={{
        height: "100%",
        display: "flex",
        flexDirection: "column",
        padding: "14px 16px",
      }}
    >
      {/* header — phase clock dead-centre, actions on the right */}
      <header
        className="orders-header"
        style={{
          position: "relative",
          display: "flex",
          alignItems: "center",
          gap: 10,
        }}
      >
        <div className="orders-title" style={{ flex: 1, minWidth: 0 }}>
          <h1 style={{ margin: 0, fontSize: 20, fontWeight: 700 }}>
            {t("order_tracker_title")}
          </h1>
          <p
            style={{
              margin: "2px 0 0",
              fontSize: 12,
              color: "var(--text-muted)",
            }}
          >
            {t("order_tracker_subtitle")}
          </p>
        </div>
        <div
          ref={clockRef}
          className="timer-digits orders-clock"
          style={{
            position: "absolute",
            left: "50%",
            top: "50%",
            transform: "translate(-50%, -50%)",
            fontSize: 21,
            fontWeight: 700,
            whiteSpace: "nowrap",
            pointerEvents: "none",
          }}
        />
        <button
          className="btn btn-ghost btn-icon"
          style={{ height: 40, width: 40, fontSize: 16 }}
          title={`${t("order_undo")} (Ctrl+Z)`}
          aria-label={t("order_undo")}
          disabled={!state.canUndo}
          onClick={() => void api().then((b) => b.order_undo())}
        >
          ↶
        </button>
        <button
          className="btn btn-ghost btn-icon"
          style={{ height: 40, width: 40, fontSize: 16 }}
          title={`${t("order_redo")} (Ctrl+Y)`}
          aria-label={t("order_redo")}
          disabled={!state.canRedo}
          onClick={() => void api().then((b) => b.order_redo())}
        >
          ↷
        </button>
        <button
          className="btn btn-ghost"
          style={{ height: 40 }}
          onClick={() => setConfirmClear(true)}
        >
          {t("order_clear_all")}
        </button>
      </header>

      {/* body */}
      <div
        className="orders-body"
        style={{
          flex: 1,
          minHeight: 0,
          display: "flex",
          gap: 12,
          marginTop: 12,
        }}
      >
        <div
          className="orders-palettes"
          style={{ flex: 11, minWidth: 0, display: "flex", gap: 10 }}
        >
          {SIDES.map((side) => (
            <Palette
              key={side}
              side={side}
              t={t}
              catalog={catalog}
              state={state}
              recentSnapshot={recentSnapshot[side]}
              onTileClick={onTileClick}
            />
          ))}
        </div>
        <div
          className="orders-right"
          style={{
            flex: 9,
            minWidth: 0,
            display: "flex",
            flexDirection: "column",
            gap: 8,
          }}
        >
          <div
            className="orders-status"
            style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 8 }}
          >
            {SIDES.map((side) => (
              <StatusCard
                key={side}
                side={side}
                t={t}
                state={state}
                byId={byId}
                elapsed={elapsed}
                indicators={indicators[side]}
              />
            ))}
          </div>
          <TimelineCanvas
            canvasRef={canvasRef}
            onPointerDown={onCanvasPointerDown}
            onPointerMove={onCanvasPointerMove}
            onPointerUp={onCanvasPointerUp}
          />
          <div
            style={{
              fontSize: 11,
              color: "var(--text-faint)",
              textAlign: "center",
              flex: "none",
            }}
          >
            {t("order_move_hint")}
          </div>
        </div>
      </div>

      {/* cancel-confirm modal */}
      <Modal open={confirm !== null} onClose={() => setConfirm(null)}>
        {confirm && (
          <ConfirmCancel
            t={t}
            orderName={confirm.order.nameJa}
            onKeep={() => setConfirm(null)}
            onRemove={() => {
              void api().then((b) =>
                b.order_remove(confirm.side, confirm.order.id),
              );
              setConfirm(null);
            }}
          />
        )}
      </Modal>

      {/* clear-all confirm modal — every clicked-at time is lost at once */}
      <Modal open={confirmClear} onClose={() => setConfirmClear(false)}>
        <h2 style={{ margin: 0, fontSize: 15, fontWeight: 700 }}>
          {t("order_clear_confirm_title")}
        </h2>
        <p
          style={{
            margin: "10px 0 0",
            fontSize: 13,
            color: "var(--text-muted)",
          }}
        >
          {t("order_clear_confirm_body")}
        </p>
        <div
          style={{
            display: "flex",
            justifyContent: "flex-end",
            gap: 8,
            marginTop: 18,
          }}
        >
          <button
            className="btn btn-ghost"
            onClick={() => setConfirmClear(false)}
            autoFocus
          >
            {t("order_cancel_confirm_no")}
          </button>
          <button
            className="btn btn-danger"
            onClick={() => {
              void api().then((b) => b.order_clear_all());
              setConfirmClear(false);
            }}
          >
            {t("order_clear_all")}
          </button>
        </div>
      </Modal>
    </div>
  );
}

function ConfirmCancel(props: {
  t: Translate;
  orderName: string;
  onKeep: () => void;
  onRemove: () => void;
}) {
  const { t, orderName, onKeep, onRemove } = props;
  // No window-level Enter handler: it fired the destructive Remove while
  // autoFocus sat on the safe Keep button, so Enter both kept AND removed.
  // Native button activation (Enter/Space on the focused button) is the
  // whole keyboard story — identical to the clear-all modal.
  return (
    <>
      <h2 style={{ margin: 0, fontSize: 15, fontWeight: 700 }}>
        {t("order_cancel_confirm_title")}
      </h2>
      <p
        style={{ margin: "10px 0 0", fontSize: 13, color: "var(--text-muted)" }}
      >
        {t("order_cancel_confirm_body", orderName)}
      </p>
      <div
        style={{
          display: "flex",
          justifyContent: "flex-end",
          gap: 8,
          marginTop: 18,
        }}
      >
        <button className="btn btn-ghost" onClick={onKeep} autoFocus>
          {t("order_cancel_confirm_no")}
        </button>
        <button className="btn btn-danger" onClick={onRemove}>
          {t("order_cancel_confirm_yes")}
        </button>
      </div>
    </>
  );
}

/* ----------------------------------------------------------------------- */

function StatusCard(props: {
  side: Side;
  t: Translate;
  state: OrdersState;
  byId: Map<number, OrderDefDto>;
  elapsed: number;
  indicators: { icon: string; name: string }[];
}) {
  const { side, t, state, byId, elapsed, indicators } = props;
  const accent = side === "us" ? "var(--us)" : "var(--enemy)";
  const { current, upcoming } = sideStatus(state.resolved, side, elapsed);

  let icon: string | null = null;
  let name: string;
  let detail: string[];
  if (current) {
    const order = byId.get(current.orderId);
    icon = order ? iconUrl(order.icon) : null;
    name = order?.nameJa ?? String(current.orderId);
    const phase = phaseAt(current, elapsed);
    let status =
      phase === "casting"
        ? `${t("order_casting")} ${formatSecondsClock(remainingInPhaseMs(current, elapsed))}`
        : `${t("order_active")} ${formatSecondsClock(effectRemainingMs(current, elapsed))}`;
    // While casting, also pin the battle-clock activation moment — the
    // fixed target players micro-adjust against. Appended to the countdown
    // LINE, not added as a third line: the card is sized for name + two
    // detail lines (minHeight 96), and a third line grew the card row and
    // pushed the whole timeline down whenever an order was casting.
    // `activationRemainingMs` owns the never-fires edge cases (2:00 cap
    // mid-prepare, no prep).
    const castingActivation = activationRemainingMs(current);
    if (phase === "casting" && castingActivation !== null) {
      status = `${status} · ${t("order_activates_at", formatSecondsClock(castingActivation))}`;
    }
    let ends = t(
      "order_ends_at",
      formatSecondsClock(BATTLE_DURATION_MS - current.effectEndMs),
    );
    if (current.isPersistent) ends = `${ends} · ${t("order_persistent")}`;
    detail = [status, ends];
  } else if (upcoming) {
    const order = byId.get(upcoming.orderId);
    icon = order ? iconUrl(order.icon) : null;
    name = `${t("order_next_label")}: ${order?.nameJa ?? upcoming.orderId}`;
    detail = [
      `${t("order_queued")} · ${t("order_starts_in", formatSecondsClock(upcoming.prepStartMs - elapsed))}`,
    ];
    const upcomingActivation = activationRemainingMs(upcoming);
    if (upcomingActivation !== null) {
      detail.push(
        t("order_activates_at", formatSecondsClock(upcomingActivation)),
      );
    }
  } else {
    name = t("order_current_none");
    detail = [];
  }

  return (
    <div
      className="card"
      style={{ position: "relative", padding: "10px 12px", minHeight: 96 }}
    >
      <div style={{ fontSize: 12, fontWeight: 700, color: accent }}>
        {t(side === "us" ? "order_side_us" : "order_side_enemy")}
      </div>
      <div
        style={{
          display: "flex",
          gap: 10,
          marginTop: 6,
          alignItems: "flex-start",
        }}
      >
        <div
          style={{
            width: 56,
            height: 56,
            borderRadius: 10,
            background: "var(--panel-2)",
            overflow: "hidden",
            flex: "none",
          }}
        >
          {icon && (
            <img src={icon} width={56} height={56} alt="" draggable={false} />
          )}
        </div>
        <div style={{ minWidth: 0 }}>
          <div
            style={{
              fontSize: 13.5,
              fontWeight: 700,
              whiteSpace: "nowrap",
              overflow: "hidden",
              textOverflow: "ellipsis",
            }}
          >
            {name}
          </div>
          {detail.map((line, i) => (
            <div
              key={i}
              style={{
                fontSize: 12,
                color: "var(--text-muted)",
                marginTop: 1,
                // One visual line per entry — a wrapped detail line would
                // grow the card row and shift the timeline below it.
                whiteSpace: "nowrap",
                overflow: "hidden",
                textOverflow: "ellipsis",
              }}
            >
              {line}
            </div>
          ))}
        </div>
      </div>
      {indicators.length > 0 && (
        <div
          style={{
            position: "absolute",
            right: 6,
            bottom: 6,
            display: "flex",
            gap: 4,
          }}
        >
          {indicators.map((ind, i) => (
            <img
              key={i}
              src={`./orders/${ind.icon}`}
              width={24}
              height={24}
              alt={ind.name}
              title={ind.name}
              draggable={false}
              style={{
                borderRadius: 6,
                border: `1px solid ${accent}`,
                background: "var(--panel-2)",
                boxShadow: "var(--shadow-thumb)",
              }}
            />
          ))}
        </div>
      )}
    </div>
  );
}

/* ----------------------------------------------------------------------- */

function Palette(props: {
  side: Side;
  t: Translate;
  catalog: OrderDefDto[];
  state: OrdersState;
  recentSnapshot: number[];
  onTileClick: (side: Side, order: OrderDefDto) => void;
}) {
  const { side, t, catalog, state, recentSnapshot, onTileClick } = props;
  const accent = side === "us" ? "var(--us)" : "var(--enemy)";
  const [search, setSearch] = useState("");
  const [category, setCategory] = useState("__all__");
  const [info, setInfo] = useState<OrderDefDto | null>(null);
  const [menu, setMenu] = useState<{
    x: number;
    y: number;
    order: OrderDefDto;
  } | null>(null);

  const categories = useMemo(() => {
    const seen: string[] = [];
    for (const o of catalog) {
      if (o.category && !seen.includes(o.category)) seen.push(o.category);
    }
    return ["__all__", ...seen];
  }, [catalog]);

  const categoryLabel = (c: string) =>
    c === "__all__"
      ? t("order_filter_all")
      : c.includes("-")
        ? c.slice(c.indexOf("-") + 1)
        : c;

  const visible = useMemo(() => {
    let items = catalog;
    if (category !== "__all__")
      items = items.filter((o) => o.category === category);
    const needle = search.trim();
    if (needle) {
      items = items.filter(
        (o) => o.nameJa.includes(needle) || o.effectJa.includes(needle),
      );
    }
    // most-recently-used first (snapshot from window open), then newest id
    const rank = (id: number) => {
      const i = recentSnapshot.indexOf(id);
      return i === -1 ? recentSnapshot.length : i;
    };
    return [...items].sort((a, b) => rank(a.id) - rank(b.id) || b.id - a.id);
  }, [catalog, category, search, recentSnapshot]);

  const deckIds = state.prefs[side].deck;
  const deck = deckIds
    .map((id) => catalog.find((o) => o.id === id))
    .filter((o): o is OrderDefDto => o !== undefined);
  const usedCount = state.active.filter(([s]) => s === side).length;
  const isActive = (id: number) =>
    state.active.some(([s, oid]) => s === side && oid === id);
  const isBlocked = (id: number) =>
    !isActive(id) && state.blocked[side].includes(id);

  const infoText = (() => {
    if (!info) return " ";
    const timing = info.effectS
      ? `${info.prepareS}s + ${info.effectS}s`
      : `${info.prepareS}s`;
    const base = `${info.nameJa} 〔${timing}〕 ${info.effectJa}`;
    return isBlocked(info.id)
      ? `⛔ ${t("order_blocked_hint")} · ${base}`
      : base;
  })();

  return (
    <section
      className="card"
      style={{
        flex: 1,
        minWidth: 0,
        display: "flex",
        flexDirection: "column",
        padding: 10,
      }}
    >
      <div style={{ display: "flex", alignItems: "baseline", gap: 8 }}>
        <h2
          style={{
            flex: 1,
            margin: 0,
            fontSize: 15,
            fontWeight: 700,
            color: accent,
          }}
        >
          {t(side === "us" ? "order_side_us" : "order_side_enemy")}
        </h2>
        <span style={{ fontSize: 12, color: "var(--text-faint)" }}>
          {t("order_count_used", usedCount)}
        </span>
      </div>
      <div style={{ display: "flex", gap: 6, marginTop: 8 }}>
        <input
          className="input"
          style={{ flex: 1, minWidth: 0 }}
          placeholder={t("order_search_placeholder")}
          value={search}
          onChange={(e) => setSearch(e.target.value)}
        />
        <select
          className="select"
          // width:auto sizes to the longest category name — fixed widths
          // truncated entries like MP回復/消費減 in the closed control.
          style={{ width: "auto", maxWidth: 180, flex: "none", height: 36 }}
          value={category}
          onChange={(e) => setCategory(e.target.value)}
        >
          {categories.map((c) => (
            <option key={c} value={c}>
              {categoryLabel(c)}
            </option>
          ))}
        </select>
      </div>

      <div
        style={{
          flex: 1,
          minHeight: 0,
          overflowY: "auto",
          marginTop: 8,
          paddingRight: 2,
        }}
      >
        <div
          className="caption"
          style={{ color: accent, textTransform: "none", fontSize: 12 }}
        >
          {t("order_deck")} · {deck.length}
        </div>
        {deck.length ? (
          <TileGrid
            orders={deck}
            t={t}
            accent={accent}
            isActive={isActive}
            isBlocked={isBlocked}
            inDeck={() => false}
            onClick={(o) => onTileClick(side, o)}
            onMenu={(o, e) => setMenu({ x: e.clientX, y: e.clientY, order: o })}
            onHover={setInfo}
          />
        ) : (
          <p
            style={{
              margin: "6px 0",
              fontSize: 11,
              color: "var(--text-faint)",
            }}
          >
            {t("order_deck_empty")}
          </p>
        )}
        <hr
          style={{
            border: "none",
            borderTop: "1px solid var(--border)",
            margin: "10px 0 8px",
          }}
        />
        <div
          className="caption"
          style={{ textTransform: "none", fontSize: 12 }}
        >
          {t("order_all")} · {visible.length}
        </div>
        <TileGrid
          orders={visible}
          t={t}
          accent={accent}
          isActive={isActive}
          isBlocked={isBlocked}
          inDeck={(id) => deckIds.includes(id)}
          onClick={(o) => onTileClick(side, o)}
          onMenu={(o, e) => setMenu({ x: e.clientX, y: e.clientY, order: o })}
          onHover={setInfo}
        />
      </div>

      <div
        style={{
          fontSize: 11,
          color: "var(--text-faint)",
          marginTop: 6,
          whiteSpace: "nowrap",
          overflow: "hidden",
          textOverflow: "ellipsis",
          minHeight: 16,
        }}
        title={infoText}
      >
        {infoText}
      </div>

      {menu && (
        <ContextMenu
          x={menu.x}
          y={menu.y}
          onClose={() => setMenu(null)}
          items={[
            {
              label: deckIds.includes(menu.order.id)
                ? t("order_deck_remove")
                : t("order_deck_add"),
              onSelect: () =>
                void api().then((b) =>
                  b.order_set_deck(
                    side,
                    menu.order.id,
                    !deckIds.includes(menu.order.id),
                  ),
                ),
            },
            {
              label: t("order_open_wiki"),
              onSelect: () =>
                void api().then((b) => b.open_external(wikiUrl(menu.order.id))),
            },
          ]}
        />
      )}
    </section>
  );
}

function TileGrid(props: {
  orders: OrderDefDto[];
  t: Translate;
  accent: string;
  isActive: (id: number) => boolean;
  isBlocked: (id: number) => boolean;
  inDeck: (id: number) => boolean;
  onClick: (o: OrderDefDto) => void;
  onMenu: (o: OrderDefDto, e: React.MouseEvent) => void;
  onHover: (o: OrderDefDto | null) => void;
}) {
  const {
    orders,
    t,
    accent,
    isActive,
    isBlocked,
    inDeck,
    onClick,
    onMenu,
    onHover,
  } = props;
  return (
    <div
      style={{
        display: "grid",
        gridTemplateColumns: "repeat(auto-fill, minmax(96px, 1fr))",
        gap: 6,
        marginTop: 6,
      }}
    >
      {orders.map((o) => {
        const active = isActive(o.id);
        const blocked = isBlocked(o.id);
        const caption = o.effectS
          ? `${o.prepareS}s+${o.effectS}s`
          : `${o.prepareS}s ✦`;
        return (
          <button
            key={o.id}
            disabled={blocked}
            aria-label={o.nameJa}
            title={blocked ? t("order_blocked_hint") : undefined}
            onClick={() => onClick(o)}
            onContextMenu={(e) => {
              e.preventDefault();
              e.stopPropagation();
              onMenu(o, e);
            }}
            onMouseEnter={() => onHover(o)}
            onMouseLeave={() => onHover(null)}
            style={{
              display: "flex",
              flexDirection: "column",
              alignItems: "center",
              gap: 4,
              padding: "8px 4px 7px",
              borderRadius: 10,
              border: active ? `2px solid ${accent}` : "2px solid transparent",
              background: active
                ? "var(--accent-soft)"
                : blocked
                  ? "transparent"
                  : "var(--panel-2)",
              cursor: blocked ? "default" : "pointer",
              opacity: blocked ? 0.55 : 1,
              transition: "background var(--duration-fast) var(--ease-out)",
              font: "inherit",
              color: "var(--text)",
            }}
            onMouseOver={(e) => {
              if (!active && !blocked)
                e.currentTarget.style.background = "var(--panel-hover)";
            }}
            onMouseOut={(e) => {
              if (!active && !blocked)
                e.currentTarget.style.background = "var(--panel-2)";
            }}
          >
            <img
              src={iconUrl(o.icon)}
              width={44}
              height={44}
              alt=""
              draggable={false}
              style={{
                borderRadius: 8,
                filter: active
                  ? "brightness(0.6)"
                  : blocked
                    ? "grayscale(1) brightness(0.45)"
                    : "none",
              }}
            />
            <span
              style={{
                fontSize: 11,
                fontWeight: 600,
                whiteSpace: "nowrap",
                color: blocked ? "var(--text-faint)" : "var(--text)",
              }}
            >
              {inDeck(o.id) ? "◆ " : ""}
              {shortName(o.nameJa)}
            </span>
            <span style={{ fontSize: 10.5, color: "var(--text-faint)" }}>
              {caption}
            </span>
          </button>
        );
      })}
    </div>
  );
}
