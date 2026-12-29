import { useLayoutEffect, useRef, useState } from "react";
import { onAnchor, utcNowMs } from "../../lib/clock";
import { Guide } from "../../guide/Guide";
import { Phrased } from "../../components/Phrased";
import { Radio, Radios, Segmented, SwitchRow } from "../../components/controls";
import { CFG, rhythmWith, windowGeometry } from "../../lib/customization";
import { RP } from "../../lib/practice/practiceCore";
import type { SettingsSnapshot } from "../../lib/bridge";
import type { Translate, Locale } from "../../lib/i18n";
import { saveRhythm } from "../setup/rhythmModel";
import { EFFECTS, LENGTHS, type Preferences, type RecordRow } from "./store";
import { DEMO_MS, TimerPicture } from "./PracticeTimer";
import { CardFace } from "./Cards";
import { pad, signed, setWindow } from "./format";

export function Intro({
  t,
  locale,
  settings,
  rhythm,
  reduced,
  done,
}: {
  t: Translate;
  locale: Locale;
  settings: SettingsSnapshot;
  rhythm: Int32Array;
  reduced: boolean;
  done: () => void;
}) {
  const [step, show] = useState(1);
  return (
    <Guide
      id="practice-intro"
      lang={locale}
      page={String(step)}
      title={t(`practice_intro_${step}_title`)}
      line={t(`practice_intro_${step}_body`)}
      step={{ index: step - 1, count: 4, label: t("practice_step", step, 4) }}
      next={{
        label: t(step === 4 ? "practice_got_it" : "practice_next"),
        onClick: step === 4 ? done : () => show(step + 1),
      }}
      back={
        step === 1
          ? null
          : { label: t("practice_back"), onClick: () => show(step - 1) }
      }
      skip={{ label: t("practice_skip"), onClick: done }}
    >
      <Picture
        step={step}
        settings={settings}
        rhythm={rhythm}
        reduced={reduced}
        perfect={t("practice_judge_perfect")}
        call={t("practice_hud_call")}
      />
    </Guide>
  );
}

/** The intro's pictures. Steps 2 and 3 loop short demos built from the
 * drill's own parts: compositor animations only, the step 2 timer at the
 * overlay's rate, everything paused while the picture is off screen, and
 * reduced motion shows one meaningful still. */
function Picture({
  step,
  settings,
  rhythm,
  reduced,
  perfect,
  call,
}: {
  step: number;
  settings: SettingsSnapshot;
  rhythm: Int32Array;
  reduced: boolean;
  perfect: string;
  call: string;
}) {
  const box = useRef<HTMLDivElement>(null);
  const [seen, setSeen] = useState(true);
  useLayoutEffect(() => {
    const el = box.current;
    if (!el || typeof IntersectionObserver === "undefined") return;
    const io = new IntersectionObserver(([entry]) =>
      setSeen(entry?.isIntersecting ?? true),
    );
    io.observe(el);
    return () => io.disconnect();
  }, []);
  // Step 2's tap, burst and word share the timer's loop on the display
  // clock: their CSS animations start at the clock's loop origin.
  useLayoutEffect(() => {
    const el = box.current;
    if (!el?.getAnimations || step !== 2 || reduced) return;
    const align = () => {
      const now = utcNowMs();
      if (now === null || !seen) return;
      const origin =
        performance.now() - (((now % DEMO_MS) + DEMO_MS) % DEMO_MS);
      for (const a of el.getAnimations({ subtree: true })) a.startTime = origin;
    };
    align();
    return onAnchor(align);
  }, [step, reduced, seen]);
  return (
    <div
      className="pr-picture"
      ref={box}
      data-demo={step === 2 || step === 3 ? step : undefined}
      data-paused={!seen || undefined}
      aria-hidden="true"
    >
      {step === 1 && (
        <TimerPicture
          settings={settings}
          rhythm={rhythm}
          called={false}
          running={false}
          still={false}
        />
      )}
      {step === 2 && (
        <>
          <div className="pr-demo-row">
            <div className="pr-call">
              {call}
              <b className="num">56</b>
            </div>
            <TimerPicture
              settings={settings}
              rhythm={rhythm}
              called
              running={seen}
              still={reduced}
            />
          </div>
          <div className="pr-demo-stage">
            <span className="pr-demo-word">
              <span className="pr-word" data-tone="0">
                <b>{perfect}</b>
              </span>
            </span>
            <span className="pr-demo-tap">
              <CardFace kind={0} ring={false} />
              <span className="pr-burst" data-element="wind" data-tone="0">
                <i />
                <i />
                <b />
              </span>
            </span>
          </div>
        </>
      )}
      {step === 3 &&
        [12, 3, 16].map((kind) => (
          <CardFace key={kind} kind={kind} ring={false}>
            <span className="pr-shadow">
              <i>
                <span />
              </i>
              <i>
                <span />
              </i>
            </span>
          </CardFace>
        ))}
      {step === 4 && (
        <div className="pr-sample">
          {[1, 2, 3, 5, 8, 7, 3, 2, 1].map((h, i) => (
            <i key={i} style={{ height: h * 12 + "%" }} />
          ))}
        </div>
      )}
    </div>
  );
}

