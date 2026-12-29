/**
 * Host-owned Battle Practice records (`preferences`, `history`, `timerSpot`).
 *
 * On desktop the host owns the stored value: every edit (one preference field,
 * one finished round with its own id, clear history, timer spot, or import) is
 * sent immediately as a small patch (`patch_practice_records`) carrying this
 * page's monotonically increasing sequence number. The page shows the host's
 * authoritative value plus its own still-pending edits in order, compacting
 * blocked-unsaved edits to a bounded state on both sides. `localStorage` is
 * only a best-effort first-paint mirror. In the browser app there is no host
 * and `localStorage` is the store.
 */
import type {
  PracticePatch,
  PracticePatchAck,
  PracticeRecords,
} from "@nanaho/shared/contracts";
import type { RecordKey, RecordStore } from "./DataPort";
import {
  append,
  browserStore,
  HISTORY_KEY,
  history,
  PREFS_KEY,
  type RecordRow,
} from "./store";
import {
  DESKTOP_SPOT_KEY,
  holdSpot,
  setDesktopSpotPatcher,
  type Spot,
} from "./timerPlace";

export type HostRecords = ReadonlyMap<RecordKey, unknown>;

interface PendingPatch {
  seq: number;
  patch: PracticePatch;
}

type HistoryOp =
  | { kind: "import"; rows: RecordRow[] }
  | { kind: "append"; rows: RecordRow[] };

/** Compacted pending state for edits accepted in memory while the host's
 * settings file is unreadable: <= 5 preference keys, <= 1 spot,
 * and bounded coalesced history ops preserving exact Import vs Append ordering. */
interface CompactPending {
  preferences: Record<string, unknown>;
  hasTimerSpot: boolean;
  timerSpot: Record<string, unknown> | null;
  clearedHistory: boolean;
  historyOps: HistoryOp[];
}

function emptyCompact(): CompactPending {
  return {
    preferences: {},
    hasTimerSpot: false,
    timerSpot: null,
    clearedHistory: false,
    historyOps: [],
  };
}

function hostBridge() {
  const api = typeof window !== "undefined" ? window.pywebview?.api : undefined;
  return typeof api?.get_practice_records === "function" &&
    typeof api.patch_practice_records === "function"
    ? {
        get: api.get_practice_records,
        patch: api.patch_practice_records,
      }
    : null;
}

/** Whether a host owns the practice records. */
export const practiceOnHost = () => hostBridge() !== null;

let hostRecords: PracticeRecords | null = null;
let hostRevision = -1;
let hostAckedSeq = 0;
let nextSeq = 0;
let nextRoundSeq = 0;
let nextClientSeq = 0;
let pageClientId = newClientId();
let pending: PendingPatch[] = [];
let unsavedCompact: CompactPending | null = null;
const listeners = new Set<() => void>();

function newClientId(): string {
  const uuid =
    typeof crypto !== "undefined" && typeof crypto.randomUUID === "function"
      ? crypto.randomUUID()
      : null;
  return uuid ?? `page-${Date.now().toString(36)}-${++nextClientSeq}`;
}

/** Unique id for a finished round so retries or re-reads never double it. */
export function newRoundId(): string {
  const uuid =
    typeof crypto !== "undefined" && typeof crypto.randomUUID === "function"
      ? crypto.randomUUID()
      : null;
  return uuid ?? `${Date.now().toString(36)}-${++nextRoundSeq}`;
}

function readMirror(): PracticeRecords {
  const read = (key: string): unknown => {
    try {
      return JSON.parse(localStorage.getItem(key) ?? "null");
    } catch {
      return null;
    }
  };
  return {
    preferences: read(PREFS_KEY),
    history: read(HISTORY_KEY),
    timerSpot: read(DESKTOP_SPOT_KEY),
  };
}

function writeMirror(records: PracticeRecords): void {
  holdSpot(records.timerSpot ?? null);
  const pairs: [RecordKey, unknown][] = [
    [PREFS_KEY, records.preferences ?? null],
    [HISTORY_KEY, records.history ?? null],
    [DESKTOP_SPOT_KEY, records.timerSpot ?? null],
  ];
  for (const [key, value] of pairs) {
    try {
      void browserStore.write(key, value);
    } catch {
      /* the host has it */
    }
  }
}

function roundKey(row: RecordRow): string {
  return JSON.stringify([
    row.at,
    row.min,
    row.fx,
    row.cd,
    row.ws,
    row.we,
    row.cal,
    row.r,
  ]);
}

function rowId(row: unknown): string | null {
  return typeof (row as { id?: unknown } | null)?.id === "string"
    ? (row as { id: string }).id
    : null;
}

