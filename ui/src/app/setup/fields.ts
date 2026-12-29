import { useEffect, useMemo, useRef, useState } from "react";
import type { SettingsSnapshot, SyncStatus } from "../../lib/bridge";
import {
  defaultLook,
  rhythmFromStored,
  rhythmWith,
  type RhythmField,
  type StoredLook,
} from "../../lib/customization";
import type { Translate } from "../../lib/i18n";
import { OVERLAY_FPS_DEFAULT } from "../../lib/timer";
import { savedEdit } from "../../mascot/savedEdit";
import { liveLook, liveRhythm } from "./liveDraft";

export {
  AdvancedOffsets,
  BattleTimePicker,
  FrameRateRow,
  ShowMsRow,
  SizeSlider,
  SyncChip,
  SyncedClockValue,
} from "./FieldControls";

const lookText = (l: StoredLook) =>
  [l.font, l.digit_rgba, l.ground_rgba, l.opacity_pct].join();

/** Fields of an edit; `undefined` takes that field's draft back. */
export type Edit<P> = { [K in keyof P]?: P[K] | undefined };

interface Live<T> {
  preview: (value: T, fps: number) => void;
  end: () => void;
}

/**
 * The fields a drag or an open picker holds, over the newest value (sent or
 * stored, `heldWrites`). Never a whole value: the other fields are always the
 * latest ones, also when those change (in another tab or window) in the middle
 * of a drag.
 */
