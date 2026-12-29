/**
 * Legion Match order tracker: two side palettes (deck + searchable
 * catalogue), per-side live status cards, the mirrored vertical timeline,
 * blocked (使用不可) tile dimming, cancel-confirm modal, clear-all, deck
 * management via right-click or long-press, and Japanese order names on
 * every locale.
 *
 * Rendering is on demand (lightweight by design: never fight the
 * game for CPU). The header clock, the status cards and the timeline's
 * now-line change once per battle second, so one 1 Hz loop on the core
 * frame grid drives them; the canvas is otherwise redrawn only when
 * something changes (state push, drag, selection, resize, theme, locale,
 * fonts, icons) and keeps a rAF going only while an easing runs. The
 * palettes re-render only when the pushed state changes, their tiles only
 * when their own flags do, and hovering only the footer line.
 */

import {
  memo,
  useCallback,
  useEffect,
  useImperativeHandle,
  useMemo,
  useRef,
  useState,
} from "react";
import { Segmented } from "../components/controls";
import { ContextMenu, menuKey } from "../components/ContextMenu";
import {
  Modal,
  ModalAction,
  ModalCancel,
  ModalDescription,
  ModalTitle,
} from "../components/Modal";
import { Select } from "../components/Select";
import { api } from "../lib/bridge";
import { onAnchor, utcNowMs } from "../lib/clock";
import { browserFrameLoopHost, startFrameLoop } from "../lib/frameLoop";
import type { Translate } from "../lib/i18n";
import { surfaceOpen } from "../lib/shortcuts";
import { frameTick } from "../lib/timer";
import { useTopEdge } from "../lib/topEdge";
import { useAppCore } from "../lib/useAppCore";
import { isParkedWindow, onWindowHidden } from "../lib/visibility";
import { historyKeyLabels, historyShortcut } from "./historyShortcut";
import { ordersController } from "./ordersController";
import {
  BATTLE_DURATION_MS,
  DRAG_THRESHOLD_PX,
  SIDES,
  activationRemainingMs,
  battleClockAt,
  computeDragLayout,
  dragAtCanvasY,
  effectRemainingMs,
  formatSecondsClock,
  hitTestTimeline,
  iconUrl,
  matchElapsedMs,
  matchHeader,
  matchNeedsReading,
  matchesOrder,
  modifierIndicators,
  phaseAt,
  questionApplies,
  remainingInPhaseMs,
  shortName,
  sideStatus,
  wikiUrl,
  type DragOverride,
  type OrderAction,
  type OrderDefDto,
  type OrderLayout,
  type OrderQuestion,
  type OrderTrackerState,
  type OrdersState,
  type Side,
  type TimelineHit,
} from "./ordersModel";
import { TimelineCanvas } from "./TimelineCanvas";
import {
  drawTimeline,
  invalidateTimelineColors,
  onTimelineIconLoad,
} from "./Timeline";
import "../styles/orders.css";

/** Pending one-shot modifier cues for the status cards: 戦術加速の陣
 * (prep cut, same side) and 定めの時辰儀 (enemy effect cut, opposite
 * side) show a small icon on the benefiting side's card from the moment
 * their preparation completes until the next order on that side
 * consumes the effect. */
/** Touch-first device: the palette footer names tap / long-press instead
 * of hover / right-click. Read once; a pointer swap mid-session is rare
 * and only changes a hint. */
const COARSE_POINTER =
  typeof window !== "undefined" &&
  typeof window.matchMedia === "function" &&
  window.matchMedia("(pointer: coarse)").matches;

/** The status cards' battle clock only steps forward within a second: a
 * grid frame or a display-clock reading must not take back a live reading
 * (or an activation stamp) the cards already took. A larger step back is a
 * real change (new battle time, clock re-anchor) and is followed. */
function forwardElapsed(prev: number, next: number): number {
  return next < prev && prev - next < 1000 ? prev : next;
}

/** A tile that just logged its order ignores the rest of a double click:
 * the second one would ask to remove what the first one logged. */
const RECLICK_MS = 400;

/** The latest time of the battle the orders themselves tell of: each was
 * logged by then, unless it stands in its side's queue (or was dragged). */
function loggedUntil(
  resolved: OrdersState["resolved"],
  fresh = resolved,
): number {
  return Math.max(
    0,
    ...fresh
      .filter(
        (r) =>
          !resolved.some(
            (o) =>
              o !== r &&
              o.side === r.side &&
              o.effectEndMs === r.activatedElapsedMs,
          ),
      )
      .map((r) => Math.min(r.activatedElapsedMs, BATTLE_DURATION_MS)),
  );
}

function reportFailure(err: unknown): void {
  console.error("order tracker host call failed", err);
}

function instantKind(order: Pick<OrderDefDto, "isModifier">, t: Translate) {
  return t(order.isModifier ? "order_effect_modifier" : "order_persistent");
}

function orderTiming(order: OrderDefDto, t: Translate) {
  const effect = order.effectS
    ? `${t("order_effect_label")} ${order.effectS}s`
    : `${t("order_effect_instant")} · ${instantKind(order, t)}`;
  return `${t("order_prep_label")} ${order.prepareS}s · ${effect}`;
}

/** Touch hold that opens the deck menu (iOS fires no contextmenu). */
const LONG_PRESS_MS = 480;
/** The last part of a hold, a timer of its own: after a stall both the timer
 * and the release are due, and this lets the waiting release go first. */
const LONG_PRESS_TAIL_MS = 20;

const { undo: UNDO_KEYS, redo: REDO_KEYS } = historyKeyLabels(
  typeof navigator !== "undefined"
    ? navigator.platform || navigator.userAgent
    : "",
);

/* -- icons: one 1.75 px stroke set, drawn for this surface --------------- */

function UndoIcon() {
  return (
    <svg viewBox="0 0 20 20" fill="none" aria-hidden="true">
      <path
        d="M7.5 5 4 8.5 7.5 12"
        stroke="currentColor"
        strokeWidth="1.75"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
      <path
        d="M4.5 8.5h7.25a4 4 0 0 1 0 8H9"
        stroke="currentColor"
        strokeWidth="1.75"
        strokeLinecap="round"
      />
    </svg>
  );
}

function RedoIcon() {
  return (
    <svg viewBox="0 0 20 20" fill="none" aria-hidden="true">
      <path
        d="M12.5 5 16 8.5 12.5 12"
        stroke="currentColor"
        strokeWidth="1.75"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
      <path
        d="M15.5 8.5H8.25a4 4 0 0 0 0 8H11"
        stroke="currentColor"
        strokeWidth="1.75"
        strokeLinecap="round"
      />
    </svg>
  );
}

function SearchIcon() {
  return (
    <svg viewBox="0 0 16 16" fill="none" aria-hidden="true">
      <circle cx="7" cy="7" r="4.75" stroke="currentColor" strokeWidth="1.6" />
      <path
        d="m10.6 10.6 3.4 3.4"
        stroke="currentColor"
        strokeWidth="1.6"
        strokeLinecap="round"
      />
    </svg>
  );
}

function CheckIcon() {
  return (
    <svg viewBox="0 0 12 12" fill="none" aria-hidden="true">
      <path
        d="m2.5 6.2 2.4 2.3 4.6-5"
        stroke="currentColor"
        strokeWidth="1.9"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
    </svg>
  );
}

/** `text` with its up / down arrows drawn: the Latin UI face has neither, and
 * one character would fetch a whole CJK fallback font. */
function ArrowText({ text }: { text: string }) {
  return text.split(/([↑↓])/).map((part, i) =>
    i % 2 ? (
      <svg
        key={i}
        className="orders-arrow"
        viewBox="0 0 12 12"
        role="img"
        aria-label={part}
        fill="none"
        stroke="currentColor"
        strokeWidth="1.6"
        strokeLinecap="round"
        strokeLinejoin="round"
      >
        <path
          d={
            part === "↑"
              ? "M6 10.5v-9M2.5 5 6 1.5 9.5 5"
              : "M6 1.5v9M2.5 7 6 10.5 9.5 7"
          }
        />
      </svg>
    ) : (
      part
    ),
  );
}

