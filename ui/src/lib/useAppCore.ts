/**
 * Shared per-window state plumbing: bootstrap pull, push subscriptions,
 * theme + locale application, clock start, and battle-day rollover.
 */

import {
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
} from "react";
import {
  api,
  onPush,
  type Bootstrap,
  type SettingsSnapshot,
  type SyncStatus,
} from "./bridge";
import {
  forceReanchor,
  onAnchor,
  resumeClock,
  startClock,
  suspendClock,
  utcNowMs,
} from "./clock";
import {
  catalogueState,
  initialLocale,
  makeT,
  markLocale,
  normalizeLocale,
  onCatalogue,
  type Locale,
  type Translate,
} from "./i18n";
import { newestGate } from "./overlayState";
import { applyTheme } from "./theme";
import type { Boundaries } from "./timer";
import {
  MIN_PULL_INTERVAL_MS,
  isParkedWindow,
  onWindowHidden,
  retainedSchedule,
  scheduleIsStale,
} from "./visibility";

export interface AppCore {
  ready: boolean;
  bootstrap?: Bootstrap | null;
  settings: SettingsSnapshot | null;
  sync: SyncStatus | null;
  boundaries: Boundaries | null;
  overlayActive: boolean;
  overlayPinned: boolean;
  locale: Locale;
  t: Translate;
}

