import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from "react";
import { createPortal } from "react-dom";
import { CFG, windowGeometry } from "../../lib/customization";
import type { SettingsSnapshot } from "../../lib/bridge";
import { onAnchor, rawUtcAtMs, rawUtcNowMs } from "../../lib/clock";
import { imeKey } from "../../lib/shortcuts";
import type { Locale, Translate } from "../../lib/i18n";
import type { Boundaries } from "../../lib/timer";
import { usePrefersReducedMotion } from "../../components/TimerSurface";
import { Phrased } from "../../components/Phrased";
import { useHostState } from "../../desktop/hostState";
import { pad } from "./format";
import { DataPort, type DataPortLabels, type RecordKey } from "./DataPort";
import { onPush } from "../../lib/bridge";
import {
  adoptHostPracticeRecords,
  createPracticeRecordStore,
  currentPracticeRecords,
  hydratePracticeFromHost,
  isPracticeHostHydrated,
  newRoundId,
  practiceOnHost,
  sendPracticePatch,
  subscribePracticeHost,
  type HostRecords,
} from "./hostStore";
export { hydratePracticeFromHost } from "./hostStore";
import { Home, Intro } from "./Home";
import { History, Report } from "./Report";
import { useCalibrationTuning } from "./calibrationChange";
import { InputClock } from "./inputClock";
import { landscapeMessage, usePortrait } from "./landscape";
import type { PageSteps } from "./pageSteps";
import { coverPage } from "./covers";
import { Play } from "./Play";
import {
  append,
  best,
  browserPreferences,
  browserRows,
  clearRounds,
  history,
  HISTORY_KEY,
  historyChanged,
  keepPreferences,
  keepRound,
  preferences,
  PREFS_KEY,
  retryUnsaved,
  type Preferences,
  type RecordRow,
} from "./store";
import type { Config, Result } from "./round";
import { RoundClock } from "./roundClock";
import { RP } from "../../lib/practice/practiceCore";
import { darkenCourt, paintCourt } from "./court";
import courtUrl from "../../assets/practice/court.webp";
import "./practice.css";
import "./landscape.css";

interface Props {
  settings: SettingsSnapshot;
  rhythm: Int32Array;
  overlayActive: boolean;
  boundaries: Boundaries | null;
  t: Translate;
  locale: Locale;
  /** A first visit starts with How to play; a link leads straight to setup. */
  intro?: boolean;
  /** Each page as a step of the browser's history. */
  steps?: PageSteps | undefined;
  /** True when mounted as its own native OS window (no Setup page behind it). */
  standalone?: boolean;
  /** Notifies the host when a round starts/ends so Setup's Nanaho stays quiet. */
  onRoundActive?: (active: boolean) => void;
  /** Return `false` (or reject) if the host refused to close so Esc/Back can
   * retry cleanly. */
  onClose: () => void | Promise<boolean | void>;
}

type Page = "intro" | "home" | "history" | "report" | "play";

