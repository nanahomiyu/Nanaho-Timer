import { useState } from "react";
import { AID, CFG, rhythmWith, windowGeometry } from "../../lib/customization";
import type { Locale, Translate } from "../../lib/i18n";
import { practiceCore, RECO, RP } from "../../lib/practice/practiceCore";
import { saveRhythm } from "../setup/rhythmModel";
import type { CalibrationTuning } from "./calibrationChange";
import { Decision } from "./Decision";
import { pad, setWindow, signed } from "./format";
import type { Result } from "./round";
import { best, EFFECTS, LENGTHS, type RecordRow } from "./store";

const percent = (r: number[]) => Math.round(r[RP.hitRatePermille] / 10) + "%";
const mean = (r: number[]) =>
  Math.sign(r[RP.meanX100]) * Math.round(Math.abs(r[RP.meanX100]) / 100);
const spread = (r: number[]) => Math.round(r[RP.sdX100] / 100);
const steady = (r: number[]) =>
  r[RP.taps] > 1 ? "±" + spread(r) + " ms" : "-";
const average = (r: number[]) => (r[RP.taps] ? signed(mean(r)) : "-");
// Taps outside the histogram range still count toward the score.
// Older reports without this count show zero.
const farOff = (r: number[]) =>
  practiceCore.practiceFarOff(Float64Array.from(r));

interface ReportProps {
  t: Translate;
  result: Result & { newBest: boolean };
  rhythm: Int32Array;
  tuning: CalibrationTuning;
  effects: number;
  setEffects: (level: number) => void;
  again: () => void;
}

interface Suggestion {
  title: string;
  detail: string;
  apply?: () => void;
  applied?: boolean;
  label?: string;
  /** Calibration, before and after. */
  change?: [number, number];
  undo?: () => void;
}

// A suggestion only reads as applied once the corresponding setting has
// changed. Re-opening History and returning preserves that state.
function suggestion(
  { t, result, rhythm, tuning, effects, setEffects }: ReportProps,
  [code, x, y]: Float64Array,
): Suggestion {
  const r = result.row.r;
  switch (code) {
    case RECO.moreTaps:
      return {
        title: t("practice_reco_more_title"),
        detail: t("practice_reco_more_detail", y, x),
      };
    case RECO.calibration: {
      const id = result.row.at;
      const done = tuning.confirmed(id);
      const applied = tuning.value === x;
      return {
        title: t(
          y > 0 ? "practice_reco_cal_late" : "practice_reco_cal_early",
          Math.abs(mean(r)),
        ),
        detail: t(
          y > 0 ? "practice_reco_cal_earlier" : "practice_reco_cal_later",
          signed(x),
          Math.abs(x - result.row.cal),
        ),
        change: [done?.before ?? (applied ? result.row.cal : tuning.value), x],
        apply: () => tuning.apply(id, x),
        applied,
        ...(done ? { undo: () => tuning.undo(id) } : {}),
      };
    }
    case RECO.highwayOn:
    case RECO.highwayApproach:
      return {
        title: t("practice_reco_spread", spread(r)),
        detail: [
          t("cue_highway"),
          t("rhythm_approach") + " " + t("rhythm_ms", x),
        ].join(" · "),
        apply: () =>
          saveRhythm(
            rhythmWith(rhythm, {
              aids: rhythm[CFG.aids] | AID.HIGHWAY,
              highway_approach_ms: x,
            }),
          ),
        applied:
          !!(rhythm[CFG.aids] & AID.HIGHWAY) &&
          rhythm[CFG.highway_approach_ms] === x,
      };
    case RECO.windowWider: {
      // The window as it is now: its start may have moved since the round.
      const start = rhythm[CFG.window_start_cs];
      const now = windowGeometry(start, rhythm[CFG.window_end_cs]);
      return {
        title: t("practice_reco_wider", x),
        detail: t("practice_reco_wider_detail", y),
        ...(x <= 200
          ? {
              label: t("practice_reco_wider_apply", x),
              apply: () => saveRhythm(rhythmWith(rhythm, setWindow(start, x))),
              applied: now.widthMs === x,
            }
          : {}),
      };
    }
    case RECO.windowTighter:
      return {
        title: t("practice_reco_tighter"),
        detail: t(
          "practice_reco_tighter_detail",
          Math.round(x / 100),
          Math.round(y / 10),
        ),
      };
    case RECO.nextDistraction:
      return {
        title: t("practice_reco_next"),
        detail: t(
          "practice_reco_next_detail",
          t("practice_effects_" + EFFECTS[x]),
        ),
        apply: () => setEffects(x),
        applied: effects === x,
        label: t("practice_reco_next_apply"),
      };
    case RECO.rowResting:
      return {
        title: t("practice_reco_resting", x),
        detail: t("practice_reco_resting_detail"),
      };
    case RECO.missedCalls:
      return {
        title: t("practice_rec_missed_calls_title"),
        detail: t("practice_rec_missed_calls_detail"),
      };
    case RECO.calLimit:
      return {
        title: t("practice_rec_cal_limit_title"),
        detail: t("practice_rec_cal_limit_detail"),
      };
    default:
      return {
        title: t("practice_reco_none"),
        detail: t("practice_reco_none_detail"),
      };
  }
}

