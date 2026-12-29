/**
 * The first-run setup wizard (lazy chunk; the setup window mounts it in
 * place of its own controls, so the setup screen's live loops stop while it
 * is open, and it costs nothing once it closes). Nanaho guides every page
 * through the shared Guide (ui/src/guide/); without her assets or with her
 * hidden it is the same pages with the bubble alone.
 *
 * Every control writes through the setup screen's own setters
 * (setup/fields, LookEditor, PreviewStage, rhythmModel); the
 * wizard keeps no settings of its own. Closing it any way (Skip, Escape,
 * Done, Start) stores WIZARD_VERSION, so it opens on launch only once.
 * Steps and flows: wizardModel.ts. The guide's bubble types each step's
 * line; a step whose staging record names a cue plays that cue at the line's
 * start under her voice switch (her mouth on the cue, then shut): only the
 * welcome does. Every other step moves her mouth with the typing.
 */
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useState,
} from "react";
import { talkLength } from "../../mascot/talk";
import { sanitizeMascotPrefs } from "../../mascot/mascotModel";
import { Guide } from "../../guide/Guide";
import { part } from "../../lib/part";
import { Phrased } from "../../components/Phrased";
import { Choice, Radios, SwitchRow } from "../../components/controls";
import { ThemeSwitch } from "../setup/HeaderChrome";
import {
  api,
  type SettingsSnapshot,
  type SyncStatus,
  type ThemeKey,
} from "../../lib/bridge";
import { AID, CFG, rhythmWith } from "../../lib/customization";
import {
  LOCALE_DISPLAY_NAMES,
  SUPPORTED_LOCALES,
  type Locale,
  type Translate,
} from "../../lib/i18n";
import type { Boundaries } from "../../lib/timer";
import type { GuideLink } from "../../mascot/MascotStage";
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
  useLookDraft,
  useRhythm,
} from "../setup/fields";
import { LookEditor, lookSummary } from "../setup/LookEditor";
import { PreviewStage } from "../setup/PreviewStage";
import { TargetWindow } from "../setup/RhythmCard";
import { AIDS, rhythmSummary, saveRhythm } from "../setup/rhythmModel";
import { IconPlay } from "../setup/icons";
import {
  WIZARD_VERSION,
  lineWithoutStart,
  stepAt,
  stepLineKey,
  whatsNewItems,
  wizardMove,
  wizardSteps,
  type WhatsNewItem,
  type WizardFlow,
  type WizardHost,
  type WizardState,
} from "./wizardModel";
import "./wizard.css";

const GuideFigure = __NANAHO_MASCOT__
  ? part("guidefigure", () => import("../../mascot/GuideFigure"))
  : null;

/** How long her first line waits for her picture. */
const FIGURE_WAIT_MS = 200;

/** Each opening of the wizard is a new guide run (GuideLink.run). */
let guideRuns = 0;

export interface WizardProps {
  flow: WizardFlow;
  host: WizardHost;
  settings: SettingsSnapshot;
  sync: SyncStatus | null;
  boundaries: Boundaries | null;
  overlayActive: boolean;
  /** The setup screen's start gate (a ready sync and clock). */
  startEnabled: boolean;
  liveRate: number | null;
  reducedMotion: boolean;
  /** Her figure may guide (a build with her assets, and she is not hidden). */
  figure: boolean;
  locale: Locale;
  t: Translate;
  /** The wizard is done (WIZARD_VERSION is stored); `start`: start the timer. */
  onClose: (start: boolean) => void;
}

