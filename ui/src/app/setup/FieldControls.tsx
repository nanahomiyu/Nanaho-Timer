/**
 * Setup controls shared by the setup screen and the first-run wizard
 * (app/wizard/): each one writes through the same bridge setter, so the
 * wizard has no settings of its own and no second source of truth.
 */
import { useEffect, useId, useRef, useState, type ReactNode } from "react";
import { ScaleSlider } from "../../components/ScaleSlider";
import { Select } from "../../components/Select";
import {
  TimeField,
  type Meridiem,
  type TimeValue,
} from "../../components/TimeField";
import { pad2 } from "../../lib/timeEntry";
import { Expand, Segmented, SwitchRow } from "../../components/controls";
import { api, type SettingsSnapshot } from "../../lib/bridge";
import type { ChipState } from "./fields";
import type { Translate } from "../../lib/i18n";
import { OVERLAY_FPS_PRESETS } from "../../lib/timer";
import type { Boundaries } from "../../lib/timer";
import { onAnchor, utcNowMs } from "../../lib/clock";
import { browserFrameLoopHost, startFrameLoop } from "../../lib/frameLoop";
import {
  sendBattleTime,
  sendOverlayScale,
  useNewestBattleTime,
  useNewestOverlayScale,
} from "../../lib/gestureQueue";
import { frameTick } from "../../lib/timer";
import { OffsetsEditor } from "./OffsetsEditor";
import { setShownScale } from "./shownScale";
import { savedEdit } from "../../mascot/savedEdit";

/* ------------------------------------------------------------ battle time */

function splitBattleTime(value: string): TimeValue {
  const m = value.match(/^(\d{2}):(\d{2}) (AM|PM)$/);
  const hour = m ? Number(m[1]) : 0;
  const minute = m ? Number(m[2]) : 0;
  if (!m || hour < 1 || hour > 12 || minute > 59)
    return { hour: 8, minute: 0, meridiem: "PM" };
  return { hour, minute, meridiem: m[3] as Meridiem };
}

/**
 * The battle time as one typed field plus an AM / PM switch (TimeField).
 * Remote updates repaint a pristine picker without clobbering an active edit.
 */
export function BattleTimePicker(props: { battleTime: string; t: Translate }) {
  const { t } = props;
  const battleTime = useNewestBattleTime(props.battleTime);
  return (
    <TimeField
      value={splitBattleTime(battleTime)}
      label={t("battle_start")}
      hourLabel={t("picker_hour")}
      minuteLabel={t("picker_minute")}
      meridiemLabel={t("picker_meridiem")}
      onCommit={(next) => {
        const to = `${pad2(next.hour)}:${pad2(next.minute)} ${next.meridiem}`;
        savedEdit({ topic: "battle_time", from: battleTime, to });
        sendBattleTime(to, true);
      }}
    />
  );
}

/* ------------------------------------------------------------ display */

export function SizeSlider(props: { scale: number; t: Translate }) {
  return (
    <ScaleSlider
      value={useNewestOverlayScale(props.scale)}
      label={props.t("timer_size")}
      onPreview={(v) => sendOverlayScale(v, false)}
      onCommit={(v, from) => {
        savedEdit({ topic: "size", from, to: v });
        sendOverlayScale(v, true);
      }}
      onDraft={setShownScale}
    />
  );
}

/** The overlay render-rate cap: a preset throttles the redraw to save
 * power (presets only, no smooth). */
export function FrameRateRow(props: {
  fps: number;
  t: Translate;
  hint?: ReactNode;
  inline?: boolean;
}) {
  const { t } = props;
  const Picker = props.inline ? Segmented : Select;
  return (
    <div
      className={props.inline ? "row frame-presets" : "row"}
      title={t("frame_rate_hint")}
    >
      <div className="txt">
        <div className="row-label">{t("frame_rate_label")}</div>
        <div className="hint">{props.hint ?? t("frame_rate_hint_short")}</div>
      </div>
      <Picker
        label={t("frame_rate_label")}
        title={t("frame_rate_hint")}
        align="end"
        value={props.fps}
        options={OVERLAY_FPS_PRESETS.map((fps) => ({
          value: fps,
          label: t("frame_rate_value", String(fps)),
        }))}
        onChange={(value) => {
          if (value === props.fps) return;
          savedEdit({ topic: "fps", from: props.fps, to: value });
          void api().then((b) => b.set_overlay_fps(value));
        }}
      />
    </div>
  );
}