/** Before and after. The arrow is drawn: the UI face has no U+2192, and the
 * character alone would fetch a whole CJK fallback font. */
function Change({ t, change }: { t: Translate; change: [number, number] }) {
  const [before, after] = change.map(
    (ms) => signed(ms) + " " + t("calibration_unit"),
  );
  return (
    <p
      className="pr-change num"
      role="img"
      aria-label={t("practice_calibration_change", before, after)}
    >
      <span>{before}</span>
      <svg
        aria-hidden="true"
        width="16"
        height="12"
        viewBox="0 0 16 12"
        fill="none"
        stroke="currentColor"
        strokeWidth="1.8"
        strokeLinecap="round"
        strokeLinejoin="round"
      >
        <path d="M1.5 6h13M10 1.5 14.5 6 10 10.5" />
      </svg>
      <b>{after}</b>
    </p>
  );
}

function Advice({ t, item }: { t: Translate; item: Suggestion }) {
  const { applied, apply, undo } = item;
  const act = applied ? undo : apply;
  return (
    <div className="pr-suggestion">
      <div>
        <h3>{item.title}</h3>
        <p className="hint">{item.detail}</p>
        {item.change && <Change t={t} change={item.change} />}
      </div>
      {apply && (
        <div className="pr-act">
          {applied && (
            <span className="pr-applied">
              <svg
                aria-hidden="true"
                width="12"
                height="12"
                viewBox="0 0 12 12"
                fill="none"
                stroke="currentColor"
                strokeWidth="2"
                strokeLinecap="round"
                strokeLinejoin="round"
              >
                <path d="M2 6.5 4.8 9.2 10 3.2" />
              </svg>
              {t("practice_applied")}
            </span>
          )}
          {/* One button for Apply and Undo keeps the keyboard's place. The rest
              of a double click, or a held Enter, never takes the change back. */}
          {act && (
            <button
              className={applied ? "btn" : "btn btn-primary"}
              data-pointer-toggle=""
              onKeyDown={(e) => {
                if (e.repeat && e.key === "Enter") e.preventDefault();
              }}
              onClick={(e) => {
                if (e.detail < 2) act();
              }}
            >
              {applied
                ? t("practice_undo")
                : (item.label ?? t("practice_apply"))}
            </button>
          )}
        </div>
      )}
    </div>
  );
}

const HIST_TICKS = [-250, -100, 0, 100, 250];

function Histogram({ t, result }: { t: Translate; result: Result }) {
  const r = result.row.r;
  const bins = result.histogram;
  // The core puts the two overflow bins after the 50 regular bins.
  const heights = [bins[50], ...bins.subarray(0, 50), bins[51]];
  const max = Math.max(...heights, 1);
  const percentPerMs = 100 / (heights.length * 10);
  const width = Math.min(r[RP.windowMs], 500) * percentPerMs;
  const meanMs = Math.max(-255, Math.min(255, r[RP.meanX100] / 100));
  return (
    <figure aria-label={t("practice_hist_a11y")}>
      <div className="pr-axis">
        <span>{t("practice_hist_early")}</span>
        {t("practice_hist_late")}
      </div>
      <div className="pr-hist">
        <div style={{ width: width + "%" }} />
        {heights.map((n, i) => (
          <i
            key={i}
            data-edge={i === 0 || i === heights.length - 1 ? "" : undefined}
            style={{ height: (n * 100) / max + "%" }}
          />
        ))}
        {r[RP.taps] > 0 && (
          <b
            style={{
              left: 50 + meanMs * percentPerMs + "%",
            }}
          />
        )}
      </div>
      <figcaption className="pr-ticks num">
        {HIST_TICKS.map((ms) => (
          <span key={ms} style={{ left: 50 + ms * percentPerMs + "%" }}>
            {signed(ms)}
            {ms === 0 && " " + t("calibration_unit")}
          </span>
        ))}
      </figcaption>
    </figure>
  );
}

