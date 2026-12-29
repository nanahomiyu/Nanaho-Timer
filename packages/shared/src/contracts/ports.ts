/**
 * What a renderer needs from its host: the command port, the pushes and the
 * clock and document it draws with. Adapters implement these; nothing here
 * reads a global.
 */
import type { StoredLook } from "../timer/customization";
import type {
  Bootstrap,
  Boundaries,
  ClockModelSnapshot,
  MascotPrefs,
  MascotTopic,
  OrderLayout,
  OrdersBootstrap,
  OrdersState,
  OverlayFrame,
  OverlayRegion,
  PracticePatch,
  PracticePatchAck,
  PracticeRecords,
  SettingsSnapshot,
  Side,
  SyncRegion,
  SyncStatus,
  ThemeKey,
  WindowReady,
} from "./dto";

/** The display clock a surface draws with (calibration included). */
export interface ClockPort {
  /** Calibrated UTC in ms (fractional), or null before the first anchor. */
  now(): number | null;
  /** Run `listener` whenever the clock moved; returns the unsubscribe. */
  onAnchor(listener: () => void): () => void;
}

/** An edit in progress (a drag). It replaces the previous preview of the same
 * gesture, is never stored, and ends with the setter that commits it, or with
 * an empty `values`. */
export interface SettingsPreview {
  /** One id per gesture, `seq` rising within it: a late preview is dropped. */
  gesture: string;
  seq: number;
  /** The stored settings the host drew this over: one older than the last
   * settings push is dropped. */
  settings_revision?: number;
  values: Partial<
    Pick<
      SettingsSnapshot,
      "overlay_scale" | "calibration_ms" | "appearance" | "rhythm"
    >
  >;
}

export type PreviewField = "overlay_scale" | "calibration_ms";

/** The host's clock at any monotonic `timeStamp` of this window, without a
 * call; null while there is none to read. */
export interface ClockProjector {
  utcAt(stamp: number): number | null;
  rawUtcAt(stamp: number): number | null;
}

