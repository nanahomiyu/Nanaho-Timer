/**
 * Rhythm aids v2 (docs/core-contracts.md section 13). Window Accent is on by
 * default; every other aid is opt-in and every aid has its own colour,
 * opacity, size and timing. The core sanitizes the packed config on every
 * edit (`rhythmWith`) and owns every range (`fieldRange`), the window geometry
 * (`windowGeometry`); this card only lays the controls out.
 */
import { useRef, useState } from "react";
import { AIDS, saveRhythm, type AidKey } from "./rhythmModel";
import { savedEdit } from "../../mascot/savedEdit";
import {
  ACCENT_STYLE,
  AID,
  CFG,
  NOTE_SHAPES,
  RHYTHM_DEFAULT,
  RHYTHM_FIELDS,
  WINDOW_PRESETS,
  CUE_FPS_PRESETS,
  fieldRange,
  rhythmWith,
  windowGeometry,
  type RhythmField,
} from "../../lib/customization";
import type { Translate } from "../../lib/i18n";
import { cancelDraft, useDraft } from "../../components/layers";
import { selectOnPress } from "../../components/selectOnPress";
import { imeKey } from "../../lib/shortcuts";
import { digitsOf } from "../../lib/timeEntry";
import {
  Choice,
  Radios,
  RangeField,
  Segmented,
  SwitchRow,
  Swatches,
  type Swatch,
} from "../../components/controls";
import type { Edit, RhythmChanges } from "./fields";
import { IconReset } from "./icons";

/** Keep the sync chip's green, yellow and red out of the aid presets
 * so the cues remain distinct from sync status. */
const AID_COLORS = [
  ["blue", 0x5b8cff],
  ["ice", 0x9db9ff],
  ["white", 0xf4f7ff],
  ["amber", 0xffc857],
  ["coral", 0xff8a65],
  ["jade", 0x4cc38a],
  ["violet", 0xc084fc],
  ["pink", 0xf472b6],
] as const;

const hex = (rgb: number) =>
  `#${(rgb & 0xffffff).toString(16).padStart(6, "0")}`;
const pad2 = (n: number) => String(n).padStart(2, "0");
const mod = (a: number, n: number) => ((a % n) + n) % n;

/** One colour row: the aid's default, the presets, a custom picker. */
function ColorRow(props: {
  label: string;
  value: number;
  fallback: number;
  t: Translate;
  /** Every step of an open picker; null once its colour is dropped. */
  onDraft: (rgb: number | null) => void;
  onChange: (rgb: number) => void;
}) {
  const { t, value, fallback } = props;
  // The default is the first swatch: a preset of the same colour could never
  // be the selected one.
  const presets = AID_COLORS.filter(([, rgb]) => rgb !== fallback);
  const swatches: Swatch[] = [
    {
      key: "default",
      label: t("color_default"),
      css: null,
      defaultCss: hex(fallback),
    },
    ...presets.map(([key, rgb]) => ({
      key,
      label: t(`rhythm_c_${key}`),
      css: hex(rgb),
    })),
  ];
  const selected =
    value === fallback
      ? "default"
      : (presets.find(([, rgb]) => rgb === value)?.[0] ?? "custom");
  return (
    <div className="aid-ctl">
      <span className="row-label">{props.label}</span>
      <Swatches
        label={props.label}
        swatches={swatches}
        selected={selected}
        customLabel={t("color_custom")}
        customHex={selected === "custom" ? hex(value) : null}
        currentHex={hex(value)}
        onPick={(key) =>
          props.onChange(
            key === "default"
              ? fallback
              : (presets.find(([k]) => k === key)?.[1] ?? fallback),
          )
        }
        onCustom={(h, commit) =>
          (commit ? props.onChange : props.onDraft)(parseInt(h.slice(1), 16))
        }
        onCustomCancel={() => props.onDraft(null)}
      />
    </div>
  );
}