export function Report(props: ReportProps) {
  const { t, result, again } = props;
  const { row } = result;
  const r = row.r;
  const caption = !r[RP.taps]
    ? "average"
    : Math.abs(r[RP.meanX100]) < 1000
      ? "on_target"
      : mean(r) > 0
        ? "average_late"
        : "average_early";
  const counts = [
    ["perfect", r[RP.perfect]],
    ["great", r[RP.great]],
    ["good", r[RP.good]],
    ["miss", r[RP.miss]],
    ["resting", r[RP.rowResting]],
    ["strays", r[RP.strays]],
    ["far", farOff(r)],
  ] as const;
  return (
    <div className="pr-cols pr-docked">
      <div className="pr-scroll">
        <section className="card pr-panel pr-stats">
          <div className="pr-grade">
            <b className="num">{"SABCD"[r[RP.grade]]}</b>
            <div>
              <strong className="num">{r[RP.score]}</strong>{" "}
              {t("practice_points")}
              <p>{t("practice_report_calls", r[RP.hits], r[RP.calls])}</p>
              {result.newBest && (
                <strong className="pr-gold">{t("practice_new_best")}</strong>
              )}
            </div>
          </div>
          <div className="pr-stats-row">
            <div>
              <b className="num">
                {average(r)}
                {r[RP.taps] ? " ms" : ""}
              </b>
              {t("practice_" + caption)}
            </div>
            <div>
              <b className="num">{steady(r)}</b>
              {t("practice_steadiness")}
            </div>
            <div>
              <b className="num">{percent(r)}</b>
              {t("practice_in_window")}
            </div>
          </div>
          <div className="pr-counts">
            {counts.map(
              ([key, count], i) =>
                (i < 4 || count > 0) && (
                  <span key={key} data-tone={i}>
                    {t("practice_count_" + key, count)}
                  </span>
                ),
            )}
          </div>
          <Histogram t={t} result={result} />
          <p className="hint">
            {[
              t(
                "practice_meta_window",
                pad(row.ws),
                pad(row.we),
                r[RP.windowMs],
              ),
              t(
                "practice_meta_effects",
                t("practice_effects_" + EFFECTS[row.fx]),
              ),
              t("practice_summary_calibration", signed(row.cal)),
            ].join(" · ")}
          </p>
        </section>
        <section className="card pr-panel pr-advice">
          <h2>{t("practice_try_title")}</h2>
          {result.advice.map((record) => (
            <Advice key={record[0]} t={t} item={suggestion(props, record)} />
          ))}
        </section>
      </div>
      <div className="pr-go">
        <button className="btn btn-primary pr-start" onClick={again}>
          {t("practice_play_again")}
        </button>
      </div>
    </div>
  );
}

function ResultsTable({
  t,
  cols,
  rows,
}: {
  t: Translate;
  cols: string[];
  rows: string[][];
}) {
  return (
    <table>
      <thead>
        <tr>
          {cols.map((col) => (
            <th key={col}>{t("practice_col_" + col)}</th>
          ))}
        </tr>
      </thead>
      <tbody>
        {rows.map((row, i) => (
          <tr key={i}>
            {row.map((cell, j) => (
              <td key={j}>{cell}</td>
            ))}
          </tr>
        ))}
      </tbody>
    </table>
  );
}

export function History({
  t,
  locale,
  rows,
  covered = false,
  clear,
}: {
  t: Translate;
  locale: Locale;
  rows: RecordRow[];
  /** The turn message is over the page: an open question closes unanswered. */
  covered?: boolean;
  clear: () => void;
}) {
  /** The rounds an open "Clear" asks about: without them it has no question,
   * also when other rounds took their place (another tab, an import). */
  const [asked, ask] = useState<RecordRow[] | null>(null);
  if (asked && (covered || !rows.some((r) => asked.some((a) => a.at === r.at))))
    ask(null);
  const when = new Intl.DateTimeFormat(locale, {
    month: "short",
    day: "numeric",
    hour: "2-digit",
    minute: "2-digit",
    hourCycle: "h23",
  });
  if (!rows.length)
    return <p className="card pr-panel">{t("practice_history_empty")}</p>;
  return (
    <div className="pr-cols pr-history">
      <section className="card pr-panel">
        <h2>{t("practice_best_title")}</h2>
        <ResultsTable
          t={t}
          cols={["round", "score", "in_window", "steady"]}
          rows={LENGTHS.flatMap((minutes) =>
            best(rows, minutes).map(({ r }, i) => [
              t("practice_best_row", minutes, i + 1),
              String(r[RP.score]),
              percent(r),
              steady(r),
            ]),
          )}
        />
      </section>
      <section className="card pr-panel">
        <h2>{t("practice_last_title")}</h2>
        <ResultsTable
          t={t}
          cols={["when", "average", "steady", "in_window", "effects"]}
          rows={rows
            .slice(-12)
            .reverse()
            .map(({ at, r, fx }) => [
              when.format(at),
              average(r),
              steady(r),
              percent(r),
              t("practice_effects_" + EFFECTS[fx]),
            ])}
        />
        <button className="btn" onClick={() => ask(rows)}>
          {t("practice_clear")}
        </button>
      </section>
      {asked && (
        <Decision
          title={t("practice_clear_confirm")}
          cancel={() => ask(null)}
          label={t("practice_cancel")}
        >
          <button
            className="btn btn-danger"
            onClick={() => {
              ask(null);
              clear();
            }}
          >
            {t("practice_clear")}
          </button>
        </Decision>
      )}
    </div>
  );
}
