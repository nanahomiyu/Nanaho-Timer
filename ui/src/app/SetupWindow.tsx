/**
 * Shared setup window. The sync and display controls stay inline. Five
 * summary rows open sheets, borrowing the one live preview for visual edits.
 * Start and Order Tracker live in a fixed dock outside the scroll column.
 *
 * Nanaho (ui/src/mascot/): only in builds that carry her art and voice
 * (`__NANAHO_MASCOT__`, assets/mascot); a lazy chunk, so other builds and
 * the other windows never load her. The header's app-icon button shows /
 * hides her (no settings card); her voice toggle sits in her bubble.
 * Only value changes and accepted Re-sync presses request topic intros.
 *
 * The first-run wizard (./wizard/, a lazy chunk) opens while the host's
 * `wizard_seen` is "", as soon as this page is reached (a link to practice
 * comes first), and from "Open the setup guide" in Tools.
 * It takes the place of the controls (their live loops stop) and of her
 * corner (she guides it instead). Shared controls in ./setup/fields.ts.
 *
 * Wide (./setup/previewDock.ts, from 960 px): the controls column keeps its
 * width and a side column to its right holds the one live preview, sticky at
 * its top, with her standing below it.
 */

import { useCallback, useEffect, useRef, useState } from "react";
import { createPortal, flushSync } from "react-dom";
import { BindRune } from "../components/BindRune";
import { Choice, Radios, SpinIcon, SwapLabel } from "../components/controls";
import { Sheet } from "../components/Sheet";
import { usePrefersReducedMotion } from "../components/TimerSurface";
import { OverlayPlaceRow, UnsavedNotice } from "../desktop/HostControls";
import { api, onPush, type SyncRegion, type SyncStatus } from "../lib/bridge";
import { clockReady } from "../lib/clock";
import { CFG } from "../lib/customization";
import { useSetupLiveRate } from "../lib/liveRate";
import { appName, type Translate } from "../lib/i18n";
import { faceName, isDefaultLook } from "../lib/look";
import {
  overlayShortcut,
  plainEscape,
  surfaceOpen,
  whenClear,
} from "../lib/shortcuts";
import { pad2 } from "../lib/timeEntry";
import { MAX_OFFSETS, OVERLAY_FPS_DEFAULT } from "../lib/timer";
import { useAppCore } from "../lib/useAppCore";
import { APP_VERSION } from "../lib/version";
import { sanitizeMascotPrefs } from "../mascot/mascotModel";
import { savedEdit } from "../mascot/savedEdit";
import { useIntroQueue } from "../mascot/useIntroQueue";
import type { PageSteps } from "./practice/pageSteps";
import { Calibration, CalibrationValue } from "./setup/Calibration";
import { LanguageMenu, MascotButton, ThemeSwitch } from "./setup/HeaderChrome";
import { LookEditor, lookSummary } from "./setup/LookEditor";
import { PreviewStage } from "./setup/PreviewStage";
import { PreviewDock, useSideColumn } from "./setup/previewDock";
import { RhythmCard } from "./setup/RhythmCard";
import { rhythmSummary } from "./setup/rhythmModel";
import {
  AdvancedOffsets,
  BattleTimePicker,
  FrameRateRow,
  ShowMsRow,
  SizeSlider,
  SyncChip,
  SyncedClockValue,
  syncBody,
  syncChip,
  syncRoom,
  useLookDraft,
  useRhythm,
  useRhythmDraft,
} from "./setup/fields";
import { part } from "../lib/part";
import { DESKTOP_HOST, WEB_HOST, wizardDue } from "./wizard/wizardModel";
import {
  IconChevron,
  IconList,
  IconPractice,
  IconPlay,
  IconStop,
  IconSync,
} from "./setup/icons";

const MascotHost = __NANAHO_MASCOT__
  ? part("mascothost", () => import("../mascot/MascotHost"))
  : null;
type PracticePage = typeof import("./practice/Practice");
let practicePage: Promise<PracticePage> | null = null;
/** One import at a time: Safari ends a second one, asked for while the first
 * still runs the file, before the file is through. */
const loadPractice = () =>
  (practicePage ??= import("./practice/Practice").catch((error: unknown) => {
    practicePage = null;
    throw error;
  }));
const Wizard = part("wizard", () => import("./wizard/Wizard"));

