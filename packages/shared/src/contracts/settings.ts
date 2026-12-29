/**
 * The settings schema's pure half: the closed choices and the wizard rule.
 * Coercions that follow a core rule (offsets, calibration, frame rate, look,
 * rhythm) live in `timer/settings.ts`.
 */
import type { SyncRegion, SyncStatus, ThemeKey } from "./dto";

export type LocaleTag = "en" | "zh-Hant" | "zh-Hans" | "ja";

export const LOCALE_TAGS: readonly LocaleTag[] = [
  "en",
  "zh-Hant",
  "zh-Hans",
  "ja",
];
export const THEME_KEYS: readonly ThemeKey[] = ["light", "dark", "system"];
export const SYNC_REGIONS: readonly SyncRegion[] = [
  "detect",
  "cn",
  "hk",
  "mo",
  "jp",
  "tw",
  "my",
  "au",
  "us",
  "global",
];

export const isLocaleTag = (v: unknown): v is LocaleTag =>
  (LOCALE_TAGS as readonly unknown[]).includes(v);
export const isThemeKey = (v: unknown): v is ThemeKey =>
  (THEME_KEYS as readonly unknown[]).includes(v);
export const sanitizeSyncRegion = (v: unknown): SyncRegion =>
  (SYNC_REGIONS as readonly unknown[]).includes(v)
    ? (v as SyncRegion)
    : "detect";

/** Settings keys absent from 1.2.x configurations. */
const V130_KEYS = [
  "appearance",
  "offset_layout",
  "offset_tags",
  "rhythm",
  "mascot",
] as const;
const WIZARD_VERSION_RE = /^\d{1,3}\.\d{1,3}\.\d{1,3}$/;

export function sanitizeWizardSeen(raw: unknown): string {
  return typeof raw === "string" && WIZARD_VERSION_RE.test(raw) ? raw : "";
}

/**
 * Prefer the saved wizard state. If `wizard_seen` is missing, the
 * absence of all newer settings identifies a 1.2.x configuration and
 * selects the shorter "what's new" flow.
 */
export function readWizardState(stored: Record<string, unknown>): {
  wizard_seen: string;
  wizard_upgrade: boolean;
} {
  if ("wizard_seen" in stored)
    return {
      wizard_seen: sanitizeWizardSeen(stored.wizard_seen),
      wizard_upgrade: stored.wizard_upgrade === true,
    };
  return {
    wizard_seen: "",
    wizard_upgrade: !V130_KEYS.some((k) => k in stored),
  };
}

/** The sync chip's word and colour for a core clock state. */
export type SyncLabel =
  | "SEARCHING"
  | "HOLDOVER"
  | "LOCKED"
  | "SYNCING"
  | "DEGRADED";
export type SyncTone = "grey" | "yellow" | "green" | "red";

export const SYNC_LABELS: Record<SyncStatus["state"], SyncLabel> = {
  UNSYNCED: "SEARCHING",
  HOLDOVER: "HOLDOVER",
  GREEN: "LOCKED",
  YELLOW: "SYNCING",
  RED: "DEGRADED",
};
export const SYNC_TONES: Record<SyncLabel, SyncTone> = {
  SEARCHING: "grey",
  HOLDOVER: "yellow",
  LOCKED: "green",
  SYNCING: "yellow",
  DEGRADED: "red",
};
/** Only a numbered state shows the clock's bound. */
export const syncLabelHasBound = (label: SyncLabel): boolean =>
  label !== "SEARCHING" && label !== "HOLDOVER";