function mergeRows(
  existing: RecordRow[],
  incoming: RecordRow[],
  dedupContent: boolean,
  sortByAt: boolean,
): RecordRow[] {
  const ids = new Set(existing.map(rowId).filter(Boolean));
  const keys = new Set(existing.map(roundKey));
  const merged = [...existing];
  for (const row of incoming) {
    const id = rowId(row);
    const key = roundKey(row);
    if ((id && ids.has(id)) || (dedupContent && keys.has(key))) continue;
    if (id) ids.add(id);
    keys.add(key);
    merged.push(row);
  }
  if (sortByAt) merged.sort((a, b) => a.at - b.at);
  return merged.slice(-200);
}

function hasCompactId(acc: CompactPending, id: string): boolean {
  return acc.historyOps.some((op) => op.rows.some((row) => rowId(row) === id));
}

function boundHistoryOps(ops: HistoryOp[]): void {
  while (ops.length > 16) {
    const a = ops.shift()!;
    const b = ops.shift()!;
    if (a.kind === "append" && b.kind === "append") {
      ops.unshift({
        kind: "append",
        rows: mergeRows(a.rows, b.rows, false, false),
      });
    } else {
      ops.unshift({
        kind: "import",
        rows: mergeRows(a.rows, b.rows, true, true),
      });
    }
  }
}

function foldCompact(acc: CompactPending, patch: PracticePatch): void {
  switch (patch.kind) {
    case "preferences":
      Object.assign(acc.preferences, patch.preferences);
      break;
    case "timerSpot":
      acc.hasTimerSpot = true;
      acc.timerSpot = patch.spot;
      break;
    case "clearHistory":
      acc.clearedHistory = true;
      acc.historyOps = [];
      break;
    case "appendRound": {
      if (hasCompactId(acc, patch.id)) break;
      const tagged = { ...patch.round, id: patch.id } as unknown as RecordRow;
      const last = acc.historyOps.at(-1);
      if (last?.kind === "append") {
        last.rows = append(last.rows, tagged);
      } else {
        acc.historyOps.push({ kind: "append", rows: [tagged] });
      }
      const tail = acc.historyOps.at(-1);
      if (tail?.kind === "append" && tail.rows.length >= 200) {
        acc.clearedHistory = true;
        acc.historyOps = [tail];
      }
      boundHistoryOps(acc.historyOps);
      break;
    }
    case "import":
      if (patch.preferences) Object.assign(acc.preferences, patch.preferences);
      if (patch.timerSpot !== undefined) {
        acc.hasTimerSpot = true;
        acc.timerSpot = patch.timerSpot;
      }
      if (patch.history) {
        const incoming = patch.history as unknown as RecordRow[];
        const last = acc.historyOps.at(-1);
        if (last?.kind === "import") {
          last.rows = mergeRows(last.rows, incoming, true, true);
        } else {
          acc.historyOps.push({
            kind: "import",
            rows: mergeRows([], incoming, true, true),
          });
        }
        boundHistoryOps(acc.historyOps);
      }
      break;
  }
}

function applyCompact(
  base: PracticeRecords,
  acc: CompactPending | null,
): PracticeRecords {
  if (!acc) return base;
  let next = base;
  if (Object.keys(acc.preferences).length > 0) {
    const prev =
      next.preferences &&
      typeof next.preferences === "object" &&
      !Array.isArray(next.preferences)
        ? (next.preferences as Record<string, unknown>)
        : {};
    next = { ...next, preferences: { ...prev, ...acc.preferences } };
  }
  if (acc.hasTimerSpot) {
    next = { ...next, timerSpot: acc.timerSpot };
  }
  if (acc.clearedHistory || acc.historyOps.length > 0) {
    let merged = acc.clearedHistory ? [] : history(next.history ?? null);
    for (const op of acc.historyOps) {
      merged =
        op.kind === "import"
          ? mergeRows(merged, op.rows, true, true)
          : mergeRows(merged, op.rows, false, false);
    }
    next = { ...next, history: merged };
  }
  return next;
}