export default function Wizard(props: WizardProps) {
  const { settings, t, locale, host, flow } = props;
  const [state, setState] = useState<WizardState>({ flow, index: 0 });
  const [room, setRoom] = useState(true);
  const [look, onLook] = useLookDraft(settings);
  const steps = wizardSteps(flow);
  const step = stepAt(state);

  const finish = (start: boolean) => {
    void api().then((b) => b.set_wizard_seen(WIZARD_VERSION));
    props.onClose(start);
  };
  const move = (action: "next" | "back") => {
    const next = wizardMove(state, action);
    if (!next) return finish(false);
    setState(next);
  };

  const stepLine = stepLineKey(step, host, flow);
  const figureWanted = props.figure && GuideFigure !== null;
  const shown = figureWanted && room;
  const wholeLine = t(
    step === "welcome" && !shown ? "wizard_welcome_line_plain" : stepLine,
  );
  const lineText =
    step === "done" && flow === "new" && props.overlayActive
      ? lineWithoutStart(wholeLine)
      : wholeLine;
  // Her line types out beside her figure (a new text starts it again; a
  // press shows it whole); alone, or with reduced motion, it shows at once.
  // The first one starts with her picture, or without it after a moment.
  const [begun, setBegun] = useState(false);
  const begin = useCallback(() => setBegun(true), []);
  useEffect(() => {
    const id = window.setTimeout(begin, FIGURE_WAIT_MS);
    return () => window.clearTimeout(id);
  }, [begin]);
  const [talk, setTalk] = useState({ text: "", at: Infinity });
  // A new text starts before paint; until then nothing of it shows (at +Infinity).
  useLayoutEffect(() => {
    if (begun && talk.text !== lineText)
      setTalk({ text: lineText, at: performance.now() });
  }, [begun, talk.text, lineText]);
  const talkAt = talk.text === lineText ? talk.at : Infinity;
  const typing = shown && !props.reducedMotion;
  const talkLen = talkLength(lineText);
  const skipTalk = useCallback(
    () => setTalk({ text: lineText, at: -Infinity }),
    [lineText],
  );
  // A new run for every opening: a reopened guide stages its first step again.
  const [run] = useState(() => ++guideRuns);
  const link = useMemo<GuideLink>(
    () => ({
      talk: typing ? { len: talkLen, at: talkAt } : null,
      nod: state.index,
      step,
      run,
      lineKey: stepLine,
    }),
    [typing, talkLen, talkAt, state.index, step, run, stepLine],
  );

  const rhythm = useRhythm(settings.rhythm);
  const offsets = settings.advanced_mode_enabled ? settings.offsets_ms : [];
  const preview = (
    <PreviewStage
      look={look}
      offsetsMs={offsets}
      showMs={settings.show_ms}
      layout={settings.offset_layout ?? 0}
      tags={settings.offset_tags ?? 0}
      rhythm={rhythm[CFG.aids] ? rhythm : null}
      scalePct={settings.overlay_scale}
      rate={props.liveRate}
      caption={t("preview_caption")}
      rateLabel={t("frame_rate_value", String(settings.overlay_fps))}
    />
  );

  const figure =
    figureWanted && GuideFigure ? (
      <GuideFigure
        // Without her code: the bubble alone, as without her files.
        onFail={() => {
          setRoom(false);
          begin();
        }}
        link={link}
        locale={locale}
        label={t("wizard_guide_name")}
        reducedMotion={props.reducedMotion}
        voice={sanitizeMascotPrefs(settings.mascot).voice}
        onRoom={setRoom}
        onReady={begin}
      />
    ) : null;

  const title: Record<typeof step, string> = {
    welcome: t("wizard_welcome_title"),
    whatsnew: t("wizard_new_title"),
    battle: t("wizard_battle_title"),
    sync: t("wizard_sync_title"),
    surface: t("wizard_surface_title"),
    look: t("wizard_look_title"),
    offsets: t("wizard_offsets_title"),
    rhythm: t("rhythm_title"),
    done: t("wizard_done_title"),
  };

  const last = state.index === steps.length - 1;
  return (
    <Guide
      id="wizard"
      page={step}
      step={{
        index: state.index,
        count: steps.length,
        label: t("wizard_step_of", state.index + 1, steps.length),
      }}
      title={title[step]}
      line={lineText}
      typed={typing ? { at: talkAt, onSkip: skipTalk } : null}
      speaker={t("wizard_guide_name")}
      figure={figure}
      figureShown={shown}
      lang={locale}
      back={
        state.index > 0
          ? { label: t("wizard_back"), onClick: () => move("back") }
          : null
      }
      next={{
        label: t(last ? "wizard_finish" : "wizard_next"),
        onClick: () => move("next"),
      }}
      // the last page: Start is the main action, Done only closes
      main={
        step === "done" && !props.overlayActive
          ? {
              label: t("start_floating_timer"),
              icon: <IconPlay className="guide-ico" />,
              disabled: !props.startEnabled,
              onClick: () => finish(true),
            }
          : null
      }
      modal
      skip={
        last ? null : { label: t("wizard_skip"), onClick: () => finish(false) }
      }
      onClose={() => finish(false)}
    >
      {step === "welcome" && (
        <Welcome theme={settings.theme} locale={locale} t={t} />
      )}
      {step === "whatsnew" && (
        <WhatsNew
          items={whatsNewItems(host)}
          fps={settings.overlay_fps}
          t={t}
          lang={locale}
        />
      )}
      {step === "battle" && (
        <div className="card wiz-card">
          <BattleTimePicker battleTime={settings.battle_time} t={t} />
          <p className="hint wiz-tz">
            {t("current_timezone")}: {props.boundaries?.tzLabel ?? "-"}
          </p>
        </div>
      )}
      {step === "sync" && (
        <SyncPage
          sync={props.sync}
          boundaries={props.boundaries}
          rate={props.liveRate}
          t={t}
          lang={locale}
        />
      )}
      {step === "surface" && (
        <>
          {preview}
          <div className="card wiz-card stack">
            <SizeSlider scale={settings.overlay_scale} t={t} />
            <FrameRateRow
              fps={settings.overlay_fps}
              t={t}
              hint={<Phrased text={t("wizard_fps_hint")} lang={locale} />}
            />
            <ShowMsRow on={settings.show_ms} t={t} />
          </div>
        </>
      )}
      {step === "look" && (
        <>
          {preview}
          <div className="card wiz-card">
            <LookEditor look={look} t={t} onChange={onLook} />
          </div>
        </>
      )}
      {step === "offsets" && (
        <>
          {preview}
          <div className="card wiz-card">
            <AdvancedOffsets
              settings={settings}
              boundaries={props.boundaries}
              rate={props.liveRate}
              t={t}
            />
          </div>
        </>
      )}
      {step === "rhythm" && (
        <>
          {preview}
          <RhythmPage packed={rhythm} t={t} lang={locale} />
        </>
      )}
      {step === "done" && (
        <DonePage
          settings={settings}
          look={lookSummary(look, t)}
          rhythm={rhythmSummary(rhythm, t)}
          waiting={!props.startEnabled && !props.overlayActive}
          t={t}
          lang={locale}
        />
      )}
    </Guide>
  );
}