export interface HostApi {
  ping(): Promise<number>;
  get_clock_utc_ms(): Promise<number>;
  /** The macOS tracker only supplies the calibrated clock. */
  get_clock_sample?(): Promise<[rawUtcMs: number, calibrationMs: number]>;
  /** The clock's model, for a page that projects it between captures. */
  get_clock_model?(): Promise<ClockModelSnapshot>;
  /** That projection. A host without it is extrapolated between samples. */
  clock_projector?: ClockProjector;
  get_bootstrap(): Promise<Bootstrap>;
  get_boundaries(): Promise<Boundaries>;
  set_battle_time(v: string): Promise<{ ok: boolean; battleTime?: string }>;
  set_locale(v: string): Promise<{ ok: boolean }>;
  set_theme(v: ThemeKey): Promise<{ ok: boolean }>;
  set_overlay_scale(
    v: number,
    commit: boolean,
  ): Promise<{ ok: boolean; scale?: number }>;
  set_sync_region(v: SyncRegion): Promise<{ ok: boolean }>;
  set_advanced_mode(v: boolean): Promise<{ ok: boolean }>;
  set_offsets(v: number[]): Promise<{ ok: boolean }>;
  set_calibration(
    v: number,
    commit: boolean,
  ): Promise<{ ok: boolean; calibrationMs?: number }>;
  set_overlay_fps(v: number): Promise<{ ok: boolean; overlayFps?: number }>;
  set_show_ms(v: boolean): Promise<{ ok: boolean; showMs?: boolean }>;
  /** The host sanitizes each customisation payload through the core. */
  set_appearance(look: StoredLook): Promise<{ ok: boolean; look?: StoredLook }>;
  set_offset_layout(v: number): Promise<{ ok: boolean }>;
  set_offset_tags(v: number): Promise<{ ok: boolean }>;
  set_rhythm(
    rhythm: Record<string, unknown>,
  ): Promise<{ ok: boolean; rhythm?: Record<string, unknown> }>;
  /** Mascot show / voice toggles (the seen set is kept host-side). */
  set_mascot(
    v: Partial<Pick<MascotPrefs, "shown" | "voice">>,
  ): Promise<{ ok: boolean; mascot?: MascotPrefs }>;
  /** Her intro for `topic` has been shown: never again. */
  mascot_seen(topic: MascotTopic): Promise<{ ok: boolean }>;
  /** The setup wizard was finished or skipped at `version`: it stops opening on launch. */
  set_wizard_seen(version: string): Promise<{ ok: boolean }>;
  /** Size the overlay window to its measured content box (logical px). Returns
   * the actual logical size placed (after any monitor clamping) plus optional
   * work-area frame geometry when the backend places the window. */
  fit_overlay(
    width: number,
    height: number,
  ): Promise<{
    ok: boolean;
    width?: number;
    height?: number;
    frame?: OverlayFrame;
    regionAvailable?: boolean;
  }>;
  /** Desktop Overlay window only: restrict click/clip region to the real timer
   * box inside the fixed-size window, or `null` to unclip the full window. */
  set_overlay_region?(region: OverlayRegion | null): Promise<{ ok: boolean }>;
  /** `request_id` names the round in the status that ends it. */
  resync(): Promise<{ ok: boolean; request_id?: number }>;
  /** Desktop only: open or raise the standalone Battle Practice window. */
  open_practice?(): Promise<{ ok: boolean }>;
  /** Desktop Practice window only: close the Practice window and return focus
   * to Setup if it is visible. */
  close_practice?(): Promise<{ ok: boolean }>;
  /** Desktop Practice window only: tell the host whether a practice round is
   * playing so Setup's Nanaho stays quiet meanwhile. */
  set_practice_round?(active: boolean): Promise<{ ok: boolean }>;
  start_overlay(): Promise<{ ok: boolean }>;
  stop_overlay(): Promise<{ ok: boolean }>;
  open_order_tracker(): Promise<{ ok: boolean }>;
  overlay_set_pinned(v: boolean): Promise<{ ok: boolean }>;
  /** Locked: no drag, and clicks reach the game (desktop only). */
  overlay_set_locked?(v: boolean): Promise<{ ok: boolean; code?: string }>;
  overlay_reset_position?(): Promise<{ ok: boolean; code?: string }>;
  /** Hand the pressed pointer to the host, which moves the window. */
  begin_overlay_drag?(): Promise<{ ok: boolean }>;
  /** A press on the timer that was no drag is over: the host gives the
   * keyboard back to the window the press took it from. */
  overlay_released?(): Promise<{ ok: boolean }>;
  /** The page has drawn: the host may show its window. */
  window_ready?(): Promise<WindowReady>;
  set_window_visible?(visible: boolean): Promise<{ ok: boolean }>;
  open_overlay_menu(): Promise<{ ok: boolean }>;
  close_overlay_menu(): Promise<{ ok: boolean }>;
  resize_overlay_menu(height: number): Promise<{ ok: boolean }>;
  exit_app(): Promise<{ ok: boolean }>;
  orders_bootstrap(): Promise<OrdersBootstrap>;
  order_activate(side: Side, id: number): Promise<{ ok: boolean }>;
  order_remove(side: Side, id: number): Promise<{ ok: boolean }>;
  order_move(
    side: Side,
    id: number,
    elapsedMs: number,
  ): Promise<{ ok: boolean }>;
  order_undo(): Promise<{ ok: boolean }>;
  order_redo(): Promise<{ ok: boolean }>;
  order_clear_all(): Promise<{ ok: boolean }>;
  order_set_layout(layout: OrderLayout): Promise<{ ok: boolean }>;
  order_set_deck(
    side: Side,
    id: number,
    add: boolean,
  ): Promise<{ ok: boolean }>;
  open_external(url: string): Promise<{ ok: boolean }>;
  /** Optional: show an edit in progress on the live surfaces without storing
   * it (`SettingsPreview`). A host without it previews through the
   * setters' `commit: false`. */
  preview_settings?(preview: SettingsPreview): Promise<{ ok: boolean }>;
  /** Optional: drop an unsaved drag preview of one field so the host's latest
   * saved value shows again. */
  clear_preview?(field: PreviewField): Promise<{ ok: boolean }>;
  /** Practice's three records, owned host-side on desktop: null is a record
   * never saved, a rejection a failed read. */
  get_practice_records?(): Promise<PracticeRecords>;
  /** Apply one incremental patch to the host's Practice records. */
  patch_practice_records?(
    patch: PracticePatch,
    seq?: number,
    clientId?: string,
  ): Promise<PracticePatchAck>;
}

/** What a host adapter installs for its pages. */
export type Bridge = HostApi;

export interface PushEvents {
  syncStatus: SyncStatus;
  /** The time source moved (a sync round re-disciplined the native clock,
   * or the browser source replaced its anchor). Not a status heartbeat. */
  clockChanged: Record<string, never>;
  settingsChanged: SettingsSnapshot;
  boundariesChanged: Boundaries;
  ordersState: OrdersState;
  /** "Custom" was chosen in a menu that lists timer sizes. */
  timerSizeAsked: null;
  /** Desktop Setup only: whether a Battle Practice round is currently playing. */
  practiceRoundChanged: { active: boolean };
  /** Desktop Practice window only: host publishes authoritative records after
   * patches and after recovery from an unreadable settings file. */
  practiceRecordsChanged: PracticeRecords;
  /** Desktop Overlay window only: hidden and parked during a Battle Practice
   * round so only one timer is visible. */
  overlayCoveredChanged: { covered: boolean };
  /** Desktop Overlay window only: updated window frame after a drag, reset or
   * display change. */
  overlayFrameChanged: OverlayFrame;
  /** Desktop Overlay window only: true while a live preview drag is active so
   * the native clip region does not shrink mid-drag. */
  overlayPreviewActive: { active: boolean };
  overlayStateChanged: {
    active: boolean;
    seq?: number;
    pinned?: boolean;
    locked?: boolean;
    lockAvailable?: boolean;
    placeAvailable?: boolean;
  };
}
