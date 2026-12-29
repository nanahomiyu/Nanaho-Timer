import {
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  type CSSProperties,
  type RefObject,
} from "react";
import { LAYOUT_CANVAS } from "@nanaho/shared/practice";
import type { SettingsSnapshot } from "../../lib/bridge";
import { rawUtcNowMs } from "../../lib/clock";
import type { Locale, Translate } from "../../lib/i18n";
import {
  EV,
  EVENT,
  practiceCore,
  RP,
  ST,
} from "../../lib/practice/practiceCore";
import { imeKey } from "../../lib/shortcuts";
import { classifyPhase, type Boundaries } from "../../lib/timer";
import { sanitizeMascotPrefs } from "../../mascot/mascotModel";
import type { InputClock } from "./inputClock";
import { Cards } from "./Cards";
import { advanceHand, type Hand } from "./handMotion";
import { ems, pad } from "./format";
import { HomeBox } from "./HomeBox";
import { Scenery, ScoreBar, Streak } from "./Hud";
import { PracticeTimer } from "./PracticeTimer";
import { Phrased } from "../../components/Phrased";
import { EFFECTS } from "./store";
import { effects, prepareCall } from "./presentation";
import { place, useLayout, useRest } from "./stage";
import { keepScreenAwake } from "./screenAwake";
import { Round, elapsed, type Config, type Result } from "./round";
import { CheckMark } from "../../components/CheckMark";
import "./play.css";

interface Props {
  config: Config;
  input: InputClock;
  settings: SettingsSnapshot;
  boundaries: Boundaries | null;
  overlayActive: boolean;
  locale: Locale;
  t: Translate;
  reduced: boolean;
  /** The viewport is portrait: the landscape message covers the round, which
   * stands still (as under the HOME box). */
  held: boolean;
  /** What a phone's back gesture does in the round, for the dialog. */
  backRef: RefObject<(() => void) | null>;
  onQuit: () => void;
  onReport: (r: Result) => void;
  showReport: () => void;
}

interface Mark {
  id: number;
  offset: number;
  tone: number;
}
interface Call {
  issued: number;
  id: number;
  label: number;
  tone: number;
}
interface Feedback {
  id: number;
  slot: number;
  tone: number;
  offset?: number;
  /** The element of the card a tap used (the ring burst's colour). */
  element?: number;
}
interface View {
  r0: number;
  hand: Hand;
  score: Float64Array;
  call: Call | null;
  log: Call[];
  feedback: Feedback | null;
  /** Go may show: the first word about a tap takes its place for good. */
  go: boolean;
  marks: Mark[];
  /** In-window hits in a row (host rule: a closed call that is not an
   * in-window hit resets it; a tap without a call leaves it). */
  streak: number;
  at: number;
  finished: boolean;
}

const words = ["perfect", "great", "good", "miss", "no_call", "row_resting"];
/** By tone; the first two (a hit) are a drawn check. */
const symbols = ["", "", "~", "×", "×"];
const elements = ["fire", "wind", "water"];
/** How long a judgement stays mounted: its word and burst end by 720 ms. */
const FEEDBACK_MS = 760;
const CALL_MS = 2000;
const clock = (s: number) => pad(Math.floor(s / 60)) + ":" + pad(s % 60);
/** No leading zero: it does not look like the battle's clock. */
const short = (s: number) => Math.floor(s / 60) + ":" + pad(s % 60);
/** The battle's last three minutes: from 02:59 the clock turns red. */
const RED_S = 180;
const points = new Intl.NumberFormat("en");

function feedbackText(t: Translate, locale: Locale, f: Feedback) {
  const ms = f.offset;
  return (
    <>
      <b>
        <Phrased text={t("practice_judge_" + words[f.tone])} lang={locale} />
      </b>
      {ms !== undefined && (
        <span>
          <Phrased
            text={
              ms === 0
                ? t("practice_offset_centre")
                : t(
                    ms > 0 ? "practice_offset_late" : "practice_offset_early",
                    Math.abs(ms),
                  )
            }
            lang={locale}
          />
        </span>
      )}
    </>
  );
}