function LockIcon() {
  return (
    <svg viewBox="0 0 12 12" fill="none" aria-hidden="true">
      <rect
        x="2.5"
        y="5.25"
        width="7"
        height="5"
        rx="1.2"
        fill="currentColor"
      />
      <path
        d="M4 5.25V4a2 2 0 0 1 4 0v1.25"
        stroke="currentColor"
        strokeWidth="1.4"
      />
    </svg>
  );
}

/** Instant-apply marker (effect fires at prep end, no timed window). */
function FireIcon() {
  return (
    <svg viewBox="0 0 10 10" aria-hidden="true">
      <path d="M5 0.5 9.5 5 5 9.5 0.5 5Z" fill="currentColor" />
    </svg>
  );
}

function ChevronIcon({ up }: { up: boolean }) {
  return (
    <svg viewBox="0 0 14 14" fill="none" aria-hidden="true">
      <path
        d={up ? "m3.5 8.5 3.5-3.5 3.5 3.5" : "m3.5 5.5 3.5 3.5 3.5-3.5"}
        stroke="currentColor"
        strokeWidth="1.75"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
    </svg>
  );
}

/* ----------------------------------------------------------------------- */

export function OrdersWindow() {
  const core = useAppCore();
  const { boundaries, t } = core;
  const rootRef = useRef<HTMLDivElement>(null);
  const fallbackFocus = () =>
    rootRef.current?.querySelector<HTMLElement>(
      '.orders-actions button:not(:disabled), .orders-actions [role="radio"][tabindex="0"]',
    ) ?? null;

  const [catalog, setCatalog] = useState<OrderDefDto[]>([]);
  const [state, setState] = useState<OrderTrackerState | null>(null);
  // Battle-elapsed ms the cards and the canvas show: the grid second, or the
  // live reading an activation brought. It changes about once per second, and
  // not at all before the battle starts. The ref is for the draws, which do
  // not wait for a render.
  const [elapsed, setElapsed] = useState(0);
  const elapsedRef = useRef(0);
  const advance = useCallback((next: number) => {
    elapsedRef.current = forwardElapsed(elapsedRef.current, next);
    setElapsed(elapsedRef.current);
  }, []);
  // The last grid second that called for no reading, and its match: where the
  // cards and the canvas stay while the match waits for the time.
  const sureRef = useRef<{ epoch: number; elapsed: number } | null>(null);
  const stay = useCallback(({ match, resolved }: OrderTrackerState) => {
    const sure = sureRef.current;
    if (sure?.epoch !== match.epoch)
      sureRef.current = { epoch: match.epoch, elapsed: loggedUntil(resolved) };
    elapsedRef.current = sureRef.current!.elapsed;
    setElapsed(elapsedRef.current);
  }, []);
  // One question at a time, on screen for as long as it applies: the match can
  // change under it (another tab or window, a clock put right).
  const [question, setQuestion] = useState<OrderQuestion | null>(null);
  const asked =
    question && state && questionApplies(question, state) ? question : null;
  // Gone, it does not come back with its reason.
  useEffect(() => {
    if (question && !asked) setQuestion(null);
  }, [question, asked]);
  const answered = () => setQuestion(null);
  // Freeze the palette order when the window opens so a new activation
  // cannot move tiles under the pointer until the next opening.
  const [recentSnapshot, setRecentSnapshot] = useState<Record<Side, number[]>>({
    us: [],
    enemy: [],
  });

  const byId = useMemo(() => new Map(catalog.map((o) => [o.id, o])), [catalog]);
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const clockRef = useRef<HTMLSpanElement>(null);
  const phaseRef = useRef<HTMLSpanElement>(null);
  const clockBoxRef = useRef<HTMLDivElement>(null);
  // Floating copy of the clock for the stacked layouts, where the page
  // scrolls the header away while the user works the palettes.
  const miniRef = useRef<HTMLDivElement>(null);
  const miniPhaseRef = useRef<HTMLSpanElement>(null);
  const miniClockRef = useRef<HTMLSpanElement>(null);
  const stateRef = useRef<OrderTrackerState | null>(null);
  stateRef.current = state;
  // The battle clock of the last drawn frame: pointer/touch handlers
  // hit-test against exactly the clock the draw stacked the label blocks
  // with (the stacking reserves the activation-stamp row only while the
  // stamp is visible).
  const drawnElapsedRef = useRef(0);
  // The current grid frame's display instant (1 Hz grid, `frameTick`).
  const gridNowRef = useRef<number | null>(null);
  const tRef = useRef<Translate>(t);
  tRef.current = t;
  const byIdRef = useRef(byId);
  byIdRef.current = byId;

  // Drag state lives in refs: a pointer move redraws the canvas without a
  // React re-render.
  const dragRef = useRef<
    | (TimelineHit & {
        pointerId: number;
        x: number;
        y: number;
        rawStart: number;
        moved: boolean;
      })
    | null
  >(null);
  const dragOverrideRef = useRef<DragOverride | null>(null);
  // The preview of a drop the host has not answered yet.
  const pendingDropRef = useRef<DragOverride | null>(null);
  // Selected timeline order (keyboard / button ±1 s fine-nudge). The drag
  // is pixel-limited (≈1–2 s/px depending on the window height), so the
  // nudge is the path to exact 1-second placement on any screen.
  const [selected, setSelected] = useState<{
    side: Side;
    orderId: number;
    late: boolean;
  } | null>(null);
  const selectedRef = useRef(selected);
  selectedRef.current = selected;
  // `late`: the nudge buttons stand at the top of the column, as the order's
  // own label is at the bottom. Settled here and at a drop, so that they do
  // not leave the finger while it nudges.
  const select = useCallback((side: Side, orderId: number) => {
    const start = stateRef.current?.resolved.find(
      (r) => r.side === side && r.orderId === orderId,
    )?.prepStartMs;
    setSelected({
      side,
      orderId,
      late: (start ?? 0) > BATTLE_DURATION_MS * 0.6,
    });
  }, []);

  /* -- on-demand canvas renderer ------------------------------------------ */

  const rafRef = useRef(0);
  const drawRef = useRef<(animate: boolean) => void>(() => {});
  const invalidate = useCallback(() => {
    // Minimised on the desktop: the grid loop draws once it is back.
    if (isParkedWindow("orders")) return;
    // A hidden page gets no animation frames (WebKit pauses rAF for an
    // occluded window), so a change there draws at once, without the
    // easing: window previews and the first visible frame stay current.
    if (document.visibilityState === "hidden") {
      drawRef.current(false);
      return;
    }
    if (rafRef.current) return;
    rafRef.current = requestAnimationFrame(() => {
      rafRef.current = 0;
      drawRef.current(true);
    });
  }, []);
  useEffect(() => {
    drawRef.current = (animate) => {
      const s = stateRef.current;
      const canvas = canvasRef.current;
      if (!s || !canvas || (gridNowRef.current ?? utcNowMs()) === null) return;
      // The cards' reading, not the last grid second: an order just logged
      // was "Queued 0:00" here while its card said "Casting".
      const e = elapsedRef.current;
      drawnElapsedRef.current = e;
      const animating = drawTimeline(
        canvas,
        byIdRef.current,
        s.resolved,
        e,
        tRef.current,
        dragOverrideRef.current,
        selectedRef.current,
      );
      if (animating && animate) invalidate();
    };
    return () => {
      if (rafRef.current) cancelAnimationFrame(rafRef.current);
      rafRef.current = 0;
    };
  }, [invalidate]);

  // Put the dragged order back and forget the gesture: its release finds no
  // drag and sends nothing. A drop still on its way keeps its own preview.
  const cancelDrag = useCallback(() => {
    const drag = dragRef.current;
    if (!drag) return;
    dragRef.current = null;
    dragOverrideRef.current = pendingDropRef.current;
    const canvas = canvasRef.current;
    if (canvas) {
      canvas.style.cursor = "default";
      if (canvas.hasPointerCapture?.(drag.pointerId))
        canvas.releasePointerCapture(drag.pointerId);
    }
    invalidate();
  }, [invalidate]);

  // Every action belongs to the match on screen when the player made it.
  const act = useCallback(async (action: OrderAction): Promise<boolean> => {
    const s = stateRef.current;
    if (!s || s.match.phase === "ended") return false;
    try {
      return await ordersController().act(action, s.match.epoch);
    } catch (err) {
      reportFailure(err);
      return false;
    }
  }, []);

  const startNewMatch = () => {
    answered();
    setSelected(null);
    const epoch = stateRef.current?.match.epoch;
    if (epoch === undefined) return;
    ordersController().newMatch(epoch).catch(reportFailure);
  };

  // Header clock: written straight into two text nodes, only on change.
  const paintHeader = useCallback(() => {
    const match = stateRef.current?.match;
    const now = gridNowRef.current;
    if (!match || now === null) return;
    const h = matchHeader(match, now);
    const label = tRef.current(`order_phase_${h.phase}`);
    const digits =
      h.remaining === null ? "-:--" : formatSecondsClock(h.remaining);
    const mini = miniRef.current;
    // The floating copy is written only while it shows (it is display:none
    // in the wide layout and hidden while the header clock is in view).
    const targets = [
      [clockBoxRef.current, phaseRef.current, clockRef.current],
      ...(mini && mini.dataset.show !== undefined
        ? [
            [
              mini.querySelector<HTMLElement>(".orders-clock"),
              miniPhaseRef.current,
              miniClockRef.current,
            ] as const,
          ]
        : []),
    ] as const;
    for (const [box, phase, clock] of targets) {
      if (box && box.dataset.phase !== h.phase) box.dataset.phase = h.phase;
      if (phase && phase.textContent !== label) phase.textContent = label;
      if (clock && clock.textContent !== digits) clock.textContent = digits;
    }
  }, []);

  // Show the floating clock only while the header clock is out of view.
  // A sticky header (desktop window) never leaves, so it never shows there;
  // CSS keeps it off in the wide layout altogether.
  const hasState = state !== null;
  const topEdge = useTopEdge();
  const drawn = core.ready && hasState;
  useEffect(() => {
    if (!drawn) return;
    void api()
      .then((b) => b.window_ready?.())
      .catch((err) => console.error("window not ready", err));
  }, [drawn]);
  useEffect(() => {
    const target = clockBoxRef.current;
    const mini = miniRef.current;
    if (!target || !mini || typeof IntersectionObserver !== "function") return;
    const io = new IntersectionObserver(
      ([entry]) => {
        if (entry.isIntersecting) {
          delete mini.dataset.show;
        } else {
          mini.dataset.show = "";
          paintHeader();
        }
      },
      // Under a notice at the top edge it is out of view, too.
      { rootMargin: `${-topEdge}px 0px 0px` },
    );
    io.observe(target);
    return () => io.disconnect();
  }, [hasState, paintHeader, topEdge]);

  // One loop on the core frame grid at 1 Hz: the battle clock only changes
  // on whole seconds. It re-aligns on clock re-anchors and when the window
  // becomes visible again (startFrameLoop handles both). Minimised on the
  // desktop it stops, next to a game: nothing here has to happen unseen, and
  // the first frame back and the check below bring everything up to date.
  useEffect(() => {
    const grid = {
      tickGrid(now: number, fps: number) {
        const tick = frameTick(now, 0, fps);
        gridNowRef.current = tick.renderMs;
        paintHeader();
        const match = stateRef.current?.match;
        if (match) {
          if (!match.waiting) advance(matchElapsedMs(match, tick.renderMs));
          const visible = document.visibilityState !== "hidden";
          if (matchNeedsReading(match, tick.renderMs, visible))
            ordersController().refresh().catch(reportFailure);
          else
            sureRef.current = {
              epoch: match.epoch,
              elapsed: elapsedRef.current,
            };
        }
        invalidate();
        return tick.waitMs;
      },
    };
    const host = browserFrameLoopHost(utcNowMs, onAnchor);
    let stop: (() => void) | null = null;
    const follow = () => {
      stop?.();
      stop = isParkedWindow("orders") ? null : startFrameLoop(grid, 1, host);
    };
    follow();
    const off = onWindowHidden(follow);
    return () => {
      off();
      stop?.();
    };
  }, [advance, invalidate, paintHeader]);

  // Anything the drawing depends on that is not the clock: redraw once.
  // The cards take the live clock here, not the last grid frame's second:
  // an order just logged is stamped at the live clock, and against the
  // grid second (up to 1 s earlier) it read "Queued · starts in 0:00"
  // until the next step. The grid loop only moves `elapsed` forward.
  useEffect(() => {
    paintHeader();
    const now = Math.max(gridNowRef.current ?? -1, utcNowMs() ?? -1);
    if (state?.match.waiting) stay(state);
    else if (state && now >= 0) advance(matchElapsedMs(state.match, now));
    invalidate();
  }, [t, state, selected, catalog, advance, stay, invalidate, paintHeader]);

  useEffect(() => {
    const canvas = canvasRef.current;
    const disposers: (() => void)[] = [];
    if (canvas && typeof ResizeObserver !== "undefined") {
      const ro = new ResizeObserver(() => invalidate());
      ro.observe(canvas);
      disposers.push(() => ro.disconnect());
    }
    // Theme flips (incl. an OS flip under "system", which theme.ts maps to
    // a data-theme change) re-read the palette on the next draw.
    const mo = new MutationObserver(() => {
      invalidateTimelineColors();
      invalidate();
    });
    mo.observe(document.documentElement, {
      attributes: true,
      attributeFilter: ["data-theme", "lang"],
    });
    disposers.push(() => mo.disconnect());
    // The UI faces load per script on first use (unicode-range): repaint
    // once they arrive so canvas labels leave the fallback face.
    const fonts = (document as Document & { fonts?: FontFaceSet }).fonts;
    if (fonts && typeof fonts.addEventListener === "function") {
      const onFonts = () => invalidate();
      fonts.addEventListener("loadingdone", onFonts);
      disposers.push(() => fonts.removeEventListener("loadingdone", onFonts));
    }
    onTimelineIconLoad(invalidate);
    disposers.push(() => onTimelineIconLoad(null));
    return () => disposers.forEach((d) => d());
  }, [invalidate, state !== null]); // eslint-disable-line react-hooks/exhaustive-deps

  useEffect(() => {
    let cancelled = false;
    let retryTimer: number | undefined;
    // A failed bootstrap (e.g. the catalogue not being readable yet) must
    // not strand the "loading" state forever - retry with a short delay.
    const load = () => {
      ordersController()
        .open()
        .then((opened) => {
          if (cancelled) return;
          setCatalog(opened.catalog);
          setState(opened.state);
          setRecentSnapshot({
            us: opened.state.prefs.us.recent,
            enemy: opened.state.prefs.enemy.recent,
          });
        })
        .catch(() => {
          if (!cancelled) retryTimer = window.setTimeout(load, 2_000);
        });
    };
    load();
    const off = ordersController().subscribe((s) => {
      // Point the draw at the accepted state synchronously, before React's
      // async re-render commits it. This is what kills the drag "shadow"
      // flash: with the override still set, the worst frame that can be
      // drawn is (new state + preview≈new), which looks correct - never
      // (stale state + no override), which drew the order back at its
      // original spot for a frame. The preview is then dropped on the move's
      // promise (see onCanvasPointerUp).
      const prev = stateRef.current;
      stateRef.current = s;
      // A match that ended (or gave way to the next) takes no more drops.
      if (s.match.phase === "ended" || s.match.epoch !== prev?.match.epoch)
        cancelDrag();
      setState(s);
      // Step the status cards in the same render as the new state: an order
      // just logged was stamped at the authority's clock (its activation
      // instant), and against the last grid second, or a display clock a
      // calibration behind it, the card painted "Queued · starts in 0:00"
      // for a frame. A redo re-adds a past activation: no effect. An order
      // queued behind a busy side is stamped at that side's busy-until (the
      // future), not at the authority's clock: it never moves the cards.
      if (s.match.waiting) stay(s);
      else {
        const now = utcNowMs();
        const live = now === null ? 0 : matchElapsedMs(s.match, now);
        const had = new Set(
          prev?.resolved.map((r) => `${r.side}:${r.orderId}`),
        );
        const fresh = s.resolved.filter(
          (r) => !had.has(`${r.side}:${r.orderId}`),
        );
        advance(Math.max(live, loggedUntil(s.resolved, fresh)));
      }
      invalidate();
    });
    return () => {
      cancelled = true;
      if (retryTimer !== undefined) window.clearTimeout(retryTimer);
      off();
    };
  }, [advance, cancelDrag, invalidate, stay]);

  // The host chose another battle, or the window came back from the
  // background: check which match this is.
  useEffect(() => {
    const check = () => {
      if (stateRef.current && document.visibilityState !== "hidden")
        ordersController().refresh().catch(reportFailure);
    };
    check();
    document.addEventListener("visibilitychange", check);
    return () => document.removeEventListener("visibilitychange", check);
  }, [boundaries]);

  // Undo / redo keyboard shortcuts, Ctrl or Cmd (no confirm - they are
  // their own undo).
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      // An open menu or dialog owns the keys, and a drag the state.
      if (dragRef.current || surfaceOpen()) return;
      const type = historyShortcut(e);
      if (!type) return;
      e.preventDefault();
      void act({ type });
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [act]);

  // ±1 s fine-nudge of the selected order. ↑ = earlier (toward battle
  // start), ↓ = later. The model clamps to the no-overlap band, so a 1 s
  // nudge against a back-to-back neighbour is a harmless no-op.
  const nudge = useCallback(
    (deltaMs: number) => {
      const sel = selectedRef.current;
      // A relative step: nudges queue while the host answers, and each one
      // moves the order from where the one before it left it.
      if (!sel) return;
      const { side, orderId } = sel;
      void act({ type: "nudge", side, orderId, deltaMs });
    },
    [act],
  );

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      // Escape during a drag puts the order back, wherever the focus is.
      if (e.key === "Escape" && dragRef.current) {
        e.preventDefault();
        cancelDrag();
        return;
      }
      // Don't hijack arrows while a form control is focused — the palette
      // has a search <input> and a category picker (the shared Select,
      // which also stops its own key events) that own ↑/↓.
      const target = e.target;
      if (
        target instanceof HTMLInputElement ||
        target instanceof HTMLSelectElement ||
        target instanceof HTMLTextAreaElement ||
        (target instanceof Element &&
          target.closest('[role="combobox"], [role="listbox"]'))
      )
        return;
      if (dragRef.current || surfaceOpen()) return;
      if (e.key === "Escape" && selectedRef.current) {
        setSelected(null);
        return;
      }
      if (e.key !== "ArrowUp" && e.key !== "ArrowDown") return;
      if (!selectedRef.current) return;
      e.preventDefault();
      // A held key would fill the undo history with one-second steps.
      if (!e.repeat) nudge(e.key === "ArrowUp" ? -1000 : 1000);
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [cancelDrag, nudge]);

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
      if (!s || s.match.phase === "ended" || e.touches.length !== 1) return;
      const rect = canvas.getBoundingClientRect();
      const t = e.touches[0];
      const hit = hitTestTimeline(
        canvas,
        s.resolved,
        t.clientX - rect.left,
        t.clientY - rect.top,
        drawnElapsedRef.current,
      );
      if (hit) e.preventDefault();
    };
    canvas.addEventListener("touchstart", onTouchStart, { passive: false });
    return () => canvas.removeEventListener("touchstart", onTouchStart);
  }, [timelineMounted]);

  const onCanvasPointerDown = (e: React.PointerEvent<HTMLCanvasElement>) => {
    // Only the primary pointer's main button drags (a right click opens a
    // menu; a second finger must not take over the first one's drag).
    if (!e.isPrimary || e.button !== 0) return;
    const s = stateRef.current;
    const canvas = e.currentTarget;
    if (!s || s.match.phase === "ended") return;
    const { px, py } = canvasPoint(e);
    const hit = hitTestTimeline(
      canvas,
      s.resolved,
      px,
      py,
      drawnElapsedRef.current,
    );
    if (!hit) {
      setSelected(null);
      return;
    }
    try {
      canvas.setPointerCapture(e.pointerId);
    } catch {
      // A pointer that already ended has no active id. Continue the
      // drag without capture.
    }
    dragRef.current = {
      pointerId: e.pointerId,
      x: e.clientX,
      y: e.clientY,
      ...hit,
      rawStart: 0,
      moved: false,
    };
    // Grabbing also selects, so the ±1 s nudge targets it.
    select(hit.side, hit.orderId);
    canvas.style.cursor = "grab";
  };

  const onCanvasPointerMove = (e: React.PointerEvent<HTMLCanvasElement>) => {
    const s = stateRef.current;
    const canvas = e.currentTarget;
    if (!s) return;
    const { px, py } = canvasPoint(e);
    const drag = dragRef.current;
    if (drag && drag.pointerId !== e.pointerId) return;
    if (!drag) {
      if (e.pointerType !== "mouse" || s.match.phase === "ended") return;
      canvas.style.cursor = hitTestTimeline(
        canvas,
        s.resolved,
        px,
        py,
        drawnElapsedRef.current,
      )
        ? "grab"
        : "default";
      return;
    }
    if (
      !drag.moved &&
      Math.hypot(e.clientX - drag.x, e.clientY - drag.y) < DRAG_THRESHOLD_PX
    )
      return;
    canvas.style.cursor = "grabbing";
    const { rawStart, blockY } = dragAtCanvasY(canvas, drag, py);
    if (
      drag.moved &&
      rawStart === drag.rawStart &&
      blockY === dragOverrideRef.current?.blockY
    )
      return;
    const layout = computeDragLayout(
      s.resolved,
      drag.side,
      drag.orderId,
      rawStart,
      byIdRef.current,
    );
    if (!layout) return;
    drag.rawStart = rawStart;
    drag.moved = true;
    dragOverrideRef.current = {
      side: drag.side,
      draggedOrderId: drag.orderId,
      blockY,
      draggedActivatedMs: layout.draggedActivatedMs,
      moves: layout.moves,
    };
    invalidate();
  };

  const onCanvasPointerUp = (e: React.PointerEvent<HTMLCanvasElement>) => {
    const drag = dragRef.current;
    if (!drag || drag.pointerId !== e.pointerId) return;
    const drop = dragOverrideRef.current;
    if (!drag.moved || !drop || e.type !== "pointerup") {
      cancelDrag();
      return;
    }
    dragRef.current = null;
    e.currentTarget.style.cursor = "default";
    pendingDropRef.current = drop;
    // Drop the preview once the move settles. On success the subscriber has
    // already pointed stateRef at the accepted state (which matches the
    // preview), so clearing here lands on (new state, no override) with no
    // flash; on rejection the position is unchanged, so reverting to it is
    // invisible too. A second drag may be under way by then: only this
    // drop's own preview goes. The raw drag target goes to the model, which
    // decides swap vs. clamp itself.
    void act({
      type: "move",
      side: drag.side,
      orderId: drag.orderId,
      elapsedMs: drag.rawStart,
    }).then(() => {
      if (pendingDropRef.current === drop) pendingDropRef.current = null;
      if (dragOverrideRef.current === drop) dragOverrideRef.current = null;
      const sel = selectedRef.current;
      if (sel?.side === drag.side && sel.orderId === drag.orderId)
        select(drag.side, drag.orderId);
      invalidate();
    });
  };

  // Tiles logging their order, or just done: until when to ignore them.
  const settlingRef = useRef(new Map<string, number>());

  // Stable across renders (reads the latest state from the ref) so the
  // memoised palettes skip the once-per-second status re-render.
  const onTileClick = useCallback(
    (side: Side, order: OrderDefDto) => {
      const s = stateRef.current;
      if (!s || s.match.phase === "ended") return;
      const settling = settlingRef.current;
      const key = `${s.match.epoch}:${side}:${order.id}`;
      if (performance.now() < (settling.get(key) ?? 0)) return;
      const isActive = s.active.some(
        ([sd, id]) => sd === side && id === order.id,
      );
      if (isActive) {
        // Cancelling an active order requires confirmation — its
        // clicked-at time is unrecoverable.
        setQuestion({
          kind: "remove",
          epoch: s.match.epoch,
          side,
          orderId: order.id,
        });
        return;
      }
      if (s.blocked[side].includes(order.id)) return;
      settling.set(key, Infinity);
      void act({ type: "activate", side, orderId: order.id }).then((ok) => {
        if (ok) settling.set(key, performance.now() + RECLICK_MS);
        else settling.delete(key);
      });
    },
    [act],
  );

  if (!state) {
    // Bootstrap in flight — name the state instead of a blank window.
    return <div className="orders-loading">{t("order_loading")}</div>;
  }

  const ended = state.match.phase === "ended";
  const phase = state.match.waiting ? "waiting" : state.match.phase;
  const layout = state.prefs.layout;
  const newMatch = t("order_new_match");
  const { epoch } = state.match;
  const logged = [...state.resolved].sort(
    (a, b) => a.prepStartMs - b.prepStartMs || a.seq - b.seq,
  );
  const indicators = modifierIndicators(state.resolved, byId, elapsed);

  return (
    <div ref={rootRef} className="orders-root" data-match={phase}>
      {/* header — live battle clock dead-centre, history + clear right */}
      <header className="orders-header">
        <div className="orders-title">
          <h1>{t("order_tracker_title")}</h1>
          <p>{t("order_tracker_subtitle")}</p>
        </div>
        <div
          ref={clockBoxRef}
          className="orders-clock"
          role="timer"
          aria-live="off"
        >
          <span ref={phaseRef} className="orders-phase" />
          <span ref={clockRef} className="timer-digits orders-clock-digits" />
        </div>
        <div className="orders-actions">
          <Segmented<OrderLayout>
            label={t("order_layout")}
            value={layout}
            options={[
              { value: "tiles", label: t("order_layout_tiles") },
              { value: "list", label: t("order_layout_list") },
            ]}
            onChange={(next) => {
              if (layout !== next) ordersController().setLayout(next);
            }}
          />
          <div className="orders-history" role="group">
            <button
              className="orders-iconbtn"
              title={`${t("order_undo")} (${UNDO_KEYS})`}
              aria-label={t("order_undo")}
              disabled={!state.canUndo}
              onClick={() => void act({ type: "undo" })}
            >
              <UndoIcon />
            </button>
            <button
              className="orders-iconbtn"
              title={`${t("order_redo")} (${REDO_KEYS})`}
              aria-label={t("order_redo")}
              disabled={!state.canRedo}
              onClick={() => void act({ type: "redo" })}
            >
              <RedoIcon />
            </button>
          </div>
          {ended || state.match.next ? (
            <button
              className="btn btn-primary orders-clear"
              // The match is over: nothing left to lose. A match still on
              // (its battle time was changed) asks first.
              onClick={
                ended
                  ? startNewMatch
                  : () => setQuestion({ kind: "new", epoch })
              }
            >
              {newMatch}
            </button>
          ) : (
            <button
              className="btn orders-clear"
              disabled={state.active.length === 0}
              onClick={() => setQuestion({ kind: "clear", epoch })}
            >
              {t("order_clear_all")}
            </button>
          )}
        </div>
      </header>
      <div ref={miniRef} className="orders-miniclock" aria-hidden="true">
        <div className="orders-clock">
          <span ref={miniPhaseRef} className="orders-phase" />
          <span
            ref={miniClockRef}
            className="timer-digits orders-clock-digits"
          />
        </div>
      </div>

      <div className="orders-body">
        <div className="orders-palettes">
          {SIDES.map((side) => (
            <Palette
              key={side}
              side={side}
              t={t}
              catalog={catalog}
              byId={byId}
              layout={layout}
              state={state}
              recentSnapshot={recentSnapshot[side]}
              onTileClick={onTileClick}
            />
          ))}
        </div>
        <div className="orders-right">
          <div className="orders-status">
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
          >
            {/* The bars for the keyboard and screen readers: focus selects
                (the canvas draws the ring), the arrows nudge. */}
            <ul className="orders-logged" aria-label={t("order_move_hint")}>
              {logged.map((r) => (
                <li key={`${r.side}:${r.orderId}`}>
                  <button onFocus={() => select(r.side, r.orderId)}>
                    {t(r.side === "us" ? "order_side_us" : "order_side_enemy")}{" "}
                    <span lang="ja">
                      {byId.get(r.orderId)?.nameJa ?? r.orderId}
                    </span>{" "}
                    {battleClockAt(r.prepStartMs)}
                  </button>
                </li>
              ))}
            </ul>
            {selected && !ended && (
              <div
                className="orders-nudge"
                data-side={selected.side}
                data-late={selected.late || undefined}
              >
                <button
                  title={t("order_nudge_earlier")}
                  aria-label={t("order_nudge_earlier")}
                  onClick={() => nudge(-1000)}
                >
                  <ChevronIcon up />1 s
                </button>
                <span className="sep" />
                <button
                  title={t("order_nudge_later")}
                  aria-label={t("order_nudge_later")}
                  onClick={() => nudge(1000)}
                >
                  <ChevronIcon up={false} />1 s
                </button>
              </div>
            )}
          </TimelineCanvas>
          <div className="orders-hint">
            <ArrowText text={t("order_move_hint")} />
          </div>
        </div>
      </div>

      {/* cancel-confirm modal */}
      <Modal
        open={asked?.kind === "remove"}
        onClose={answered}
        fallbackFocus={fallbackFocus}
      >
        {asked?.kind === "remove" && (
          <ConfirmCancel
            t={t}
            orderName={byId.get(asked.orderId)?.nameJa ?? String(asked.orderId)}
            onKeep={answered}
            onRemove={() => {
              const { side, orderId } = asked;
              void act({ type: "remove", side, orderId });
              answered();
            }}
          />
        )}
      </Modal>

      {/* clear-all confirm modal — every clicked-at time is lost at once */}
      <Modal
        open={asked?.kind === "clear"}
        onClose={answered}
        fallbackFocus={fallbackFocus}
      >
        <div className="orders-modal">
          <ModalTitle>{t("order_clear_confirm_title")}</ModalTitle>
          <ModalDescription>
            {t("order_clear_confirm_body", UNDO_KEYS)}
          </ModalDescription>
          <div className="orders-modal-actions">
            <ModalCancel className="btn" onClick={answered}>
              {t("order_cancel_confirm_no")}
            </ModalCancel>
            <ModalAction
              className="btn btn-danger"
              onClick={() => {
                void act({ type: "clear" });
                answered();
              }}
            >
              {t("order_clear_all")}
            </ModalAction>
          </div>
        </div>
      </Modal>

      {/* leaving a match that is still on: its log and history go */}
      <Modal
        open={asked?.kind === "new"}
        onClose={answered}
        fallbackFocus={fallbackFocus}
      >
        <div className="orders-modal">
          <ModalTitle>{newMatch}</ModalTitle>
          <ModalDescription>{t("order_clear_confirm_title")}</ModalDescription>
          <div className="orders-modal-actions">
            <ModalCancel className="btn" onClick={answered}>
              {t("order_cancel_confirm_no")}
            </ModalCancel>
            <ModalAction className="btn btn-danger" onClick={startNewMatch}>
              {newMatch}
            </ModalAction>
          </div>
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
  // The name is Japanese on every locale: split the sentence around it so
  // only the name takes the ja stack.
  const mark = "\uE000";
  const [before, after = ""] = t(
    "order_cancel_confirm_body",
    mark,
    UNDO_KEYS,
  ).split(mark);
  // Native button activation (Enter/Space on the focused button) is the
  // whole keyboard story — identical to the clear-all modal.
  return (
    <div className="orders-modal">
      <ModalTitle>{t("order_cancel_confirm_title")}</ModalTitle>
      <ModalDescription>
        {before}
        <span lang="ja">{orderName}</span>
        {after}
      </ModalDescription>
      <div className="orders-modal-actions">
        <ModalCancel className="btn" onClick={onKeep}>
          {t("order_cancel_confirm_no")}
        </ModalCancel>
        <ModalAction className="btn btn-danger" onClick={onRemove}>
          {t("order_cancel_confirm_yes")}
        </ModalAction>
      </div>
    </div>
  );
}

