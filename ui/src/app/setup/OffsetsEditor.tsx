/**
 * Advanced-mode offsets: up to `MAX_OFFSETS` (6) rows, each a millisecond
 * value, its seconds equivalent and the live readout it shows on the
 * floating timer. Drafts stay editable, but only valid rows reach the host.
 *
 * Every row's live readout comes from one frame loop (not one per row), on
 * the setup live rate, touching the DOM only when a digit changes.
 */
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { api } from "../../lib/bridge";
import { onAnchor, utcNowMs } from "../../lib/clock";
import { browserFrameLoopHost, startFrameLoop } from "../../lib/frameLoop";
import { gestureQueue } from "../../lib/gestureQueue";
import { heldWrites } from "../../lib/heldWrites";
import type { Translate } from "../../lib/i18n";
import {
  MAX_OFFSETS,
  OFFSET_MS_LIMIT,
  classifyPhase,
  formatOffsetSeconds,
  frameTick,
  type Boundaries,
} from "../../lib/timer";
import { Segmented, SwitchRow } from "../../components/controls";
import { cancelDraft, useDraft } from "../../components/layers";
import { useRemoteEdits } from "../../components/sliderDraft";
import { imeKey } from "../../lib/shortcuts";
import { OFFSET_TAGS_OFF, OFFSET_TAGS_ON } from "../../lib/customization";
import { savedEdit } from "../../mascot/savedEdit";
import { IconClose, IconPlus } from "./icons";

type Parsed = number | null | "invalid";

function parseOffset(raw: string): Parsed {
  const text = raw.trim();
  // A number-pad user may choose the sign before typing the first digit.
  if (!text || text === "-" || text === "+") return null;
  if (!/^[-+]?\d+$/.test(text)) return "invalid";
  const ms = Number(text);
  if (!Number.isSafeInteger(ms) || Math.abs(ms) > OFFSET_MS_LIMIT) {
    return "invalid";
  }
  return ms;
}

// A blur followed immediately by Remove or Done must reach the desktop
// bridge in order, even across a sheet close and reopen.
const sendOffsets = gestureQueue<() => Promise<void>>((send) => send());
const offsetWrites = heldWrites<readonly number[]>();
function saveOffsets(values: number[]): void {
  const sent = offsetWrites.hold(values);
  sendOffsets(() => sent(async () => (await api()).set_offsets(values)), true);
}
/** `saved`: the stored offset this row edits, null for a new row. */
type Row = { key: number; text: string; saved: number | null };

function secondsText(ms: number): string {
  const s = ms / 1000;
  return `${s > 0 ? "+" : ""}${s.toFixed(3).replace(/\.?0+$/, "")}`;
}

let rowKeySeq = 0;
const newKey = () => ++rowKeySeq;
const savedRow = (ms: number): Row => ({
  key: newKey(),
  text: String(ms),
  saved: ms,
});
const blankRow = (): Row => ({ key: newKey(), text: "", saved: null });
/** The setting as `useRemoteEdits` compares it. */
const asText = (offsets: readonly number[]) => offsets.join(",");

/** The row still stands for its stored offset: only an emptied or removed row
 * deletes one, a typing mistake or a lone sign never does. */
const holdsSaved = (row: Row) => row.saved !== null && row.text.trim() !== "";

/** Rows whose valid number cannot be saved without dropping a stored offset:
 * existing saved slots win first (an invalid edit keeps its slot), then
 * unsaved drafts up to `MAX_OFFSETS`. */
function overLimitRows(
  rows: readonly Row[],
  parsed: readonly Parsed[],
): boolean[] {
  const keptSaved = rows.filter(holdsSaved).length;
  let freeSlots = Math.max(0, MAX_OFFSETS - keptSaved);
  return rows.map((r, i) => {
    if (typeof parsed[i] !== "number" || r.saved !== null) return false;
    if (freeSlots > 0) {
      freeSlots--;
      return false;
    }
    return true;
  });
}

/** The row as it stands once its stored offset became `ms` (null: removed):
 * an edit in progress stays, an untouched row follows. Null: drop the row. */