function useEdits<T, P extends object>(
  newest: T,
  over: (base: T, part: Partial<P>) => T,
  live: Live<T>,
  fps: number,
) {
  const [draft, setDraft] = useState<Partial<P>>({});
  /** The same draft, readable by the event that changed it. */
  const at = useRef(draft);
  /** Whether the page that edits is still there; its end ends the live edit. */
  const here = useRef(true);
  useEffect(() => {
    here.current = true;
    return () => {
      here.current = false;
      live.end();
    };
  }, [live]);

  const show = () => {
    if (here.current && Object.keys(at.current).length)
      live.preview(over(newest, at.current), fps);
    else live.end();
  };
  const seen = useRef(newest);
  useEffect(() => {
    if (seen.current === newest) return;
    seen.current = newest;
    if (Object.keys(at.current).length) show();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [newest]);

  /** `saved`: the caller is saving `part` now, so it is a draft no more. */
  const change = (part: Edit<P>, saved: boolean) => {
    const next = { ...at.current, ...part } as Partial<P>;
    for (const key of Object.keys(part) as (keyof P)[])
      if (saved || part[key] === undefined) delete next[key];
    at.current = next;
    setDraft(next);
    if (!saved) show();
  };
  const shown = useMemo(
    () => (Object.keys(draft).length ? over(newest, draft) : newest),
    [newest, draft, over],
  );
  return { shown, change };
}

const overLook = (base: StoredLook, part: Partial<StoredLook>): StoredLook => ({
  ...base,
  ...part,
});

/**
 * The timer look being edited: a drag or a pick is previewed here and on the
 * running timer, and saved on release.
 */
export function useLookDraft(
  settings: SettingsSnapshot | null,
): [StoredLook, (part: Edit<StoredLook>, commit: boolean) => void] {
  const json = JSON.stringify(settings?.appearance?.overlay ?? null);
  const stored = useMemo(
    () => (JSON.parse(json) as StoredLook | null) ?? defaultLook(),
    [json],
  );
  const newest = liveLook.useNewest(stored);
  const { shown, change } = useEdits<StoredLook, StoredLook>(
    newest,
    overLook,
    liveLook,
    settings?.overlay_fps ?? OVERLAY_FPS_DEFAULT,
  );
  const onLook = (part: Edit<StoredLook>, commit: boolean) => {
    change(part, commit);
    if (!commit) return;
    const next = overLook(newest, part as Partial<StoredLook>);
    // Against the saved look: a drag has already drawn its own.
    savedEdit({ topic: "look", from: lookText(newest), to: lookText(next) });
    liveLook.commit(next);
  };
  return [shown, onLook];
}

/** The rhythm config every edit builds on: the newest one sent, else the
 * setting. The setting's object is new on every push: keyed by its JSON. */
export function useRhythm(setting: unknown): Int32Array {
  const json = JSON.stringify(setting ?? null);
  const stored = useMemo(() => rhythmFromStored(JSON.parse(json)), [json]);
  return liveRhythm.useNewest(stored);
}

export type RhythmChanges = Record<RhythmField, number | boolean>;

/**
 * The rhythm config the live preview draws: `newest` with a drag's or an
 * open colour picker's fields over it. The running timer draws the same.
 * Nothing is saved here: `saved` says that the caller is saving `part` now.
 */
export function useRhythmDraft(
  newest: Int32Array,
  fps: number,
): [Int32Array, (part: Edit<RhythmChanges>, saved?: boolean) => void] {
  const { shown, change } = useEdits<Int32Array, RhythmChanges>(
    newest,
    rhythmWith,
    liveRhythm,
    fps,
  );
  return [shown, (part, saved = false) => change(part, saved)];
}

export type ChipState =
  | "searching"
  | "holdover"
  | "locked"
  | "syncing"
  | "degraded";

export function syncChip(
  t: Translate,
  sync: SyncStatus | null,
): { text: string; state: ChipState } {
  if (!sync || sync.state === "UNSYNCED") {
    return { text: t("status_searching"), state: "searching" };
  }
  if (sync.state === "HOLDOVER")
    return { text: t("status_holdover"), state: "holdover" };
  if (sync.state === "GREEN") {
    return { text: t("status_locked", sync.uncertaintyMs), state: "locked" };
  }
  if (sync.state === "YELLOW") {
    return {
      text: t("status_syncing", sync.uncertaintyMs),
      state: "syncing",
    };
  }
  return { text: t("status_degraded", sync.uncertaintyMs), state: "degraded" };
}

/** The longest the chip and the line beside it can get: their room is kept,
 * so a new state moves neither Re-sync nor the page below. */
export function syncRoom(t: Translate): { chip: string; body: string } {
  const bodies = [
    t("syncing_remote"),
    t("status_holdover_body"),
    t("status_manual_fail"),
    t("status_searching_body"),
    ...[
      "status_manual_locked_body",
      "status_manual_body",
      "status_locked_body",
      "status_syncing_body",
      "status_degraded_body",
    ].map((key) => t(key, 99.9)),
  ];
  return {
    chip: t("status_degraded", 999),
    body: bodies.reduce((a, b) => (b.length > a.length ? b : a)),
  };
}

/** `resyncing`: the last manual result is not news while the next one runs. */
export function syncBody(
  t: Translate,
  sync: SyncStatus | null,
  resyncing = false,
): string {
  if (!sync) return t("syncing_remote");
  // Before any manual result: one can still be the last after a suspend.
  if (sync.state === "HOLDOVER") return t("status_holdover_body");
  const kind = resyncing ? "auto" : sync.kind;
  if (kind === "manual-failed") return t("status_manual_fail");
  if (kind === "manual") {
    if (sync.state === "UNSYNCED") return t("status_manual_fail");
    if (sync.uncertaintyMs <= 10.0)
      return t("status_manual_locked_body", sync.uncertaintyMs);
    return t("status_manual_body", sync.uncertaintyMs);
  }
  if (sync.state === "UNSYNCED") return t("status_searching_body");
  if (sync.uncertaintyMs <= 10.0)
    return t("status_locked_body", sync.uncertaintyMs);
  if (sync.uncertaintyMs <= 25.0)
    return t("status_syncing_body", sync.uncertaintyMs);
  return t("status_degraded_body", sync.uncertaintyMs);
}
