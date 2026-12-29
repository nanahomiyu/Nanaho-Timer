/**
 * The desktop host's bridge. The only module that imports the Tauri API: it
 * serves the pages the same calls and pushes as every other host adapter
 * (`lib/bridge.ts`), so no window knows which host it runs in.
 *
 * Pushes and answers arrive in any order. The listeners are up before the
 * first bootstrap is asked for; what they hear until it lands is held and
 * merged into it, and from then on only a newer capture of each stream passes.
 */
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import {
  newestGate,
  type Bootstrap,
  type Boundaries,
  type Bridge,
  type ClockChange,
  type ClockModelSnapshot,
  type OverlayFrame,
  type OverlayRegion,
  type PersistenceState,
  type PracticePatch,
  type PracticePatchAck,
  type PracticeRecords,
  type PreviewField,
  type PushEvents,
  type SettingsPreview,
  type SettingsSnapshot,
  type SyncStatus,
  type WindowReady,
} from "@nanaho/shared/contracts";
import type { OrderPrefs, OrderStamp } from "@nanaho/shared/orders";
import {
  BATTLE_DURATION_MS,
  PREP_DURATION_MS,
  setWindowHidden,
} from "@nanaho/shared/timer";
import type { OrdersBridge } from "../app/ordersController";
import "../lib/bridge";
import { resumeClock, suspendClock } from "../lib/clock";
import { core } from "../lib/core";
import { createDesktopClock, type ClockProjectionClass } from "./desktopClock";
import { patchHostState, setHostState } from "./hostState";
import type { WindowRole } from "./index";

/** `{ok:true, ...}` or `{ok:false, code}`: a refusal is an answer. */
type Answer<T = object> = { ok: boolean; code?: string } & Partial<T>;

/** A call the host could not answer. */
export class HostError extends Error {
  readonly code: string;
  constructor(command: string, cause: unknown) {
    const code =
      typeof cause === "object" && cause !== null && "code" in cause
        ? String(cause.code)
        : "internal";
    super(`${command}: ${code}`, { cause });
    this.name = "HostError";
    this.code = code;
  }
}

async function call<T>(
  command: string,
  args?: Record<string, unknown>,
): Promise<T> {
  try {
    return await invoke<T>(command, args);
  } catch (err) {
    throw new HostError(command, err);
  }
}

interface OverlayState {
  active: boolean;
  seq: number;
  pinned: boolean;
  locked: boolean;
  lockAvailable: boolean;
  placeAvailable: boolean;
}

/** The narrow order calls the page's own match runs on. */
interface NativeStamp {
  rawUtcMs: number;
  battleStartUtcMs: number;
  epoch: number;
  scheduleRevision: number;
}

/** These cannot be cured by asking again. */
const FINAL = ["stale_window", "forbidden"];
const RETRY_MS = 250;
const RETRY_MAX_MS = 5_000;
/** Trailing-edge throttle cap for drag previews (<= 30 IPC/s). */
const PREVIEW_MIN_INTERVAL_MS = 35;
/** A page that does not say when it has drawn (the tracker) is ready this
 * long after its bootstrap. */
const READY_FALLBACK_MS = 1_000;

function push<E extends keyof PushEvents>(
  event: E,
  payload: PushEvents[E],
): void {
  window.__nanaho?.dispatch({ event, payload });
}

let gestures = 0;
const newGesture = () => `${Date.now().toString(36)}-${++gestures}`;

