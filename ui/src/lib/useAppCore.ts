/**
 * Shared per-window state plumbing: bootstrap pull, push subscriptions,
 * theme + locale application, clock start, and battle-day rollover.
 */

import { useEffect, useRef, useState } from "react";
import {
  api,
  onPush,
  type Bootstrap,
  type SettingsSnapshot,
  type SyncStatus,
} from "./bridge";
import { startClock, utcNowMs } from "./clock";
import { makeT, normalizeLocale, type Locale, type Translate } from "./i18n";
import { applyTheme } from "./theme";
import type { Boundaries } from "./timer";

export interface AppCore {
  ready: boolean;
  settings: SettingsSnapshot | null;
  sync: SyncStatus | null;
  boundaries: Boundaries | null;
  overlayActive: boolean;
  overlayPinned: boolean;
  locale: Locale;
  t: Translate;
}

export function useAppCore(): AppCore {
  const [bootstrap, setBootstrap] = useState<Bootstrap | null>(null);
  const [settings, setSettings] = useState<SettingsSnapshot | null>(null);
  const [sync, setSync] = useState<SyncStatus | null>(null);
  const [boundaries, setBoundaries] = useState<Boundaries | null>(null);
  const [overlayActive, setOverlayActive] = useState(false);
  const [overlayPinned, setOverlayPinned] = useState(true);
  const refreshing = useRef(false);

  useEffect(() => {
    startClock();
    let cancelled = false;
    void api()
      .then(async (bridge) => {
        const boot = await bridge.get_bootstrap();
        if (cancelled) return;
        setBootstrap(boot);
        setSettings(boot.settings);
        setSync(boot.sync);
        setBoundaries(boot.boundaries);
        setOverlayActive(boot.overlayActive);
        setOverlayPinned(boot.overlayPinned);
      })
      // Never swallow a bootstrap failure silently: a rejected pull leaves
      // boundaries null and the timer surface frozen, so surface it.
      .catch((err) => console.error("bootstrap pull failed", err));
    const offSettings = onPush("settingsChanged", setSettings);
    const offSync = onPush("syncStatus", setSync);
    const offBoundaries = onPush("boundariesChanged", setBoundaries);
    const offOverlay = onPush("overlayStateChanged", (s) =>
      setOverlayActive(s.active),
    );
    return () => {
      cancelled = true;
      offSettings();
      offSync();
      offBoundaries();
      offOverlay();
    };
  }, []);

  // Battle-day rollover: once the disciplined clock passes battle end,
  // ask Python for the next day's boundaries (Python's own cache also
  // invalidates on rollover, so this is one cheap round trip).
  useEffect(() => {
    if (!boundaries) return;
    const id = window.setInterval(() => {
      const now = utcNowMs();
      if (now === null || refreshing.current) return;
      if (now >= boundaries.battleEndUtcMs + 100) {
        refreshing.current = true;
        void api()
          .then((bridge) => bridge.get_boundaries())
          .then(setBoundaries)
          .finally(() => {
            refreshing.current = false;
          });
      }
    }, 1000);
    return () => window.clearInterval(id);
  }, [boundaries]);

  const locale = normalizeLocale(settings?.locale ?? "en");

  useEffect(() => {
    applyTheme(settings?.theme ?? "system");
  }, [settings?.theme]);

  useEffect(() => {
    document.documentElement.lang = locale;
  }, [locale]);

  return {
    ready: bootstrap !== null && settings !== null,
    settings,
    sync,
    boundaries,
    overlayActive,
    overlayPinned,
    locale,
    t: makeT(locale),
  };
}