export default function Practice({
  settings,
  rhythm,
  overlayActive,
  boundaries,
  t,
  locale,
  intro = true,
  steps,
  standalone = false,
  onRoundActive,
  onClose,
}: Props) {
  const [input] = useState(() => new InputClock());
  const [onHost] = useState(practiceOnHost);
  const [prefs, setPrefs] = useState(() =>
    onHost
      ? preferences(currentPracticeRecords().preferences ?? null)
      : browserPreferences(),
  );
  const [rows, setRows] = useState(() =>
    onHost ? history(currentPracticeRecords().history ?? null) : browserRows(),
  );
  const latestRows = useRef(rows);
  latestRows.current = rows;
  /** The host has every change but cannot write them now. */
  const unsaved = useHostState()?.settingsUnsaved ?? false;
  const [saveFailed, setSaveFailed] = useState(
    () => !onHost && !retryUnsaved(),
  );
  const [recordStore] = useState(() => {
    const store = createPracticeRecordStore();
    if (onHost) return store;
    return {
      ...store,
      // An export or import first tries to store what could not be.
      read(key: RecordKey) {
        setSaveFailed(!retryUnsaved());
        return store.read(key);
      },
    };
  });
  const dataPortLabels = useMemo<DataPortLabels>(
    () => ({
      export: t("practice_export"),
      importFile: t("practice_import_file"),
      importText: t("practice_import_text"),
      text: t("practice_data_text"),
      exported: t("practice_exported"),
      empty: t("practice_empty"),
      imported: (rounds) => t("practice_imported", rounds),
      importedPending: t("settings_save_failed"),
      invalid: t("practice_invalid"),
      failed: t("practice_failed"),
    }),
    [t],
  );
  const chooseInitialPage = useCallback(
    (p: Preferences): Page => {
      const kept = steps?.pages().at(-1);
      if (kept === "history" || kept === "intro") return kept;
      return intro && !p.introSeen ? "intro" : "home";
    },
    [intro, steps],
  );
  // A reload comes back to the page it left; a round and its report are gone.
  // On desktop, wait (bounded) for the host's records before choosing intro vs
  // home so a fresh WebView2 cache never flashes or gets stuck on the tutorial.
  const [page, setPage] = useState<Page | null>(() =>
    onHost && !isPracticeHostHydrated() ? null : chooseInitialPage(prefs),
  );
  /** How to play came first: no setup page is under it. */
  const [introFirst, setIntroFirst] = useState(
    () => page === "intro" && !steps?.pages().includes("home"),
  );
  const introDone = useRef(false);
  const [summary, setSummary] = useState<HTMLElement | null>(null);
  const bindSummary = useCallback((frame: HTMLDivElement | null) => {
    setSummary(frame?.querySelector<HTMLElement>(".pr-tags") ?? null);
  }, []);
  const [result, setResult] = useState<(Result & { newBest: boolean }) | null>(
    null,
  );
  const [config, setConfig] = useState<Config | null>(null);
  const tuning = useCalibrationTuning(settings.calibration_ms);
  const [ready, setReady] = useState(() => rawUtcNowMs() !== null);
  const dialog = useRef<HTMLDialogElement>(null);
  const systemReduced = usePrefersReducedMotion();
  const reduced = prefs.reduced ?? systemReduced;
  const portrait = usePortrait();
  const [message] = useState(landscapeMessage);
  const cover = useRef<HTMLDivElement>(null);
  const roundBack = useRef<(() => void) | null>(null);

  // Keep setup's scroll position and make the entire background (including
  // a floating timer) inert when mounted over Setup. In a standalone desktop
  // window there is no Setup page behind it.
  const open = useRef(true);
  useLayoutEffect(() => {
    const host = dialog.current!;
    host.showModal();
    if (!standalone) coverPage(true);
    // A close the page did not ask for (see `onClose`) is told only later.
    const uncover = (e: Event) => {
      if (!standalone && (e as ToggleEvent).newState === "closed")
        coverPage(false);
    };
    host.addEventListener("beforetoggle", uncover);
    return () => {
      open.current = false;
      host.removeEventListener("beforetoggle", uncover);
      host.close();
      if (!standalone) coverPage(false);
    };
  }, [standalone]);

  // Tell the host whenever a round starts or ends (and clear on unmount) so
  // Setup's Nanaho silences immediately and disarms her battle-start call.
  const onRoundActiveRef = useRef(onRoundActive);
  useLayoutEffect(() => {
    onRoundActiveRef.current = onRoundActive;
  });
  const roundPlaying = page === "play";
  useEffect(() => {
    onRoundActiveRef.current?.(roundPlaying);
  }, [roundPlaying]);
  useEffect(() => {
    return () => {
      onRoundActiveRef.current?.(false);
    };
  }, []);

  // Standalone window losing focus during a round ends it cleanly to Report
  // (if already finished) or Home, matching MacPracticeWindow.windowDidResignKey.
  const resultRef = useRef(result);
  resultRef.current = result;
  useEffect(() => {
    if (!standalone || page !== "play") return;
    const onBlur = () => {
      setConfig(null);
      setPage(resultRef.current ? "report" : "home");
    };
    window.addEventListener("blur", onBlur);
    return () => window.removeEventListener("blur", onBlur);
  }, [standalone, page]);
  // After the commit's own clean-up: until then the HOME box, just closed,
  // would take the focus back.
  useEffect(() => {
    // Under the landscape message the message holds focus, so Escape still
    // reaches the dialog's own handler. A round focuses its court, never HOME:
    // Space or Enter there would open its box mid-round. A box that was open
    // under the message comes back with its own focus.
    const host = dialog.current!;
    if (!cover.current && host.querySelector(".pr-home-box[data-state=open]"))
      return;
    (
      cover.current ??
      host.querySelector<HTMLElement>(".guide-title, .pr-heading, .pr-play")
    )?.focus({ preventScroll: true });
  }, [page, portrait]);
  // The pages stay mounted under the landscape message (a round stands
  // still) and take no input or focus.
  useLayoutEffect(() => {
    for (const el of dialog.current!.children)
      if (el !== cover.current) el.toggleAttribute("inert", portrait);
  }, [portrait, page]);
  useLayoutEffect(() => {
    if (ready) return;
    if (rawUtcNowMs() !== null) {
      setReady(true);
      return;
    }
    return onAnchor(() => setReady(true));
  }, [ready]);

  const showRows = useCallback((next: RecordRow[]) => {
    latestRows.current = next;
    setRows(next);
  }, []);

  /** Refresh React state from the host's authoritative records + local
   * unconfirmed patches. */
  const syncFromHost = useCallback(() => {
    const current = currentPracticeRecords();
    setPrefs(preferences(current.preferences ?? null));
    showRows(history(current.history ?? null));
  }, [showRows]);

  /** What this browser holds now, after `stored` said if all of it is saved. */
  const showBrowser = useCallback(
    (stored: boolean) => {
      setSaveFailed(!stored);
      showRows(browserRows());
    },
    [showRows],
  );

  // Desktop host owns the records: subscribe to patch updates and host pushes,
  // and hydrate from the host on mount. Wait (bounded) before choosing the
  // initial page so a fresh WebView2 cache with saved `introSeen: true` opens
  // straight on Home without flashing the tutorial.
  useEffect(() => {
    if (!onHost) return;
    let alive = true;
    const settleInitial = () => {
      if (!alive) return;
      const current = currentPracticeRecords();
      const nextPrefs = preferences(current.preferences ?? null);
      setPrefs(nextPrefs);
      showRows(history(current.history ?? null));
      setPage((prev) => {
        if (prev !== null) return prev;
        const picked = chooseInitialPage(nextPrefs);
        setIntroFirst(picked === "intro" && !steps?.pages().includes("home"));
        return picked;
      });
    };
    const unsubStore = subscribePracticeHost(syncFromHost);
    const unsubPush = onPush("practiceRecordsChanged", (records) => {
      adoptHostPracticeRecords(records);
      if (alive) setSaveFailed(false);
      settleInitial();
    });
    const limit = window.setTimeout(settleInitial, 500);
    void hydratePracticeFromHost().then(
      () => {
        window.clearTimeout(limit);
        if (alive) setSaveFailed(false);
        settleInitial();
      },
      (err) => {
        window.clearTimeout(limit);
        console.error("practice records could not be read", err);
        if (alive) setSaveFailed(true);
        settleInitial();
      },
    );
    return () => {
      alive = false;
      window.clearTimeout(limit);
      unsubStore();
      unsubPush();
    };
  }, [onHost, syncFromHost, showRows, chooseInitialPage, steps]);

  useLayoutEffect(() => {
    // Another tab of the browser app. The host has one practice window.
    if (onHost) return;
    function refresh(event: StorageEvent) {
      const all = event.key === null;
      if (all || event.key === PREFS_KEY) {
        setSaveFailed(!retryUnsaved());
        setPrefs(browserPreferences());
      }
      if (all || event.key === HISTORY_KEY) showBrowser(historyChanged());
    }
    window.addEventListener("storage", refresh);
    return () => window.removeEventListener("storage", refresh);
  }, [onHost, showBrowser]);

  function addRow(row: RecordRow) {
    // A different tab may have scored or cleared the board while we played.
    const current = onHost ? latestRows.current : browserRows();
    const next = append(current, row);
    if (next === current) return current;
    if (!onHost) {
      showBrowser(keepRound(row));
      return current;
    }
    const id = newRoundId();
    void sendPracticePatch({
      kind: "appendRound",
      id,
      round: row as unknown as Record<string, unknown>,
    }).then((res) => {
      setSaveFailed(!res.accepted);
    });
    return current;
  }

  function clearRows() {
    if (!onHost) return showBrowser(clearRounds());
    void sendPracticePatch({ kind: "clearHistory" }).then((res) => {
      setSaveFailed(!res.accepted);
    });
  }

  function update(changes: Partial<Preferences>) {
    if (!onHost) {
      setSaveFailed(!keepPreferences(changes));
      return setPrefs(browserPreferences());
    }
    void sendPracticePatch({
      kind: "preferences",
      preferences: changes as Record<string, unknown>,
    }).then((res) => {
      setSaveFailed(!res.accepted);
    });
  }

  function showImported(records: HostRecords) {
    if (onHost) return syncFromHost();
    setSaveFailed(!retryUnsaved());
    if (records.has(PREFS_KEY)) setPrefs(preferences(records.get(PREFS_KEY)));
    if (records.has(HISTORY_KEY)) showRows(history(records.get(HISTORY_KEY)));
  }

  function home() {
    setResult(null);
    setConfig(null);
    setPage("home");
  }

  // The history follows the page, whatever brought it here.
  const reported = result !== null;
  useLayoutEffect(() => {
    if (!page) return;
    if (page !== "intro") introDone.current = true;
    if (!steps) return;
    if (page === "home") steps.show(["home"]);
    else if (page === "intro" && introFirst && !introDone.current)
      steps.show(["intro"]);
    else if (page === "history" && reported)
      steps.show(["home", "report", "history"]);
    else steps.show(["home", page]);
  }, [steps, page, reported, introFirst]);

  /** The person went to another step; false keeps practice where it is. */
  function arrive(next: string | null): boolean {
    if (next === null && (portrait || page !== "play")) return true;
    // Forward to a report that is gone.
    if (next === "report" && !result) return false;
    if (portrait && (next === "home" || next === "report")) {
      // Back, as the message's own button: the one thing to see.
      void close();
      return false;
    }
    if (page === "play") {
      // The round stays until its HOME box says so.
      if (!result) roundBack.current?.();
      return false;
    }
    // Forward to a round that is gone.
    if (next === "play") return false;
    if (next === "intro" || next === "history" || next === "report")
      setPage(next);
    else home();
    return true;
  }
  const arriveRef = useRef(arrive);
  useLayoutEffect(() => {
    arriveRef.current = arrive;
  });
  useLayoutEffect(
    () => steps?.guard((next) => arriveRef.current(next)),
    [steps],
  );

  function start() {
    const mono = performance.now();
    const now = rawUtcAtMs(mono) ?? rawUtcNowMs();
    if (now === null || portrait) return;
    const seed = crypto.getRandomValues(new Uint32Array(1))[0];
    const calibration = settings.calibration_ms;
    setConfig({
      prefs,
      rhythm,
      calibration,
      seed,
      start: now + 3000,
      // Its T0 is captured at the same instant as `start`.
      clock: new RoundClock(mono + 3000),
    });
    setResult(null);
    setPage("play");
  }

  function finish(report: Result) {
    const { row } = report;
    const previous = best(addRow(row), row.min)[0];
    setResult({
      ...report,
      newBest: !!previous && row.r[RP.score] > previous.r[RP.score],
    });
  }

  const closing = useRef(false);
  async function close() {
    if (closing.current) return;
    closing.current = true;
    const host = dialog.current;
    if (standalone || reduced || !host?.animate) {
      try {
        const ok = await onClose();
        if (ok === false) closing.current = false;
      } catch {
        closing.current = false;
      }
      return;
    }
    const fade = host.animate([{ opacity: 1 }, { opacity: 0 }], {
      duration: 180,
      fill: "forwards",
    });
    // Back may have closed this one already, and another be open.
    fade.onfinish = () => {
      if (open.current) void onClose();
    };
  }

  function skip() {
    update({ introSeen: true });
    home();
  }

  function back() {
    // A finished round is showing its Time banner: nothing skips it.
    if (page === "play" && result) return;
    if (page === "history" && result) setPage("report");
    else if (page === "intro") skip();
    else if (page === "home") void close();
    else home();
  }

  const backButton = (onClick: () => void) => (
    <button className="btn pr-back" onClick={onClick}>
      <svg
        aria-hidden="true"
        viewBox="0 0 16 16"
        fill="none"
        stroke="currentColor"
        strokeWidth="2.2"
        strokeLinecap="round"
        strokeLinejoin="round"
      >
        <path d="M10 3.5 5.5 8 10 12.5" />
      </svg>
      {t("practice_back")}
    </button>
  );

  return (
    <dialog
      className="practice"
      ref={dialog}
      aria-label={t("practice_title")}
      data-page={page}
      data-reduced={reduced || undefined}
      onPointerOverCapture={(e) => input.observe(e.nativeEvent.timeStamp)}
      onPointerDownCapture={(e) => {
        if (page !== "play") input.observe(e.nativeEvent.timeStamp);
      }}
      // Escape navigates on keydown: a cancelled keydown sends no close
      // request, so Chromium's CloseWatcher never gets to close the dialog on
      // a second Escape without a click between (its cancel is then not
      // cancelable). The play page handles its own Escape (HOME), except
      // under the landscape message, where Escape is its button.
      onKeyDown={(e) => {
        if (
          e.key !== "Escape" ||
          e.defaultPrevented ||
          (page === "play" && !portrait) ||
          imeKey(e)
        )
          return;
        e.preventDefault();
        if (e.repeat) return;
        if (portrait) void close();
        else back();
      }}
      onCancel={(e) => {
        e.preventDefault();
        if (portrait) void close();
        else if (page !== "play") back();
        else roundBack.current?.();
      }}
      // A close request the page could not cancel (a phone's back gesture
      // twice) leaves practice the same way as the close button.
      onClose={() => {
        if (open.current) void close();
      }}
    >
      <Court dark={page === "play"} />
      <div className="pr-veil" aria-hidden="true" />
      {page === "intro" && (
        <Intro
          t={t}
          locale={locale}
          settings={settings}
          rhythm={rhythm}
          reduced={reduced}
          done={skip}
        />
      )}
      {page === "play" && config && (
        <Play
          config={config}
          input={input}
          settings={settings}
          t={t}
          locale={locale}
          overlayActive={overlayActive}
          boundaries={boundaries}
          reduced={reduced}
          held={portrait}
          backRef={roundBack}
          onQuit={home}
          onReport={finish}
          showReport={() => {
            setConfig(null);
            setPage("report");
          }}
        />
      )}
      {page !== null && page !== "play" && page !== "intro" && (
        // One bar for these pages: only what is under it changes.
        <section className="pr-page">
          <header className="pr-top">
            <div className="pr-top-inner">
              {page !== "report" && backButton(back)}
              {/* A new heading for each page: a screen reader reads it when
                  it takes the focus, which one kept in focus never does. */}
              <h1 className="pr-heading" key={page} tabIndex={-1}>
                <svg
                  className="pr-crest"
                  aria-hidden="true"
                  viewBox="0 0 24 24"
                  fill="none"
                  stroke="currentColor"
                  strokeWidth="1.5"
                  strokeLinejoin="round"
                >
                  <path d="M12 2 8 9l4 10 4-10zM12 19 5 16 1 7l7 4m4 8 7-3 4-9-7 4" />
                  <path d="M12 18v5" />
                </svg>
                {t(
                  page === "history"
                    ? "practice_history"
                    : page === "report"
                      ? "practice_report_title"
                      : "practice_title",
                )}
              </h1>
              {page === "home" && (
                <button className="btn" onClick={() => setPage("intro")}>
                  <svg
                    aria-hidden="true"
                    viewBox="0 0 20 20"
                    fill="none"
                    stroke="currentColor"
                    strokeWidth="1.6"
                    strokeLinecap="round"
                  >
                    <circle cx="10" cy="10" r="8" />
                    <path d="M7.6 7.6a2.45 2.45 0 1 1 3.7 2.1Q10 10.4 10 11.6M10 14h.01" />
                  </svg>
                  {t("practice_how")}
                </button>
              )}
              {page !== "history" && (
                <button className="btn" onClick={() => setPage("history")}>
                  {t("practice_history")}
                </button>
              )}
              {page === "report" && (
                <button className="btn" onClick={home}>
                  {t("practice_done")}
                </button>
              )}
            </div>
          </header>
          <div
            className="pr-frame"
            key={page}
            ref={page === "home" ? bindSummary : undefined}
          >
            {(saveFailed || unsaved) && (
              <p className="warn" role="status">
                {t("settings_save_failed")}
              </p>
            )}
            {page === "home" &&
              summary &&
              createPortal(<WindowScale rhythm={rhythm} t={t} />, summary)}
            {page === "home" && (
              <Home
                t={t}
                locale={locale}
                prefs={prefs}
                reduced={reduced}
                update={update}
                rhythm={rhythm}
                calibration={settings.calibration_ms}
                ready={ready}
                start={start}
                best={best(rows, prefs.minutes)[0]}
              />
            )}
            {page === "history" && (
              <div className="pr-history-stack">
                <History
                  t={t}
                  locale={locale}
                  rows={rows}
                  covered={portrait}
                  clear={clearRows}
                />
                <section className="card pr-panel">
                  <DataPort
                    labels={dataPortLabels}
                    store={recordStore}
                    onImport={showImported}
                  />
                </section>
              </div>
            )}
            {page === "report" && result && (
              <Report
                t={t}
                result={result}
                rhythm={rhythm}
                tuning={tuning}
                effects={prefs.effects}
                setEffects={(effects) => update({ effects })}
                again={start}
              />
            )}
          </div>
        </section>
      )}
      {portrait && (
        <div className="pr-portrait" tabIndex={-1} ref={cover}>
          <p role="alert">
            <Phrased text={t(message)} lang={locale} />
          </p>
          {/* The pages are hidden here: a step between them would look dead. */}
          {backButton(close)}
        </div>
      )}
    </dialog>
  );
}

