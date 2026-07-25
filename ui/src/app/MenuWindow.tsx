/**
 * Overlay right-click menu — its own frameless popup window, because the
 * overlay box is far too small to host a DOM menu (it visibly cropped).
 *
 * Items: pinned toggle, timer-size slider (live overlay resize while
 * dragging, persisted on release), order tracker, stop floating timer.
 * Closes itself on blur, Escape, or after any selection. (No "change battle
 * time" item - the setup window stays visible alongside the overlay, so
 * battle time is edited there and streams to the overlay live.)
 *
 * The popup window is created at a near-correct height, then fitted exactly
 * to its measured content (see the resize effect) so the box always hugs
 * the rows - hand-maintaining the pixel height left an empty strip at the
 * bottom when the "change battle time" row was removed.
 */

import { useEffect, useRef, useState } from "react";
import { ScaleSlider } from "../components/ScaleSlider";
import { api } from "../lib/bridge";
import { useAppCore } from "../lib/useAppCore";

export function MenuWindow() {
  const core = useAppCore();
  const { settings, overlayPinned, t } = core;
  const [pinned, setPinned] = useState<boolean | null>(null);
  const contentRef = useRef<HTMLDivElement>(null);

  const shownPinned = pinned ?? overlayPinned;
  const ready = settings !== null;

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

  // Fit the popup window to its content once the rows are rendered, so the
  // box hugs them with no empty strip at the bottom. The row set is fixed,
  // but measuring keeps us honest if rows are ever added/removed (and dodges
  // a hand-tuned per-locale pixel height).
  useEffect(() => {
    if (!ready) return;
    const el = contentRef.current;
    if (!el) return;
    // Window chrome around the panel: .menu-window padding (6+6) + border
    // (1+1) = 14px, added back so the panel fills the window exactly.
    const CHROME_PX = 14;
    const height = Math.ceil(el.getBoundingClientRect().height) + CHROME_PX;
    void api().then((b) => b.resize_overlay_menu(height));
  }, [ready]);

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
      <div className="menu-content" ref={contentRef}>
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
            label={t("timer_size")}
            onPreview={(v) =>
              void api().then((b) => b.set_overlay_scale(v, false))
            }
            onCommit={(v) =>
              void api().then((b) => b.set_overlay_scale(v, true))
            }
          />
        </div>
        <hr />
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
          onClick={() => void api().then((b) => b.stop_overlay())}
        >
          <span style={{ width: 14, display: "inline-block" }} />
          {t("stop_floating_timer")}
        </button>
      </div>
    </div>
  );
}
