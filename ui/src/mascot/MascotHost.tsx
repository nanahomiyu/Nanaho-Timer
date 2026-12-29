/**
 * The setup screen loads this corner figure lazily when the build
 * includes the mascot assets (see mascotModel.ts).
 *
 * The host manages presence and feature introductions. Unmounting
 * MascotStage stops playback and the timer and releases the WebGL context.
 *
 * She greets once per session. Greetings and idle lines require a visible,
 * focused setup window even when an overlay or PiP is active. At battle
 * start, `callAllowed` also suppresses the call if her voice is off or a
 * live surface already shows the battle timer.
 *
 * Hidden from the header button: `leaving` keeps her drawn through her exit
 * transition (EXIT_MS), then `onGone` lets the setup window unmount the
 * host; she was not drawn (absent, loading) or motion is reduced: at once.
 */
import { useEffect, useRef, useState } from "react";
import { api } from "../lib/bridge";
import type { Translate } from "../lib/i18n";
import {
  mascotPresence,
  SETUP_FITS_QUERY,
  type MascotPrefs,
  type MascotTopic,
} from "./mascotModel";
import {
  MASCOT_BASE,
  useFits,
  useWindowFocused,
  useWindowVisible,
} from "./mascotRuntime";
import { forgetAssets } from "./assets";
import { useOpenSurfaces } from "../components/layers";
import { useBuried } from "./buried";
import { useManifest } from "./useManifest";
import { MascotStage, type Intro, type Say } from "./MascotStage";
import { onAnchor, utcNowMs } from "../lib/clock";
import { callAllowed, callFor, localDayNumber } from "./voiceRules";
import { armCallAt, type CallClock } from "./callTimer";
import { mascotSession } from "./session";
import "./mascot.css";

/** At most one intro this often, so a busy minute of setup is not a chatter. */
const INTRO_COOLDOWN_MS = 3_000;
/** Her exit after the header button hides her (mascot.css: .mascot[data-leaving]). */
const EXIT_MS = 320;
/** A start call fires only this close to the battle's start (a late wake is no start). */
const CALL_LATE_MS = 2_000;
/** The synced clock the start call waits on (re-aimed on every re-anchor). */
const callClock: CallClock = {
  now: () => utcNowMs() ?? Date.now(),
  onRealign: onAnchor,
  setTimer: (fn, ms) => window.setTimeout(fn, ms),
  clearTimer: (id) => window.clearTimeout(id),
};

