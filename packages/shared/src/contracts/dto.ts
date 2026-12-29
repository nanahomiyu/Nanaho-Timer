/**
 * The records every host and renderer exchange. Types only: importing this
 * module costs nothing at run time.
 */
import type { StoredLook } from "../timer/customization";

/** Setup controls the mascot introduces, once each. */
export type MascotTopic =
  | "battle_time"
  | "size"
  | "fps"
  | "show_ms"
  | "look"
  | "advanced"
  | "rhythm"
  | "region"
  | "calibration"
  | "resync";

export interface MascotPrefs {
  shown: boolean;
  voice: boolean;
  seen: MascotTopic[];
}

/** A catalogue lookup bound to one locale. */
export type Translate = (key: string, ...args: (string | number)[]) => string;

export interface Boundaries {
  /** Capture number (desktop host; see `newestGate`). */
  revision?: number;
  battleTime: string;
  prepStartUtcMs: number;
  battleStartUtcMs: number;
  battleEndUtcMs: number;
  /** The calibrated clock, UTC ms, at which the host chose this battle (in an
   * order stamp the raw one). The choice holds on `[computedAt, battleEnd]` only
   * (docs/core-contracts.md section 3): a backward clock step below it
   * can make the previous battle live again. */
  computedAtUtcMs: number;
  tzLabel: string;
  tzIana: string;
  tzOffsetMinutes: number;
  /** Pool family auto-detection would pick for this zone ("hk"/"cn"/…/"auto"). */
  detectedRegion: string;
}

export type Side = "us" | "enemy";
export type ThemeKey = "light" | "dark" | "system";
export type SizeKey = "Small" | "Medium" | "Large";

export interface SettingsSnapshot {
  /** Capture number (desktop host; see `newestGate`). */
  revision?: number;
  battle_time: string;
  overlay_size: SizeKey;
  overlay_scale: number;
  locale: string;
  theme: ThemeKey;
  advanced_mode_enabled: boolean;
  offsets_ms: number[];
  calibration_ms: number;
  overlay_fps: number;
  show_ms: boolean;
  sync_region: SyncRegion;
  order_tracker: unknown;
  /** Customisation settings (see timer/customization.ts).
   * Optional: absent means the built-in look and every aid off. */
  appearance?: { overlay: StoredLook };
  offset_layout?: number;
  offset_tags?: number;
  rhythm?: Record<string, unknown>;
  /** The Nanaho mascot (setup screen only; the mascot module). Absent = shown, voice on, nothing seen. */
  mascot?: MascotPrefs;
  /** First-run setup wizard: the wizard version
   * finished or skipped, "" = open it on launch; absent = a host without it. */
  wizard_seen?: string;
  /** The wizard's short "what's new" flow (a 1.2.x config), decided once. */
  wizard_upgrade?: boolean;
  /** The desktop host's push only: fields a drag still holds, whose preview
   * stays over the stored value. */
  active_draft_fields?: string[];
}

export type SyncRegion =
  | "detect"
  | "cn"
  | "hk"
  | "mo"
  | "jp"
  | "tw"
  | "my"
  | "au"
  | "us"
  | "global";

export interface SyncStatus {
  state: "UNSYNCED" | "HOLDOVER" | "GREEN" | "YELLOW" | "RED";
  uncertaintyMs: number;
  lastGoodSyncAgeMs: number;
  acceptedServers: string[];
  providerFamily: string;
  kind: "auto" | "manual" | "manual-failed";
  /** The Re-sync this outcome answers (`resync`'s `request_id`). */
  manual_request_id?: number | null;
}

export interface OrderDefDto {
  id: number;
  nameJa: string;
  icon: string;
  effectJa: string;
  prepareS: number;
  effectS: number;
  cost: number;
  rarity: string;
  category: string;
  categoryCode: string;
  isModifier: boolean;
  isPersistent: boolean;
  endsAtTwoMin: boolean;
  effectType: string;
  shortensPrep: boolean;
  shortensEnemyEffect: boolean;
}

export interface ResolvedOrderDto {
  orderId: number;
  side: Side;
  seq: number;
  activatedElapsedMs: number;
  prepStartMs: number;
  prepEndMs: number;
  effectEndMs: number;
  isPersistent: boolean;
  isModifier: boolean;
  prepReduced: boolean;
  effectReduced: boolean;
  twoMinCapped: boolean;
  startDelayed: boolean;
}

