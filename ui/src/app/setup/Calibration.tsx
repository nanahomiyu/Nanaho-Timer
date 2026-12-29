import { useState } from "react";
import {
  endPreview,
  useRemoteEdits,
  useSliderDraft,
} from "../../components/sliderDraft";
import { ValueSlider } from "../../components/ValueSlider";
import { sendCalibration, useNewestCalibration } from "../../lib/gestureQueue";
import type { Translate } from "../../lib/i18n";
import {
  CALIBRATION_MS_LIMIT as limit,
  CALIBRATION_STEP_MS as step,
} from "../../lib/timer";
import { savedEdit } from "../../mascot/savedEdit";
import { IconReset } from "./icons";

export function CalibrationValue({ ms, t }: { ms: number; t: Translate }) {
  return (
    <span className="num">
      {ms > 0 ? "+" : ""}
      {ms} <span className="unit">{t("calibration_unit")}</span>
    </span>
  );
}

export function Calibration(props: { ms: number; t: Translate }) {
  const { t } = props;
  const ms = useNewestCalibration(props.ms);
  // The saved value the steps start from. Slow echoes of this sheet's own
  // calls must never roll back repeated presses or interrupt a drag, while
  // an edit from another tab moves it.
  const [value, setValue] = useState(ms);
  const send = (next: number, save: boolean) => {
    sent(String(next), save);
    sendCalibration(next, save);
  };
  const commit = (next: number, from = value) => {
    savedEdit({ topic: "calibration", from, to: next });
    setValue(next);
    send(next, true);
  };
  const gesture = useSliderDraft({
    value,
    onPreview: (next) => send(next, false),
    onEndPreview: (start) =>
      endPreview("calibration_ms", () => send(start, false)),
    onCommit: commit,
  });
  const sent = useRemoteEdits({
    stored: String(ms),
    adopt: () => setValue(ms),
    busy: gesture.active,
  });
  const { shown } = gesture;
  return (
    <div className="calibration">
      <p className="hint">{t("calibration_hint")}</p>
      <div className="calib-ctl">
        <button
          type="button"
          className="btn"
          disabled={value <= -limit}
          onClick={() => commit(value - step)}
        >
          -{step} {t("calibration_unit")}
        </button>
        <output>
          <CalibrationValue ms={shown} t={t} />
        </output>
        <button
          type="button"
          className="btn"
          disabled={value >= limit}
          onClick={() => commit(value + step)}
        >
          +{step} {t("calibration_unit")}
        </button>
      </div>
      <ValueSlider
        gesture={gesture}
        min={-limit}
        max={limit}
        step={step}
        label={t("calibration_label")}
        text={`${shown > 0 ? "+" : ""}${shown} ${t("calibration_unit")}`}
      />
      <button
        type="button"
        className="btn"
        disabled={value === 0}
        onClick={() => commit(0)}
      >
        <IconReset />
        {t("calibration_reset")}
      </button>
      <p className="hint">{t("calibration_sync_hint")}</p>
    </div>
  );
}
