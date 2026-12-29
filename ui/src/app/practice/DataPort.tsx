/**
 * Transfer the three practice records by file. A text copy also works
 * where the host cannot open or download a file.
 */
import { useId, useRef, useState, type ChangeEvent } from "react";
import { REPORT_LEN, RP } from "../../lib/practice/practiceCore";
import {
  browserStore,
  EFFECTS,
  HISTORY_KEY,
  LENGTHS,
  PREFS_KEY,
  type Preferences,
  type RecordRow,
} from "./store";
import { DESKTOP_SPOT_KEY, type Spot } from "./timerPlace";

interface Records {
  [PREFS_KEY]?: Partial<Preferences>;
  [HISTORY_KEY]?: RecordRow[];
  [DESKTOP_SPOT_KEY]?: Spot;
}
export type RecordKey = keyof Records;

/** Where the records live. A write of null removes one; a failed write throws
 * or rejects. */
export interface RecordStore {
  read(key: RecordKey): unknown;
  write(key: RecordKey, value: unknown): void | Promise<void>;
  /** Every record at once, null where there is none. Rejects when they cannot
   * be read, and then nothing is imported over them. */
  readAll?(): Promise<ReadonlyMap<RecordKey, unknown>>;
  /** All of `records` or none. Without it each is written, and put back when
   * one fails. */
  writeAll?(records: ReadonlyMap<RecordKey, unknown>): Promise<void>;
  /** Host-owned atomic import patch: the host merges preferences and history
   * and returns how many rounds were newly added (or null when the settings
   * file is blocked and the count is unconfirmed) plus the resulting records. */
  importPatch?(records: Records): Promise<{
    added: number | null;
    next: ReadonlyMap<RecordKey, unknown>;
  }>;
}

export interface DataPortLabels {
  export: string;
  /** Opens a file and imports it. */
  importFile: string;
  /** Imports the text in the field. */
  importText: string;
  text: string;
  exported: string;
  /** Nothing is stored here yet. */
  empty: string;
  /** How many rounds of the file were not here yet. */
  imported: (rounds: number) => string;
  /** Shown instead of an unconfirmed count when the file is blocked/unsaved. */
  importedPending?: string;
  /** Not a practice file, or a damaged one. Nothing was changed. */
  invalid: string;
  /** The records could not be stored. Nothing was changed. */
  failed: string;
}

export interface DataPortProps {
  labels: DataPortLabels;
  store?: RecordStore;
  /** Saves the exported file. The default is a browser download. */
  saveFile?: (name: string, text: string) => void;
  /** The records that changed, as they are stored now. */
  onImport?: (records: ReadonlyMap<RecordKey, unknown>) => void;
}

const KEYS = [PREFS_KEY, HISTORY_KEY, DESKTOP_SPOT_KEY] as const;
const FORMAT = "nanaho-practice";
const VERSION = 1;
const FILE_NAME = "nanaho-practice.json";
/** As many rounds as the store keeps. */
const MAX_ROUNDS = 200;
/** Far above 200 rounds, far below what would stall the page. */
const MAX_BYTES = 1_000_000;
const MAX_SPOT_PX = 100_000;

function download(name: string, text: string) {
  const url = URL.createObjectURL(
    new Blob([text], { type: "application/json" }),
  );
  const link = document.createElement("a");
  link.href = url;
  link.download = name;
  link.click();
  setTimeout(() => URL.revokeObjectURL(url), 10_000);
}

type Fields = Record<string, unknown>;