/** A slider over a core field (range and step from the core's specs). */
function FieldRange(props: {
  field: RhythmField;
  label: string;
  packed: ArrayLike<number>;
  format: (v: number) => string;
  onDraft: (field: RhythmField, v: number | null) => void;
  onCommit: (field: RhythmField, v: number) => void;
}) {
  const r = fieldRange(props.field);
  return (
    <div className="aid-ctl">
      <span className="row-label">{props.label}</span>
      <RangeField
        value={props.packed[CFG[props.field]]}
        min={r.min}
        max={r.max}
        step={r.step}
        label={props.label}
        format={props.format}
        onDraft={(v) => props.onDraft(props.field, v)}
        onCommit={(v) => props.onCommit(props.field, v)}
      />
    </div>
  );
}

/** The window shown clearly: `:90 -> :80`, width and centre, and one second
 * of the countdown (`:00` left, `:00` right) with the window shaded. */
function WindowView(props: {
  startCs: number;
  endCs: number;
  t: Translate;
  /** The typed pair is refused: the reason stands in the pair's place, so
   * nothing below it moves. */
  refused: boolean;
}) {
  const { t } = props;
  const w = windowGeometry(props.startCs, props.endCs);
  const centreCs = mod(Math.round(w.centreMs / 10), 100);
  // The left boundary is the previous second's :00. A window ending
  // at :00 closes on the right, while one starting there opens on the left.
  const left = w.startCs === 0 ? 0 : 100 - w.startCs;
  const right = 100 - w.endCs;
  const pieces = w.crosses
    ? [
        [left, 100],
        [0, right],
      ]
    : [[left, right]];
  const fromSec = w.startCs === 0 ? 57 : 56;
  const from = `00:${fromSec}:${pad2(w.startCs)}`;
  const to = `00:${w.crosses ? "55" : "56"}:${pad2(w.endCs)}`;
  return (
    <div className="win-view">
      <div className="win-say">
        <div className="win-label num" data-away={props.refused || undefined}>
          <span>:{pad2(w.startCs)}</span>
          <svg viewBox="0 0 24 24" aria-hidden="true">
            <path d="M4 12h15m-5-5 5 5-5 5" />
          </svg>
          <span>:{pad2(w.endCs)}</span>
          <small>
            {t("rhythm_window_width", w.widthMs)} ·{" "}
            {t("rhythm_window_centre", pad2(centreCs))}
          </small>
        </div>
        <p
          id="win-err"
          className="field-err"
          role="alert"
          hidden={!props.refused}
        >
          {t("rhythm_window_invalid")}
        </p>
      </div>
      <div className="win-vis" aria-hidden="true">
        {pieces.map(([a, b], i) => (
          <i key={i} style={{ left: `${a}%`, width: `${b - a}%` }} />
        ))}
        <b style={{ left: `${mod(100 - w.centreMs / 10, 100)}%` }} />
      </div>
      <div className="win-ticks num" aria-hidden="true">
        <span>:00</span>
        <span>:75</span>
        <span>:50</span>
        <span>:25</span>
        <span>:00</span>
      </div>
      <p className="hint">
        {w.crosses ? `${t("rhythm_window_crosses")} ` : ""}
        {t("rhythm_window_example", "56", from, to)}
        {w.widthMs > 300 ? ` ${t("rhythm_window_wide")}` : ""}
      </p>
    </div>
  );
}

/** Manual exact range: two fixed-width `:cs` fields
 * that take digits only (0-99). Typing replaces the value (the field is
 * selected on focus); Arrow Up / Down step and wrap. Complete
 * pairs apply immediately, single digits on Enter or blur (30-990 ms),
 * Escape puts the saved pair back. An invalid pair stays on screen with the
 * reason under both fields, in the place of the saved pair; nothing moves as you type. The inputs live
 * through every save (a remount dropped the focus): the last pair applied
 * here shows until its own echo lands (an older echo never undoes a newer
 * step), and a pair changed from outside (a preset) replaces an edit in
 * progress. */