const presets = [
  [90, 100],
  [95, 100],
  [0, 100],
  [95, 150],
];

interface HomeProps {
  t: Translate;
  locale: Locale;
  prefs: Preferences;
  reduced: boolean;
  update: (p: Partial<Preferences>) => void;
  rhythm: Int32Array;
  calibration: number;
  ready: boolean;
  start: () => void;
  best: RecordRow | undefined;
}

export function Home({
  t,
  locale,
  prefs,
  reduced,
  update,
  rhythm,
  calibration,
  ready,
  start,
  best,
}: HomeProps) {
  const say = (key: string, ...args: (string | number)[]) => (
    <Phrased text={t(key, ...args)} lang={locale} />
  );
  const w = windowGeometry(
    rhythm[CFG.window_start_cs],
    rhythm[CFG.window_end_cs],
  );
  const matches = (a: number, width: number) =>
    a === w.startCs && width === w.widthMs;
  const windows = presets.some(([a, b]) => matches(a, b))
    ? presets
    : [...presets, [w.startCs, w.widthMs]];
  return (
    <div className="pr-cols pr-docked">
      <div className="pr-scroll">
        <section className="card pr-panel pr-ready">
          <h2>{say("practice_headline")}</h2>
          <p>{say("practice_lead")}</p>
          <div className="pr-tags">
            <span>
              {t("practice_summary_calibration", signed(calibration))}
            </span>
          </div>
          <p className="hint">{say("practice_timer_note")}</p>
        </section>
        <section className="card pr-panel pr-options">
          <h2>{t("practice_this_round")}</h2>
          <div>
            <h3>{t("practice_length")}</h3>
            <Segmented
              label={t("practice_length")}
              value={prefs.minutes}
              options={LENGTHS.map((value) => ({
                value,
                label: t("practice_minutes_value", value),
              }))}
              onChange={(minutes) => update({ minutes })}
            />
          </div>
          <div>
            <h3>{t("practice_effects")}</h3>
            <p className="hint">{say("practice_effects_hint")}</p>
            <Segmented
              label={t("practice_effects")}
              value={prefs.effects}
              options={EFFECTS.map((name, value) => ({
                value,
                label: t("practice_effects_" + name),
              }))}
              onChange={(effects) => update({ effects })}
            />
          </div>
          <SwitchRow
            label={t("practice_rest")}
            hint={say("practice_rest_hint")}
            checked={prefs.cooldown}
            onChange={(cooldown) => update({ cooldown })}
          />
          <div>
            <h3>{t("practice_window")}</h3>
            <p className="hint">{say("practice_window_hint")}</p>
            <Radios
              className="seg pr-windows"
              label={t("practice_window")}
              value={`${w.startCs}-${w.widthMs}`}
              values={windows.map(([a, b]) => `${a}-${b}`)}
              onChange={(picked) => {
                const found = windows.find(([a, b]) => `${a}-${b}` === picked);
                if (found)
                  saveRhythm(rhythmWith(rhythm, setWindow(found[0], found[1])));
              }}
            >
              {windows.map(([a, b]) => (
                <Radio key={`${a}-${b}`} value={`${a}-${b}`}>
                  {t("practice_window_value", pad(a), b)}
                </Radio>
              ))}
            </Radios>
          </div>
          <SwitchRow
            label={t("practice_reduce_motion")}
            hint={say("practice_reduce_motion_hint")}
            checked={reduced}
            onChange={(value) => update({ reduced: value })}
          />
        </section>
      </div>
      {/* The primary action, outside the scrolling settings, with the best
            score for this length beside it once there is one. */}
      <div className="pr-go">
        <button
          className="btn btn-primary pr-start"
          disabled={!ready}
          onClick={start}
        >
          <svg viewBox="0 0 16 16" aria-hidden="true">
            <path d="M4 2.5v11l9.5-5.5z" />
          </svg>
          {t("practice_start")}
        </button>
        {best && (
          <strong className="pr-gold">
            {say("practice_best_line", prefs.minutes, best.r[RP.score])}
          </strong>
        )}
      </div>
    </div>
  );
}