export function installTauriBridge(
  role: WindowRole,
  projection: ClockProjectionClass | null = core.ClockModel,
) {
  let disposed = false;
  let visible = document.visibilityState === "visible";
  let overlayCovered = false;

  // --------------------------------------------------------------- clock
  const clock = createDesktopClock(
    {
      projection,
      model: () => call<ClockModelSnapshot>("get_clock_model"),
      sample: () => call<[number, number]>("get_clock_sample"),
      moved: () => push("clockChanged", {}),
    },
    visible,
  );

  // -------------------------------------------------------------- streams
  const gates = {
    settings: newestGate(),
    schedule: newestGate(),
    overlay: newestGate(),
    persistence: newestGate(),
  };
  let landed = false;
  let settings: SettingsSnapshot | null = null;
  let schedule: Boundaries | null = null;
  let overlay: OverlayState | null = null;
  let sync: SyncStatus | null = null;
  let syncPushes = 0;
  let settingsUnsaved = false;
  /** How often the host said whether it is saving; 0 from one that never
   * does, whose answers are then all there is. */
  let persistenceNews = 0;

  /** Edits in progress, drawn over the stored settings and never stored. */
  let drafts: SettingsPreview["values"] = {};
  /** This window's own drags; `seq` rises within one. */
  const dragging = new Map<PreviewField, { gesture: string; seq: number }>();
  interface PreviewThrottle {
    lastSentAt: number;
    timer: number | undefined;
    latest: {
      command: string;
      v: number;
      step: { gesture: string; seq: number };
    } | null;
    waiters: {
      resolve: (value: Answer<unknown>) => void;
      reject: (reason?: unknown) => void;
    }[];
  }
  const previewThrottle = new Map<PreviewField, PreviewThrottle>();
  let heard: { gesture: string; seq: number } | null = null;
  let previewActive = false;

  function cancelPreviewThrottle(field?: PreviewField): void {
    const keys =
      field !== undefined ? [field] : Array.from(previewThrottle.keys());
    for (const key of keys) {
      const entry = previewThrottle.get(key);
      if (!entry) continue;
      if (entry.timer !== undefined) {
        window.clearTimeout(entry.timer);
        entry.timer = undefined;
      }
      entry.latest = null;
      const pending = entry.waiters.splice(0);
      for (const w of pending) w.resolve({ ok: true });
      previewThrottle.delete(key);
    }
  }

  const shown = (stored: SettingsSnapshot): SettingsSnapshot => ({
    ...stored,
    ...drafts,
  });

  /** Unnumbered: this module already ordered it, and the page would take a
   * repeat (a draft added or dropped) for a late one. */
  function pushSettings(): void {
    if (!settings) return;
    const { revision: _, ...next } = shown(settings);
    clock.previewCalibration(drafts.calibration_ms ?? null);
    const nextPreview = Object.keys(drafts).length > 0;
    if (nextPreview !== previewActive) {
      previewActive = nextPreview;
      if (landed) push("overlayPreviewActive", { active: nextPreview });
    }
    if (landed) push("settingsChanged", next);
  }

  function takeSettings(next: SettingsSnapshot): boolean {
    if (!gates.settings.accept(next.revision)) return false;
    const { active_draft_fields: held = [], ...stored } = next;
    settings = stored;
    // The stored value is the news, except under a finger still dragging,
    // here or in the window the host names the fields for.
    drafts = Object.fromEntries(
      Object.entries(drafts).filter(
        ([field]) =>
          dragging.has(field as PreviewField) || held.includes(field),
      ),
    );
    clock.setCalibration(stored.calibration_ms);
    return true;
  }

  function takePersistence(revision: number | undefined, unsaved: boolean) {
    if (!gates.persistence.accept(revision)) return;
    if (revision !== undefined) persistenceNews++;
    settingsUnsaved = unsaved;
    patchHostState({ settingsUnsaved });
  }

  function takeOverlay(next: OverlayState): boolean {
    if (!gates.overlay.accept(next.seq)) return false;
    overlay = next;
    patchHostState({
      overlayLocked: next.locked,
      overlayLockAvailable: next.lockAvailable,
      overlayPlaceAvailable: next.placeAvailable,
    });
    return true;
  }

  function takeSchedule(next: Boundaries): boolean {
    if (!gates.schedule.accept(next.revision)) return false;
    schedule = next;
    return true;
  }

  function applyCovered(next: boolean, forcePush = false): void {
    const changed = overlayCovered !== next;
    overlayCovered = next;
    clock.setVisible(visible && !overlayCovered);
    if (overlayCovered) suspendClock();
    else if (visible) resumeClock();
    if (changed || forcePush) push("overlayCoveredChanged", { covered: next });
  }

  const heardEvents: Partial<
    Record<string, { roles?: WindowRole[]; take(payload: never): void }>
  > = {
    "clock-changed": { take: (next: ClockChange) => clock.changed(next) },
    "settings-changed": {
      take: (next: SettingsSnapshot) => {
        if (takeSettings(next)) pushSettings();
      },
    },
    "boundaries-changed": {
      take: (next: Boundaries) => {
        if (takeSchedule(next) && landed) push("boundariesChanged", next);
      },
    },
    "sync-status": {
      roles: ["setup"],
      take: (next: SyncStatus) => {
        sync = next;
        syncPushes++;
        if (landed) push("syncStatus", next);
      },
    },
    "overlay-state-changed": {
      roles: ["setup", "practice"],
      take: (next: OverlayState) => {
        if (takeOverlay(next) && landed) push("overlayStateChanged", next);
      },
    },
    "timer-size-asked": {
      roles: ["setup"],
      take: () => push("timerSizeAsked", null),
    },
    "practice-round-changed": {
      roles: ["setup"],
      take: (next: { active: boolean }) => push("practiceRoundChanged", next),
    },
    "practice-records-changed": {
      roles: ["practice"],
      take: (next: PracticeRecords) => push("practiceRecordsChanged", next),
    },
    "overlay-covered-changed": {
      roles: ["overlay"],
      take: (next: { covered: boolean }) => applyCovered(next.covered),
    },
    "overlay-frame-changed": {
      roles: ["overlay"],
      take: (next: OverlayFrame) => push("overlayFrameChanged", next),
    },
    "settings-persistence-changed": {
      roles: ["setup", "practice"],
      take: (next: PersistenceState) =>
        takePersistence(next.revision, next.unsaved || next.blocked),
    },
    "settings-preview": {
      roles: ["overlay"],
      take: (next: SettingsPreview) => {
        // Drawn before settings this page already has: its drag has ended.
        if ((next.settings_revision ?? Infinity) < (settings?.revision ?? 0))
          return;
        if (heard?.gesture === next.gesture && next.seq <= heard.seq) return;
        heard = { gesture: next.gesture, seq: next.seq };
        drafts = next.values;
        pushSettings();
      },
    },
  };

  const removals: (() => unknown)[] = [];
  /** Tauri's own unlisten is async underneath and fails with its window. */
  const remove = (off: () => unknown) =>
    void Promise.resolve()
      .then(off)
      .catch(() => undefined);
  const removeAll = () => removals.splice(0).forEach(remove);

  async function attach(): Promise<void> {
    const results = await Promise.allSettled(
      Object.entries(heardEvents).map(async ([event, stream]) => {
        if (!stream || (stream.roles && !stream.roles.includes(role))) return;
        const off = await listen<never>(
          event,
          ({ payload }) => {
            if (!disposed) stream.take(payload);
          },
          // Without a target it would hear what is sent to the others.
          { target: { kind: "WebviewWindow", label: role } },
        );
        // The page may be gone by the time the host answers.
        if (disposed) remove(off);
        else removals.push(off);
      }),
    );
    const failed = results.find((r) => r.status === "rejected");
    if (!failed) return;
    // All or none: a retry must not leave an event heard twice.
    removeAll();
    throw new HostError("listen", failed.reason);
  }
  let attached: Promise<void> | null = null;
  const connect = () =>
    (attached ??= attach().catch((err: unknown) => {
      attached = null;
      throw err;
    }));

  // ------------------------------------------------------------ bootstrap
  function land(boot: Bootstrap, sentAt: number): Bootstrap {
    takeSettings(boot.settings);
    takeSchedule(boot.boundaries);
    // A status pushed since this was asked for is no older than it.
    if (!sync || syncPushes === sentAt) sync = boot.sync;
    const answer: OverlayState = {
      active: boot.overlayActive,
      seq: boot.overlaySeq ?? 0,
      pinned: boot.overlayPinned,
      locked: boot.overlayLocked ?? false,
      lockAvailable: boot.overlayLockAvailable ?? false,
      placeAvailable: boot.overlayPlaceAvailable ?? false,
    };
    takeOverlay(answer);
    takePersistence(
      boot.settings_persistence_revision,
      boot.settingsUnsaved ?? false,
    );
    const now = overlay ?? answer;
    landed = true;
    setHostState({
      overlayLocked: now.locked,
      overlayLockAvailable: now.lockAvailable,
      overlayPlaceAvailable: now.placeAvailable,
      settingsUnsaved,
    });
    const next = shown(settings ?? boot.settings);
    clock.previewCalibration(drafts.calibration_ms ?? null);
    if (role === "overlay" && typeof boot.overlayCovered === "boolean") {
      applyCovered(boot.overlayCovered);
    }
    return {
      ...boot,
      settings: next,
      sync,
      boundaries: schedule ?? boot.boundaries,
      overlayActive: now.active,
      overlaySeq: now.seq,
      overlayPinned: now.pinned,
      overlayLocked: now.locked,
      overlayLockAvailable: now.lockAvailable,
      overlayPlaceAvailable: now.placeAvailable,
    };
  }

  /** Asks until the host answers: a window without its bootstrap can only
   * wait, and the host may still be starting. */
  async function bootstrap(): Promise<Bootstrap> {
    for (let wait = RETRY_MS; ; wait = Math.min(wait * 2, RETRY_MAX_MS)) {
      try {
        await connect();
        const sentAt = syncPushes;
        const boot = await call<Bootstrap>("get_bootstrap");
        if (disposed) throw new HostError("get_bootstrap", null);
        return land(boot, sentAt);
      } catch (err) {
        const code = err instanceof HostError ? err.code : "";
        if (disposed || FINAL.includes(code)) throw err;
        console.warn("bootstrap failed, asking again", err);
        await new Promise((r) => window.setTimeout(r, wait));
      }
    }
  }

  // ------------------------------------------------- readiness, visibility
  let life: WindowReady | null = null;
  let readying: Promise<WindowReady> | null = null;
  let readyTimer: number | undefined;
  let reported: boolean | null = null;

  const setVisible = (now: boolean) =>
    call<Answer>("set_window_visible", { visible: now });
  function reportVisible(): void {
    if (!life || disposed || reported === visible) return;
    reported = visible;
    setVisible(visible).catch(() => (reported = null));
  }

  function ready(): Promise<WindowReady> {
    window.clearTimeout(readyTimer);
    readying ??= call<WindowReady>("window_ready").then(
      (answer) => {
        life = answer;
        reportVisible();
        return answer;
      },
      (err: unknown) => {
        readying = null;
        throw err;
      },
    );
    return readying;
  }

  function onVisibility(): void {
    const now = document.visibilityState === "visible";
    if (now === visible || disposed) return;
    visible = now;
    setWindowHidden(!now);
    clock.setVisible(now && !overlayCovered);
    reportVisible();
    if (!now) return suspendClock();
    if (!overlayCovered) resumeClock();
    if (landed) void repair();
  }

  /** Back in view: whatever was missed is in a fresh bootstrap. Everything is
   * pushed again, unnumbered, so the page restarts what it had parked. */
  async function repair(): Promise<void> {
    try {
      const boot = await bootstrap();
      const { revision: _, ...boundaries } = boot.boundaries;
      pushSettings();
      push("boundariesChanged", boundaries);
      push("syncStatus", boot.sync);
      push("overlayStateChanged", {
        active: boot.overlayActive,
        pinned: boot.overlayPinned,
      });
      if (role === "overlay") {
        applyCovered(boot.overlayCovered ?? false, true);
      }
    } catch (err) {
      if (!disposed) console.error("refresh failed", err);
    }
  }

  // --------------------------------------------------------------- setters
  /** A saved edit; its answer also says whether edits are being kept, unless
   * the host has said so itself since it was asked. */
  async function store<T>(
    command: string,
    args?: Record<string, unknown>,
  ): Promise<Answer<T>> {
    const asked = persistenceNews;
    const answer = await call<Answer<T>>(command, args);
    if (asked !== persistenceNews) return answer;
    if (answer.code === "settings_unsaved") takePersistence(undefined, true);
    else if (answer.ok && !persistenceNews) takePersistence(undefined, false);
    return answer;
  }

  /** One step of a drag, shown here at once: the host shows it on the live
   * surfaces (throttled to <= 30 previews/s with trailing delivery) and stores
   * the last one. */
  async function drag<T>(
    field: PreviewField,
    command: string,
    v: number,
    commit: boolean,
  ): Promise<Answer<T>> {
    const open = dragging.get(field);
    let step: { gesture: string; seq: number } | undefined;
    if (open || !commit)
      step = {
        gesture: open?.gesture ?? newGesture(),
        seq: (open?.seq ?? 0) + 1,
      };
    if (commit) dragging.delete(field);
    else dragging.set(field, step!);
    drafts = { ...drafts, [field]: v };
    pushSettings();
    const takeBack = () => {
      if (!commit || drafts[field] !== v) return;
      dropDraft(field);
    };
    if (commit) {
      cancelPreviewThrottle(field);
      const args = { v, commit: true, ...step };
      try {
        const answer = await store<T>(command, args);
        if (!answer.ok && answer.code !== "settings_unsaved") takeBack();
        return answer;
      } catch (err) {
        takeBack();
        throw err;
      }
    }

    let entry = previewThrottle.get(field);
    if (!entry) {
      entry = {
        lastSentAt: -Infinity,
        timer: undefined,
        latest: null,
        waiters: [],
      };
      previewThrottle.set(field, entry);
    }
    const now = performance.now();
    const elapsed = now - entry.lastSentAt;
    if (entry.timer === undefined && elapsed >= PREVIEW_MIN_INTERVAL_MS) {
      entry.lastSentAt = now;
      return call<Answer<T>>(command, { v, commit: false, ...step });
    }
    entry.latest = { command, v, step: step! };
    return new Promise<Answer<T>>((resolve, reject) => {
      entry!.waiters.push({
        resolve: resolve as (value: Answer<unknown>) => void,
        reject,
      });
      if (entry!.timer !== undefined) return;
      const wait = Math.max(1, Math.ceil(PREVIEW_MIN_INTERVAL_MS - elapsed));
      entry!.timer = window.setTimeout(() => {
        entry!.timer = undefined;
        const latest = entry!.latest;
        entry!.latest = null;
        const waiters = entry!.waiters.splice(0);
        if (disposed || !latest || !dragging.has(field)) {
          for (const w of waiters) w.resolve({ ok: true });
          return;
        }
        entry!.lastSentAt = performance.now();
        call<Answer<T>>(latest.command, {
          v: latest.v,
          commit: false,
          ...latest.step,
        }).then(
          (answer) => {
            for (const w of waiters) w.resolve(answer);
          },
          (err: unknown) => {
            for (const w of waiters) w.reject(err);
          },
        );
      }, wait);
    });
  }

  function dropDraft(field: PreviewField): void {
    const { [field]: _, ...rest } = drafts;
    drafts = rest;
    pushSettings();
  }

  // --------------------------------------------------------- order tracker
  // Its own chunk: the other windows never load the match.
  const tracker = async () =>
    (await import("../app/ordersController")).ordersController();
  let publishing = false;
  let catalogue: Promise<unknown> | null = null;
  function catalogRows(): Promise<unknown> {
    catalogue ??= fetch(`${import.meta.env.BASE_URL}orders/orders.json`)
      .then((res) => {
        if (!res.ok) throw new Error(`orders.json: ${res.status}`);
        return res.json() as Promise<unknown>;
      })
      .catch((err: unknown) => {
        catalogue = null;
        throw err;
      });
    return catalogue;
  }
  async function act(
    action: Parameters<Awaited<ReturnType<typeof tracker>>["act"]>[0],
  ): Promise<{ ok: boolean }> {
    const match = await tracker();
    const { state } = await match.open();
    return { ok: await match.act(action, state.match.epoch) };
  }

  const bridge = {
    ping: () => call<number>("ping"),
    get_clock_utc_ms: async () => {
      const [rawUtcMs, calibrationMs] = await clock.read();
      return rawUtcMs + calibrationMs;
    },
    get_clock_sample: () => clock.read(),
    clock_projector: clock.projector,
    get_clock_model: () => call<ClockModelSnapshot>("get_clock_model"),
    get_bootstrap: async () => {
      const boot = await bootstrap();
      if (!readying && !disposed) {
        window.clearTimeout(readyTimer);
        readyTimer = window.setTimeout(
          () => void ready().catch((err) => console.error(err)),
          READY_FALLBACK_MS,
        );
      }
      return boot;
    },
    get_boundaries: async () => {
      const next = await call<Boundaries>("get_boundaries");
      takeSchedule(next);
      return schedule ?? next;
    },
    window_ready: ready,
    set_window_visible: setVisible,

    set_battle_time: (v) =>
      store<{ battleTime: string }>("set_battle_time", { v }),
    set_locale: (v) => store("set_locale", { v }),
    set_theme: (v) => store("set_theme", { v }),
    set_sync_region: (v) => store("set_sync_region", { v }),
    set_advanced_mode: (v) => store("set_advanced_mode", { v }),
    set_offsets: (v) => store("set_offsets", { v }),
    set_overlay_fps: (v) =>
      store<{ overlayFps: number }>("set_overlay_fps", { v }),
    set_show_ms: (v) => store<{ showMs: boolean }>("set_show_ms", { v }),
    set_offset_layout: (v) => store("set_offset_layout", { v }),
    set_offset_tags: (v) => store("set_offset_tags", { v }),
    set_mascot: (v) => store("set_mascot", { v }),
    mascot_seen: (topic) => store("mascot_seen", { topic }),
    set_wizard_seen: (version) => store("set_wizard_seen", { version }),
    set_appearance: (look) => store("set_appearance", { look }),
    set_rhythm: (rhythm) => store("set_rhythm", { rhythm }),
    set_overlay_scale: (v, commit) =>
      drag<{ scale: number }>("overlay_scale", "set_overlay_scale", v, commit),
    set_calibration: (v, commit) =>
      drag<{ calibrationMs: number }>(
        "calibration_ms",
        "set_calibration",
        v,
        commit,
      ),
    preview_settings: (preview) =>
      call<Answer>("preview_settings", { preview }),
    clear_preview: (field) => {
      cancelPreviewThrottle(field);
      dragging.delete(field);
      dropDraft(field);
      return call<Answer>("clear_preview", { field });
    },
    get_practice_records: () => call<PracticeRecords>("get_practice_records"),
    patch_practice_records: (
      patch: PracticePatch,
      seq?: number,
      clientId?: string,
    ) =>
      store<PracticePatchAck>("patch_practice_records", {
        patch,
        ...(clientId !== undefined && { clientId }),
        ...(seq !== undefined && { seq }),
      }),

    resync: () => call<Answer<{ request_id: number }>>("resync"),
    open_practice: () => call<Answer>("open_practice"),
    close_practice: () => call<Answer>("close_practice"),
    set_practice_round: (active) =>
      call<Answer>("set_practice_round", { active }),
    start_overlay: () => call<Answer>("start_overlay"),
    stop_overlay: () => call<Answer>("stop_overlay"),
    open_order_tracker: () => call<Answer>("open_order_tracker"),
    overlay_set_pinned: (v) => store("overlay_set_pinned", { v }),
    overlay_set_locked: (v) => store("overlay_set_locked", { v }),
    overlay_reset_position: () => store("overlay_reset_position"),
    exit_app: () => call<Answer>("exit_app"),

    fit_overlay: (width, height) =>
      call<
        Answer<{
          width?: number;
          height?: number;
          frame?: OverlayFrame;
          regionAvailable?: boolean;
        }>
      >("fit_overlay", {
        width,
        height,
      }),
    set_overlay_region: (region: OverlayRegion | null) =>
      call<Answer>("set_overlay_region", { region }),
    begin_overlay_drag: () => call<Answer>("begin_overlay_drag"),
    overlay_released: () => call<Answer>("overlay_released"),
    open_overlay_menu: () => call<Answer>("open_overlay_menu"),
    // The menu is the system's own.
    close_overlay_menu: async () => ({ ok: false }),
    resize_overlay_menu: async () => ({ ok: false }),

    orders_context: async () => {
      const [catalog, { prefs, match }] = await Promise.all([
        catalogRows(),
        call<{ prefs: OrderPrefs; match: string | null }>("orders_context"),
      ]);
      return { catalog, prefs, match };
    },
    order_stamp: async (): Promise<OrderStamp> => {
      const { rawUtcMs, battleStartUtcMs, epoch } =
        await call<NativeStamp>("order_stamp");
      // Stamped for another life of this window.
      if (life && epoch !== life.incarnation)
        throw new HostError("order_stamp", { code: "stale_epoch" });
      return {
        rawUtcMs,
        schedule: {
          prepStartUtcMs: battleStartUtcMs - PREP_DURATION_MS,
          battleStartUtcMs,
          battleEndUtcMs: battleStartUtcMs + BATTLE_DURATION_MS,
        },
      };
    },
    save_order_prefs: (prefs: OrderPrefs) =>
      store("save_order_prefs", { prefs }),
    keep_order_match: (text, seq) =>
      call<Answer>("keep_order_match", { text, seq }),
    open_external: (url) => call<Answer>("open_external", { url }),

    orders_bootstrap: async () => {
      const match = await tracker();
      if (!publishing) {
        publishing = true;
        match.subscribe((state) => push("ordersState", state));
      }
      const [{ catalog, state }, boot] = await Promise.all([
        match.open(),
        bootstrap(),
      ]);
      return {
        catalog,
        state,
        boundaries: boot.boundaries,
        settings: boot.settings,
      };
    },
    order_activate: (side, orderId) => act({ type: "activate", side, orderId }),
    order_remove: (side, orderId) => act({ type: "remove", side, orderId }),
    order_move: (side, orderId, elapsedMs) =>
      act({ type: "move", side, orderId, elapsedMs }),
    order_undo: () => act({ type: "undo" }),
    order_redo: () => act({ type: "redo" }),
    order_clear_all: () => act({ type: "clear" }),
    order_set_layout: async (layout) => {
      (await tracker()).setLayout(layout);
      return { ok: true };
    },
    order_set_deck: async (side, id, add) => {
      (await tracker()).setDeck(side, id, add);
      return { ok: true };
    },
  } satisfies Bridge & OrdersBridge;

  const host = { api: bridge };
  window.pywebview = host;
  // A page can start hidden, loaded again in a minimised window: no event
  // says so. The overlay has to draw before it is shown.
  setWindowHidden(!visible);
  if (!visible && role !== "overlay") suspendClock();
  document.addEventListener("visibilitychange", onVisibility);
  // Listening first: a change during the first round is heard, not missed.
  void connect().then(
    () => clock.start(),
    () => clock.start(),
  );

  return {
    bridge,
    dispose() {
      if (disposed) return;
      disposed = true;
      cancelPreviewThrottle();
      document.removeEventListener("visibilitychange", onVisibility);
      window.clearTimeout(readyTimer);
      removeAll();
      clock.dispose();
      setWindowHidden(false);
      setHostState(null);
      if (window.pywebview === host) delete window.pywebview;
    },
  };
}