function WindowFields(props: {
  startCs: number;
  endCs: number;
  t: Translate;
  onApply: (startCs: number, endCs: number) => void;
}) {
  const { t } = props;
  type Draft = { s: string; e: string; invalid?: boolean };
  const [draft, putDraft] = useState<Draft | null>(null);
  // The same draft, readable by the blur that Escape causes in its event.
  const live = useRef<Draft | null>(null);
  const setDraft = (next: Draft | null) => {
    live.current = next;
    putDraft(next);
  };
  const box = useRef<HTMLDivElement>(null);
  useDraft({
    owns: (target) => target instanceof Node && !!box.current?.contains(target),
    cancel: () => {
      const typed = live.current !== null;
      setDraft(null);
      return typed;
    },
  });
  /** Pairs applied here whose echo has not landed, oldest first. */
  const [inFlight, setInFlight] = useState<[number, number][]>([]);
  const [saved, setSaved] = useState<[number, number]>([
    props.startCs,
    props.endCs,
  ]);
  if (saved[0] !== props.startCs || saved[1] !== props.endCs) {
    setSaved([props.startCs, props.endCs]);
    const echo = inFlight.findIndex(
      ([a, b]) => a === props.startCs && b === props.endCs,
    );
    setInFlight(echo < 0 ? [] : inFlight.slice(echo + 1));
    if (echo < 0) setDraft(null);
  }
  const [baseS, baseE] = inFlight.at(-1) ?? saved;
  const s = draft?.s ?? pad2(baseS);
  const e = draft?.e ?? pad2(baseE);
  const check = (a: string, b: string) => {
    const num = (v: string) => (/^\d{1,2}$/.test(v) ? Number(v) : NaN);
    const sv = num(a);
    const ev = num(b);
    const geom =
      Number.isNaN(sv) || Number.isNaN(ev) ? null : windowGeometry(sv, ev);
    // The core falls back to :90-:80 for an invalid pair: valid = kept.
    return {
      sv,
      ev,
      valid: geom !== null && geom.startCs === sv && geom.endCs === ev,
    };
  };
  const complete = (a: string, b: string) => a.length === 2 && b.length === 2;
  const showError = draft?.invalid === true;
  const apply = (a: string, b: string) => {
    const c = check(a, b);
    if (!c.valid) {
      setDraft({ s: a, e: b, invalid: true });
      return;
    }
    setDraft(null);
    if (c.sv === baseS && c.ev === baseE) return;
    setInFlight([...inFlight, [c.sv, c.ev]]);
    props.onApply(c.sv, c.ev);
  };
  const field = (which: "s" | "e", label: string) => {
    const value = which === "s" ? s : e;
    const write = (v: string) => {
      const next = { s, e, [which]: v };
      if (complete(next.s, next.e)) apply(next.s, next.e);
      else setDraft(next);
    };
    return (
      <label className="win-field">
        <span className="hint">{label}</span>
        <span className="win-in field" data-invalid={showError || undefined}>
          <i aria-hidden="true">:</i>
          <input
            className="num"
            inputMode="numeric"
            maxLength={2}
            autoComplete="off"
            aria-label={label}
            aria-invalid={showError}
            aria-describedby={showError ? "win-err" : undefined}
            value={value}
            {...selectOnPress}
            onChange={(ev2) => {
              // An IME's text stays as it wrote it until it ends.
              if ((ev2.nativeEvent as InputEvent).isComposing)
                setDraft({ s, e, [which]: ev2.target.value });
              else write(digitsOf(ev2.target.value));
            }}
            onCompositionEnd={(ev2) => write(digitsOf(ev2.currentTarget.value))}
            onBlur={() => {
              if (live.current) apply(live.current.s, live.current.e);
            }}
            onKeyDown={(k) => {
              if (k.defaultPrevented || imeKey(k.nativeEvent)) return;
              if (k.key === "Enter") {
                if (draft) apply(s, e);
              } else if (k.key === "Escape") {
                if (!cancelDraft(k.currentTarget)) return;
                k.preventDefault();
                k.stopPropagation();
              } else if (k.key === "ArrowUp" || k.key === "ArrowDown") {
                k.preventDefault();
                const cur = /^\d{1,2}$/.test(value) ? Number(value) : 0;
                const next = pad2(
                  mod(cur + (k.key === "ArrowUp" ? 1 : -1), 100),
                );
                const pair = which === "s" ? [next, e] : [s, next];
                apply(pair[0], pair[1]);
              } else if (
                k.key.length === 1 &&
                !digitsOf(k.key) &&
                !k.ctrlKey &&
                !k.metaKey
              ) {
                k.preventDefault();
              }
            }}
          />
        </span>
      </label>
    );
  };
  return (
    <>
      <div className="win-fields" ref={box}>
        {field("s", t("rhythm_window_from"))}
        <svg className="win-arrow" viewBox="0 0 24 24" aria-hidden="true">
          <path d="M4 12h15m-5-5 5 5-5 5" />
        </svg>
        {field("e", t("rhythm_window_to"))}
      </div>
      <WindowView
        startCs={props.startCs}
        endCs={props.endCs}
        t={t}
        refused={showError}
      />
    </>
  );
}