function applyPatch(
  base: PracticeRecords,
  patch: PracticePatch,
): PracticeRecords {
  switch (patch.kind) {
    case "preferences": {
      const prev =
        base.preferences &&
        typeof base.preferences === "object" &&
        !Array.isArray(base.preferences)
          ? (base.preferences as Record<string, unknown>)
          : {};
      return {
        ...base,
        preferences: { ...prev, ...patch.preferences },
      };
    }
    case "appendRound": {
      const rows = history(base.history ?? null);
      if (rows.some((row) => rowId(row) === patch.id)) return base;
      const tagged = { ...patch.round, id: patch.id } as unknown as RecordRow;
      return {
        ...base,
        history: append(rows, tagged),
      };
    }
    case "clearHistory":
      return { ...base, history: [] };
    case "timerSpot":
      return { ...base, timerSpot: patch.spot };
    case "import": {
      let next = base;
      if (patch.preferences) {
        next = applyPatch(next, {
          kind: "preferences",
          preferences: patch.preferences,
        });
      }
      if (patch.timerSpot !== undefined) {
        next = { ...next, timerSpot: patch.timerSpot };
      }
      if (patch.history) {
        next = {
          ...next,
          history: mergeRows(
            history(next.history ?? null),
            patch.history as unknown as RecordRow[],
            true,
            true,
          ),
        };
      }
      return next;
    }
  }
}

function notify(): void {
  for (const listener of listeners) listener();
}

function syncView(mirror = true): void {
  const effective = currentPracticeRecords();
  if (mirror) writeMirror(effective);
  else holdSpot(effective.timerSpot ?? null);
  notify();
}

/** Whether the host's authoritative records have been received at least once
 * during this page load (false before initial hydration on a fresh cache). */
export function isPracticeHostHydrated(): boolean {
  return hostRecords !== null;
}

/** Authoritative host records (or first-paint mirror before first read) plus
 * any compacted blocked-unsaved state and still-pending edits in order. */
export function currentPracticeRecords(): PracticeRecords {
  const base = applyCompact(hostRecords ?? readMirror(), unsavedCompact);
  return pending.reduce((acc, item) => applyPatch(acc, item.patch), base);
}

/** Current size of in-flight + compacted blocked queues. */
export function practicePendingStats(): {
  inFlight: number;
  unsavedPrefKeys: number;
  unsavedRounds: number;
} {
  return {
    inFlight: pending.length,
    unsavedPrefKeys: unsavedCompact
      ? Object.keys(unsavedCompact.preferences).length
      : 0,
    unsavedRounds: unsavedCompact
      ? unsavedCompact.historyOps.reduce((sum, op) => sum + op.rows.length, 0)
      : 0,
  };
}

/** Subscribe to host record updates (pushes, patch confirmations, rollbacks). */
export function subscribePracticeHost(listener: () => void): () => void {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
}

/** Adopt authoritative records from the host (`get_practice_records`,
 * `patch_practice_records` answer, or `practiceRecordsChanged` push). */
export function adoptHostPracticeRecords(
  records: PracticeRecords,
  alwaysNotify = false,
): void {
  let changed = alwaysNotify;
  if (
    records.ackedClient === pageClientId &&
    typeof records.ackedSeq === "number" &&
    records.ackedSeq > hostAckedSeq
  ) {
    hostAckedSeq = records.ackedSeq;
    const before = pending.length;
    pending = pending.filter((item) => item.seq > hostAckedSeq);
    if (pending.length !== before) changed = true;
  }
  if (
    typeof records.revision !== "number" ||
    records.revision >= hostRevision
  ) {
    if (typeof records.revision === "number") {
      hostRevision = records.revision;
    }
    hostRecords = records;
    // Any blocked-unsaved edits were replayed into the host's authoritative
    // merged records upon recovery.
    unsavedCompact = null;
    changed = true;
  }
  if (changed) syncView(true);
}

/** Reset cached module state between mounts. */
export function resetPracticeHostStore(): void {
  hostRecords = null;
  hostRevision = -1;
  hostAckedSeq = 0;
  nextSeq = 0;
  pageClientId = newClientId();
  pending = [];
  unsavedCompact = null;
  holdSpot(undefined);
}

export interface PatchOutcome {
  accepted: boolean;
  unsaved: boolean;
  /** Number of newly added rounds, or null when the file is blocked and the
   * count cannot be confirmed yet. */
  addedRounds: number | null;
  code?: string;
}

/** Send one incremental patch to the host immediately. Shows optimistically
 * until confirmed; drops and rolls back on refusal. */