/* ----------------------------------------------------------------------- */

/** "activates at 13:59": its words may be cut short, the time never is. */
function ActivatesAt(props: { remainingMs: number; t: Translate }) {
  const time = formatSecondsClock(props.remainingMs);
  const [before, after] = props.t("order_activates_at", time).split(time);
  return (
    <span className="fire">
      {before && <span>{before}</span>}
      <b>{time}</b>
      {after && <span>{after}</span>}
    </span>
  );
}

function StatusCard(props: {
  side: Side;
  t: Translate;
  state: OrdersState;
  byId: Map<number, OrderDefDto>;
  elapsed: number;
  indicators: { icon: string; name: string }[];
}) {
  const { side, t, state, byId, elapsed, indicators } = props;
  const { current, upcoming } = sideStatus(state.resolved, side, elapsed);

  let icon: string | null = null;
  let name: React.ReactNode;
  let detail: React.ReactNode[];
  let progress: {
    phase: "casting" | "active";
    key: string;
    to: number;
  } | null = null;
  if (current) {
    const order = byId.get(current.orderId);
    icon = order ? iconUrl(order.icon) : null;
    name = <span lang="ja">{order?.nameJa ?? String(current.orderId)}</span>;
    const phase = phaseAt(current, elapsed);
    const casting = phase === "casting";
    const status = casting
      ? `${t("order_casting")} ${formatSecondsClock(remainingInPhaseMs(current, elapsed))}`
      : `${t("order_active")} ${formatSecondsClock(effectRemainingMs(current, elapsed))}`;
    // While casting, also pin the battle-clock activation moment - the
    // fixed target players micro-adjust against. It leads the second line
    // (before the end time) rather than trailing the countdown, where a
    // half-width card ellipsised exactly the digits that matter; the card
    // stays name + two lines, so the timeline never jumps down while an
    // order casts. `activationRemainingMs` owns the never-fires edge cases
    // (2:00 cap mid-prepare, no prep).
    const castingActivation = activationRemainingMs(current);
    // An instant order frees its slot when it fires. A second, identical
    // "ends at" stamp would suggest that the change also expires then.
    const effectDetail =
      current.isPersistent || current.isModifier
        ? instantKind(current, t)
        : t(
            "order_ends_at",
            formatSecondsClock(BATTLE_DURATION_MS - current.effectEndMs),
          );
    detail = [
      <b>{status}</b>,
      casting && castingActivation !== null ? (
        // Two pieces that wrap independently inside a one-line box: when
        // the card is too narrow for both, the end time drops out whole
        // (onto the clipped second row) instead of ellipsising mid-number.
        <span className="orders-card-pair">
          <ActivatesAt remainingMs={castingActivation} t={t} />
          <span>{` · ${effectDetail}`}</span>
        </span>
      ) : (
        effectDetail
      ),
    ];
    // Progress through the current phase, stepped once per battle second
    // with a short ease (CSS transition). A 1 s linear glide looked smoother
    // but kept the compositor drawing 60 frames a second for the whole
    // battle; the step costs a few frames per second.
    const [from, to] = casting
      ? [current.prepStartMs, Math.min(current.prepEndMs, current.effectEndMs)]
      : [current.prepEndMs, current.effectEndMs];
    if (to > from) {
      progress = {
        phase: casting ? "casting" : "active",
        key: `${current.orderId}:${phase}`,
        to: Math.min(Math.max((elapsed - from) / (to - from), 0), 1),
      };
    }
  } else if (upcoming) {
    const order = byId.get(upcoming.orderId);
    icon = order ? iconUrl(order.icon) : null;
    name = (
      <>
        {`${t("order_next_label")}: `}
        <span lang="ja">{order?.nameJa ?? upcoming.orderId}</span>
      </>
    );
    detail = [
      `${t("order_queued")} · ${t("order_starts_in", formatSecondsClock(upcoming.prepStartMs - elapsed))}`,
    ];
    const upcomingActivation = activationRemainingMs(upcoming);
    if (upcomingActivation !== null) {
      detail.push(<ActivatesAt remainingMs={upcomingActivation} t={t} />);
    }
  } else {
    name = t("order_current_none");
    detail = [];
  }

  return (
    <div
      className="card orders-card"
      data-side={side}
      data-idle={current || upcoming ? undefined : ""}
    >
      <div className="orders-card-side">
        {t(side === "us" ? "order_side_us" : "order_side_enemy")}
      </div>
      <div className="orders-card-row">
        <div className="orders-card-icon">
          {icon && <img src={icon} alt="" draggable={false} />}
        </div>
        <div className="orders-card-text">
          <div className="orders-card-name">{name}</div>
          {/* Always both lines, empty at rest: the card keeps one height, so
              the timeline under it never moves. */}
          {[0, 1].map((i) => (
            <div key={i} className="orders-card-detail">
              {detail[i]}
            </div>
          ))}
        </div>
      </div>
      {indicators.length > 0 && (
        <div className="orders-card-mods">
          {indicators.map((ind, i) => (
            <img
              key={i}
              src={iconUrl(ind.icon)}
              alt={ind.name}
              title={ind.name}
              draggable={false}
            />
          ))}
        </div>
      )}
      {progress && (
        <div className="orders-progress" data-phase={progress.phase}>
          <ProgressFill key={progress.key} to={progress.to} />
        </div>
      )}
    </div>
  );
}