function ShapePicker(props: {
  value: number;
  rgb: number;
  t: Translate;
  onChange: (v: number) => void;
}) {
  const label = props.t("rhythm_shape");
  return (
    <div className="aid-ctl">
      <span className="row-label">{label}</span>
      <Radios
        className="shapes"
        label={label}
        value={props.value}
        values={NOTE_SHAPES.map((_, i) => i)}
        onChange={props.onChange}
      >
        {NOTE_SHAPES.map((shape, i) => (
          <Choice
            key={shape}
            value={i}
            className="shape-btn"
            aria-label={props.t(`rhythm_shape_${shape}`)}
            title={props.t(`rhythm_shape_${shape}`)}
          >
            <i
              className="cue-shape"
              data-shape={shape}
              style={{ "--c-hw": hex(props.rgb) } as React.CSSProperties}
            />
          </Choice>
        ))}
      </Radios>
    </div>
  );
}

/** The team's target window: Setup's rhythm card and the guide's rhythm page. */
export function TargetWindow(props: {
  startCs: number;
  endCs: number;
  t: Translate;
  onChange: (startCs: number, endCs: number) => void;
}) {
  const { startCs, endCs, t, onChange } = props;
  return (
    <div className="win-ctl">
      <div className="row-label">{t("rhythm_window_label")}</div>
      <p className="hint">{t("rhythm_window_hint")}</p>
      <Radios
        className="win-presets"
        label={t("rhythm_window_presets")}
        value={`${startCs}-${endCs}`}
        values={WINDOW_PRESETS.map(([a, b]) => `${a}-${b}`)}
        onChange={(id) => {
          const [a, b] = id.split("-").map(Number);
          onChange(a, b);
        }}
      >
        {WINDOW_PRESETS.map(([a, b]) => (
          <Choice
            key={`${a}-${b}`}
            value={`${a}-${b}`}
            className="wchip num"
            title={t("rhythm_window_width", windowGeometry(a, b).widthMs)}
          >
            :{pad2(a)}-:{pad2(b)}
          </Choice>
        ))}
      </Radios>
      <WindowFields startCs={startCs} endCs={endCs} t={t} onApply={onChange} />
    </div>
  );
}