/**
 * Hiding Nanaho lets her leave smoothly: her host stays mounted, `leaving`,
 * until it reports her gone (MascotHost: after her exit transition, or at
 * once when she was not drawn), then unmounts and frees everything she held.
 * Showing her again mid-exit cancels the exit.
 */
function useMascotMount(on: boolean): {
  mounted: boolean;
  leaving: boolean;
  gone: () => void;
} {
  const [prev, setPrev] = useState(on);
  const [leaving, setLeaving] = useState(false);
  if (prev !== on) {
    setPrev(on);
    setLeaving(!on);
  }
  const gone = useCallback(() => setLeaving(false), []);
  return { mounted: on || leaving, leaving: !on && leaving, gone };
}

/** In her place when she is hidden before her code ever came: no exit to wait for. */
function NeverCame({ gone }: { gone: () => void }) {
  useEffect(gone, [gone]);
  return null;
}

/** While the guide's code is on its way; Escape goes back, as in the guide. */
function GuideLoading({ text, back }: { text: string; back: () => void }) {
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (!plainEscape(e)) return;
      e.preventDefault();
      back();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  });
  return <div className="setup-loading">{text}</div>;
}

/**
 * Whether a Re-sync is running. The host repeats its last status, so an
 * outcome counts only if it answers this press: by its request number, or
 * from a host that does not number them, by arriving after it.
 */
function useResync(sync: SyncStatus | null) {
  const [running, setRunning] = useState(false);
  const request = useRef<{
    answered: boolean;
    id?: number | undefined;
    outcome: SyncStatus | null;
  } | null>(null);
  const settle = useCallback(() => {
    const asked = request.current;
    if (!asked?.answered || !asked.outcome) return;
    if (asked.id !== undefined && asked.outcome.manual_request_id !== asked.id)
      return;
    request.current = null;
    setRunning(false);
  }, []);
  useEffect(() => {
    if (!request.current || !sync || sync.kind === "auto") return;
    request.current.outcome = sync;
    settle();
  }, [sync, settle]);
  const begin = useCallback(() => {
    request.current = { answered: false, outcome: null };
    setRunning(true);
  }, []);
  /** The host's answer to the press; its outcome may have come first. */
  const answer = useCallback(
    (reply: { ok: boolean; request_id?: number }) => {
      if (!request.current) return;
      if (!reply.ok) {
        request.current = null;
        setRunning(false);
        return;
      }
      request.current.answered = true;
      request.current.id = reply.request_id;
      settle();
    },
    [settle],
  );
  return [running, answer, begin] as const;
}

/** Selectable region overrides, in display order. "detect" is rendered
 *  separately as "Auto (detected)" so it stays first and dynamic. */
const REGION_OPTIONS: SyncRegion[] = [
  "hk",
  "mo",
  "cn",
  "tw",
  "jp",
  "my",
  "au",
  "us",
  "global",
];

/** Human label for a pool-family key. Unknown / non-regional ("auto")
 *  folds into "Global / Other". */
function regionName(t: Translate, key: string): string {
  switch (key) {
    case "hk":
      return t("region_hk");
    case "mo":
      return t("region_mo");
    case "cn":
      return t("region_cn");
    case "tw":
      return t("region_tw");
    case "jp":
      return t("region_jp");
    case "my":
      return t("region_my");
    case "au":
      return t("region_au");
    case "us":
      return t("region_us");
    default:
      return t("region_global");
  }
}

const SHEET_LABELS = {
  look: "look_label",
  rhythm: "rhythm_title",
  advanced: "advanced_mode",
  region: "region_label",
  calibration: "calibration_label",
} as const;
type Panel = keyof typeof SHEET_LABELS;

// The dock and figure both clear the desktop scrollbar, even in builds
// without the mascot or before her lazy chunk arrives.
function measureScrollbar(scroller: HTMLDivElement | null) {
  if (!scroller) return;
  const update = () =>
    scroller.style.setProperty(
      "--setup-scrollbar",
      `${Math.max(0, scroller.offsetWidth - scroller.clientWidth)}px`,
    );
  update();
  if (typeof ResizeObserver !== "function") return;
  const observer = new ResizeObserver(update);
  observer.observe(scroller);
  return () => observer.disconnect();
}

