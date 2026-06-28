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
import {
  forceReanchor,
  resumeClock,
  startClock,
  suspendClock,
  utcNowMs,
} from "./clock";
import { makeT, normalizeLocale, type Locale, type Translate } from "./i18n";
import { applyTheme } from "./theme";
import type { Boundaries } from "./timer";
import { isParkedSetupWindow, isPastBattleEnd } from "./visibility";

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

  // The setup window now stays visible alongside the overlay, so no window
  // is ever alive-but-hidden and nothing parks (see `visibility.ts`). The
  // role is still read for the clock-suspend wiring below, kept as a thin
  // shell so a hidden state could be reintroduced in one place.
  const windowRole =
    typeof document !== "undefined" ? document.body?.dataset.window : undefined;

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
  //
  // Gated on `isParkedSetupWindow` (now always false - the setup window
  // stays visible alongside the overlay), kept so a reintroduced hidden
  // state would park this loop in one place. The eager check on
  // (re)mount/resume still catches a rollover that landed while unmounted.
  useEffect(() => {
    if (!boundaries) return;
    if (isParkedSetupWindow(windowRole, overlayActive)) return;
    const checkRollover = () => {
      if (refreshing.current) return;
      if (!isPastBattleEnd(utcNowMs(), boundaries.battleEndUtcMs)) return;
      refreshing.current = true;
      void api()
        .then((bridge) => bridge.get_boundaries())
        .then(setBoundaries)
        .finally(() => {
          refreshing.current = false;
        });
    };
    checkRollover();
    const id = window.setInterval(checkRollover, 1000);
    return () => window.clearInterval(id);
  }, [boundaries, windowRole, overlayActive]);

  const locale = normalizeLocale(settings?.locale ?? "en");

  // Manual calibration is folded into the Python clock anchor, so a change
  // only reaches this window's extrapolated `utcNowMs()` on the next
  // re-anchor. Force one immediately whenever the value changes so the
  // live overlay shifts in real time rather than up to a second later.
  useEffect(() => {
    if (settings?.calibration_ms === undefined) return;
    forceReanchor();
  }, [settings?.calibration_ms]);

  // The setup window stays visible while the overlay runs (so battle-time
  // and display edits stream to the overlay live), so it never parks its
  // re-anchor loop - `isParkedSetupWindow` is always false now. The wiring
  // is kept (resume is idempotent) as the single seam to reintroduce a
  // hidden/parked state later.
  useEffect(() => {
    if (windowRole !== "setup") return;
    if (isParkedSetupWindow(windowRole, overlayActive)) suspendClock();
    else resumeClock();
  }, [windowRole, overlayActive]);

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
