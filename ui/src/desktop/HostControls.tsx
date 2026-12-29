/** Setup controls for what the host of this window can do. */
import { IconReset } from "../app/setup/icons";
import { SwitchRow } from "../components/controls";
import { api } from "../lib/bridge";
import type { Translate } from "../lib/i18n";
import { TopNotice } from "../components/TopNotice";
import { useHostState } from "./hostState";

const report = (err: unknown) => console.error("overlay control failed", err);
/** Moved but not saved is `UnsavedNotice`'s to say. */
const check = (answer: { ok: boolean; code?: string } | undefined) => {
  if (answer && !answer.ok && answer.code !== "settings_unsaved")
    report(answer.code);
};

/** Reset of the floating timer's place, and on the desktop its lock (in the
 * browser no game lies under the timer). */
export function OverlayPlaceRow({ t }: { t: Translate }) {
  const host = useHostState();
  if (!host && document.body.dataset.web !== "1") return null;
  return (
    <div className="place-row">
      {host && (
        <SwitchRow
          label={t("position_lock_label")}
          hint={t("position_lock_hint")}
          checked={host.overlayLocked}
          disabled={!host.overlayLockAvailable}
          onChange={(locked) =>
            void api()
              .then((b) => b.overlay_set_locked?.(locked))
              .then(check)
              .catch(report)
          }
        />
      )}
      <button
        type="button"
        className="btn place-reset"
        disabled={host !== null && !host.overlayPlaceAvailable}
        onClick={() =>
          void api()
            .then((b) => b.overlay_reset_position?.())
            .then(check)
            .catch(report)
        }
      >
        <IconReset />
        {t("position_reset")}
      </button>
    </div>
  );
}

/** Shown for as long as the host cannot write this session's settings. */
export function UnsavedNotice({ t }: { t: Translate }) {
  if (!useHostState()?.settingsUnsaved) return null;
  return <TopNotice text={t("settings_save_failed")} />;
}