/** Phase progress fill. Mounted at the current value without a transition
 * (a new phase must not sweep back from the previous one), then each
 * once-per-second update glides over the following second. */
function ProgressFill({ to }: { to: number }) {
  const ref = useRef<HTMLElement>(null);
  const mounted = useRef(false);
  useEffect(() => {
    const el = ref.current;
    if (!el) return;
    if (!mounted.current) {
      el.style.transition = "none";
      el.style.transform = `scaleX(${to})`;
      void el.offsetWidth;
      el.style.transition = "";
      mounted.current = true;
      return;
    }
    el.style.transform = `scaleX(${to})`;
  }, [to]);
  return <i ref={ref} />;
}

/* ----------------------------------------------------------------------- */

const NOT_MARKED: ReadonlySet<number> = new Set();

/** The order named by the tile an event landed on. */
function tileOrder(
  target: EventTarget,
  byId: ReadonlyMap<number, OrderDefDto>,
): OrderDefDto | undefined {
  const tile =
    target instanceof Element
      ? target.closest<HTMLElement>(".orders-tile")
      : null;
  return tile ? byId.get(Number(tile.dataset.id)) : undefined;
}

/** The tile a mouse event enters or leaves (none: a move inside it). */
function crossedTile(e: React.MouseEvent): Element | null {
  const tile = (e.target as Element).closest(".orders-tile");
  return tile &&
    !(e.relatedTarget instanceof Node && tile.contains(e.relatedTarget))
    ? tile
    : null;
}

