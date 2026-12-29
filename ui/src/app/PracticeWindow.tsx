/**
 * Standalone Battle Practice window for the Windows and Linux desktop host.
 *
 * Loads the lazy Practice chunk (keeping `nanaho_wasm_practice` out of the
 * setup, overlay and orders entries), subscribes to live settings, boundaries
 * and overlay state from the host, and coordinates round-active silencing +
 * floating-overlay hiding with the host.
 */
import { useCallback, useEffect, useMemo, useState } from "react";
import { api } from "../lib/bridge";
import { rhythmFromStored } from "../lib/customization";
import { useAppCore } from "../lib/useAppCore";
import { liveRhythm } from "./setup/liveDraft";

const HYDRATE_WAIT_MS = 500;

type PracticePage = typeof import("./practice/Practice");
let practicePage: Promise<PracticePage> | null = null;
const loadPractice = () =>
  (practicePage ??= import("./practice/Practice")
    .then(async (mod) => {
      if (mod.hydratePracticeFromHost) {
        await Promise.race([
          mod.hydratePracticeFromHost().catch(() => undefined),
          new Promise<void>((r) => window.setTimeout(r, HYDRATE_WAIT_MS)),
        ]);
      }
      return mod;
    })
    .catch((error: unknown) => {
      practicePage = null;
      throw error;
    }));

export function PracticeWindow() {
  const { settings, boundaries, overlayActive, t, locale } = useAppCore({
    subscribeSync: false,
  });
  const rhythmJson = JSON.stringify(settings?.rhythm ?? null);
  const storedRhythm = useMemo(
    () => rhythmFromStored(JSON.parse(rhythmJson)),
    [rhythmJson],
  );
  const rhythmPacked = liveRhythm.useNewest(storedRhythm);
  const [page, setPage] = useState<"loading" | "failed" | PracticePage>(
    "loading",
  );

  useEffect(() => {
    let active = true;
    void loadPractice().then(
      (mod) => {
        if (active) setPage(mod);
      },
      () => {
        if (active) setPage("failed");
      },
    );
    return () => {
      active = false;
    };
  }, []);

  const ready = settings !== null && page !== "loading";
  useEffect(() => {
    if (!ready) return;
    void api()
      .then((b) => b.window_ready?.())
      .catch((err) => console.error("window not ready", err));
  }, [ready]);

  const onClose = useCallback(async (): Promise<boolean> => {
    try {
      const res = await (await api()).close_practice?.();
      return res?.ok !== false;
    } catch (err) {
      console.error("practice close failed", err);
      return false;
    }
  }, []);

  const onRoundActive = useCallback((active: boolean) => {
    void api()
      .then((b) => b.set_practice_round?.(active))
      .catch((err) => console.error("practice round state failed", err));
  }, []);

  if (!settings || page === "loading") {
    return <div className="setup-loading">{t("setup_loading")}</div>;
  }
  if (page === "failed") {
    return <div className="setup-loading">{t("practice_load_failed")}</div>;
  }
  const Practice = page.default;
  return (
    <Practice
      standalone
      settings={settings}
      rhythm={rhythmPacked}
      boundaries={boundaries}
      overlayActive={overlayActive}
      t={t}
      locale={locale}
      onClose={onClose}
      onRoundActive={onRoundActive}
    />
  );
}