export type OrderLayout = "tiles" | "list";

export interface SidePrefs {
  deck: number[];
  recent: number[];
}

export interface OrdersState {
  resolved: ResolvedOrderDto[];
  active: [Side, number][];
  blocked: Record<Side, number[]>;
  prefs: Record<Side, SidePrefs> & { layout: OrderLayout };
  canUndo: boolean;
  canRedo: boolean;
}

export interface Bootstrap {
  settings: SettingsSnapshot;
  sync: SyncStatus;
  boundaries: Boundaries;
  overlayActive: boolean;
  /** Publication number of `overlayActive` (desktop host; see `newestGate`). */
  overlaySeq?: number;
  overlayPinned: boolean;
  /** Clicks pass through the overlay to the game (desktop host). */
  overlayLocked?: boolean;
  /** False where the session cannot pass clicks through. */
  overlayLockAvailable?: boolean;
  overlayPlaceAvailable?: boolean;
  /** True where the host supports native window/input clip regions so the
   * overlay keeps a fixed 300%-max window across scale edits. */
  overlayRegionAvailable?: boolean;
  /** True while the floating overlay is temporarily hidden during a Battle
   * Practice round (desktop host). */
  overlayCovered?: boolean;
  /** Settings cannot be read or written: this session's edits are not kept. */
  settingsUnsaved?: boolean;
  /** Capture number of `settingsUnsaved` (see `PersistenceState`). */
  settings_persistence_revision?: number;
}

/** Whether the desktop host's settings file is keeping up with its edits. */
export interface PersistenceState {
  revision: number;
  /** An edit is not on disk yet. */
  unsaved: boolean;
  /** The file cannot be read, so nothing is written over it. */
  blocked: boolean;
}

/** Which publication of the clock a window holds. */
export interface ClockChange {
  /** A new time source or a discontinuity: never filtered as noise. */
  source_revision: number;
  model_revision: number;
  calibration_revision: number;
}

/** One consistent capture of the desktop host's disciplined clock. The i64
 * nanoseconds are decimal strings: a JS number holds only 53 bits. */
export interface ClockModelSnapshot extends ClockChange {
  utc_ref: string;
  mono_ref: string;
  drift_ppm: number;
  slew_start: string;
  slew_end: string;
  slew_total: string;
  /** The host's monotonic clock at the capture. */
  mono_ns: string;
  /** The model at `mono_ns`, without calibration. */
  raw_utc_ms: number;
  calibration_ms: number;
}

/** Which life of its window a page is (desktop host). */
export interface WindowReady {
  role: "setup" | "overlay" | "orders" | "practice";
  incarnation: number;
}

export interface OrdersBootstrap {
  catalog: OrderDefDto[];
  state: OrdersState;
  boundaries: Boundaries;
  settings: SettingsSnapshot;
}

export interface OverlayFrame {
  /** Window origin relative to the monitor's work area top-left (logical px). */
  x: number;
  y: number;
  /** Stored top-centre anchor relative to the work area top-left (logical px). */
  anchorX: number;
  anchorY: number;
  /** Monitor work area dimensions (logical px). */
  workW: number;
  workH: number;
}

export interface OverlayRegion {
  /** Real visible timer box inside the overlay window (logical px from window top-left). */
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface PracticeRecords {
  /** Capture number (desktop host; see `newestGate`). */
  revision?: number;
  /** Page load id that `ackedSeq` belongs to. */
  ackedClient?: string;
  /** Highest contiguous client patch sequence number applied by the host for
   * `ackedClient`. */
  ackedSeq?: number;
  preferences?: unknown;
  history?: unknown;
  timerSpot?: unknown;
}

export type PracticePatch =
  | { kind: "preferences"; preferences: Record<string, unknown> }
  | { kind: "appendRound"; id: string; round: Record<string, unknown> }
  | { kind: "clearHistory" }
  | { kind: "timerSpot"; spot: Record<string, unknown> | null }
  | {
      kind: "import";
      preferences?: Record<string, unknown>;
      history?: Record<string, unknown>[];
      timerSpot?: Record<string, unknown>;
    };

export interface PracticePatchAck {
  ok: boolean;
  code?: string;
  records?: PracticeRecords;
  addedRounds?: number;
}