export function useAppCore(options?: {
  subscribeSync?: boolean;
  parked?: boolean;
}): AppCore {
  const subscribeSync = options?.subscribeSync ?? true;
  const externallyParked = options?.parked ?? false;
  const [bootstrap, setBootstrap] = useState<Bootstrap | null>(null);
  const [settings, setSettings] = useState<SettingsSnapshot | null>(null);
  const [sync, setSync] = useState<SyncStatus | null>(null);
  const [boundaries, setBoundaries] = useState<Boundaries | null>(null);
  const [overlayActive, setOverlayActive] = useState(false);
  const [overlayPinned, setOverlayPinned] = useState(true);
  const refreshing = useRef(false);
  // Outlive the rollover effect's re-runs, so a re-run cannot bypass the
  // pull spacing (`MIN_PULL_INTERVAL_MS`).
  const lastPullAt = useRef(-Infinity);
  const deferredPull = useRef<number | null>(null);
  // Pushes, the bootstrap answer and the rollover pull can arrive out of
  // order: keep the newest numbered state only (`newestGate`). One gate per
  // kind for the window's life, shared by both effects below.
  const [gates] = useState(() => ({
    overlay: newestGate(),
    settings: newestGate(),
    schedule: newestGate(),
  }));

  // The desktop host says when Setup or the tracker is minimised
  // (`setWindowHidden`): the 1 Hz rollover loop and the clock stop at once.
  const windowRole =
    typeof document !== "undefined" ? document.body?.dataset.window : undefined;
  const windowParked = useSyncExternalStore(
    onWindowHidden,
    () => isParkedWindow(windowRole),
    () => false,
  );
  const parked = externallyParked || windowParked;

  useEffect(() => {
    startClock();
    let cancelled = false;
    void api()
      .then(async (bridge) => {
        const boot = await bridge.get_bootstrap();
        if (cancelled) return;
        setBootstrap(boot);
        if (gates.settings.accept(boot.settings.revision)) {
          setSettings(boot.settings);
        }
        setSync(boot.sync);
        if (gates.schedule.accept(boot.boundaries.revision)) {
          setBoundaries(boot.boundaries);
        }
        if (gates.overlay.accept(boot.overlaySeq)) {
          setOverlayActive(boot.overlayActive);
        }
        setOverlayPinned(boot.overlayPinned);
      })
      // Never swallow a bootstrap failure silently: a rejected pull leaves
      // boundaries null and the timer surface frozen, so surface it.
      .catch((err) => console.error("bootstrap pull failed", err));
    const offSettings = onPush("settingsChanged", (s) => {
      if (gates.settings.accept(s.revision)) setSettings(s);
    });
    const offSync = subscribeSync ? onPush("syncStatus", setSync) : () => {};
    const offBoundaries = onPush("boundariesChanged", (b) => {
      if (gates.schedule.accept(b.revision)) setBoundaries(b);
    });
    const offOverlay = onPush("overlayStateChanged", (s) => {
      if (gates.overlay.accept(s.seq)) setOverlayActive(s.active);
    });
    return () => {
      cancelled = true;
      offSettings();
      offSync();
      offBoundaries();
      offOverlay();
    };
  }, [gates, subscribeSync]);

  // Battle-day rollover and clock steps: once the disciplined clock passes
  // battle end, or steps back below the instant the host chose this battle
  // (the previous battle can be live again), ask the host for the boundaries
  // again (its own cache applies the same window, so this is one cheap
  // round trip). The check runs on every accepted re-anchor (where a step
  // first shows) and at 1 Hz; pulls are spaced by `MIN_PULL_INTERVAL_MS`
  // (a check inside the spacing is deferred, not dropped), and an answer
  // that changes nothing keeps the old object (`retainedSchedule`), so the
  // effect does not re-run on a timestamp-only change.
  //
  // Parked with the window; the eager check on (re)mount and resume catches
  // a rollover that landed meanwhile.
  useEffect(() => {
    if (!boundaries) return;
    if (parked) return;
    let disposed = false;
    const checkRollover = () => {
      if (disposed || refreshing.current) return;
      if (!scheduleIsStale(utcNowMs(), boundaries)) return;
      const wait =
        lastPullAt.current + MIN_PULL_INTERVAL_MS - performance.now();
      if (wait > 0) {
        if (deferredPull.current === null) {
          deferredPull.current = window.setTimeout(() => {
            deferredPull.current = null;
            checkRollover();
          }, wait);
        }
        return;
      }
      refreshing.current = true;
      lastPullAt.current = performance.now();
      void api()
        .then((bridge) => bridge.get_boundaries())
        .then((next) => {
          if (!gates.schedule.accept(next.revision)) return;
          setBoundaries((prev) => retainedSchedule(prev, next));
        })
        .catch((err) => console.error("boundary pull failed", err))
        .finally(() => {
          refreshing.current = false;
        });
    };
    checkRollover();
    const id = window.setInterval(checkRollover, 1000);
    const offAnchor = onAnchor(checkRollover);
    return () => {
      disposed = true;
      window.clearInterval(id);
      offAnchor();
      if (deferredPull.current !== null) {
        window.clearTimeout(deferredPull.current);
        deferredPull.current = null;
      }
    };
  }, [boundaries, parked, gates]);

  const locale = normalizeLocale(settings?.locale ?? initialLocale());
  const catalogue = useSyncExternalStore(onCatalogue, () =>
    catalogueState(locale),
  );
  // One `t` per locale: memoised children (the order palettes) skip the
  // host's per-second renders. A language that arrives after the page gave
  // up waiting for it makes a new one.
  // eslint-disable-next-line react-hooks/exhaustive-deps
  const t = useMemo(() => makeT(locale), [locale, catalogue]);

  // Manual calibration is folded into the host's clock anchor, so a change
  // only reaches this window's extrapolated `utcNowMs()` on the next
  // re-anchor. Force one immediately whenever the value changes so the
  // live overlay shifts in real time rather than up to a second later.
  useEffect(() => {
    if (settings?.calibration_ms === undefined) return;
    forceReanchor();
  }, [settings?.calibration_ms]);

  // The re-anchor loop parks with the window (or covered overlay) too.
  useEffect(() => {
    if (
      windowRole !== "setup" &&
      windowRole !== "practice" &&
      !externallyParked
    ) {
      if (windowRole === "overlay") resumeClock();
      return;
    }
    if (parked) suspendClock();
    else resumeClock();
  }, [windowRole, parked, externallyParked]);

  // Retain the head's palette while the host is loading. A forced dark
  // preference must never pass through the OS light palette.
  const theme = settings?.theme;
  useLayoutEffect(() => {
    if (theme) applyTheme(theme);
  }, [theme]);

  useEffect(() => {
    markLocale(locale);
  }, [locale]);

  return {
    ready: bootstrap !== null && settings !== null,
    bootstrap,
    settings,
    sync,
    boundaries,
    overlayActive,
    overlayPinned,
    locale,
    t,
  };
}