/** The scroll counts as over this long after its last event. */
const SCROLL_REST_MS = 120;

/**
 * Which tile of a palette its footer explains, over both its grids: the last
 * one the mouse entered or the focus reached. When the mouse leaves it is the
 * tile reached by keyboard, and when the focus leaves the one the mouse still
 * rests on.
 * Tiles moving under a resting pointer are not hovers: while the list scrolls
 * nothing new is explained, and once it rests the tile under the pointer is, or
 * the one reached by keyboard.
 * Returns the handlers of the element that holds the grids.
 */
function useExplainedTile(
  listRef: React.RefObject<HTMLDivElement | null>,
  byId: ReadonlyMap<number, OrderDefDto>,
  setLine: (o: OrderDefDto | null) => void,
  /** The orders that have a tile now. */
  tiles: ReadonlySet<number>,
) {
  const mouseOn = useRef<Element | null>(null);
  const scroll = useRef({ timer: 0, missed: false });
  const shown = useRef<OrderDefDto | null>(null);
  const show = useCallback(
    (o: OrderDefDto | null) => setLine((shown.current = o)),
    [setLine],
  );
  const handlers = useMemo(() => {
    const orderOf = (tile: Element | null | undefined) =>
      (tile && tileOrder(tile, byId)) ?? null;
    // A tile a filter took away says nothing when the mouse leaves it.
    const hovered = () =>
      orderOf(mouseOn.current?.isConnected ? mouseOn.current : null);
    const focused = () =>
      orderOf(
        listRef.current?.querySelector(":root[data-keys] .orders-tile:focus"),
      );
    const onHover = () => {
      if (scroll.current.timer) scroll.current.missed = true;
      else show(hovered() ?? focused());
    };
    return {
      onRest: () => show(hovered() ?? focused()),
      props: {
        onMouseOver: (e: React.MouseEvent) => {
          const tile = crossedTile(e);
          if (!tile) return;
          mouseOn.current = tile;
          onHover();
        },
        onMouseOut: (e: React.MouseEvent) => {
          if (!crossedTile(e)) return;
          mouseOn.current = null;
          onHover();
        },
        onFocus: (e: React.FocusEvent) =>
          show(tileOrder(e.target, byId) ?? hovered()),
        onBlur: () => show(hovered()),
      },
    };
  }, [listRef, byId, show]);
  useEffect(() => {
    const list = listRef.current;
    const st = scroll.current;
    if (!list) return;
    const rest = () => {
      st.timer = 0;
      if (!st.missed) return;
      st.missed = false;
      handlers.onRest();
    };
    const onScroll = () => {
      window.clearTimeout(st.timer);
      st.timer = window.setTimeout(rest, SCROLL_REST_MS);
    };
    list.addEventListener("scroll", onScroll, { passive: true });
    return () => {
      window.clearTimeout(st.timer);
      st.timer = 0;
      list.removeEventListener("scroll", onScroll);
    };
  }, [listRef, handlers]);
  // The line forgets an order whose last tile a filter or the deck took away.
  useEffect(() => {
    if (shown.current && !tiles.has(shown.current.id)) handlers.onRest();
  }, [tiles, handlers]);
  return { props: handlers.props, show };
}