function followed(row: Row, ms: number | null): Row | null {
  if (row.saved === ms) return row;
  if (parseOffset(row.text) !== row.saved) return { ...row, saved: ms };
  return ms === null ? null : { ...row, text: String(ms), saved: ms };
}

/**
 * The rows after the stored offsets were changed elsewhere. Stored rows pair
 * with the new list from both ends, then by position, so removing one offset
 * does not shift an edit onto its neighbour. New rows stay as they are.
 */
function mergeRows(
  rows: readonly Row[],
  stored: readonly number[],
  follow: (row: Row, ms: number | null) => Row | null,
): Row[] {
  const old = rows.flatMap((r) => r.saved ?? []);
  const most = Math.min(old.length, stored.length);
  let head = 0;
  while (head < most && old[head] === stored[head]) head++;
  let tail = 0;
  while (tail < most - head && old.at(-1 - tail) === stored.at(-1 - tail))
    tail++;
  const paired = most - tail;
  const added = stored.slice(paired, stored.length - tail).map(savedRow);
  const out: Row[] = [];
  let i = 0;
  let end = 0;
  for (const row of rows) {
    let next: Row | null = row;
    if (row.saved !== null) {
      if (i < paired) next = follow(row, stored[i] ?? null);
      else if (i < old.length - tail) next = follow(row, null);
      i++;
    }
    if (next) out.push(next);
    // New offsets go after the last pair, before the rows the tail kept.
    if (row.saved !== null && i <= old.length - tail) end = out.length;
  }
  out.splice(end, 0, ...added);
  return out;
}