export function Play(props: Props) {
  const { config, settings, t, reduced, held, backRef } = props;
  const [view, show] = useState<View | null>(null);
  const [asking, ask] = useState(false);
  const [subtitle, say] = useState("");
  const court = useRef<HTMLElement>(null);
  const layer = useRef<HTMLDivElement>(null);
  const [timer, rest] = useRest();
  const layout = useLayout(layer, timer);
  const { rects, text } = layout;
  const latest = useRef(props);
  const controls = useRef<{
    tap: (slot: number, stamp: number) => void;
    /** The round stands still from now on; false when it is over. */
    pause: () => boolean;
    finish: () => void;
    quit: () => void;
  } | null>(null);
  useLayoutEffect(() => {
    latest.current = props;
  });

  useLayoutEffect(() => {
    let voice = __NANAHO_MASCOT__
      ? prepareCall(config.seed, latest.current.locale, say)
      : null;
    let id = 0;
    let leave = 0;
    let called = false;
    let exited = false;
    let feedbackEnd = Infinity;
    // Events from the core are discrete. The only React clock updates are
    // the two HUD seconds, countdown and expiry of transient feedback.
    function emit(ev: Float64Array, at: number, inputSlot?: number) {
      const kind = ev[EV.kind];
      const slot = ev[EV.slot];
      const call = {
        id: ev[EV.callIndex],
        issued: ev[EV.issued],
        label: ev[EV.label],
        tone: ev[EV.judgement],
      };
      if (kind === EVENT.call) state.call = call;
      if (kind === EVENT.expired || kind === EVENT.judged) {
        if (ev[EV.reason] === 2) call.tone = 4;
        state.log = [call, ...state.log.slice(0, 2)];
        state.score = round.report();
        state.streak = ev[EV.streak]; // Only completed calls update the streak.
      }
      if (kind === EVENT.judged || kind === EVENT.stray) {
        state.hand = advanceHand(state.hand.nextHand, round.state(), slot, at);
        ++id;
        if (kind === EVENT.judged)
          state.marks = [
            ...state.marks.slice(-7),
            {
              id,
              offset: ev[EV.offset],
              tone: ev[EV.hit] ? -1 : ev[EV.judgement],
            },
          ];
        state.go = false;
        state.feedback = {
          id,
          slot,
          tone: kind === EVENT.stray ? 4 : ev[EV.judgement],
          element: practiceCore.cardElement(ev[EV.card]),
          ...(kind === EVENT.judged ? { offset: ev[EV.offset] } : {}),
        };
        feedbackEnd = now() + FEEDBACK_MS;
      }
      if (kind === EVENT.expired) {
        state.go = false;
        state.feedback = {
          id: ++id,
          slot: 2,
          tone: ev[EV.reason] === 2 ? 5 : 3,
        };
        feedbackEnd = now() + FEEDBACK_MS;
      }
      if (kind === EVENT.locked && inputSlot !== undefined) {
        layer.current?.parentElement
          ?.querySelectorAll(".pr-slot")
          .item(inputSlot)
          ?.animate?.([{ opacity: 1 }, { opacity: 0.58 }, { opacity: 1 }], {
            duration: 240,
          });
      }
    }
    const round = new Round(config, emit);
    const state: View = {
      r0: round.r0,
      hand: { nextHand: round.state() },
      score: round.report(),
      call: null,
      log: [],
      feedback: null,
      go: true,
      marks: [],
      streak: 0,
      at: -3000,
      finished: false,
    };
    // Elapsed since T0 on the monotonic clock: NTP steps never move the
    // round, so calls, taps and waking never jump mid-round.
    const now = () => elapsed(config);
    function finish(banner: boolean) {
      if (exited) return;
      exited = true;
      loop.stop();
      // Save synchronously. Only navigation waits for the Time banner,
      // since the tab may close or freeze before its timer fires.
      latest.current.onReport(round.result());
      if (banner)
        leave = window.setTimeout(() => latest.current.showReport(), 900);
      else latest.current.showReport();
    }
    function quit() {
      if (exited) return;
      exited = true;
      latest.current.onQuit();
    }
    const loop = config.clock.loop(() => {
      if (exited || state.finished) return null;
      if (document.hidden) {
        quit();
        return null;
      }
      const at = now();
      round.pump(at);
      if (at >= 0 && !called) {
        called = true;
        if (__NANAHO_MASCOT__) {
          void voice?.play(() => {
            const { settings, boundaries, overlayActive } = latest.current;
            const utc = rawUtcNowMs();
            if (utc === null) return null;
            const sinceGo = elapsed(config);
            if (sinceGo < 0 || sinceGo >= 900) return null;
            return {
              foreground: document.hasFocus() && !document.hidden,
              voice: sanitizeMascotPrefs(settings.mascot).voice,
              silenced: config.clock.still,
              realSurface: overlayActive,
              realPhase: boundaries
                ? classifyPhase(utc, boundaries).phase
                : "WAITING",
            };
          });
        }
      }
      if (at >= feedbackEnd) {
        state.feedback = null;
        feedbackEnd = Infinity;
      }
      state.at = at;
      state.finished = round.finished;
      show({ ...state });
      if (round.finished) {
        ask(false);
        finish(true);
        return null;
      }
      const unlock = state.hand.nextHand[ST.unlock];
      const battle = practiceCore.practiceRemainingMs(round.r0, at);
      // Time the popup from the core event, even when catching up after
      // a delayed wake. Closing it never removes the leader's chat line.
      const callEnd = state.call ? state.call.issued + CALL_MS : 0;
      const next = Math.min(
        round.nextWake,
        callEnd > at ? callEnd : Infinity,
        feedbackEnd,
        unlock > at ? unlock : Infinity,
        (Math.floor(at / 1000) + 1) * 1000,
        at + (battle % 1000) + 1,
      );
      return Math.max(1, next - now());
    });

    controls.current = {
      quit,
      finish() {
        if (exited) return;
        // The round ends where it stood still. An open call stays uncounted.
        round.pump(now());
        finish(false);
      },
      pause() {
        if (exited || state.finished) return false;
        // Its call and lines end for good.
        voice?.dispose();
        voice = null;
        if (config.clock.still) return true;
        config.clock.pause();
        // What was due by now still happens, and may be the round's end.
        loop.wake();
        if (state.finished) config.clock.resume();
        return !state.finished;
      },
      tap(slot, stamp) {
        if (exited || state.finished) return;
        // Score the press at its own instant, matching Apple/Android. One
        // made before HOME counts, however late it is delivered.
        const instant = latest.current.input.monotonic(stamp);
        const at = instant === null ? null : config.clock.at(instant);
        if (at === null) return;
        round.tap(slot, Math.floor(at));
        loop.wake();
      },
    };
    const visibility = () => {
      if (document.hidden) quit();
    };
    window.addEventListener("pagehide", quit);
    document.addEventListener("visibilitychange", visibility);
    loop.wake();
    return () => {
      exited = true;
      controls.current = null;
      round.free();
      loop.stop();
      clearTimeout(leave);
      window.removeEventListener("pagehide", quit);
      document.removeEventListener("visibilitychange", visibility);
      voice?.dispose();
    };
  }, [config]);

  // From Start to the report, however long the round stands still.
  useLayoutEffect(keepScreenAwake, []);

  const done = view?.finished;
  useEffect(() => {
    if (done) return;
    return effects(config, layer.current!, reduced);
  }, [config, reduced, done]);

  // Not while a box is still folding up. The round stands still from this
  // very press on, not from the box's first frame.
  const askHome = () => {
    if (!court.current!.querySelector(".pr-home") && controls.current?.pause())
      ask(true);
  };
  const paused = (asking || held) && !done;
  useLayoutEffect(() => {
    if (paused) controls.current?.pause();
    else config.clock.resume();
  }, [paused, config]);
  useStandStill(court, paused);
  useLayoutEffect(() => {
    function key(e: KeyboardEvent) {
      // The Time banner ignores Escape without sending a close request (each
      // one spends Chromium's cancelable budget; the report's Escape needs it).
      if (done && e.key === "Escape") return e.preventDefault();
      if (
        done ||
        e.defaultPrevented ||
        e.ctrlKey ||
        e.altKey ||
        e.metaKey ||
        e.shiftKey ||
        imeKey(e)
      )
        return;
      if (e.key === "Escape") {
        // The box and the landscape message have their own.
        if (asking || held) return;
        e.preventDefault();
        if (!e.repeat) askHome();
      } else {
        const digit = /^Digit([1-5])$/.exec(e.code)?.[1] ?? e.key;
        if (!/^[1-5]$/.test(digit)) return;
        if (!asking && !held) e.preventDefault();
        if (!e.repeat) controls.current?.tap(Number(digit) - 1, e.timeStamp);
      }
    }
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  }, [asking, held, done]);
  useLayoutEffect(() => {
    backRef.current = () => {
      if (done) return;
      if (asking) ask(false);
      else askHome();
    };
    return () => {
      backRef.current = null;
    };
  }, [backRef, asking, done]);

  // The HOME box, however it was opened, hands the keys back to the court. After
  // the box's own effects: it lets go of the focus there.
  const box = asking && !held;
  const hadBox = useRef(false);
  useEffect(() => {
    if (hadBox.current && !box && !held)
      court.current!.focus({ preventScroll: true });
    hadBox.current = box;
  }, [box, held]);

  const elapsedMs = view?.at ?? -3000;
  const countdown = Math.min(3, Math.ceil(-elapsedMs / 1000));
  const banner = done
    ? t("practice_time_up")
    : countdown > 0
      ? String(countdown)
      : elapsedMs < 900 && view?.go
        ? t("practice_go")
        : null;
  const score = view?.score[RP.score] ?? 0;
  const calls = view?.score[RP.calls] ?? 0;
  const hits = view?.score[RP.hits] ?? 0;
  const par = calls * 200;
  const call = view?.call;
  const active = call && call.id !== view.log[0]?.id;
  const feedback = view?.feedback;
  const popup = active && !done && elapsedMs < call.issued + CALL_MS;
  const battle = view
    ? Math.floor(practiceCore.practiceRemainingMs(view.r0, elapsedMs) / 1000)
    : 0;
  const level = config.prefs.effects;
  // A word that shares the stage with a CALL stands beside it, on the canvas:
  // a cutout on one side moves that off the screen's middle.
  const middle = rects.call.x + rects.call.w / 2;
  const edge = middle - (LAYOUT_CANVAS.w / 2) * layout.u;
  const wordAt: CSSProperties = {
    top: rects.call.y + rects.call.h / 2,
    left: popup ? (edge + rects.call.x) / 2 : middle,
  };
  return (
    <section
      className="pr-play"
      ref={court}
      tabIndex={-1}
      data-asking={box || undefined}
      style={{ "--u": layout.u + "px" } as CSSProperties}
      onKeyDown={(e) => {
        // The court itself has no action. HOME and the cards keep theirs.
        if (e.target === e.currentTarget && ["Enter", " "].includes(e.key))
          e.preventDefault();
      }}
    >
      <div className="pr-fx" ref={layer} aria-hidden="true" />
      <Scenery layout={layout} t={t} />
      <button
        type="button"
        className="pr-home-button"
        aria-haspopup="dialog"
        disabled={done}
        style={place(rects.homeTouch)}
        onClick={askHome}
      >
        <span
          className="pr-plate"
          style={{
            ...place({
              ...rects.home,
              x: rects.home.x - rects.homeTouch.x,
              y: rects.home.y - rects.homeTouch.y,
            }),
            fontSize: text.menu,
          }}
        >
          <span className="pr-caps">{t("practice_hud_home")}</span>
        </span>
      </button>
      <div
        className="pr-score"
        data-side="left"
        style={{ ...place(rects.scoreLeft), fontSize: text.score }}
      >
        {points.format(score)}
      </div>
      <div
        className="pr-score"
        data-side="right"
        style={{ ...place(rects.scoreRight), fontSize: text.score }}
      >
        {points.format(par)}
      </div>
      <ScoreBar
        rect={rects.scoreBar}
        share={calls ? score / (par + score) : 0.5}
        lively={level > 0}
        still={!calls}
      />
      <div
        className="pr-clock"
        style={{ ...place(rects.battleClock), fontSize: text.battleClock }}
      >
        {view && clock(battle)}
        {view && battle < RED_S && !reduced && (
          <span aria-hidden="true">{clock(battle)}</span>
        )}
      </div>
      <div
        className="pr-pill"
        style={{ ...place(rects.pill), fontSize: text.pillLevel }}
      >
        {level > 0 && t("practice_effects_" + EFFECTS[level])}
        <b className="num pr-left" style={{ fontSize: text.pillTime }}>
          {/* The core finishes once no further call fits, up to a few
              seconds early: the round's own clock reads 0:00 at Time. */}
          {short(
            done
              ? 0
              : Math.ceil(
                  Math.max(
                    0,
                    config.prefs.minutes * 60000 - Math.max(0, elapsedMs),
                  ) / 1000,
                ),
          )}
        </b>
      </div>
      <div
        className="pr-log"
        style={{ ...place(rects.log), fontSize: Math.max(11, 14 * layout.u) }}
      >
        {view?.log.map((c) => (
          <span key={c.id} className="pr-plate num" data-tone={c.tone}>
            {pad(c.label)}{" "}
            {symbols[c.tone] || (
              <CheckMark label={t("practice_judge_" + words[c.tone])} />
            )}
          </span>
        ))}
      </div>
      <div className="pr-announce" role="status">
        {active && !box && (
          <span key={call.id}>{t("practice_call_a11y", call.label)}</span>
        )}
      </div>
      {/* Hidden while the HOME box is open. */}
      <div className="pr-cues">
        {popup && (
          <div
            key={call.id}
            className="pr-call"
            data-active
            aria-hidden="true"
            style={
              {
                ...place(rects.call),
                "--c": rects.call.h / 142 + "px",
                "--call-time": CALL_MS + "ms",
              } as CSSProperties
            }
          >
            <span>{t("practice_hud_call")}</span>
            <b className="num">{pad(call.label)}</b>
          </div>
        )}
        {view && (
          <HitBar
            t={t}
            marks={view.marks}
            windowMs={view.score[RP.windowMs]}
            style={{ ...place(rects.timingBar), fontSize: text.timing }}
          />
        )}
        {subtitle && (
          <div
            className="pr-subtitle"
            role="status"
            style={place(rects.subtitle)}
          >
            <p>
              <Phrased text={subtitle} lang={props.locale} />
            </p>
          </div>
        )}
      </div>
      <div
        className="pr-banner"
        aria-live="polite"
        style={
          { left: middle, "--ems": banner ? ems(banner) : 1 } as CSSProperties
        }
      >
        {banner && <span key={banner}>{banner}</span>}
      </div>
      {/* Centre stage, after the tap: the word in its tone, the offset under it.
          At Time the banner owns the stage (the last call can close then). */}
      <div className="pr-words" role="status" style={wordAt}>
        {feedback && !done && (
          <div
            className="pr-word"
            data-beside={popup || undefined}
            data-tone={feedback.tone}
            key={feedback.id}
          >
            {feedbackText(t, props.locale, feedback)}
          </div>
        )}
      </div>
      {view && (
        <PracticeTimer
          config={config}
          settings={settings}
          r0={view.r0}
          paused={paused}
          over={held ? "turn" : box ? "box" : null}
          t={t}
          go={elapsedMs >= 0}
          locale={props.locale}
          onRest={rest}
          onTap={(x, y) => {
            const home = rects.homeTouch;
            if (
              done ||
              box ||
              x < home.x ||
              y < home.y ||
              x >= home.x + home.w ||
              y >= home.y + home.h
            )
              return false;
            askHome();
            return true;
          }}
        />
      )}
      <div
        className="pr-gauge"
        data-wide={calls >= 10 || undefined}
        style={{ ...place(rects.ring), fontSize: text.ringCount }}
      >
        <svg viewBox="0 0 92 92" aria-hidden="true">
          <circle cx="46" cy="46" r="41" />
          <circle
            cx="46"
            cy="46"
            r="43.2"
            pathLength="100"
            strokeDasharray={`${calls ? (hits * 100) / calls : 0} 100`}
          />
        </svg>
        <b>
          {hits}/{calls}
        </b>
        {layout.show.ringLabel && (
          <span style={{ fontSize: text.ringLabel }}>
            {t("practice_hud_in_window")}
          </span>
        )}
      </div>
      <div
        className="pr-slots"
        style={
          {
            left: rects.card0.x,
            top: rects.card0.y,
            "--d": rects.card0.w + "px",
            "--pitch": rects.card1.x - rects.card0.x + "px",
          } as CSSProperties
        }
      >
        {feedback?.element !== undefined && (
          <span
            className="pr-burst"
            aria-hidden="true"
            key={feedback.id}
            data-element={elements[feedback.element]}
            data-tone={feedback.tone}
            style={{ "--i": feedback.slot } as CSSProperties}
          >
            <i />
            {feedback.tone < 3 && <i />}
            {feedback.tone === 0 && <b />}
          </span>
        )}
        {view && (
          <Cards
            config={config}
            hand={view.hand}
            reduced={reduced}
            resting={
              view.hand.nextHand[ST.unlock] >= 0 &&
              view.hand.nextHand[ST.unlock] > elapsedMs
            }
            disabled={elapsedMs < 0 || !!done}
            t={t}
            onCard={(slot, stamp) => controls.current?.tap(slot, stamp)}
          />
        )}
      </div>
      <Streak n={view?.streak ?? 0} layout={layout} />
      <div
        className="pr-chat"
        aria-hidden="true"
        style={{ ...place(rects.chatText), fontSize: text.chat }}
      >
        {call && (
          <p key={call.id}>
            <b>{t("practice_hud_leader")}</b>
            <b>:</b>
            {pad(call.label)}
          </p>
        )}
      </div>
      {/* The landscape message covers the box too; it returns with the round. */}
      <HomeBox
        open={box}
        u={layout.u}
        t={t}
        locale={props.locale}
        onKeep={() => ask(false)}
        onReport={() => controls.current?.finish()}
        onQuit={() => controls.current?.quit()}
      />
    </section>
  );
}