/* ------------------------------------------------------------ pages */

function Welcome(props: { theme: ThemeKey; locale: Locale; t: Translate }) {
  const { t, locale } = props;
  return (
    <>
      <div className="card wiz-card">
        <div className="row-label">{t("language_menu_title")}</div>
        <Radios
          className="wiz-langs"
          label={t("language_menu_title")}
          value={locale}
          values={SUPPORTED_LOCALES}
          onChange={(loc) => {
            void api().then((b) => b.set_locale(loc));
          }}
        >
          {SUPPORTED_LOCALES.map((loc) => (
            <Choice key={loc} value={loc} lang={loc} className="wiz-lang">
              {LOCALE_DISPLAY_NAMES[loc]}
            </Choice>
          ))}
        </Radios>
        <div className="row-label wiz-gap">{t("theme_tooltip")}</div>
        <ThemeSwitch theme={props.theme} t={t} labelled />
      </div>
    </>
  );
}

function WhatsNew(props: {
  items: readonly WhatsNewItem[];
  fps: number;
  t: Translate;
  lang: string;
}) {
  const { t, lang } = props;
  return (
    <ul className="wiz-news">
      {props.items.map((item) => (
        <li key={item} className="card wiz-new">
          <div className="row-label">{t(`wizard_new_${item}_title`)}</div>
          <p className="hint">
            <Phrased text={t(`wizard_new_${item}_body`)} lang={lang} />
          </p>
          {item === "fps" && (
            <div className="wiz-inline">
              <FrameRateRow
                fps={props.fps}
                t={t}
                hint={<Phrased text={t("wizard_fps_hint")} lang={lang} />}
              />
            </div>
          )}
        </li>
      ))}
    </ul>
  );
}