export function OffsetsEditor(props: {
  enabled: boolean;
  stored: readonly number[];
  boundaries: Boundaries | null;
  rate: number | null;
  layout: number;
  tags: number;
  t: Translate;
}) {
  const { enabled, boundaries, rate, t } = props;
  // The same list for as long as its values are the same.
  const text = asText(props.stored);
  // eslint-disable-next-line react-hooks/exhaustive-deps
  const setting = useMemo(() => props.stored, [text]);
  const stored = offsetWrites.useNewest(setting);
  // Hydrated from settings. Later pushes update the untouched rows and never
  // clobber an edit.
  const [rows, setRows] = useState<Row[]>(() => {
    const init = stored.map(savedRow);
    while (init.length < 2) init.push(blankRow());
    return init;
  });
  /** The same rows, readable by the event that changed them. */
  const latest = useRef(rows);
  const write = (next: Row[]) => {
    latest.current = next;
    setRows(next);
  };
  const [entering, setEntering] = useState<number | null>(null);
  const liveRefs = useRef(new Map<number, HTMLSpanElement>());

  const parsed = rows.map((r) => parseOffset(r.text));
  const overLimit = overLimitRows(rows, parsed);
  const anyInvalid = parsed.some((p) => p === "invalid");
  const wrong = enabled && (anyInvalid || overLimit.some(Boolean));

  /** The rows hold an edit that is not saved yet. */
  const pending = useRef(false);
  /** The saved offset list this editor last adopted or sent. */
  const committed = useRef(asText(stored));
  /** The focused row as it was before this edit: Escape puts it back. */
  const before = useRef<Row | null>(null);
  const list = useRef<HTMLDivElement>(null);
  const commit = () => {
    if (!pending.current) return;
    pending.current = false;
    before.current = null;
    const nextParsed = latest.current.map((r) => parseOffset(r.text));
    const nextOver = overLimitRows(latest.current, nextParsed);
    const saved = latest.current.map((r, i) => {
      const p = nextParsed[i];
      if (typeof p !== "number")
        return holdsSaved(r) ? r : { ...r, saved: null };
      return { ...r, saved: nextOver[i] ? null : p };
    });
    write(saved);
    const numbers = saved.flatMap((r) => r.saved ?? []);
    const nextText = asText(numbers);
    if (nextText === committed.current) return;
    savedEdit({
      topic: "advanced",
      from: committed.current,
      to: nextText,
      introduce: enabled,
    });
    committed.current = nextText;
    sent(nextText, true);
    saveOffsets(numbers);
  };
  const sent = useRemoteEdits({
    stored: asText(stored),
    adopt: () => {
      committed.current = asText(stored);
      const was = before.current;
      const typing = !!list.current?.contains(document.activeElement);
      let next = mergeRows(latest.current, stored, (row, ms) => {
        // Escape now goes back to the new stored offset.
        if (was?.key === row.key && row.saved !== ms)
          before.current = {
            ...was,
            text: ms === null ? "" : String(ms),
            saved: ms,
          };
        return followed(row, ms);
      });
      // Empty places are used up first, unless one may be being filled in.
      while (!typing && next.length > 2) {
        const blank = next.findIndex((r) => !r.text && r.saved === null);
        if (blank < 0) break;
        next = next.filter((_, i) => i !== blank);
      }
      while (next.length < 2) next.push(blankRow());
      write(next);
    },
  });
  // WebKit can remove a focused input without a blur on step changes or
  // a native Back request. Only flush an edit the user actually made.
  const flush = useRef(commit);
  flush.current = commit;
  useLayoutEffect(() => () => flush.current(), []);
  const edit = (next: Row[]) => {
    pending.current = true;
    write(next);
  };

  useDraft({
    owns: (target) =>
      target instanceof Node && !!list.current?.contains(target),
    cancel: () => {
      const was = before.current;
      before.current = null;
      if (!was || !pending.current) return false;
      pending.current = false;
      write(latest.current.map((r) => (r.key === was.key ? was : r)));
      return true;
    },
  });

  // One loop for every row's live readout.
  const liveKey = parsed
    .map((p, i) => `${rows[i].key}:${typeof p === "number" ? p : "-"}`)
    .join(",");
  useEffect(() => {
    if (!enabled || !boundaries || rate === null) return;
    const items = rows
      .map((r, i) => ({ key: r.key, ms: parsed[i] }))
      .filter(
        (x): x is { key: number; ms: number } => typeof x.ms === "number",
      );
    if (!items.length) return;
    const last = new Map<number, string>();
    return startFrameLoop(
      {
        tickGrid(now, fps) {
          const tick = frameTick(now, 0, fps);
          const { remainingMs } = classifyPhase(tick.renderMs, boundaries);
          for (const it of items) {
            const text = formatOffsetSeconds(remainingMs, it.ms);
            if (last.get(it.key) === text) continue;
            const el = liveRefs.current.get(it.key);
            if (el) el.textContent = text;
            last.set(it.key, text);
          }
          return tick.waitMs;
        },
      },
      rate,
      browserFrameLoopHost(utcNowMs, onAnchor),
    );
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [enabled, boundaries, rate, liveKey]);

  // The six are readouts, so only filled rows count (the setup screen's
  // summary counts the same ones). Rows are drafts, bounded on their own.
  const filled = parsed.filter(
    (p, i) => (typeof p === "number" && !overLimit[i]) || holdsSaved(rows[i]),
  ).length;
  const full = filled >= MAX_OFFSETS;

  return (
    <div className="offs-wrap">
      <div className="offs" ref={list}>
        {rows.map((row, i) => {
          const p = parsed[i];
          const over = overLimit[i];
          const invalid = p === "invalid" || over;
          const negative = row.text.trimStart().startsWith("-");
          const change = (text: string) => {
            if (before.current?.key !== row.key) before.current = row;
            edit(rows.map((r) => (r.key === row.key ? { ...r, text } : r)));
          };
          return (
            <div
              key={row.key}
              className="orow"
              data-enter={entering === row.key || undefined}
            >
              <span className="ix num" aria-hidden="true">
                {i + 1}
              </span>
              <div className="offset-value">
                <button
                  className="offset-sign"
                  type="button"
                  disabled={!enabled}
                  aria-label={t("offset_sign_toggle", i + 1)}
                  aria-pressed={negative}
                  title={t(
                    negative ? "offset_sign_negative" : "offset_sign_positive",
                  )}
                  onClick={(event) => {
                    const digits = row.text.trim().replace(/^[-+]/, "");
                    change(negative ? digits : "-" + digits);
                    if (digits) commit();
                    event.currentTarget.parentElement
                      ?.querySelector("input")
                      ?.focus();
                  }}
                >
                  ±
                </button>
                <input
                  className="oin field"
                  inputMode="numeric"
                  placeholder={t("offset_placeholder")}
                  aria-label={t("offset_row_label", i + 1)}
                  aria-invalid={invalid}
                  aria-describedby={
                    p === "invalid"
                      ? "offset-error"
                      : over && !anyInvalid
                        ? "offset-limit-error"
                        : undefined
                  }
                  value={row.text}
                  disabled={!enabled}
                  onChange={(e) => change(e.target.value.replace(/^−/, "-"))}
                  onBlur={() => {
                    if (row.saved === null && typeof p === "number" && !over)
                      pending.current = true;
                    commit();
                  }}
                  onKeyDown={(e) => {
                    if (e.defaultPrevented || imeKey(e.nativeEvent)) return;
                    if (e.key === "Enter") e.currentTarget.blur();
                    if (e.key === "Escape" && cancelDraft(e.currentTarget)) {
                      e.preventDefault();
                      e.currentTarget.blur();
                    }
                  }}
                />
              </div>
              <span className="sec num">
                {typeof p === "number" && (
                  <>
                    {secondsText(p)}{" "}
                    <span className="unit">{t("offset_seconds_unit")}</span>
                  </>
                )}
              </span>
              <span
                className="live num"
                title={t("offset_preview_label")}
                ref={(el) => {
                  if (el) liveRefs.current.set(row.key, el);
                  else liveRefs.current.delete(row.key);
                }}
              >
                {typeof p === "number" ? "00" : ""}
              </span>
              <button
                type="button"
                className="btn btn-icon rm"
                aria-label={t("offset_remove", i + 1)}
                title={t("offset_remove", i + 1)}
                disabled={!enabled}
                onClick={() => {
                  edit(rows.filter((r) => r.key !== row.key));
                  commit();
                }}
              >
                <IconClose />
              </button>
            </div>
          );
        })}
      </div>
      {/* The error takes the button's place: under a finger nothing moves. */}
      <div className="offs-add">
        {wrong && (
          <p
            id={anyInvalid ? "offset-error" : "offset-limit-error"}
            className="err"
          >
            {anyInvalid ? t("offset_invalid") : t("offset_limit", MAX_OFFSETS)}
          </p>
        )}
        <button
          type="button"
          className="btn add"
          data-away={wrong || undefined}
          disabled={!enabled || full}
          onClick={() => {
            // No room for another draft: finish one that holds no value yet.
            if (rows.length >= MAX_OFFSETS) {
              list.current
                ?.querySelectorAll<HTMLInputElement>(".oin")
                .item(parsed.findIndex((p) => typeof p !== "number"))
                ?.focus();
              return;
            }
            const row = blankRow();
            write([...latest.current, row]);
            setEntering(row.key);
            // Focus the new row once it exists.
            requestAnimationFrame(() => {
              const inputs =
                document.querySelectorAll<HTMLInputElement>(".orow .oin");
              inputs[inputs.length - 1]?.focus();
              setEntering(null);
            });
          }}
        >
          <IconPlus />
          {full
            ? t("offset_limit", MAX_OFFSETS)
            : t("offset_add", filled, MAX_OFFSETS)}
        </button>
      </div>
      <div className="offs-foot">
        <div>
          <div className="row-label" style={{ marginBottom: 8 }}>
            {t("place_label")}
          </div>
          <Segmented
            label={t("place_label")}
            value={props.layout}
            disabled={!enabled}
            options={[
              { value: 0, label: t("place_auto") },
              { value: 1, label: t("place_below") },
              { value: 2, label: t("place_sides") },
            ]}
            onChange={(v) => {
              savedEdit({
                topic: "advanced",
                from: props.layout,
                to: v,
              });
              void api().then((b) => b.set_offset_layout(v));
            }}
          />
        </div>
        {/* tags: off by default, on shows +Ns beside every readout */}
        <SwitchRow
          label={t("tags_label")}
          hint={t("tags_hint")}
          checked={props.tags === OFFSET_TAGS_ON}
          disabled={!enabled}
          onChange={(v) => {
            const to = v ? OFFSET_TAGS_ON : OFFSET_TAGS_OFF;
            savedEdit({
              topic: "advanced",
              from: props.tags,
              to,
            });
            void api().then((b) => b.set_offset_tags(to));
          }}
        />
      </div>
    </div>
  );
}