export async function sendPracticePatch(
  patch: PracticePatch,
): Promise<PatchOutcome> {
  const host = hostBridge();
  if (!host) {
    return { accepted: false, unsaved: false, addedRounds: 0, code: "no_host" };
  }
  const clientId = pageClientId;
  const seq = ++nextSeq;
  pending = [...pending, { seq, patch }];
  syncView(false);

  let answer: PracticePatchAck;
  try {
    answer = await host.patch(patch, seq, clientId);
  } catch (err) {
    console.error("practice patch failed", err);
    if (clientId === pageClientId) {
      pending = pending.filter((item) => item.seq !== seq);
      syncView(false);
    }
    return {
      accepted: false,
      unsaved: false,
      addedRounds: 0,
      code: "save_failed",
    };
  }

  if (clientId !== pageClientId) {
    return {
      accepted: answer.ok || answer.code === "settings_unsaved",
      unsaved: answer.code === "settings_unsaved",
      addedRounds: answer.ok ? (answer.addedRounds ?? 0) : null,
      ...(answer.code !== undefined && { code: answer.code }),
    };
  }

  if (answer.ok) {
    const removed = pending.some((item) => item.seq === seq);
    pending = pending.filter((item) => item.seq !== seq);
    if (answer.records) {
      adoptHostPracticeRecords(answer.records, removed);
    } else if (seq > hostAckedSeq) {
      hostRecords = applyPatch(hostRecords ?? readMirror(), patch);
      syncView(true);
    } else if (removed) {
      syncView(true);
    }
    return {
      accepted: true,
      unsaved: false,
      addedRounds: answer.addedRounds ?? 0,
    };
  }

  if (answer.code === "settings_unsaved") {
    const removed = pending.some((item) => item.seq === seq);
    pending = pending.filter((item) => item.seq !== seq);
    if (answer.records) {
      adoptHostPracticeRecords(answer.records, removed);
    } else if (seq > hostAckedSeq) {
      unsavedCompact ??= emptyCompact();
      foldCompact(unsavedCompact, patch);
      syncView(true);
    } else if (removed) {
      syncView(true);
    }
    return {
      accepted: true,
      unsaved: true,
      addedRounds: answer.addedRounds ?? null,
      code: answer.code,
    };
  }

  console.error("practice patch refused", answer.code);
  pending = pending.filter((item) => item.seq !== seq);
  syncView(false);
  return {
    accepted: false,
    unsaved: false,
    addedRounds: 0,
    code: answer.code ?? "save_failed",
  };
}

setDesktopSpotPatcher((spot) => {
  if (practiceOnHost()) {
    void sendPracticePatch({
      kind: "timerSpot",
      spot: { ...spot } as Record<string, unknown>,
    });
  }
});

/** Read the host's authoritative records, or null without a host. Rejects when
 * the settings file cannot be read yet (`not_ready`). */
export async function hydratePracticeFromHost(): Promise<PracticeRecords | null> {
  const host = hostBridge();
  if (!host) return null;
  const records = await host.get();
  if ("ok" in records && (records as { ok?: boolean }).ok === false) {
    throw new Error("the practice records could not be read");
  }
  adoptHostPracticeRecords(records, true);
  return currentPracticeRecords();
}

function recordsMap(records: PracticeRecords): HostRecords {
  return new Map<RecordKey, unknown>([
    [PREFS_KEY, records.preferences ?? null],
    [HISTORY_KEY, records.history ?? null],
    [DESKTOP_SPOT_KEY, records.timerSpot ?? null],
  ]);
}

/** The store `DataPort` moves records in and out of. */
export function createPracticeRecordStore(): RecordStore {
  const host = hostBridge();
  if (!host) return browserStore;
  return {
    read: async (key) => {
      const records = await hydratePracticeFromHost();
      return records ? recordsMap(records).get(key) : null;
    },
    write: async (key, value) => {
      const patch: PracticePatch =
        key === PREFS_KEY
          ? {
              kind: "preferences",
              preferences: (value ?? {}) as Record<string, unknown>,
            }
          : key === DESKTOP_SPOT_KEY
            ? {
                kind: "timerSpot",
                spot: (value as Spot | null)
                  ? ({ ...(value as Spot) } as Record<string, unknown>)
                  : null,
              }
            : { kind: "clearHistory" };
      const res = await sendPracticePatch(patch);
      if (!res.accepted) throw new Error(res.code ?? "save_failed");
    },
    readAll: async () => {
      const records = await hydratePracticeFromHost();
      if (!records) throw new Error("the practice records could not be read");
      return recordsMap(records);
    },
    importPatch: async (imported) => {
      const patch: Extract<PracticePatch, { kind: "import" }> = {
        kind: "import",
        ...(imported[PREFS_KEY] !== undefined && {
          preferences: imported[PREFS_KEY] as Record<string, unknown>,
        }),
        ...(imported[HISTORY_KEY] !== undefined && {
          history: imported[HISTORY_KEY] as unknown as Record<
            string,
            unknown
          >[],
        }),
        ...(imported[DESKTOP_SPOT_KEY] !== undefined && {
          timerSpot: imported[DESKTOP_SPOT_KEY] as unknown as Record<
            string,
            unknown
          >,
        }),
      };
      const res = await sendPracticePatch(patch);
      if (!res.accepted) throw new Error(res.code ?? "save_failed");
      return {
        added: res.addedRounds,
        next: recordsMap(currentPracticeRecords()),
      };
    },
  };
}