type InfoLine = { show: (order: OrderDefDto | null) => void } | null;

/** The palette's footer: what the hovered or focused order does. It holds
 * that order itself, so moving over the tiles re-renders this line only. */
function PaletteInfo(props: {
  ref: React.Ref<InfoLine>;
  blocked: ReadonlySet<number>;
  t: Translate;
}) {
  const { t } = props;
  const [info, setInfo] = useState<OrderDefDto | null>(null);
  useImperativeHandle(props.ref, () => ({ show: setInfo }), []);
  return (
    <div className="orders-info" aria-live="polite">
      {info ? (
        <>
          {props.blocked.has(info.id) && (
            <span className="orders-info-blocked">
              {t("order_blocked_hint")} ·{" "}
            </span>
          )}
          <b lang="ja">{info.nameJa}</b> · {orderTiming(info, t)} ·{" "}
          <span lang="ja">{info.effectJa}</span>
        </>
      ) : (
        <span className="orders-info-idle">
          {t(COARSE_POINTER ? "order_info_idle_touch" : "order_info_idle")}
        </span>
      )}
    </div>
  );
}

const Palette = memo(function Palette(props: {
  side: Side;
  t: Translate;
  catalog: OrderDefDto[];
  byId: ReadonlyMap<number, OrderDefDto>;
  layout: OrderLayout;
  state: OrderTrackerState;
  recentSnapshot: number[];
  onTileClick: (side: Side, order: OrderDefDto) => void;
}) {
  const { side, t, catalog, byId, state, recentSnapshot, onTileClick } = props;
  const [search, setSearch] = useState("");
  const [category, setCategory] = useState("__all__");
  const infoRef = useRef<InfoLine>(null);
  const listRef = useRef<HTMLDivElement>(null);
  const setInfoLine = useCallback(
    (o: OrderDefDto | null) => infoRef.current?.show(o),
    [],
  );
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
    if (search.trim()) items = items.filter((o) => matchesOrder(o, search));
    // most-recently-used first (snapshot from window open), then newest id
    const rank = (id: number) => {
      const i = recentSnapshot.indexOf(id);
      return i === -1 ? recentSnapshot.length : i;
    };
    return [...items].sort((a, b) => rank(a.id) - rank(b.id) || b.id - a.id);
  }, [catalog, category, search, recentSnapshot]);

  // The state object is new with every push; a tile re-renders only when its
  // own flags change.
  const { active, blocked: blockedIds, prefs } = state;
  const deckIds = prefs[side].deck;
  const deck = useMemo(
    () =>
      deckIds
        .map((id) => byId.get(id))
        .filter((o): o is OrderDefDto => o !== undefined),
    [deckIds, byId],
  );
  const inDeck = useMemo(() => new Set(deckIds), [deckIds]);
  const used = useMemo(
    () => new Set(active.flatMap(([s, id]) => (s === side ? [id] : []))),
    [active, side],
  );
  const blocked = useMemo(
    () => new Set(blockedIds[side].filter((id) => !used.has(id))),
    [blockedIds, side, used],
  );
  const { phase, waiting } = state.match;
  const tiles = useMemo(
    () => new Set([...deck, ...visible].map((o) => o.id)),
    [deck, visible],
  );
  const explained = useExplainedTile(listRef, byId, setInfoLine, tiles);
  const click = useCallback(
    (o: OrderDefDto) => onTileClick(side, o),
    [onTileClick, side],
  );
  const openMenu = useCallback(
    (o: OrderDefDto, x: number, y: number) => setMenu({ x, y, order: o }),
    [],
  );
  const closeMenu = useCallback(() => setMenu(null), []);

  const grid = (orders: OrderDefDto[], marked: ReadonlySet<number>) => (
    <TileGrid
      layout={props.layout}
      orders={orders}
      byId={byId}
      t={t}
      used={used}
      blocked={blocked}
      ended={phase === "ended"}
      waiting={waiting}
      inDeck={marked}
      onClick={click}
      onMenu={openMenu}
      onMenuClose={closeMenu}
      onInfo={explained.show}
    />
  );

  const sideName = t(side === "us" ? "order_side_us" : "order_side_enemy");
  return (
    <section className="card orders-palette" data-side={side}>
      <div className="orders-palette-head">
        <h2 className="orders-side-name">{sideName}</h2>
        <span className="orders-used" data-count={used.size}>
          {t("order_count_used", used.size)}
        </span>
      </div>
      <div className="orders-filters">
        <label className="orders-search">
          <SearchIcon />
          <input
            className="input field"
            type="search"
            aria-label={`${sideName} · ${t("order_search_placeholder")}`}
            placeholder={t("order_search_placeholder")}
            value={search}
            onChange={(e) => setSearch(e.target.value)}
          />
        </label>
        <Select
          className="sel-compact"
          label={t("order_all")}
          align="end"
          value={category}
          options={categories.map((c) => ({
            value: c,
            label: categoryLabel(c),
            lang: c === "__all__" ? undefined : "ja",
          }))}
          onChange={setCategory}
        />
      </div>

      <div className="orders-list" ref={listRef} {...explained.props}>
        <div className="orders-section-label">
          {t("order_deck")} <span>{deck.length}</span>
        </div>
        {deck.length ? (
          grid(deck, NOT_MARKED)
        ) : (
          <p className="orders-deck-empty">{t("order_deck_empty")}</p>
        )}
        <div className="orders-divider" />
        <div className="orders-section-label">
          {t("order_all")} <span>{visible.length}</span>
        </div>
        {visible.length ? (
          grid(visible, inDeck)
        ) : (
          <p className="orders-empty">{t("order_search_empty")}</p>
        )}
      </div>

      <PaletteInfo ref={infoRef} blocked={blocked} t={t} />

      {menu && (
        <ContextMenu
          x={menu.x}
          y={menu.y}
          onClose={closeMenu}
          items={[
            {
              label: deckIds.includes(menu.order.id)
                ? t("order_deck_remove")
                : t("order_deck_add"),
              onSelect: () =>
                ordersController().setDeck(
                  side,
                  menu.order.id,
                  !deckIds.includes(menu.order.id),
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
});

/** One order. Memoised on its own flags: logging an order re-renders the
 * tiles it changed, not all of them. Its grid handles every event. */
const OrderTile = memo(function OrderTile(props: {
  order: OrderDefDto;
  layout: OrderLayout;
  state: "active" | "blocked" | "normal";
  disabled: boolean;
  marked: boolean;
  t: Translate;
}) {
  const { order: o, state, t } = props;
  return (
    <button
      className="orders-tile"
      data-id={o.id}
      data-state={state}
      aria-disabled={props.disabled || undefined}
      aria-pressed={state === "active"}
      aria-label={o.nameJa}
      aria-description={orderTiming(o, t)}
      title={state === "blocked" ? t("order_blocked_hint") : undefined}
    >
      {props.marked && <span className="orders-tile-deck" />}
      <span className="orders-tile-icon">
        <img
          src={iconUrl(o.icon)}
          alt=""
          draggable={false}
          loading="lazy"
          decoding="async"
        />
        {state !== "normal" && (
          <span className="orders-tile-badge">
            {state === "active" ? <CheckIcon /> : <LockIcon />}
          </span>
        )}
      </span>
      <span className="orders-tile-name" lang="ja">
        {props.layout === "list" ? o.nameJa : shortName(o.nameJa)}
      </span>
      <span className="orders-tile-time">
        <span className="ot-fig">
          <b>{o.prepareS}s</b>
          <small>{t("order_prep_label")}</small>
        </span>
        <span className="ot-fig ot-eff">
          <b>{o.effectS ? `${o.effectS}s` : <FireIcon />}</b>
          <small>
            {t(o.effectS ? "order_effect_label" : "order_effect_instant")}
          </small>
        </span>
      </span>
    </button>
  );
});

const TileGrid = memo(function TileGrid(props: {
  layout: OrderLayout;
  orders: OrderDefDto[];
  byId: ReadonlyMap<number, OrderDefDto>;
  t: Translate;
  used: ReadonlySet<number>;
  blocked: ReadonlySet<number>;
  /** The match is over: the tiles still show and explain, but log nothing. */
  ended: boolean;
  /** It waits for the time: only a used order's tile does something. */
  waiting: boolean;
  inDeck: ReadonlySet<number>;
  onClick: (o: OrderDefDto) => void;
  onMenu: (o: OrderDefDto, x: number, y: number) => void;
  onMenuClose: () => void;
  onInfo: (o: OrderDefDto | null) => void;
}) {
  const { orders, byId, t, used, blocked, ended, waiting, inDeck } = props;
  const { onClick, onMenu, onMenuClose, onInfo } = props;
  // Long-press opens the deck menu, with any pointer: iOS Safari never
  // fires `contextmenu`, so every touch browser goes through this timer (a
  // native `contextmenu` that arrives after it is ignored), and a mouse or
  // trackpad hold does the same (holding the button
  // logged the order instead). A long-press swallows the click that
  // follows it.
  const press = useRef<{
    timer: number;
    x: number;
    y: number;
    at: number;
    open: () => void;
    fired: boolean;
    moved: boolean;
  } | null>(null);
  const cancelPress = () => {
    if (press.current) window.clearTimeout(press.current.timer);
    press.current = null;
  };
  /** The pointer went on from where it was pressed: no menu any more. Held
   * as long as for one, its click is not an order either. */
  const movePress = () => {
    if (!press.current) return;
    window.clearTimeout(press.current.timer);
    press.current.moved = true;
  };
  return (
    <div
      className="orders-grid"
      data-layout={props.layout}
      onKeyDown={(e) => {
        // A held Enter clicks again on every repeat: the order just
        // logged would open its own cancel dialog.
        if (e.repeat && e.key === "Enter") e.preventDefault();
        // no click follows a hold the keyboard takes over from
        if (e.key === "ContextMenu" || e.key === "F10") cancelPress();
        menuKey(e, (e.target as Element).closest(".orders-tile"));
      }}
      onClick={(e) => {
        const o = tileOrder(e.target, byId);
        // the click a fired hold ends with (a pointer's: Return / Space
        // on a focused tile has no detail) is the hold's own
        const held = press.current?.fired;
        press.current = null;
        if (!o) return;
        if (held && e.detail > 0) {
          e.preventDefault();
          return;
        }
        if (blocked.has(o.id)) onInfo(o);
        else onClick(o);
      }}
      onContextMenu={(e) => {
        const o = tileOrder(e.target, byId);
        if (!o) return;
        e.preventDefault();
        e.stopPropagation();
        if (press.current?.fired) return;
        onMenu(o, e.clientX, e.clientY);
      }}
      onPointerDown={(e) => {
        cancelPress();
        const o = tileOrder(e.target, byId);
        if (!o || e.button !== 0) return;
        const x = e.clientX;
        const y = e.clientY;
        onInfo(o);
        // The events' own times say how long it was held: a busy page
        // handles both ends late. Only against each other: WebKit counts
        // them from another moment than `performance.now`.
        const { timeStamp: at, pointerId } = e;
        const released = (up: PointerEvent) => {
          if (up.pointerId !== pointerId || up.timeStamp - at >= LONG_PRESS_MS)
            return;
          onMenuClose();
          if (blocked.has(o.id)) onInfo(o);
          else onClick(o);
        };
        const open = () => {
          entry.fired = true;
          window.addEventListener("pointerup", released, {
            capture: true,
            once: true,
          });
          onMenu(o, x, y);
        };
        const entry = {
          x,
          y,
          at,
          open,
          fired: false,
          moved: false,
          timer: window.setTimeout(() => {
            entry.timer = window.setTimeout(open, LONG_PRESS_TAIL_MS);
          }, LONG_PRESS_MS - LONG_PRESS_TAIL_MS),
        };
        press.current = entry;
      }}
      onPointerMove={(e) => {
        const p = press.current;
        if (p && !p.fired && Math.hypot(e.clientX - p.x, e.clientY - p.y) > 8)
          movePress();
      }}
      onPointerUp={(e) => {
        const p = press.current;
        if (!p || p.fired) return;
        window.clearTimeout(p.timer);
        if (e.timeStamp - p.at < LONG_PRESS_MS) press.current = null;
        else if (p.moved) p.fired = true;
        else p.open();
      }}
      onPointerCancel={cancelPress}
      onPointerOut={(e) => {
        // a pending hold ends; a fired one stays to swallow its click
        if (
          e.pointerType === "mouse" &&
          !press.current?.fired &&
          crossedTile(e)
        )
          movePress();
      }}
      onTouchEnd={(e) => {
        // After a long-press, cancel the touch's compatibility
        // mousedown + click: the mousedown would close the menu that
        // just opened, the click would activate the order.
        if (press.current?.fired) {
          e.preventDefault();
          press.current = null;
        }
      }}
    >
      {orders.map((o) => (
        <OrderTile
          key={o.id}
          order={o}
          layout={props.layout}
          state={
            used.has(o.id) ? "active" : blocked.has(o.id) ? "blocked" : "normal"
          }
          disabled={ended || blocked.has(o.id) || (waiting && !used.has(o.id))}
          marked={inDeck.has(o.id)}
          t={t}
        />
      ))}
    </div>
  );
});