export function RhythmCard(props: {
  /** A drag or an open colour picker, for the preview and the running timer:
   * nothing is saved. A field is `undefined` once it is dropped; `saved` with
   * what this card is saving. */
  onDraft?: (part: Edit<RhythmChanges>, saved?: boolean) => void;
  packed: Int32Array;
  reducedMotion: boolean;
  t: Translate;
}) {
  const { packed, reducedMotion, t } = props;
  const v = (name: RhythmField) => packed[CFG[name]];
  const fallback = (name: RhythmField) => RHYTHM_DEFAULT[CFG[name]];
  const aids = v("aids");

  const set = (
    changes: Partial<RhythmChanges>,
    next = rhythmWith(packed, changes),
  ) => {
    savedEdit({ topic: "rhythm", from: packed.join(), to: next.join() });
    props.onDraft?.(changes, true);
    saveRhythm(next);
  };
  const draft = (field: RhythmField, value: number | null) =>
    props.onDraft?.({ [field]: value ?? undefined });

  const ms = (n: number) => t("rhythm_ms", n);
  const pct = (n: number) => `${n}%`;
  const commitField = (field: RhythmField, value: number) =>
    set({ [field]: value });
  const range = (field: RhythmField, label: string, format = pct) => (
    <FieldRange
      field={field}
      label={label}
      packed={packed}
      format={format}
      onDraft={draft}
      onCommit={commitField}
    />
  );
  const color = (field: RhythmField, label = t("rhythm_color")) => (
    <ColorRow
      label={label}
      value={v(field)}
      fallback={fallback(field)}
      t={t}
      onDraft={(rgb) => draft(field, rgb)}
      onChange={(rgb) => set({ [field]: rgb })}
    />
  );
  const seg = (
    field: RhythmField,
    label: string,
    options: [number, string][],
  ) => (
    <div className="aid-ctl">
      <span className="row-label">{label}</span>
      <Segmented
        label={label}
        value={v(field)}
        options={options.map(([value, l]) => ({ value, label: l }))}
        onChange={(n) => set({ [field]: n })}
      />
    </div>
  );

  const body = (key: AidKey) => {
    switch (key) {
      case "accent":
        return (
          <>
            {color("accent_rgb")}
            {range("accent_opacity", t("rhythm_opacity"))}
            {seg("accent_style", t("rhythm_style"), [
              [ACCENT_STYLE.UNDERLINE, t("rhythm_style_underline")],
              [ACCENT_STYLE.BOX, t("rhythm_style_box")],
              [ACCENT_STYLE.DIGITS, t("rhythm_style_digits")],
            ])}
            {/* tinted digits have no size of their own */}
            {v("accent_style") !== ACCENT_STYLE.DIGITS &&
              range("accent_size", t("rhythm_size"))}
            {range("accent_ready_ms", t("rhythm_ready"), ms)}
            <p className="hint">{t("rhythm_ready_hint")}</p>
            <SwitchRow
              label={t("rhythm_light_bar")}
              checked={v("accent_light_bar") !== 0}
              onChange={(on) => set({ accent_light_bar: on })}
            />
          </>
        );
      case "highway":
        return (
          <>
            {color("highway_rgb")}
            {range("highway_opacity", t("rhythm_opacity"))}
            <ShapePicker
              value={v("highway_shape")}
              rgb={v("highway_rgb")}
              t={t}
              onChange={(n) => set({ highway_shape: n })}
            />
            {seg("highway_side", t("rhythm_bar_side"), [
              [0, t("rhythm_side_left")],
              [1, t("rhythm_side_right")],
            ])}
            {seg("highway_lane", t("rhythm_lane"), [
              [0, t("rhythm_lane_below")],
              [1, t("rhythm_lane_above")],
            ])}
            {range("highway_approach_ms", t("rhythm_approach"), ms)}
            {range("highway_size", t("rhythm_size"))}
            <SwitchRow
              label={t("rhythm_zone")}
              checked={v("highway_zone") !== 0}
              onChange={(on) => set({ highway_zone: on })}
            />
          </>
        );
      case "brackets":
        return (
          <>
            {color("brackets_rgb")}
            {range("brackets_opacity", t("rhythm_opacity"))}
            {range("brackets_approach_ms", t("rhythm_approach"), ms)}
            {range("brackets_travel", t("rhythm_travel"))}
            {range("brackets_size", t("rhythm_size"))}
          </>
        );
      case "bounce":
        return (
          <>
            {color("bounce_rgb")}
            {range("bounce_opacity", t("rhythm_opacity"))}
            {range("bounce_fall_ms", t("rhythm_fall"), ms)}
            {range("bounce_size", t("rhythm_size"))}
          </>
        );
      case "pulse":
        return (
          <>
            {color("pulse_rgb")}
            {range("pulse_opacity", t("rhythm_opacity"))}
            {range("pulse_hold_ms", t("rhythm_hold"), ms)}
            {range("pulse_fade_ms", t("rhythm_fade"), ms)}
            {range("pulse_size", t("rhythm_size"))}
            <SwitchRow
              label={t("rhythm_ring")}
              hint={t("rhythm_ring_desc")}
              checked={v("ring") !== 0}
              onChange={(on) => set({ ring: on })}
            />
            {v("ring") !== 0 && (
              <div className="aid-sub">
                {color("ring_rgb")}
                {range("ring_approach_ms", t("rhythm_approach"), ms)}
                {range("ring_start", t("rhythm_ring_start"))}
                {range("ring_width", t("rhythm_ring_width"))}
                {range("ring_opacity", t("rhythm_opacity"))}
              </div>
            )}
          </>
        );
    }
  };

  const startCs = v("window_start_cs");
  const endCs = v("window_end_cs");
  const both = (aids & AID.BOUNCE) !== 0 && (aids & AID.PULSE) !== 0;
  const cueFps = v("cue_fps");

  return (
    <div>
      <p className="hint">{t("rhythm_hint")}</p>
      <div className="cues">
        {AIDS.map(({ bit, key, Icon }) => {
          const on = (aids & bit) !== 0;
          return (
            <SwitchRow
              key={key}
              icon={<Icon />}
              label={t(`cue_${key}`)}
              hint={t(`cue_${key}_desc`)}
              checked={on}
              onChange={(next) =>
                set({ aids: next ? aids | bit : aids & ~bit })
              }
            />
          );
        })}
      </div>
      {both && <p className="note">{t("rhythm_both_note")}</p>}

      <div className="rhythm-opts">
        <TargetWindow
          startCs={startCs}
          endCs={endCs}
          t={t}
          onChange={(a, b) => set({ window_start_cs: a, window_end_cs: b })}
        />

        <div>
          <div className="row-label" style={{ marginBottom: 8 }}>
            {t("rhythm_motion_label")}
          </div>
          <Segmented
            label={t("rhythm_motion_label")}
            value={cueFps}
            options={CUE_FPS_PRESETS.map((n) => ({
              value: n,
              label: n
                ? t("frame_rate_value", String(n))
                : t("rhythm_motion_display"),
            }))}
            onChange={(n) => set({ cue_fps: n })}
          />
          <p className="hint num-hint">{t("rhythm_motion_hint")}</p>
        </div>
      </div>

      {reducedMotion && (
        <div className="notes">
          <SwitchRow
            label={t("rhythm_allow_motion")}
            hint={t("rhythm_note_reduced")}
            checked={v("allow_motion") !== 0}
            onChange={(on) => set({ allow_motion: on })}
          />
        </div>
      )}

      {AIDS.filter(({ bit }) => (aids & bit) !== 0).map(({ key, Icon }) => (
        <section className="aid-body" key={key}>
          <h3 className="row-label">
            <span className="glyph" aria-hidden="true">
              <Icon />
            </span>
            {t(`cue_${key}`)}
          </h3>
          {body(key)}
        </section>
      ))}

      <div className="rhythm-foot">
        <button
          type="button"
          className="btn"
          disabled={RHYTHM_DEFAULT.every((value, i) => value === packed[i])}
          onClick={() =>
            set(
              Object.fromEntries(
                RHYTHM_FIELDS.map((name) => [name, fallback(name)]),
              ),
              Int32Array.from(RHYTHM_DEFAULT),
            )
          }
        >
          <IconReset />
          {t("rhythm_reset")}
        </button>
      </div>
    </div>
  );
}