/**
 * The court behind every practice page, painted once per settled stage size
 * (court.ts). Freed with practice: the canvas is zeroed on unmount.
 */
function Court({ dark }: { dark: boolean }) {
  const canvas = useRef<HTMLCanvasElement>(null);
  const night = useRef(dark);
  const repaint = useRef<(() => void) | null>(null);
  // The round darkens the pixels that are there, so it starts at once; the
  // pages get the plain court painted again under their veil.
  useLayoutEffect(() => {
    if (night.current === dark) return;
    night.current = dark;
    if (dark) darkenCourt(canvas.current!);
    else repaint.current?.();
  }, [dark]);
  useEffect(() => {
    const el = canvas.current;
    if (!el || typeof createImageBitmap !== "function") return;
    let blob: Promise<Blob> | null = null;
    const source = () =>
      (blob ??= fetch(courtUrl).then((r) => {
        if (!r.ok) throw new Error(`court ${r.status}`);
        return r.blob();
      }));
    let generation = 0;
    let painted = "";
    let timer = 0;
    const paint = () => {
      const box = el.getBoundingClientRect();
      // Limit the court to two device pixels per CSS pixel. The canvas
      // backing store grows with the square of this ratio.
      const dpr = Math.min(window.devicePixelRatio || 1, 2);
      const key = `${Math.round(box.width)}x${Math.round(box.height)}@${dpr}`;
      if (key === painted) return;
      painted = key;
      const mine = ++generation;
      paintCourt(
        el,
        source,
        dpr,
        () => mine === generation,
        () => night.current,
      ).catch(() => {
        // The night ground stays; a later resize tries again.
        blob = null;
        if (mine === generation) painted = "";
      });
    };
    repaint.current = () => {
      painted = "";
      paint();
    };
    paint();
    const resize =
      typeof ResizeObserver === "function"
        ? new ResizeObserver(() => {
            window.clearTimeout(timer);
            timer = window.setTimeout(paint, 200);
          })
        : null;
    resize?.observe(el);
    return () => {
      generation++;
      resize?.disconnect();
      window.clearTimeout(timer);
      el.width = 0;
      el.height = 0;
    };
  }, []);
  return (
    <div className="pr-court" aria-hidden="true">
      <canvas ref={canvas} />
    </div>
  );
}

const scaleTicks = Array.from(
  { length: 101 },
  (_, i) => `M${4 * i} 23V${i % 5 ? 18 : i % 25 ? 12 : 4}`,
).join("");

// One second of the descending centisecond dial. Draw a second copy one
// period earlier so a target that crosses :00 lights both ends of the scale.
function WindowScale({ rhythm, t }: Pick<Props, "rhythm" | "t">) {
  const w = windowGeometry(
    rhythm[CFG.window_start_cs],
    rhythm[CFG.window_end_cs],
  );
  const start = (100 - w.startCs) % 100;
  return (
    <>
      <strong>
        {t("practice_meta_window", pad(w.startCs), pad(w.endCs), w.widthMs)}
      </strong>
      <div className="pr-scale num" aria-hidden="true">
        <svg viewBox="0 0 400 26" preserveAspectRatio="none">
          {[start - 100, start].map((x) => (
            <rect
              key={x}
              x={4 * x}
              y="1"
              rx="2"
              width={w.widthMs * 0.4}
              height="24"
            />
          ))}
          <path d={scaleTicks} fill="none" />
        </svg>
        {[0, 75, 50, 25, 0].map((value, i) => (
          <b key={i}>:{pad(value)}</b>
        ))}
      </div>
    </>
  );
}