function isObject(value: unknown): value is Fields {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function whole(value: unknown, min: number, max: number): value is number {
  return Number.isSafeInteger(value) && between(value, min, max);
}

function between(value: unknown, min: number, max: number): value is number {
  return typeof value === "number" && value >= min && value <= max;
}

/** The valid fields: the store has a default for each of the others. */
function cleanPreferences(value: unknown): Partial<Preferences> | null {
  if (!isObject(value)) return null;
  const { minutes, effects, cooldown, reduced, introSeen } = value;
  const flag = (v: unknown): v is boolean => typeof v === "boolean";
  return {
    ...(LENGTHS.includes(minutes as number) && { minutes: minutes as number }),
    ...(whole(effects, 0, EFFECTS.length - 1) && { effects }),
    ...(flag(cooldown) && { cooldown }),
    ...((flag(reduced) || reduced === null) && { reduced }),
    ...(flag(introSeen) && { introSeen }),
  };
}

/** One round by the store's own rules, without fields it does not know. */
function cleanRow(value: unknown): RecordRow | null {
  if (!isObject(value)) return null;
  const { at, min, fx, cd, ws, we, cal, r } = value;
  const any = Number.MAX_SAFE_INTEGER;
  if (
    !whole(at, 0, 8.64e15) ||
    !LENGTHS.includes(min as number) ||
    !whole(fx, 0, EFFECTS.length - 1) ||
    typeof cd !== "boolean" ||
    !whole(ws, -any, any) ||
    !whole(we, -any, any) ||
    !whole(cal, -any, any) ||
    !Array.isArray(r) ||
    r.length !== REPORT_LEN ||
    !r.every((n) => whole(n, -any, any)) ||
    !((r as number[])[RP.calls]! > 0)
  )
    return null;
  return { at, min: min as number, fx, cd, ws, we, cal, r: r as number[] };
}

function cleanHistory(value: unknown): RecordRow[] | null {
  if (!Array.isArray(value)) return null;
  const rows = value.map(cleanRow).filter((row) => row !== null);
  // A damaged round goes alone, but a list of nothing else is no history.
  return value.length > 0 && rows.length === 0 ? null : rows;
}

function cleanSpot(value: unknown): Spot | null {
  if (!isObject(value)) return null;
  const { x, y, w } = value;
  if (
    !between(x, -MAX_SPOT_PX, MAX_SPOT_PX) ||
    !between(y, -MAX_SPOT_PX, MAX_SPOT_PX)
  )
    return null;
  return {
    x: Math.round(x),
    y: Math.round(y),
    ...(between(w, 1, MAX_SPOT_PX) && { w: Math.round(w) }),
  };
}

const CLEAN = {
  [PREFS_KEY]: cleanPreferences,
  [HISTORY_KEY]: cleanHistory,
  [DESKTOP_SPOT_KEY]: cleanSpot,
};

/** The records of an exported text, or null when any of it is not one. */
function parse(text: string): Records | null {
  let file: unknown;
  try {
    // Some editors save a byte order mark.
    file = JSON.parse(text.replace(/^\uFEFF/, ""));
  } catch {
    return null;
  }
  if (!isObject(file) || file.format !== FORMAT || file.version !== VERSION)
    return null;
  const stored = file.records;
  if (!isObject(stored)) return null;
  const records: Fields = {};
  for (const key of KEYS) {
    if (!Object.hasOwn(stored, key)) continue;
    const clean = CLEAN[key](stored[key]);
    if (clean === null) return null;
    records[key] = clean;
  }
  return Object.keys(records).length > 0 ? (records as Records) : null;
}

/** Both histories in time order, each round once, the newest ones kept. */
function merge(here: RecordRow[], there: RecordRow[]) {
  const rounds = new Map<string, RecordRow>();
  for (const row of here) rounds.set(JSON.stringify(row), row);
  const known = new Set(rounds.keys());
  for (const row of there) rounds.set(JSON.stringify(row), row);
  const kept = [...rounds]
    .sort(([, a], [, b]) => a.at - b.at)
    .slice(-MAX_ROUNDS);
  return {
    rows: kept.map(([, row]) => row),
    added: kept.filter(([id]) => !known.has(id)).length,
  };
}

async function load(
  store: RecordStore,
): Promise<ReadonlyMap<RecordKey, unknown>> {
  if (store.readAll) return store.readAll();
  const records = new Map<RecordKey, unknown>();
  for (const key of KEYS) {
    try {
      records.set(key, (await store.read(key)) ?? null);
    } catch {
      records.set(key, null);
    }
  }
  return records;
}

async function exportRecords(store: RecordStore): Promise<string | null> {
  const stored = await load(store);
  const records: Fields = {};
  for (const key of KEYS) {
    const clean = CLEAN[key](stored.get(key));
    if (clean !== null) records[key] = clean;
  }
  if (Object.keys(records).length === 0) return null;
  return JSON.stringify({ format: FORMAT, version: VERSION, records });
}

/** Stores all of `records` or none, and says how many rounds are new. */
async function importRecords(store: RecordStore, records: Records) {
  if (store.importPatch) {
    return store.importPatch(records);
  }
  const before = await load(store);
  let added = 0;
  const next = new Map<RecordKey, unknown>();
  for (const key of KEYS) {
    if (records[key] === undefined) continue;
    if (key === HISTORY_KEY) {
      const here = cleanHistory(before.get(key)) ?? [];
      const merged = merge(here, records[key] ?? []);
      added = merged.added;
      next.set(key, merged.rows);
    } else {
      next.set(key, records[key]);
    }
  }
  if (store.writeAll) {
    await store.writeAll(next);
    return { added, next };
  }
  const written: RecordKey[] = [];
  try {
    for (const [key, value] of next) {
      written.push(key);
      await store.write(key, value);
    }
  } catch (error) {
    for (const key of written) {
      try {
        await store.write(key, before.get(key) ?? null);
      } catch {
        /* the others can still go back */
      }
    }
    throw error;
  }
  return { added, next };
}

export function DataPort({
  labels,
  store = browserStore,
  saveFile = download,
  onImport,
}: DataPortProps) {
  const id = useId();
  const field = useRef<HTMLTextAreaElement>(null);
  const picker = useRef<HTMLInputElement>(null);
  const [text, setText] = useState("");
  const [status, setStatus] = useState("");
  const [busy, setBusy] = useState(false);

  const run = async (job: () => Promise<string>) => {
    if (busy) return;
    setBusy(true);
    setStatus("");
    try {
      setStatus(await job());
    } catch {
      setStatus(labels.failed);
    } finally {
      setBusy(false);
    }
  };

  const take = async (source: string) => {
    const records = source.length > MAX_BYTES ? null : parse(source);
    if (records === null) return labels.invalid;
    const { added, next } = await importRecords(store, records);
    setText("");
    onImport?.(next);
    return added === null
      ? (labels.importedPending ?? "")
      : labels.imported(added);
  };

  const onExport = () =>
    run(async () => {
      const json = await exportRecords(store);
      if (json === null) return labels.empty;
      setText(json);
      // Selected once it is drawn: ready to copy by hand.
      setTimeout(() => field.current?.select());
      saveFile(FILE_NAME, json);
      return labels.exported;
    });

  const onFile = (event: ChangeEvent<HTMLInputElement>) => {
    const file = event.target.files?.[0];
    // The same file again must be a change too.
    event.target.value = "";
    if (!file) return;
    void run(async () =>
      file.size > MAX_BYTES ? labels.invalid : take(await file.text()),
    );
  };

  return (
    <div className="pr-data" aria-busy={busy}>
      <div className="pr-data-row">
        <button
          type="button"
          className="btn"
          disabled={busy}
          onClick={() => void onExport()}
        >
          {labels.export}
        </button>
        <button
          type="button"
          className="btn"
          disabled={busy}
          onClick={() => picker.current?.click()}
        >
          {labels.importFile}
        </button>
        <input
          ref={picker}
          type="file"
          accept=".json,application/json"
          hidden
          onChange={onFile}
        />
      </div>
      <label className="label" htmlFor={id}>
        {labels.text}
      </label>
      <textarea
        className="field"
        ref={field}
        id={id}
        rows={3}
        spellCheck={false}
        autoComplete="off"
        value={text}
        onChange={(event) => setText(event.target.value)}
      />
      <button
        type="button"
        className="btn"
        disabled={busy || text.trim() === ""}
        onClick={() => void run(() => take(text))}
      >
        {labels.importText}
      </button>
      <p role="status">{status}</p>
    </div>
  );
}
