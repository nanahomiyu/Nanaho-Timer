import {
  DISTRACTION_DEFAULT,
  MINUTES_DEFAULT,
  REPORT_LEN,
  RP,
} from "../../lib/practice/practiceCore";
import type { RecordStore } from "./DataPort";

export const LENGTHS = [2, 3, 5];
export const EFFECTS = ["off", "low", "medium", "real"];
export const PREFS_KEY = "nanaho.practice.v1";
export const HISTORY_KEY = "nanaho.practice.history.v1";

export interface Preferences {
  minutes: number;
  effects: number;
  cooldown: boolean;
  reduced: boolean | null;
  introSeen: boolean;
}

export interface RecordRow {
  at: number;
  min: number;
  fx: number;
  cd: boolean;
  ws: number;
  we: number;
  cal: number;
  r: number[];
}

// Storage may be denied (private browsing) or full. Keep the current visit usable.
function read(key: string) {
  try {
    return JSON.parse(localStorage.getItem(key) ?? "null");
  } catch {
    return null;
  }
}

/** What this browser refused to store. It outlives the practice window, and
 * nothing here is ever in `localStorage` too. A host has its own (Practice). */
const unsaved = {
  prefs: null as Partial<Preferences> | null,
  rows: [] as RecordRow[],
  cleared: false,
};
const rowsUnsaved = () => unsaved.cleared || unsaved.rows.length > 0;

/** This browser's records, with what it could not store. */
export const browserPreferences = (): Preferences => ({
  ...preferences(),
  ...unsaved.prefs,
});
export const browserRows = () =>
  unsaved.rows.reduce(append, unsaved.cleared ? [] : history());

/** Tries again to store what is unsaved; says whether everything is stored. */
export function retryUnsaved(): boolean {
  if (unsaved.prefs && save(PREFS_KEY, browserPreferences()))
    unsaved.prefs = null;
  if (rowsUnsaved() && save(HISTORY_KEY, browserRows())) forgetRows();
  return !unsaved.prefs && !rowsUnsaved();
}
function forgetRows() {
  unsaved.rows = [];
  unsaved.cleared = false;
}

/** Each says whether everything is stored. Only what was changed goes on top of
 * what is stored now: another tab may have saved the rest since. */
export function keepPreferences(changes: Partial<Preferences>): boolean {
  unsaved.prefs = { ...unsaved.prefs, ...changes };
  return retryUnsaved();
}
export function keepRound(row: RecordRow): boolean {
  unsaved.rows.push(row);
  return retryUnsaved();
}
export function clearRounds(): boolean {
  unsaved.rows = [];
  unsaved.cleared = true;
  return retryUnsaved();
}
/** Another tab wrote the history: its rounds stay, and its clear is a clear. */
export function historyChanged(): boolean {
  unsaved.cleared = false;
  if (history().length === 0) unsaved.rows = [];
  return retryUnsaved();
}

/** This browser's own storage. Reads carry what could not be stored, so an
 * export has every round and an import adds to them. */
export const browserStore: RecordStore = {
  read(key) {
    if (key === PREFS_KEY && unsaved.prefs) return browserPreferences();
    if (key === HISTORY_KEY && rowsUnsaved()) return browserRows();
    const text = localStorage.getItem(key);
    return text === null ? null : (JSON.parse(text) as unknown);
  },
  write(key, value) {
    if (value === null) localStorage.removeItem(key);
    else localStorage.setItem(key, JSON.stringify(value));
    // Written whole: what waited is in it, or replaced by it.
    if (key === PREFS_KEY) unsaved.prefs = null;
    if (key === HISTORY_KEY) forgetRows();
  },
};

export function save(key: string, value: Preferences | RecordRow[]) {
  try {
    localStorage.setItem(key, JSON.stringify(value));
    return true;
  } catch {
    return false;
  }
}

function between(n: unknown, min: number, max: number): n is number {
  return typeof n === "number" && n >= min && n <= max;
}

export function preferences(stored: unknown = read(PREFS_KEY)): Preferences {
  const s = (stored ?? {}) as Preferences;
  return {
    minutes: LENGTHS.includes(s.minutes) ? s.minutes : MINUTES_DEFAULT,
    effects:
      Number.isInteger(s.effects) && between(s.effects, 0, EFFECTS.length - 1)
        ? s.effects
        : DISTRACTION_DEFAULT,
    cooldown: s.cooldown !== false,
    reduced: typeof s.reduced === "boolean" ? s.reduced : null,
    introSeen: s.introSeen === true,
  };
}

const MAX_HISTORY = 200;

function valid(row: RecordRow): boolean {
  return (
    Array.isArray(row?.r) &&
    row.r.length === REPORT_LEN &&
    row.r.every(Number.isSafeInteger) &&
    row.r[RP.calls] > 0 &&
    LENGTHS.includes(row.min) &&
    Number.isInteger(row.fx) &&
    between(row.fx, 0, EFFECTS.length - 1) &&
    typeof row.cd === "boolean" &&
    [row.ws, row.we, row.cal, row.at].every(Number.isSafeInteger) &&
    between(row.at, 0, 8.64e15)
  );
}

export function history(rows: unknown = read(HISTORY_KEY)): RecordRow[] {
  return Array.isArray(rows) ? rows.filter(valid).slice(-MAX_HISTORY) : [];
}

export function append(rows: RecordRow[], row: RecordRow) {
  return valid(row) ? [...rows.slice(1 - MAX_HISTORY), row] : rows;
}

export function best(rows: RecordRow[], minutes: number) {
  return rows
    .filter((row) => row.min === minutes)
    .sort((a, b) => b.r[RP.score] - a.r[RP.score])
    .slice(0, 3);
}
