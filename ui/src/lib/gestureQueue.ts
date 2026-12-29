/** The gesture-ordered host calls (`gestureQueue`) of each setup control. */
import { gestureQueue, type PreviewField } from "@nanaho/shared/contracts";
import { api } from "./bridge";
import { heldWrites } from "./heldWrites";

export { gestureQueue, type GestureSend } from "@nanaho/shared/contracts";

/**
 * One setting's queue. `useNewest` is what the next change builds on: the last
 * value saved here, also while it still waits its turn behind a slow disk,
 * whichever control (open or closed since) sent it.
 */
function settingQueue<T>(
  write: (value: T, commit: boolean) => Promise<unknown>,
  field?: PreviewField,
) {
  const writes = heldWrites<T>();
  const queue = gestureQueue<() => Promise<unknown>>((run) => run());
  return {
    send(value: T, commit: boolean): void {
      if (!commit) return queue(() => write(value, false), false);
      const held = writes.hold(value);
      queue(() => held(() => write(value, true)), true);
    },
    clear: () =>
      queue(
        () => api().then((b) => (field ? b.clear_preview?.(field) : undefined)),
        true,
      ),
    useNewest: writes.useNewest,
  };
}

const overlayScale = settingQueue<number>(
  (v, commit) => api().then((b) => b.set_overlay_scale(v, commit)),
  "overlay_scale",
);
const calibration = settingQueue<number>(
  (v, commit) => api().then((b) => b.set_calibration(v, commit)),
  "calibration_ms",
);
const battleTime = settingQueue<string>((v) =>
  api().then((b) => b.set_battle_time(v)),
);

/** The overlay size slider (setup screen and overlay menu). */
export const sendOverlayScale = overlayScale.send;
export const useNewestOverlayScale = overlayScale.useNewest;

/** The manual calibration slider and its reset. */
export const sendCalibration = calibration.send;
export const useNewestCalibration = calibration.useNewest;

/** Drop an unsaved drag preview strictly in order with that field's previews. */
export const clearPreview = (field: PreviewField): void =>
  (field === "overlay_scale" ? overlayScale : calibration).clear();

/** The battle-time field (setup screen and wizard): a wheel gesture's steps
 * are writes in a row, each one kept. */
export const sendBattleTime = battleTime.send;
export const useNewestBattleTime = battleTime.useNewest;