export function SetupWindow({
  preparePractice,
  practiceOpen = false,
  onPracticeOpenChange,
  practiceSteps,
}: {
  preparePractice?: () => Promise<void>;
  practiceOpen?: boolean;
  onPracticeOpenChange?: (open: boolean) => void;
  /** The browser's history, for practice's pages. */
  practiceSteps?: PageSteps;
}) {
  const core = useAppCore();
  const { settings, sync, boundaries, overlayActive, t, locale } = core;
  const [practiceRound, setPracticeRound] = useState(false);
  useEffect(
    () =>
      onPush("practiceRoundChanged", ({ active }) => setPracticeRound(active)),
    [],
  );
  const [page, setPage] = useState<
    "closed" | "loading" | "failed" | PracticePage
  >("closed");
  const pageRef = useRef(page);
  pageRef.current = page;
  const Practice = typeof page === "string" ? null : page.default;
  const practice = Practice !== null;
  const opening = page === "loading";
  const practiceToken = useRef(0);
  const onPracticeOpenChangeRef = useRef(onPracticeOpenChange);
  onPracticeOpenChangeRef.current = onPracticeOpenChange;

  const guideOpen = useRef(false);
  useEffect(
    () => () => {
      ++practiceToken.current;
    },
    [],
  );

  // Desktop opens Battle Practice in its own window (`open_practice`), leaving
  // Setup untouched. The browser app keeps practice in its page (covering
  // Setup once any open sheet or guide clears).
  const openPractice = useCallback(async () => {
    try {
      const host = await api();
      if (!practiceOpen && typeof host.open_practice === "function") {
        const res = await host.open_practice();
        if (res && !res.ok) {
          setPage("failed");
          return;
        }
        setPage("closed");
        return;
      }
    } catch {
      setPage("failed");
      return;
    }
    const token = ++practiceToken.current;
    setPage("loading");
    try {
      await preparePractice?.();
      const module = await loadPractice();
      const stale = () => practiceToken.current !== token;
      const covered = () => !stale() && (guideOpen.current || surfaceOpen());
      await whenClear(covered);
      if (stale()) return;
      // Now, not on a later render a press could get ahead of.
      flushSync(() => setPage(module));
      onPracticeOpenChangeRef.current?.(true);
    } catch {
      if (practiceToken.current !== token) return;
      setPage("failed");
      onPracticeOpenChangeRef.current?.(false);
    }
  }, [preparePractice, practiceOpen]);

  const practiceRef = useRef<HTMLButtonElement>(null);
  useEffect(() => {
    if (!practice) return;
    return () => {
      // Closed by whatever way: only now can what is under it take the focus.
      // eslint-disable-next-line react-hooks/exhaustive-deps -- the button there now
      practiceRef.current?.focus({ preventScroll: true });
    };
  }, [practice]);

  const [sheet, setSheet] = useState<{
    panel: Panel;
    trigger: HTMLButtonElement;
  } | null>(null);
  const sheetSlot = useRef<HTMLDivElement>(null);
  const previewInSheet =
    sheet?.panel === "look" ||
    sheet?.panel === "rhythm" ||
    sheet?.panel === "advanced";
  const rate = useSetupLiveRate(
    settings?.overlay_fps ?? OVERLAY_FPS_DEFAULT,
    overlayActive,
    sheet !== null,
  );
  const liveRate = practice ? null : rate;
  const reducedMotion = usePrefersReducedMotion();
  // Off until the settings load: a stored hide never mounts her, not even
  // for the exit of a figure that was never drawn.
  const mascot = __NANAHO_MASCOT__
    ? sanitizeMascotPrefs(settings?.mascot)
    : { shown: false, voice: false, seen: [] };
  const shown = MascotHost !== null && !!settings && mascot.shown;
  const mascotStage = useMascotMount(shown);

  // One preview host for the display card, the side column and the editors.
  const side = useSideColumn();
  const [previewHost] = useState(() => {
    const el = document.createElement("div");
    el.className = "preview-host";
    return el;
  });
  const previewSlot = useRef<HTMLDivElement>(null);
  const sideSlot = useRef<HTMLDivElement>(null);
  const columnRef = useRef<HTMLElement>(null);

  const [resyncInFlight, endResync, beginResync] = useResync(sync);
  const [sawSync, setSawSync] = useState(false);
  // The setup wizard: "auto" when this page is first reached while the host's
  // wizard_seen is "", at most once per window (an upgrader's first launch:
  // the short "what's new" flow). Opening the guide manually always gives the
  // full walk.
  const [wizard, setWizard] = useState<"auto" | "manual" | null>(null);
  // A link to practice goes straight there: until the reader leaves it, this
  // page, its guide and Nanaho do not exist yet.
  const [reached, setReached] = useState(false);
  if (
    settings &&
    !reached &&
    !practice &&
    (!practiceOpen || page === "failed")
  ) {
    // While rendering: neither page shows for a frame before the guide.
    setReached(true);
    if (wizardDue(settings.wizard_seen)) setWizard("auto");
  }
  const intros = useIntroQueue(
    shown,
    mascot.seen,
    reached && wizard === null,
    resyncInFlight,
  );
  guideOpen.current = wizard !== null;
  const reopenRef = useRef<HTMLButtonElement>(null);

  // Honor a host's request to open practice, after a guide that is open
  // already, and close or cancel it when the host withdraws the request.
  const wizardActive = wizard !== null;
  const prevPracticeOpen = useRef(false);
  const practiceHandled = useRef(false);
  useEffect(() => {
    if (!practiceOpen) {
      if (prevPracticeOpen.current) {
        ++practiceToken.current;
        setPage((was) => (was === "failed" ? was : "closed"));
      }
      prevPracticeOpen.current = false;
      practiceHandled.current = false;
      return;
    }
    prevPracticeOpen.current = true;
    if (!settings || wizardActive || practiceHandled.current) return;
    practiceHandled.current = true;
    if (pageRef.current === "closed" || pageRef.current === "failed") {
      void openPractice();
    }
  }, [practiceOpen, settings, wizardActive, openPractice]);

  useEffect(() => {
    if (sync) setSawSync(true);
  }, [sync]);

  const rhythmPacked = useRhythm(settings?.rhythm);

  const [look, onLook] = useLookDraft(settings);
  const [rhythmShown, onRhythmDraft] = useRhythmDraft(
    rhythmPacked,
    settings?.overlay_fps ?? OVERLAY_FPS_DEFAULT,
  );

  const closeWizard = (start: boolean) => {
    const manual = wizard === "manual";
    setWizard(null);
    if (start) void api().then((b) => b.start_overlay());
    // Back where the guide was opened from (the auto one leaves focus at the top).
    if (manual) requestAnimationFrame(() => reopenRef.current?.focus());
  };

  // A host that waits for the page shows its window once this has drawn.
  const drawn = settings !== null;
  useEffect(() => {
    if (!drawn) return;
    void api()
      .then((b) => b.window_ready?.())
      .catch((err) => console.error("window not ready", err));
  }, [drawn]);

  // Return starts, Escape / Cmd-Ctrl+. stop (lib/shortcuts.ts); the guide
  // has its own keys while it is open.
  const shortcutState = useRef({
    overlayActive,
    startEnabled: false,
    wizard,
    practice,
  });
  useEffect(() => {
    shortcutState.current = {
      overlayActive,
      startEnabled: sawSync && clockReady(),
      wizard,
      practice,
    };
  });
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const s = shortcutState.current;
      const blocked = s.wizard !== null || s.practice || surfaceOpen();
      const action = overlayShortcut(
        e,
        e.target instanceof Element ? e.target : null,
        s.overlayActive,
        blocked,
      );
      if (!action || (action === "start" && !s.startEnabled)) return;
      e.preventDefault();
      void api().then((b) =>
        action === "start" ? b.start_overlay() : b.stop_overlay(),
      );
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);

  // "Custom" in the timer's or the tray's menu: the size, ready to type.
  useEffect(
    () =>
      onPush("timerSizeAsked", () => {
        if (shortcutState.current.practice) return;
        setSheet(null);
        void whenClear().then(() => {
          const field = document.querySelector<HTMLInputElement>(
            ".scale-slider-value",
          );
          field?.scrollIntoView({ block: "center" });
          field?.focus({ preventScroll: true });
          field?.select();
        });
      }),
    [],
  );

  if (!settings) {
    // First settings push in flight: name the state instead of a blank
    // window (mirrors the Orders window's named loading state).
    return <div className="setup-loading">{t("setup_loading")}</div>;
  }

  const practiceView = Practice && (
    <Practice
      settings={settings}
      rhythm={rhythmPacked}
      boundaries={boundaries}
      overlayActive={overlayActive}
      t={t}
      locale={locale}
      intro={!practiceOpen}
      steps={practiceSteps}
      onClose={() => {
        ++practiceToken.current;
        setPage("closed");
        onPracticeOpenChangeRef.current?.(false);
      }}
    />
  );
  if (!reached)
    return (
      practiceView || <div className="setup-loading">{t("setup_loading")}</div>
    );

  const chip = syncChip(t, sync);
  const room = syncRoom(t);
  const startEnabled = sawSync && clockReady();
  const offsets = settings.advanced_mode_enabled ? settings.offsets_ms : [];
  const rhythm = rhythmShown[CFG.aids] ? rhythmShown : null;

  if (wizard) {
    // The guide takes the screen: the controls (and their live loops) and
    // her corner are gone until it closes; she guides it instead.
    return (
      <div className="setup-scroll">
        <UnsavedNotice t={t} />
        <main className="app wiz-host">
          <Wizard
            fallback={
              <GuideLoading
                text={t("setup_loading")}
                back={() => closeWizard(false)}
              />
            }
            // The page without the guide, which is due again next time.
            onFail={() => closeWizard(false)}
            flow={
              wizard === "auto" && settings.wizard_upgrade ? "upgrade" : "new"
            }
            host={document.body.dataset.web === "1" ? WEB_HOST : DESKTOP_HOST}
            settings={settings}
            sync={sync}
            boundaries={boundaries}
            overlayActive={overlayActive}
            startEnabled={startEnabled}
            liveRate={liveRate}
            reducedMotion={reducedMotion}
            figure={MascotHost !== null && mascot.shown}
            locale={locale}
            t={t}
            onClose={closeWizard}
          />
        </main>
      </div>
    );
  }

  const regions = [
    {
      value: "detect" as const,
      label: boundaries
        ? t("region_auto_detected", regionName(t, boundaries.detectedRegion))
        : t("region_auto"),
    },
    ...REGION_OPTIONS.map((value) => ({ value, label: regionName(t, value) })),
  ];
  const summaryRow = (panel: Panel, summary: React.ReactNode) => (
    <button
      type="button"
      className="summary-row"
      aria-haspopup="dialog"
      onClick={(event) => setSheet({ panel, trigger: event.currentTarget })}
    >
      <span className="row-label">{t(SHEET_LABELS[panel])}</span>{" "}
      <span className="summary-value">{summary}</span>
      <IconChevron />
    </button>
  );

  return (
    <div
      className="setup-scroll"
      ref={measureScrollbar}
      data-mascot={(MascotHost && mascotStage.mounted) || undefined}
    >
      <div className="setup-cols">
        <main className="app" ref={columnRef}>
          {/* header */}
          <header className="hd">
            <h1 className="brand">
              {appName(locale)} <span className="ver">v{APP_VERSION}</span>
            </h1>
            <div className="chrome">
              {MascotHost && <MascotButton shown={mascot.shown} t={t} />}
              <ThemeSwitch theme={settings.theme} t={t} />
              <LanguageMenu locale={locale} t={t} />
            </div>
          </header>

          <UnsavedNotice t={t} />

          <section className="card sync-card">
            <div className="tiles">
              <div className="tile">
                <div className="label">{t("synced_local_time")}</div>
                {boundaries ? (
                  <SyncedClockValue
                    offsetMinutes={boundaries.tzOffsetMinutes}
                    rate={liveRate}
                  />
                ) : (
                  <div className="v v-wait">{t("preparing_synced_time")}</div>
                )}
              </div>
              <div className="tile">
                <div className="label">{t("current_timezone")}</div>
                <div className="v">{boundaries?.tzLabel ?? "-"}</div>
              </div>
            </div>
            <div className="sync-actions">
              <div className="chip-room" data-room={room.chip}>
                <SyncChip
                  text={resyncInFlight ? t("status_resyncing") : chip.text}
                  state={chip.state}
                />
                <span className="chip chip-sizer" aria-hidden="true">
                  <i />
                  {room.chip}
                </span>
              </div>
              <p className="status" data-room={room.body}>
                <span>{syncBody(t, sync, resyncInFlight)}</span>
              </p>
              <button
                type="button"
                className="btn btn-secondary"
                disabled={resyncInFlight}
                onClick={() => {
                  beginResync();
                  // Declined (a round the host runs already, e.g. after a
                  // wake): no Re-sync outcome will come to clear it.
                  void api()
                    .then((b) => b.resync())
                    .then(
                      (r) => {
                        endResync(r);
                        if (r.ok)
                          savedEdit({
                            topic: "resync",
                            from: "asked",
                            to: "accepted",
                          });
                      },
                      () => endResync({ ok: false }),
                    );
                }}
              >
                <SpinIcon active={resyncInFlight}>
                  <IconSync />
                </SpinIcon>
                <SwapLabel second={resyncInFlight}>
                  {t("resync")}
                  {t("resync_in_flight")}
                </SwapLabel>
              </button>
            </div>
          </section>

          {/* battle time picker */}
          <section className="card battle-card">
            <h2 className="card-title">{t("battle_start")}</h2>
            <BattleTimePicker battleTime={settings.battle_time} t={t} />
          </section>

          {/* display group: everything that shapes the live timer surface */}
          <section className="card">
            <h2 className="card-title">{t("display_section_title")}</h2>
            <div className="preview-slot" ref={previewSlot} />
            <div className="stack">
              <div>
                <ShowMsRow on={settings.show_ms} t={t} />
              </div>
              <FrameRateRow inline fps={settings.overlay_fps} t={t} />
              <div>
                <SizeSlider scale={settings.overlay_scale} t={t} />
              </div>
              <OverlayPlaceRow t={t} />
              <div>
                {summaryRow(
                  "look",
                  <>
                    {isDefaultLook(look) && `${faceName(look.font, t)} · `}
                    {lookSummary(look, t)}
                  </>,
                )}
              </div>
            </div>
          </section>

          <section className="card practice-entry">
            <div>
              <h2 className="card-title">
                <span className="practice-badge">
                  <IconPractice />
                </span>
                {t("practice_entry_title")}
              </h2>
              <p className="hint" role="status">
                {t(
                  page === "failed"
                    ? "practice_load_failed"
                    : "practice_entry_body",
                )}
              </p>
            </div>
            <button
              type="button"
              className="btn btn-primary"
              ref={practiceRef}
              aria-haspopup={
                typeof window.pywebview?.api?.open_practice === "function"
                  ? undefined
                  : "dialog"
              }
              aria-busy={opening}
              disabled={opening}
              onClick={() => void openPractice()}
            >
              {t(opening ? "setup_loading" : "practice_entry_button")}
            </button>
          </section>

          <section className="card tools-card">
            {summaryRow(
              "rhythm",
              <>
                {rhythmSummary(rhythmPacked, t)}{" "}
                <span className="num">
                  :{pad2(rhythmPacked[CFG.window_start_cs])}-:
                  {pad2(rhythmPacked[CFG.window_end_cs])}
                </span>
              </>,
            )}
            {summaryRow(
              "advanced",
              <>
                {!settings.advanced_mode_enabled && `${t("rhythm_off")} · `}
                <span className="num">
                  {settings.offsets_ms.length} <span className="unit">/</span>{" "}
                  {MAX_OFFSETS}
                </span>
              </>,
            )}
            {summaryRow(
              "region",
              regions.find((r) => r.value === settings.sync_region)?.label,
            )}
            {summaryRow(
              "calibration",
              <CalibrationValue ms={settings.calibration_ms} t={t} />,
            )}
            <button
              ref={reopenRef}
              type="button"
              className="btn foot-guide"
              onClick={() => setWizard("manual")}
            >
              <BindRune size={20} />
              {t("wizard_reopen")}
            </button>
          </section>

          <footer className="foot">
            {/* The browser app's floating timer has hover / tap controls,
              not the desktop overlay's right-click menu. */}
            <p>
              {t(
                document.body.dataset.web === "1"
                  ? "hint_web_floating"
                  : "hint_double_click",
              )}
            </p>
          </footer>
        </main>
        {/* the side column: shown from 960 px (setup.css), always in the DOM
            so the preview moves between two places that both exist */}
        <div className="setup-side">
          <div className="preview-slot" ref={sideSlot} />
        </div>
        {sheet && (
          <Sheet
            title={t(SHEET_LABELS[sheet.panel])}
            done={t("practice_done")}
            trigger={sheet.trigger}
            onClose={() => setSheet(null)}
            preview={
              previewInSheet && (
                <div className="sheet-preview" ref={sheetSlot} />
              )
            }
          >
            {sheet.panel === "look" && (
              <LookEditor look={look} t={t} onChange={onLook} />
            )}
            {sheet.panel === "rhythm" && (
              <RhythmCard
                onDraft={onRhythmDraft}
                packed={rhythmPacked}
                reducedMotion={reducedMotion}
                t={t}
              />
            )}
            {sheet.panel === "advanced" && (
              <AdvancedOffsets
                flat
                settings={settings}
                boundaries={boundaries}
                rate={liveRate}
                t={t}
              />
            )}
            {sheet.panel === "region" && (
              <>
                <p className="hint">{t("region_hint")}</p>
                <Radios
                  className="region-list"
                  label={t("region_label")}
                  value={settings.sync_region}
                  values={regions.map((r) => r.value)}
                  onChange={(value) => {
                    savedEdit({
                      topic: "region",
                      from: settings.sync_region,
                      to: value,
                    });
                    void api().then((b) => b.set_sync_region(value));
                  }}
                >
                  {regions.map(({ value, label }) => (
                    <Choice key={value} value={value} className="region">
                      {label}
                    </Choice>
                  ))}
                </Radios>
              </>
            )}
            {sheet.panel === "calibration" && (
              <Calibration ms={settings.calibration_ms} t={t} />
            )}
          </Sheet>
        )}
        <PreviewDock
          sheetSlot={previewInSheet ? sheetSlot : null}
          host={previewHost}
          side={side}
          slot={previewSlot}
          column={columnRef}
          sideSlot={sideSlot}
        />
        {createPortal(
          <PreviewStage
            compact={previewInSheet}
            look={look}
            offsetsMs={offsets}
            showMs={settings.show_ms}
            layout={settings.offset_layout ?? 0}
            tags={settings.offset_tags ?? 0}
            rhythm={rhythm}
            scalePct={settings.overlay_scale}
            rate={liveRate}
            caption={t("preview_caption")}
            rateLabel={t("frame_rate_value", String(settings.overlay_fps))}
            side={side}
          />,
          previewHost,
        )}
      </div>
      <div className="start-dock">
        <button
          type="button"
          className={`btn ${overlayActive ? "btn-danger" : "btn-primary"} btn-main`}
          data-live={overlayActive || undefined}
          data-overlay-stop={overlayActive || undefined}
          data-pointer-toggle=""
          aria-keyshortcuts={
            overlayActive ? "Escape Control+Period Meta+Period" : "Enter"
          }
          disabled={!overlayActive && !startEnabled}
          onClick={() =>
            void api().then((b) =>
              overlayActive ? b.stop_overlay() : b.start_overlay(),
            )
          }
        >
          {overlayActive ? <IconStop /> : <IconPlay />}
          <SwapLabel second={overlayActive}>
            {t("start_floating_timer")}
            {t("stop_floating_timer")}
          </SwapLabel>
          <kbd className="btn-kbd" aria-hidden="true">
            {overlayActive ? "Esc" : "\u21b5"}
          </kbd>
        </button>
        {typeof window.pywebview?.api?.open_order_tracker === "function" && (
          <button
            type="button"
            className="btn tracker-quick"
            aria-label={t("order_tracker_open")}
            title={t("order_tracker_open")}
            onClick={() => void api().then((b) => b.open_order_tracker())}
          >
            <IconList />
            <span>{t("order_tracker_open")}</span>
          </button>
        )}
      </div>
      {practiceView}
      {!practice && MascotHost && mascotStage.mounted && (
        <MascotHost
          fallback={
            mascotStage.leaving && <NeverCame gone={mascotStage.gone} />
          }
          prefs={mascot}
          pendingIntro={intros.next}
          onIntroduced={intros.shown}
          leaving={mascotStage.leaving}
          onGone={mascotStage.gone}
          overlayActive={overlayActive}
          battleStartUtcMs={boundaries?.battleStartUtcMs ?? null}
          locale={locale}
          t={t}
          reducedMotion={reducedMotion}
          silenced={practiceRound}
        />
      )}
    </div>
  );
}