/** Whether a running animation is the round's: its words, bursts, lights and
 * bars. Not the box, a button's press, or what steps back for the box; the
 * timer's aids have their own clock. */
function ofRound({ target }: KeyframeEffect, slides: boolean): boolean {
  if (!target?.closest(".pr-play, .pr-court")) return false;
  if (slides) return target.closest(".pr-balance") !== null;
  return !target.closest(".pr-home, .pr-timer");
}

/** The browser's own animations of the scene stand still with the round and go
 * on from the same frame. After every render: one may bring a new word. */
function useStandStill(court: RefObject<HTMLElement | null>, paused: boolean) {
  const stopped = useRef(new Set<Animation>());
  useLayoutEffect(() => {
    if (!paused) {
      for (const a of stopped.current) if (a.playState === "paused") a.play();
      stopped.current.clear();
      return;
    }
    const scene = court.current!.closest(".practice") ?? court.current!;
    for (const a of scene.getAnimations?.({ subtree: true }) ?? []) {
      const slides = "transitionProperty" in a;
      if (
        a.playState !== "running" ||
        !ofRound(a.effect as KeyframeEffect, slides)
      )
        continue;
      const at = a.currentTime;
      a.pause();
      a.currentTime = at; // not a frame later
      stopped.current.add(a);
    }
  });
}

/** The same ±250 ms scale as the report. Only judged taps leave marks. */
function HitBar({
  t,
  marks,
  windowMs,
  style,
}: {
  t: Translate;
  marks: Mark[];
  windowMs: number;
  style: CSSProperties;
}) {
  return (
    <div className="pr-hit-bar" aria-hidden="true" style={style}>
      <span>{t("practice_hist_early")}</span>
      <div className="pr-errors">
        <span style={{ width: Math.min(100, windowMs / 5) + "%" }} />
        {marks.map((mark) => (
          <i
            key={mark.id}
            data-tone={mark.tone}
            style={{
              left: Math.min(99, Math.max(1, 50 + mark.offset / 5)) + "%",
            }}
          />
        ))}
      </div>
      <span>{t("practice_hist_late")}</span>
    </div>
  );
}
