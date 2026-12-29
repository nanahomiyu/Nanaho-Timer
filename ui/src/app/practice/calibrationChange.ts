import { useState } from "react";
import { sendCalibration } from "../../lib/gestureQueue";

/** One applied calibration suggestion, kept with its report by the practice
 * host so History and back never lose it. */
export interface CalibrationChange {
  /** The report's own row time. */
  reportId: number;
  before: number;
  after: number;
  /** The calibration revision the host's answer creates. Any later change of
   * the setting has a higher one, even one that lands on `after` again. */
  revision: number;
}

export interface CalibrationTuning {
  value: number;
  /** The host confirmed the change and nothing has touched the setting since. */
  confirmed: (reportId: number) => CalibrationChange | null;
  apply: (reportId: number, after: number) => void;
  undo: (reportId: number) => void;
}

/** `value` is the host's own calibration: it moves only once a write landed
 * (from here, another window or the setup screen), so it is the
 * acknowledgement as well as the edit that retires a stale Undo. */
export function useCalibrationTuning(value: number): CalibrationTuning {
  const [seen, see] = useState({ value, revision: 0 });
  const [change, setChange] = useState<CalibrationChange | null>(null);
  let revision = seen.revision;
  if (seen.value !== value) see({ value, revision: ++revision });
  const confirmed = (reportId: number) =>
    change?.reportId === reportId &&
    change.revision === revision &&
    change.after === value
      ? change
      : null;
  return {
    value,
    confirmed,
    apply(reportId, after) {
      setChange({ reportId, before: value, after, revision: revision + 1 });
      sendCalibration(after, true);
    },
    undo(reportId) {
      const live = confirmed(reportId);
      if (live) sendCalibration(live.before, true);
    },
  };
}