export default function MascotHost(props: {
  prefs: MascotPrefs;
  pendingIntro?: MascotTopic | undefined;
  onIntroduced?: (topic: MascotTopic) => void;
  /** Hidden from the header button: play her exit, then call onGone. */
  leaving: boolean;
  onGone: () => void;
  overlayActive: boolean;
  /** The real battle's start (UTC ms), or null before the boundaries arrive. */
  battleStartUtcMs: number | null;
  locale: string;
  t: Translate;
  reducedMotion: boolean;
  /** True while a standalone Battle Practice round is playing: silences any
   * current line and disarms her own lines and start alarm. */
  silenced?: boolean;
}) {
  const {
    prefs,
    leaving,
    onGone,
    overlayActive,
    locale,
    t,
    reducedMotion,
    silenced = false,
  } = props;
  const [say, setSay] = useState<Say | null>(null);
  const win = useWindowVisible();
  const focused = useWindowFocused();
  const fits = useFits(SETUP_FITS_QUERY);
  const manifest = useManifest((prefs.shown || leaving) && fits, win.visible);
  const [intro, setIntro] = useState<Intro | null>(null);
  const [speaking, setSpeaking] = useState(false);
  const [running, setRunning] = useState(false);
  const lastIntro = useRef(-Infinity);

  const presence = mascotPresence({
    available: manifest !== null,
    shown: prefs.shown || leaving,
    fits,
    visible: win.visible,
  });

  // Hidden for good: nothing of her stays in memory.
  const leavingRef = useRef(leaving);
  leavingRef.current = leaving;
  useEffect(
    () => () => {
      if (leavingRef.current) forgetAssets();
    },
    [],
  );

  // Her exit: drawn through the transition, else gone at once.
  const drawn = presence !== "absent" && !!manifest;
  useEffect(() => {
    if (!leaving) return;
    if (!drawn || reducedMotion) {
      onGone();
      return;
    }
    const id = window.setTimeout(onGone, EXIT_MS);
    return () => window.clearTimeout(id);
    // Decided once when the exit starts; a re-show cancels it (leaving false).
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [leaving]);

  // A dismissed or finished intro, or a said call, never outlives her: a
  // remounted stage must not replay it.
  useEffect(() => {
    if (presence !== "absent") return;
    setRunning(false);
    setIntro(null);
    setSay(null);
  }, [presence]);

  // A deliberate edit can reach a visible window before its focus event.
  // Unprompted lines and battle calls still require focus.
  const { pendingIntro } = props;
  // Any menu, list, sheet, dialog or active Practice round: her line ends,
  // her idle goes on silently behind it and her start alarm disarms.
  const surfaces = useOpenSurfaces();
  const covered = surfaces > 0 || silenced;
  const buried = useBuried(surfaces, drawn);
  useEffect(() => {
    if (
      !pendingIntro ||
      covered ||
      !running ||
      presence !== "live" ||
      leaving ||
      speaking
    )
      return;
    const delay = Math.ceil(
      lastIntro.current + INTRO_COOLDOWN_MS - performance.now(),
    );
    const timer = window.setTimeout(
      () => {
        setIntro({
          topic: pendingIntro,
          text: t(`mascot_intro_${pendingIntro}`),
          seq: performance.now(),
        });
      },
      Math.max(0, delay),
    );
    return () => window.clearTimeout(timer);
  }, [pendingIntro, covered, running, presence, leaving, speaking, t]);

  // The battle's start while she is live on the setup screen: the start call.
  const battleAt = props.battleStartUtcMs;
  const voiceOn = prefs.voice;
  // Read when the call fires: a setup window beside the game (unfocused)
  // leaves the start to the game.
  const focusedRef = useRef(focused);
  useEffect(() => {
    focusedRef.current = focused;
  }, [focused]);
  useEffect(() => {
    if (
      presence !== "live" ||
      covered ||
      !manifest ||
      leaving ||
      battleAt === null
    )
      return;
    return armCallAt(battleAt, CALL_LATE_MS, callClock, () => {
      const ok = callAllowed({
        foreground: focusedRef.current,
        voice: voiceOn,
        silenced: false,
        realSurface: overlayActive,
        realPhase: "BATTLE",
      });
      const clip = ok
        ? callFor(manifest.clips, "start", localDayNumber(new Date()))
        : null;
      if (clip) setSay({ id: clip, seq: performance.now() });
    });
  }, [presence, covered, manifest, leaving, battleAt, voiceOn, overlayActive]);

  if (presence === "absent" || !manifest) return null;
  return (
    <MascotStage
      manifest={manifest}
      base={MASCOT_BASE}
      paused={presence === "paused" || buried}
      covered={covered}
      buried={buried}
      leaving={leaving}
      voice={prefs.voice}
      onVoice={(v) => void api().then((b) => b.set_mascot({ voice: v }))}
      locale={locale}
      label={t("mascot_aria")}
      closeLabel={t("mascot_bubble_close")}
      voiceLabel={t("mascot_voice_label")}
      reducedMotion={reducedMotion}
      onFigure={() => setRunning(true)}
      intro={intro}
      onIntroShown={(topic) => {
        lastIntro.current = performance.now();
        props.onIntroduced?.(topic);
      }}
      introText={intro ? t(`mascot_intro_${intro.topic}`) : undefined}
      idleLines={focused}
      say={say}
      greet={!mascotSession.greeted}
      onGreeted={() => (mascotSession.greeted = true)}
      onSpeaking={setSpeaking}
    />
  );
}