export function ShowMsRow(props: { on: boolean; t: Translate }) {
  const { t } = props;
  return (
    <SwitchRow
      label={t("show_ms_label")}
      hint={t("show_ms_hint_short")}
      title={t("show_ms_hint")}
      checked={props.on}
      onChange={(v) => {
        savedEdit({ topic: "show_ms", from: props.on, to: v, introduce: !v });
        void api().then((b) => b.set_show_ms(v));
      }}
    />
  );
}

/* ------------------------------------------------------------ offsets */

/** Advanced mode: the switch opens the offsets editor (up to six rows,
 * placement, tags). */
export function AdvancedOffsets(props: {
  settings: SettingsSnapshot;
  boundaries: Boundaries | null;
  rate: number | null;
  t: Translate;
  /** In the sheet keep the fields visible, even when disabled. */
  flat?: boolean;
}) {
  const { settings, t } = props;
  const advanced = settings.advanced_mode_enabled;
  const body = useId();
  const toggle = (enabled: boolean) => {
    savedEdit({
      topic: "advanced",
      from: advanced,
      to: enabled,
      introduce: enabled,
    });
    void api().then((b) => b.set_advanced_mode(enabled));
  };
  const editor = (
    <OffsetsEditor
      enabled={advanced}
      stored={settings.offsets_ms}
      boundaries={props.boundaries}
      rate={props.rate}
      layout={settings.offset_layout ?? 0}
      tags={settings.offset_tags ?? 0}
      t={t}
    />
  );
  return (
    <>
      <SwitchRow
        label={t("advanced_mode")}
        hint={t("advanced_mode_hint_six")}
        checked={advanced}
        controls={props.flat ? undefined : body}
        onChange={toggle}
      />
      {props.flat ? (
        editor
      ) : (
        <Expand id={body} open={advanced}>
          {editor}
        </Expand>
      )}
    </>
  );
}

/* ------------------------------------------------------------ sync */

/** Sync chip; the dot swells once when the state reaches LOCKED (the only
 * celebratory motion on the screen, and it does not repeat). */
export function SyncChip(props: { text: string; state: ChipState }) {
  const [moment, setMoment] = useState(false);
  const prev = useRef<ChipState | null>(null);
  useEffect(() => {
    if (props.state === "locked" && prev.current && prev.current !== "locked")
      setMoment(true);
    prev.current = props.state;
  }, [props.state]);
  return (
    <span
      className={moment ? "chip lock-moment" : "chip"}
      data-s={props.state}
      role="status"
      onAnimationEnd={() => setMoment(false)}
    >
      <i />
      {props.text}
    </span>
  );
}

/** Live synced-local-time readout - isolated leaf so its loop only
 * re-renders this one text node, never the whole window. Runs on the frame
 * grid at `rate` (`useSetupLiveRate`: the overlay fps while focused, 1 Hz
 * unfocused, stopped while hidden), showing the grid frame's own instant. */
export function SyncedClockValue({
  offsetMinutes,
  rate,
}: {
  offsetMinutes: number;
  rate: number | null;
}) {
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (rate === null) return;
    let lastText = "";
    return startFrameLoop(
      {
        tickGrid(now, fps) {
          const tick = frameTick(now, 0, fps);
          const local = new Date(tick.renderMs + offsetMinutes * 60_000);
          const p2 = (n: number) => String(n).padStart(2, "0");
          const text =
            `${local.getUTCFullYear()}-${p2(local.getUTCMonth() + 1)}-${p2(local.getUTCDate())} ` +
            `${p2(local.getUTCHours())}:${p2(local.getUTCMinutes())}:${p2(local.getUTCSeconds())}.` +
            p2(Math.floor(local.getUTCMilliseconds() / 10));
          if (text !== lastText && ref.current) {
            ref.current.textContent = text;
            lastText = text;
          }
          return tick.waitMs;
        },
      },
      rate,
      browserFrameLoopHost(utcNowMs, onAnchor),
    );
  }, [offsetMinutes, rate]);
  return (
    <div ref={ref} className="v num">
      &nbsp;
    </div>
  );
}
