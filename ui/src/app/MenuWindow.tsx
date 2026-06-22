/**
 * Overlay right-click menu — its own frameless popup window, because the
 * overlay box is far too small to host a DOM menu (it visibly cropped).
 *
 * Items: pinned toggle, timer-size slider (live overlay resize while
 * dragging, persisted on release), change battle time, order tracker,
 * exit. Closes itself on blur, Escape, or after any selection.
 */

import { useEffect, useState } from "react";
import { ScaleSlider } from "../components/ScaleSlider";
import { api } from "../lib/bridge";
import { useAppCore } from "../lib/useAppCore";

export function MenuWindow() {
  const core = useAppCore();
  const { settings, overlayPinned, t } = core;
  const [pinned, setPinned] = useState<boolean | null>(null);

  const shownPinned = pinned ?? overlayPinned;

  useEffect(() => {
    const close = () => void api().then((b) => b.close_overlay_menu());
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") close();
    };
    window.addEventListener("blur", close);
    window.addEventListener("keydown", onKey);
    return () => {
      window.removeEventListener("blur", close);
      window.removeEventListener("keydown", onKey);
    };
  }, []);

  if (!settings) return <div className="menu-window" />;

  const closeAfter = (
    action: (b: Awaited<ReturnType<typeof api>>) => unknown,
  ) =>
    void api().then((b) => {
      void action(b);
      void b.close_overlay_menu();
    });

  return (
    <div className="menu-window">
      <button
        className="menu-item"
        onClick={() => {
          const next = !shownPinned;
          setPinned(next);
          void api().then((b) => b.overlay_set_pinned(next));
        }}
      >
        <span style={{ width: 14, display: "inline-block" }}>
          {shownPinned ? "✓" : ""}
        </span>
        {t("menu_pinned")}
      </button>
      <hr />
      <div className="menu-section-label">{t("timer_size")}</div>
      <div style={{ padding: "0 10px" }}>
        <ScaleSlider
          value={settings.overlay_scale}
          onPreview={(v) =>
            void api().then((b) => b.set_overlay_scale(v, false))
          }
          onCommit={(v) => void api().then((b) => b.set_overlay_scale(v, true))}
        />
      </div>
      <hr />
      <button
        className="menu-item"
        onClick={() => closeAfter((b) => b.open_settings())}
      >
        <span style={{ width: 14, display: "inline-block" }} />
        {t("menu_change_time")}
      </button>
      <button
        className="menu-item"
        onClick={() => closeAfter((b) => b.open_order_tracker())}
      >
        <span style={{ width: 14, display: "inline-block" }} />
        {t("menu_order_tracker")}
      </button>
      <hr />
      <button
        className="menu-item"
        style={{ color: "var(--danger)" }}
        onClick={() => void api().then((b) => b.exit_app())}
      >
        <span style={{ width: 14, display: "inline-block" }} />
        {t("menu_exit")}
      </button>
    </div>
  );
}