function SyncPage(props: {
  sync: SyncStatus | null;
  boundaries: Boundaries | null;
  rate: number | null;
  t: Translate;
  lang: string;
}) {
  const { sync, boundaries, t, lang } = props;
  const chip = syncChip(t, sync);
  return (
    <>
      <div className="card wiz-card wiz-sync">
        <SyncChip text={chip.text} state={chip.state} />
        <p className="wiz-sync-body">{syncBody(t, sync)}</p>
        {chip.state !== "locked" && (
          <p className="hint">
            <Phrased text={t("wizard_sync_wait")} lang={lang} />
          </p>
        )}
      </div>
      <section className="tiles">
        <div className="tile card">
          <div className="label">{t("synced_local_time")}</div>
          {boundaries ? (
            <SyncedClockValue
              offsetMinutes={boundaries.tzOffsetMinutes}
              rate={props.rate}
            />
          ) : (
            <div className="v v-wait">{t("preparing_synced_time")}</div>
          )}
        </div>
        <div className="tile card">
          <div className="label">{t("current_timezone")}</div>
          <div className="v">{boundaries?.tzLabel ?? "-"}</div>
        </div>
      </section>
      <p className="hint wiz-note">
        <Phrased text={t("wizard_sync_zone_hint")} lang={lang} />
      </p>
    </>
  );
}

function RhythmPage(props: { packed: Int32Array; t: Translate; lang: string }) {
  const { packed, t, lang } = props;
  const aids = packed[CFG.aids];
  const toggle = (bit: number, on: boolean) => {
    saveRhythm(rhythmWith(packed, { aids: on ? aids | bit : aids & ~bit }));
  };
  const row = (a: (typeof AIDS)[number]) => {
    const on = (aids & a.bit) !== 0;
    return (
      <SwitchRow
        key={a.key}
        icon={<a.Icon />}
        label={t(`cue_${a.key}`)}
        hint={t(`cue_${a.key}_desc`)}
        checked={on}
        onChange={(next) => toggle(a.bit, next)}
      />
    );
  };
  const accent = AIDS.find((a) => a.bit === AID.ACCENT)!;
  return (
    <>
      <div className="card wiz-card">
        <TargetWindow
          startCs={packed[CFG.window_start_cs]}
          endCs={packed[CFG.window_end_cs]}
          t={t}
          onChange={(a, b) =>
            saveRhythm(
              rhythmWith(packed, { window_start_cs: a, window_end_cs: b }),
            )
          }
        />
      </div>
      <div className="card wiz-card cues">{row(accent)}</div>
      <div className="card wiz-card">
        <div className="row-label wiz-sub">{t("wizard_rhythm_others")}</div>
        <div className="cues">
          {AIDS.filter((a) => a.bit !== AID.ACCENT).map(row)}
        </div>
      </div>
      <p className="hint wiz-note">
        <Phrased text={t("wizard_rhythm_more")} lang={lang} />
      </p>
    </>
  );
}

function DonePage(props: {
  settings: SettingsSnapshot;
  look: string;
  rhythm: string;
  /** Start is still waiting for the clock. */
  waiting: boolean;
  t: Translate;
  lang: string;
}) {
  const { settings: s, t, lang } = props;
  const rows: [string, string][] = [
    [t("battle_start"), s.battle_time],
    [t("timer_size"), `${s.overlay_scale}%`],
    [t("frame_rate_label"), t("frame_rate_value", String(s.overlay_fps))],
    [t("look_label"), props.look],
    [t("rhythm_title"), props.rhythm],
  ];
  return (
    <>
      <dl className="card wiz-card wiz-summary">
        {rows.map(([k, v]) => (
          <div key={k} className="wiz-sum-row">
            <dt className="row-label">{k}</dt>
            <dd>{v}</dd>
          </div>
        ))}
      </dl>
      {props.waiting && (
        <p className="hint wiz-note">
          <Phrased text={t("wizard_done_wait")} lang={lang} />
        </p>
      )}
    </>
  );
}
