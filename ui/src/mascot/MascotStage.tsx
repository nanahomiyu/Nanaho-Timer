/**
 * Nanaho live (live/livePainter.ts: the clean-room Spine player, one WebGL
 * canvas): one timer (or the display's frames while something moves) that
 * draws only when the picture changes. Mounted only while she is present
 * (MascotHost); unmounting stops the timer and the audio and releases the
 * GL context. Without WebGL there is no figure, and her lines, bubble and
 * voice still run (nothing takes a click where she would stand).
 *
 * `covered` (a menu, list, sheet or dialog over the page): her line ends as if closed, and her idle
 * goes on, eyes ahead; nothing makes her speak and no press is hers.
 *
 * `paused` (nothing of her can be seen: the window hidden or minimised, a sheet
 * over the whole of her): timer stopped, audio paused; resuming shifts her clocks by the
 * pause, so she carries on with no fade and no re-intro. `buried` (a sheet over the
 * whole of her) also ends what still plays: she waits on her idle, and nothing of
 * the old line shows when she can be seen again. She fades in (alpha
 * only, where she stands) only when she arrives: mounted from absent.
 *
 * Each line has a motion, face, blush and mouth rule (staging.ts).
 * The motion plays its intro once and loops while the line remains
 * active. Its end clip and the return to a calm expression begin
 * together. A recording ends with its audio even if the bubble lingers.
 * A text line ends when the bubble closes or the wizard step changes.
 *
 * The painter's `open` flag blocks taps during intros and end clips.
 * No other cooldown applies. While audio loads, she finishes any end
 * clip and waits in idle. Motion, expression, bubble and audio start
 * together on playback. After 1.5 s the motion and text can start alone.
 * Text-only lines (setup intros, wizard steps) cut straight to their own single
 * face and motion in the same frame their text appears, with no waiting intro
 * or old face under the new text. With no body to wait for (reduced motion, no
 * figure) every line starts at once.
 *
 * Each subtitle page types out in the bubble. Her mouth follows the
 * recording or, for silent lines, the typing. A line marked "shut"
 * keeps it closed throughout. A press anywhere reveals the remaining
 * text without consuming the press.
 * Reduced motion: one still frame, no blinks, no motion, no lip movement, the
 * text shown at once; her voice and subtitles still play.
 *
 * At every width the drawn silhouette SVG (cached idle + cached ~100 ms pieces
 * written directly to `<path>` in the draw frame) owns pointer, click, hover
 * and focus interception inside her drawn outline (and stays paired with the
 * canvas when paused); controls outside her outline stay directly reachable,
 * and vertical touch drags scroll the page. Only a completed, free tap speaks.
 *
 * Room at the end of the scroll: she overlaps the column's edge (no layout
 * inset), so the page keeps enough room below its last control that at the
 * bottom of the scroll no control sits under her silhouette
 * (`--mascot-room`, from the same hit mask, re-measured by a
 * ResizeObserver only when a size changes).
 *
 * A line with a `cue` plays it on a separate channel as the line starts,
 * so the cue's duration never shortens the bubble's lifetime. Her mouth
 * follows the cue and rests while the remaining text types out. If
 * audio is off or unavailable, the mouth follows the typing instead.
 * The hourly greeting (once per session) and battle call play as full
 * recordings, like tap responses.
 *
 * Guide mode (`guide`, the setup wizard's figure, ui/src/guide/): the same
 * figure and loop, placed by its container instead of the corner. It draws
 * no bubble and plays no recorded line of its own (a tap on her does nothing
 * there): each step stages its own line (`guide.lineKey`), plays the line's
 * cue when it has one, and her mouth follows the guide's bubble typing it
 * (`guide.talk`). No end-of-scroll room, no scrollbar offset: those belong
 * to the corner.
 */
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import {
  Blinker,
  ClipPlayer,
  clipFile,
  cueClipFor,
  greetingFor,
  idleLineAt,
  maskLeft,
  maskPath,
  mouthAt,
  pageAt,
  revealCount,
  talkEndMs,
  talkLength,
  textMouth,
  unlockVoices,
  type BlinkPhase,
  type ClipMeta,
  type FaceName,
  type MouthKey,
} from "@nanaho/shared/mascot";
import {
  chooseLine,
  introMs,
  type TapRegion,
  type MascotManifest,
  type MascotTopic,
} from "./mascotModel";
import { watchFigureTaps } from "./figureTaps";
import { mascotSession } from "./session";
import { dockClearance, mascotRoom } from "./room";
import { loadPainter, loadStagingTable, warmAssets } from "./assets";
import { useBubbleLines } from "./bubbleLines";
import type { Painter, PainterHit } from "./painter";
import { Typed } from "../components/Typed";
import {
  UNSTAGED,
  recordFace,
  type StageRecord,
  type Staging,
} from "./staging";

/** The setup wizard's hold on her (see the header comment). */
export interface GuideLink {
  /** The line the guide's bubble types: its visible character count and when it began (performance.now(); -Infinity once skipped). */
  talk: { len: number; at: number } | null;
  /** Changes for every step: she stages the step's line. */
  nod: number;
  /** The step's id (wizardModel WizardStep). */
  step: string;
  /** This guide's run (a new one for every opening): a reopened guide stages its first step again. */
  run: number;
  /** The i18n key of the step's line (its staging record). */
  lineKey: string;
}

export interface Intro {
  topic: MascotTopic;
  text: string;
  /** Changes for every new intro. */
  seq: number;
}

/** A recorded line the host asks for at a real moment (a battle call). */
export interface Say {
  id: string;
  /** Changes for every request. */
  seq: number;
}

/** While her mouth moves, wake at least this often (the track has 30 steps a second). */
const TALK_WAKE_MS = 1000 / 30;
/** A wait this short rides the display's frames (requestAnimationFrame); longer waits (e.g. 30 fps idle) use a timer. */
const RAF_MS = 18;
/** The bubble stays this long after her line ends. */
const LINGER_MS = 1500;
/** A recording that stalls holds its line this much longer at most. */
const STALL_MS = 10_000;
/** She stops following a pointer that has not moved for this long. */
const GAZE_IDLE_MS = 3000;

interface Speech {
  kind: "voice" | "intro";
  /** How the line is staged (staging.json). */
  record: StageRecord;
  text: string;
  /** Voice: the clip (null: the intro). */
  clip: ClipMeta | null;
  pages: string[];
  /** Her body was ready for it (a voiced line then begins with its sound). */
  begun?: boolean;
  /** Its motion has been staged on the painter. */
  staged?: boolean;
  /** Its voice failed before its body was ready. */
  audioFailed?: boolean;
  /** performance.now() it began (NaN: it waits for her body, or for its sound). */
  startedAt: number;
  /** Voice: the clip's url (her voice can be turned on mid-line). */
  url?: string;
  /** ms the bubble stays from startedAt. */
  lasts: number;
  /** ms from startedAt that her recording ends on the clip's clock (Infinity: no recording). */
  sounds: number;
  /** Her recording is over: her motion is released, only the bubble lingers. */
  over?: boolean;
  /** The page whose typing a press finished (-1: none). */
  skipped: number;
  /** The page shown: its text, visible character count and start (s into the line). */
  pageText: string;
  pageLen: number;
  pageFrom: number;
  /** Its cue played (her mouth then stays shut once the cue ends). */
  voiced?: boolean;
}

/** A short cue voicing a line's opening (its own audio element, never the line's). */
interface Cue {
  player: ClipPlayer;
  /** performance.now() its sound started (NaN until play() resolves). */
  at: number;
  /** Its mouth track. */
  track: string;
  /** Whose: the corner speech it voices, or the wizard step. */
  owner: Speech | string;
}

/** Interactions that keep her idle line away. */
const INTERACTIONS = [
  "pointerdown",
  "pointermove",
  "keydown",
  "wheel",
  "touchstart",
] as const;

/** The scroll container that actually scrolls (desktop: .setup-scroll; browser app: the document). */
function scroller(sc: HTMLElement): HTMLElement {
  return sc.scrollHeight > sc.clientHeight + 1
    ? sc
    : ((document.scrollingElement as HTMLElement | null) ?? sc);
}

export function MascotStage(props: {
  manifest: MascotManifest;
  base: string;
  paused: boolean;
  /** Behind a menu, sheet or dialog: her line is over, her idle goes on. */
  covered?: boolean;
  /** It hides the whole of her (she is paused too): her motion is over as well. */
  buried?: boolean;
  /** Hidden from the header button: her exit transition is playing. */
  leaving: boolean;
  voice: boolean;
  onVoice: (on: boolean) => void;
  locale: string;
  label: string;
  closeLabel: string;
  voiceLabel: string;
  reducedMotion: boolean;
  intro: Intro | null;
  onIntroShown?: (topic: MascotTopic) => void;
  /** The intro's text in the current language (follows a switch mid-line). */
  introText?: string | undefined;
  /** She may say a line on her own (her idle line after a quiet half
   * minute; her arrival greeting). The setup host keeps it on
   * while the app is on screen, overlay / PiP up or not;
   * `covered` holds them. */
  idleLines?: boolean;
  /** A recorded line at a real moment the host saw (a battle call). */
  say?: Say | null;
  /** Her first appearance this session: she greets by the hour (onGreeted marks it done). */
  greet?: boolean;
  onGreeted?: () => void;
  onSpeaking: (speaking: boolean) => void;
  guide?: GuideLink;
  /** Whether her figure could be drawn (false: no WebGL or its files failed); her lines run either way. */
  onFigure?: (ok: boolean) => void;
}) {
  const { manifest, base, paused, reducedMotion } = props;
  // Fixed for the stage's life: a corner figure never becomes a guide.
  const [guided] = useState(() => !!props.guide);
  const fr = manifest.box;
  // Her box (sized by mascot.css, so measured before anything is fetched);
  // the painter sizes its canvas from it and follows it (`resize`).
  const [box, setBox] = useState<{ w: number; h: number; dpr: number } | null>(
    null,
  );

  const canvasRef = useRef<HTMLCanvasElement>(null);
  const rootRef = useRef<HTMLDivElement>(null);
  const hitSvgRef = useRef<SVGSVGElement>(null);
  const hitPathRef = useRef<SVGPathElement>(null);
  /** Her picture is on screen (her hit area exists only then). */
  const [ready, setReady] = useState(false);
  /** Playback can start once the line records and painter have loaded or failed. */
  const [running, setRunning] = useState(false);
  /** Loads of her painter after one that failed. */
  const [tries, setTries] = useState(0);
  const [bubble, setBubble] = useState<string | null>(null);
  /** Characters of the bubble's text shown so far (it types out). */
  const [typed, setTyped] = useState(0);
  const slipRef = useRef<HTMLDivElement>(null);
  // Set once per line or page: the typing reveal keeps the whole text laid
  // out, so it never changes the slip's size.
  const lines = useBubbleLines(slipRef, bubble, props.locale);

  // Everything the draw loop reads lives in one mutable record: React state
  // only carries what the DOM shows (the bubble text).
  const st = useRef({
    painter: null as Painter | null,
    blinks: new Blinker(performance.now(), Math.random, 1000),
    speech: null as Speech | null,
    /** Her line's voice (null: subtitles alone). */
    voice: null as ClipPlayer | null,
    cue: null as Cue | null,
    /** The wizard step whose cue played (her mouth stays shut on the rest of its line). */
    stepVoiced: null as string | null,
    timer: 0,
    raf: 0,
    page: -1,
    typed: -1,
    /** performance.now() when she paused (NaN: not paused). */
    pausedAt: NaN,
    /** Line records, or null until loaded or if unavailable. */
    staging: null as Staging | null,
    /** The face her spoken line shows now. */
    lineFace: null as { face: FaceName; cheek: boolean } | null,
    /** The wizard step's line (it shows the whole step): its face. */
    stepFace: null as { face: FaceName; cheek: boolean } | null,
    /** The pointer, for her gaze (client px, when, a counter). */
    pointer: null as { x: number; y: number; at: number; seq: number } | null,
    pointerSeen: -1,
    /** The expression that shows. */
    shown: { face: "calm" as FaceName, cheek: false },
    /** What starts when the motion staged last does (a line, a cue). */
    begin: null as (() => void) | null,
    /** Monotonic timestamps for the idle line delay. */
    lastLineEnd: performance.now(),
    lastInteraction: performance.now(),
    /** Last live outline written straight to the SVG path (never triggers React state). */
    hit: null as PainterHit | null,
    hitViewBox: "",
  });
  const propsRef = useRef(props);
  propsRef.current = props;

  /** Writes the live outline directly to the SVG element in the same frame the canvas draws. */
  function writeLiveHit(hit: PainterHit | null): void {
    const s = st.current;
    s.hit = hit;
    const svg = hitSvgRef.current;
    const path = hitPathRef.current;
    if (!svg || !path) return;
    if (!hit || !hit.path) {
      s.hitViewBox = "";
      svg.removeAttribute("viewBox");
      path.removeAttribute("d");
      return;
    }
    const vb = `0 0 ${hit.mask.w} ${hit.mask.h}`;
    if (vb !== s.hitViewBox) {
      s.hitViewBox = vb;
      svg.setAttribute("viewBox", vb);
    }
    if (hit.overhang) {
      svg.style.left = `${-hit.overhang.x * 100}%`;
      svg.style.width = `${(1 + 2 * hit.overhang.x) * 100}%`;
      svg.style.top = `${-hit.overhang.top * 100}%`;
      svg.style.height = `${(1 + hit.overhang.top) * 100}%`;
    }
    path.setAttribute("d", hit.path);
  }

  const measureBox = () => {
    const h = rootRef.current?.getBoundingClientRect().height || fr.css.h;
    return {
      w: (h * fr.css.w) / fr.css.h,
      h,
      dpr: window.devicePixelRatio || 1,
    };
  };
  const refit = () => {
    const p = st.current.painter;
    if (!p) return;
    p.resize(measureBox());
    schedule();
  };
  useLayoutEffect(() => {
    setBox(measureBox());
    // The first measure starts her painter; `resize` follows later changes.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);
  // Her box grows and shrinks with the window (mascot.css): a new backing
  // store at the new size (the same GL context) and the gaze reach with it.
  useEffect(() => {
    const root = rootRef.current;
    if (!running || !root || typeof ResizeObserver !== "function") return;
    const ro = new ResizeObserver(refit);
    ro.observe(root);
    return () => ro.disconnect();
    // refit reads everything through refs.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [running]);

  // Load her painter (the live figure); release everything on unmount. A
  // painter that cannot start (no WebGL, a file missing) leaves her lines,
  // bubble and voice running with no figure.
  useEffect(() => {
    if (!box) return;
    const s = st.current;
    const canvas = canvasRef.current;
    if (!canvas) return;
    let live = true;
    const abort = new AbortController();
    warmAssets(base);
    void loadStagingTable(base)
      .then((staging) => {
        s.staging = staging;
        return loadPainter().then((create) =>
          create({
            canvas,
            manifest,
            base,
            box: measureBox(),
            signal: abort.signal,
            onScale: refit,
            onHit: (hit) => {
              if (!live) return;
              writeLiveHit(hit);
            },
            onShown: (shown) => {
              if (!live) return;
              setReady(shown);
              if (shown) schedule();
            },
          }),
        );
      })
      .then(
        (p) => {
          if (!live) return p.dispose();
          s.painter = p;
          // Loaded at a later try: the loop runs already.
          if (tries) schedule();
          setReady(true);
          setRunning(true);
          propsRef.current.onFigure?.(true);
        },
        () => {
          if (!live) return;
          setRunning(true);
          propsRef.current.onFigure?.(false);
        },
      );
    return () => {
      live = false;
      abort.abort();
      s.painter?.dispose();
      s.painter = null;
      s.hit = null;
      s.hitViewBox = "";
      if (canvas) canvas.width = canvas.height = 0; // drop the backing store now, not at GC
    };
    // The manifest is fixed while mounted; `box` is set once (resizes go to `resize`).
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [box, tries]);
  // Her line does not end with a failed painter, only with her stage.
  useEffect(
    () => () => {
      stopTimers();
      stopAudio();
      stopCue();
      st.current.speech = null;
      propsRef.current.onSpeaking(false);
    },
    [],
  );

  function stopTimers(): void {
    const s = st.current;
    window.clearTimeout(s.timer);
    cancelAnimationFrame(s.raf);
  }

  function stopAudio(): void {
    st.current.voice?.stop();
    st.current.voice = null;
  }

  function stopCue(): void {
    st.current.cue?.player.stop();
    st.current.cue = null;
  }

  /**
   * The cue that voices a line's opening (`utter`, the record's cue), when her
   * voice is on; it marks the line voiced only once its sound has started.
   */
  function startCue(utter: string | undefined, owner: Speech | string): void {
    const p = propsRef.current;
    const id = cueClipFor(manifest.clips, utter);
    stopCue();
    if (!id || !p.voice || p.paused) return;
    const clip = manifest.clips[id];
    const player = new ClipPlayer(base + clipFile(clip), {
      onPlaying() {
        // Resumed: its clock was shifted by the pause.
        if (!Number.isNaN(c.at)) return;
        c.at = performance.now() - player.time * 1000;
        if (typeof owner === "string") {
          st.current.stepVoiced = owner;
          mascotSession.voicedRun = propsRef.current.guide?.run ?? null;
        } else owner.voiced = true;
        schedule();
      },
      onEnded() {
        st.current.cue = null;
        schedule();
      },
      // The line stays unvoiced (codec or autoplay policy).
      onFailed() {
        st.current.cue = null;
      },
    });
    const c: Cue = { player, at: NaN, track: clip.track, owner };
    st.current.cue = c;
    player.play();
  }

  /** Her mouth on a voiced line: the cue's track while it plays, else at rest. */
  function cueMouthNow(owner: Speech | string, now: number): MouthKey {
    const c = st.current.cue;
    if (!c || c.owner !== owner || Number.isNaN(c.at)) return 0;
    return mouthAt(c.track, (now - c.at) / 1000);
  }

  /** Seconds into the current speech (the audio clock while her voice plays). */
  function speechT(now: number): number {
    const s = st.current;
    if (!s.speech) return 0;
    if (s.voice?.playing && s.voice.time > 0) return s.voice.time;
    return (now - s.speech.startedAt) / 1000;
  }

  /** Draws the picture for `now` if it changed (and runs her line with or without a figure); returns ms to the next wake (or -1: none needed). */
  function frame(now: number): number {
    const s = st.current;
    const p = s.painter;
    const rm = propsRef.current.reducedMotion;
    if (!rm) p?.advance(now);
    if (s.begin && !bodyBusy()) begin();

    // Face: the line's record (one face for the whole line), blinks, the mouth.
    let face: FaceName = "calm";
    let cheek = false;
    let mouth: MouthKey = 0;
    let wait = Infinity;
    if (s.stepFace) ({ face, cheek } = s.stepFace);
    if (s.speech && !s.voice && now - s.speech.startedAt >= s.speech.sounds)
      relax(s.speech);
    if (
      s.speech &&
      now - s.speech.startedAt >= s.speech.lasts + (s.voice ? STALL_MS : 0)
    )
      endSpeech();
    const sp = s.speech;
    if (sp) {
      const begun = !Number.isNaN(sp.startedAt);
      const t = begun ? speechT(now) : 0;
      const page = sp.clip ? pageAt(sp.clip.turns ?? [], t) : 0;
      if (begun && page !== s.page) {
        s.page = page;
        sp.pageText = sp.pages[Math.min(page, sp.pages.length - 1)] ?? sp.text;
        sp.pageLen = talkLength(sp.pageText);
        sp.pageFrom = page > 0 && sp.clip?.turns ? sp.clip.turns[page - 1] : 0;
        s.typed = -1;
        showLine(sp.pageText);
      }
      if (begun && !sp.over) {
        const f = recordFace(sp.record) ?? s.lineFace ?? { face, cheek };
        ({ face, cheek } = f);
        s.lineFace = f;
      }
      // The page types out from its start; a press or reduced motion shows it whole.
      const ms = Math.floor((t - sp.pageFrom) * 1000);
      const whole = rm || sp.skipped === page;
      const n = whole ? sp.pageLen : revealCount(ms, sp.pageLen);
      if (begun && n !== s.typed) {
        s.typed = n;
        setTyped(n);
      }
      // Her mouth: with her voice while it plays; on a voiced line with its
      // cue (then shut); else with the typing (never "shut").
      if (begun && !rm && !sp.over && sp.record.mouth === "talk") {
        if (sp.clip && s.voice) mouth = mouthAt(sp.clip.track, t);
        else if (sp.voiced || s.cue?.owner === sp) mouth = cueMouthNow(sp, now);
        else if (!whole) mouth = textMouth(ms, sp.pageLen);
      }
    } else {
      // The wizard's line, typed by the guide's bubble.
      const guide = propsRef.current.guide;
      const g = guide?.talk;
      if (guide && !rm && lineRecord(guide.lineKey).mouth === "talk") {
        if (s.stepVoiced === guide.step || s.cue?.owner === guide.step) {
          mouth = cueMouthNow(guide.step, now);
          if (s.cue) wait = Math.min(wait, TALK_WAKE_MS);
        } else if (g) {
          const ms = Math.floor(now - g.at);
          mouth = textMouth(ms, g.len);
          if (ms < talkEndMs(g.len)) wait = Math.min(wait, TALK_WAKE_MS);
        }
      }
    }
    // Her expression and her body change together: while the intro of a line
    // that is over still plays, its expression stays.
    if (!rm && p?.held) ({ face, cheek } = s.shown);
    else if (face !== s.shown.face || cheek !== s.shown.cheek) {
      s.shown = { face, cheek };
      s.blinks.restart(now);
    }
    let phase: BlinkPhase = 0;
    if (!rm && p) {
      s.blinks.update(now);
      phase = s.blinks.phase(now);
      wait = Math.min(wait, phase === 0 ? s.blinks.due - now : 25);
      // Her gaze: the pointer's last move, in her box; let go once it rests.
      const pt = s.pointer;
      if (pt && now - pt.at > GAZE_IDLE_MS) {
        s.pointer = null;
        p.look(null);
      } else if (pt && pt.seq !== s.pointerSeen) {
        s.pointerSeen = pt.seq;
        // Her box (the live canvas may reach past it for her hands).
        const r = canvasRef.current?.parentElement?.getBoundingClientRect();
        if (r?.width)
          p.look({
            x: (pt.x - r.left) / r.width,
            y: (pt.y - r.top) / r.height,
          });
      }
    }

    const body = p ? p.draw(now, { face, cheek, blink: phase, mouth }, rm) : -1;
    if (body >= 0) wait = Math.min(wait, body);
    if (s.speech) wait = Math.min(wait, rm ? 100 : TALK_WAKE_MS);
    return wait === Infinity ? -1 : wait;
  }

  function schedule(): void {
    const s = st.current;
    stopTimers();
    if (propsRef.current.paused) return;
    const wait = frame(performance.now());
    if (wait < 0) return;
    if (wait <= RAF_MS) s.raf = requestAnimationFrame(schedule);
    else s.timer = window.setTimeout(schedule, wait);
  }

  /** Her words, into her bubble (the guide's figure never speaks a line of its own). */
  function showLine(text: string | null): void {
    setBubble(text);
  }

  /** Her motion ends and her face goes back to calm, once a line. */
  function relax(sp: Speech): void {
    if (sp.over) return;
    sp.over = true;
    st.current.lineFace = null;
    st.current.painter?.release(performance.now());
  }

  /** `next`: a new line follows at once. Its motion takes over from the one
   * on stage, never through the idle, and a blank face keeps this one. */
  function endSpeech(next = false): void {
    const s = st.current;
    const sp = s.speech;
    if (sp) {
      if (!next) relax(sp);
      s.lastLineEnd = performance.now();
    }
    s.speech = null;
    s.begin = null;
    s.page = -1;
    s.typed = -1;
    stopAudio();
    if (s.cue && typeof s.cue.owner !== "string") stopCue();
    showLine(null);
    propsRef.current.onSpeaking(false);
  }

  /** What was on stage still comes to its end (no body: never). */
  function bodyBusy(): boolean {
    return !propsRef.current.reducedMotion && !!st.current.painter?.waiting;
  }

  function begin(): void {
    const start = st.current.begin;
    st.current.begin = null;
    start?.();
  }

  /** Cuts straight to a text-only line's motion (or idle) in the same frame as its text. */
  function cutMotion(r: StageRecord, then: (() => void) | null = null): void {
    const s = st.current;
    if (!propsRef.current.reducedMotion) {
      if (s.painter?.cut) s.painter.cut(performance.now(), r.motion);
      else s.painter?.stage(performance.now(), r.motion);
    }
    s.begin = then;
    begin();
  }

  /** Stages a speech's motion once it truly begins (on audio play or text fallback). */
  function stageSpeech(sp: Speech): void {
    if (st.current.speech !== sp || sp.staged) return;
    sp.staged = true;
    if (!propsRef.current.reducedMotion)
      st.current.painter?.stage(performance.now(), sp.record.motion);
  }

  function lineRecord(key: string): StageRecord {
    return st.current.staging?.lines[key] ?? UNSTAGED;
  }

  /**
   * Her voice for a line, from `offset` seconds in (0, or mid-line when turned
   * on while she talks). Paused once the line has begun, it waits: her return plays it. A line that
   * waits for her body has it fetched now, inside the press that asked for it.
   */
  function startAudio(sp: Speech, offset: number): void {
    const s = st.current;
    if (!sp.url) return;
    const player = new ClipPlayer(
      sp.url,
      {
        // Its line's clock, motion, face and bubble start together with the sound.
        onPlaying() {
          if (st.current.speech !== sp) return;
          sp.startedAt = performance.now() - player.time * 1000;
          stageSpeech(sp);
          schedule();
        },
        onEnded() {
          if (st.current.speech !== sp) return;
          s.voice = null;
          // Only the last page stays a moment after her voice ends.
          sp.lasts = performance.now() - sp.startedAt + LINGER_MS;
          relax(sp);
          schedule();
        },
        // No playback (codec, policy, or 1.5 s fallback): motion and subtitles start together.
        onFailed() {
          if (st.current.speech !== sp) return;
          s.voice = null;
          sp.audioFailed = true;
          textAlone(sp);
          if (sp.begun) stageSpeech(sp);
          schedule();
        },
      },
      offset,
    );
    s.voice = player;
    if (!sp.begun) player.load();
    else if (!propsRef.current.paused) player.play();
  }

  /** Its line goes on with no sound: begun now, unless its sound had begun it. */
  function textAlone(sp: Speech): void {
    if (sp.begun && Number.isNaN(sp.startedAt))
      sp.startedAt = Number.isNaN(st.current.pausedAt)
        ? performance.now()
        : st.current.pausedAt;
  }

  /** A new line, over whatever she said. Nothing starts while paused. */
  function speak(sp: Speech, now = false): void {
    if (propsRef.current.paused) return;
    const s = st.current;
    endSpeech(true);
    s.speech = sp;
    propsRef.current.onSpeaking(true);
    const voiced = () => !!sp.url && propsRef.current.voice;
    const { cue } = sp.record;
    // Text-only lines cut straight to their own single face and motion in the same frame.
    if (!sp.clip) {
      sp.begun = true;
      sp.staged = true;
      textAlone(sp);
      cutMotion(sp.record, cue ? () => startCue(cue, sp) : null);
      schedule();
      return;
    }
    // Recorded lines: while a recording loads she stays in idle (finishing any prior
    // end clip first); motion, face, bubble and sound (or 1.5 s text fallback) start together.
    const launch = () => {
      sp.begun = true;
      if (!voiced() || sp.audioFailed) {
        textAlone(sp);
        stageSpeech(sp);
        return;
      }
      if (!s.voice) startAudio(sp, 0);
      else if (!propsRef.current.paused) s.voice.play();
    };
    const rm = propsRef.current.reducedMotion;
    const busy =
      !now && !rm && !!s.painter && (s.painter.moving || s.painter.waiting);
    if (busy) {
      s.painter!.release(performance.now());
      s.begin = launch;
      if (voiced()) startAudio(sp, 0);
      if (!bodyBusy()) begin();
    } else {
      if (now && !rm && s.painter?.moving && voiced())
        s.painter.release(performance.now());
      launch();
    }
    schedule();
  }

  /** One of her recorded lines by clip id, with her voice when it is on (`record`: staged as another line, her arrival for a greeting; `now`: its moment is now). */
  function sayClip(id: string, record?: StageRecord, now = false): void {
    const clip = manifest.clips[id];
    if (!clip?.pages) return;
    const pages = clip.pages[propsRef.current.locale] ?? clip.pages.en;
    speak(
      {
        kind: "voice",
        record: record ?? st.current.staging?.clips[id] ?? UNSTAGED,
        text: pages[0],
        clip,
        pages,
        startedAt: NaN,
        lasts: clip.duration * 1000 + LINGER_MS,
        sounds: clip.duration * 1000,
        url: base + clipFile(clip),
        skipped: -1,
        pageText: "",
        pageLen: 0,
        pageFrom: 0,
      },
      now,
    );
  }

  /** Drawn, awake, not covered and not on her way out: what comes at another
   * time is dropped. */
  function canSpeak(): boolean {
    const p = propsRef.current;
    return ready && !p.paused && !p.covered && !p.leaving;
  }

  function tap(region: TapRegion): void {
    // While an intro or an end clip plays she does not answer.
    const body = st.current.painter;
    if (!canSpeak()) return;
    if (body && !body.open && !propsRef.current.reducedMotion) return;
    const picked = chooseLine(
      manifest.clips,
      region,
      new Date(),
      mascotSession.memory,
    );
    // Session-wide (each special row once a session, across remounts).
    mascotSession.memory = picked.memory;
    if (picked.id) sayClip(picked.id);
  }

  // Run / pause the loop.
  useEffect(() => {
    if (!running) return;
    const s = st.current;
    if (paused) {
      // She stays exactly where she was: nothing fades, the clocks stop.
      stopTimers();
      if (Number.isNaN(s.pausedAt)) s.pausedAt = performance.now();
      s.voice?.pause();
      s.cue?.player.pause();
      // A line whose sound or text has not really begun yet is dropped on hide: nothing old starts on return.
      if (s.speech && Number.isNaN(s.speech.startedAt)) endSpeech();
      return;
    }
    if (!Number.isNaN(s.pausedAt)) {
      // Resume where she was: shift every clock by the pause (Android's
      // MascotLive.shift, Apple's MascotDirector.setPaused).
      const gap = performance.now() - s.pausedAt;
      s.painter?.shift(gap);
      if (s.speech) s.speech.startedAt += gap;
      s.blinks.shift(gap);
      if (s.pointer) s.pointer.at += gap;
      s.pausedAt = NaN;
      // What failed to load gets another try now that she is needed again.
      if (!s.staging)
        void loadStagingTable(base).then((table) => (s.staging = table));
      if (!s.painter) setTries((n) => n + 1);
      if (s.speech && !Number.isNaN(s.speech.startedAt)) s.voice?.play();
      if (s.cue) {
        s.cue.at += gap; // still NaN if its sound never started: it starts now
        s.cue.player.play();
      }
    }
    schedule();
    return stopTimers;
    // schedule reads everything through refs.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [running, paused, reducedMotion]);

  // Motion reduced while a clip plays: nothing of it is left for later.
  useEffect(() => {
    if (reducedMotion) st.current.painter?.settle();
  }, [reducedMotion]);

  // The browser lets her voice sound on its own once a press has unlocked it.
  useEffect(() => unlockVoices(), []);

  // A sheet comes over her: her line closes (also while the page is hidden)
  // and she goes back to her idle, which goes on.
  const covered = !!props.covered;
  useEffect(() => {
    if (!covered) return;
    endSpeech();
    schedule();
    // endSpeech and schedule read everything through refs.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [covered]);

  // Nothing of her can be seen: what still plays is over. Drawn once on her
  // idle, so the picture is that one when the sheet goes.
  const buried = !!props.buried;
  useEffect(() => {
    const s = st.current;
    if (!buried || !running) return;
    // Her clock stands at the pause.
    const now = Number.isNaN(s.pausedAt) ? performance.now() : s.pausedAt;
    s.pointer = null;
    s.blinks.restart(now);
    s.painter?.settle();
    frame(now);
    // frame reads everything through refs.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [buried, running]);

  // Feature introductions use text and a gesture without a recording.
  useEffect(() => {
    const intro = props.intro;
    if (!intro || !running) return;
    // A tap or a pause can land between the host's wake and this effect.
    // Leave the request queued until the stage is free again.
    if (paused || covered || props.leaving) return;
    if (st.current.speech?.kind === "voice") return;
    speak({
      kind: "intro",
      record: lineRecord(`mascot_intro_${intro.topic}`),
      text: intro.text,
      clip: null,
      pages: [intro.text],
      startedAt: NaN,
      lasts: introMs(intro.text),
      sounds: Infinity,
      skipped: -1,
      pageText: "",
      pageLen: 0,
      pageFrom: 0,
    });
    props.onIntroShown?.(intro.topic);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [props.intro?.seq, running]);

  // Her arrival greeting: the first time she is up (live, not paused) this
  // session (corner only), as on the phones. Never while her own lines are
  // off (it waits for her next return) or behind a popup (for its closing).
  useEffect(() => {
    const p = propsRef.current;
    if (!running || paused || covered || guided) return;
    if (!p.greet || !p.idleLines) return;
    p.onGreeted?.();
    const id = greetingFor(manifest.clips, new Date());
    const arrival = st.current.staging?.arrival;
    if (id) sayClip(id, arrival ? { ...arrival, fadeIn: false } : undefined);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [running, paused, covered]);

  // A battle call the host asked for (it checked the moment and the gate). It
  // belongs to that moment: said now or, before she is ready or behind a
  // sheet, never.
  useEffect(() => {
    if (props.say && running && !paused && !covered && !props.leaving)
      sayClip(props.say.id, undefined, true);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [props.say?.seq]);

  // Guide mode: each step's own line staged; her mouth follows its typing.
  const talkAt = props.guide?.talk?.at;
  useEffect(() => {
    if (talkAt === undefined || !running || propsRef.current.paused) return;
    schedule();
    // schedule reads everything through refs.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [talkAt, running]);
  const nodKey = props.guide?.nod;
  useEffect(() => {
    const step = propsRef.current.guide?.step;
    if (nodKey === undefined || step === undefined || !running) return;
    // A stage mounted again on the same step (overlay, width) does not replay it.
    const s = st.current;
    const r = lineRecord(propsRef.current.guide?.lineKey ?? "");
    // The step's line shows for the whole step: its face holds, its motion loops.
    s.stepFace = r.face ? { face: r.face, cheek: r.cheek } : s.stepFace;
    const key = `${propsRef.current.guide?.run ?? 0}:${step}`;
    if (key === mascotSession.lastStep) return;
    mascotSession.lastStep = key;
    s.stepVoiced = null;
    stopCue();
    // Text-only wizard step cuts straight to its own face and motion in the same frame.
    const { cue } = r;
    const voiced = mascotSession.voicedRun === propsRef.current.guide?.run;
    cutMotion(r, cue && !voiced ? () => startCue(cue, step) : null);
    schedule();
    // stageMotion / schedule read everything through refs.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [nodKey, running]);

  // Her gaze follows the pointer while she is live (one passive listener that
  // only stores the point; the frame reads it).
  useEffect(() => {
    if (!ready || paused || covered || reducedMotion) return;
    const s = st.current;
    let seq = 0;
    const onMove = (e: PointerEvent) => {
      s.pointer = {
        x: e.clientX,
        y: e.clientY,
        at: performance.now(),
        seq: ++seq,
      };
    };
    const onLeave = () => {
      s.pointer = null;
      s.painter?.look(null);
    };
    window.addEventListener("pointermove", onMove, { passive: true });
    document.documentElement.addEventListener("pointerleave", onLeave);
    return () => {
      window.removeEventListener("pointermove", onMove);
      document.documentElement.removeEventListener("pointerleave", onLeave);
      onLeave();
    };
  }, [ready, paused, covered, reducedMotion]);

  // Her voice toggle (in her bubble): off stops her voice and keeps the
  // subtitles on the clip's clock; on picks the line up where it is.
  useEffect(() => {
    const s = st.current;
    const sp = s.speech;
    if (!props.voice) {
      stopCue();
      if (s.voice) {
        if (sp && !Number.isNaN(sp.startedAt))
          sp.startedAt = performance.now() - speechT(performance.now()) * 1000;
        stopAudio();
        if (sp) {
          textAlone(sp);
          if (sp.begun) stageSpeech(sp);
        }
        schedule();
      }
      return;
    }
    if (!sp || sp.kind !== "voice" || s.voice || props.paused) return;
    const t = speechT(performance.now());
    if (sp.clip && t < sp.clip.duration - 0.3) {
      startAudio(sp, t);
      schedule();
    }
    // speechT / startAudio / schedule read everything through refs.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [props.voice]);

  // Hidden from the header button: her line ends, her exit plays (mascot.css).
  useEffect(() => {
    if (props.leaving) endSpeech();
    // endSpeech reads everything through refs.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [props.leaving]);

  // A press reveals the rest of the text without consuming the event.
  // Listen only while a bubble is visible and keep it beside her as the
  // page scrolls.
  const bubbleUp = bubble !== null;
  useEffect(() => {
    if (!bubbleUp) return;
    const onPress = () => {
      const s = st.current;
      if (!s.speech || s.typed >= s.speech.pageLen) return;
      s.speech.skipped = s.page;
      schedule();
    };
    document.addEventListener("pointerdown", onPress, {
      capture: true,
      passive: true,
    });
    return () =>
      document.removeEventListener("pointerdown", onPress, { capture: true });
    // schedule reads everything through refs.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [bubbleUp]);

  // A language switch mid-line: the bubble shows the line in the new
  // language at once, on the same page.
  const introText = props.introText;
  useEffect(() => {
    const s = st.current;
    const sp = s.speech;
    if (!sp) return;
    if (sp.kind === "voice" && sp.clip?.pages)
      sp.pages = sp.clip.pages[props.locale] ?? sp.clip.pages.en ?? sp.pages;
    else if (sp.kind === "intro" && introText) {
      sp.text = introText;
      sp.pages = [introText];
    } else return;
    if (Number.isNaN(sp.startedAt)) return;
    const page = Math.max(0, s.page);
    sp.pageText = sp.pages[Math.min(page, sp.pages.length - 1)] ?? sp.text;
    sp.pageLen = talkLength(sp.pageText);
    s.typed = -1;
    showLine(sp.pageText);
    if (!propsRef.current.paused) schedule();
    // showLine / schedule read everything through refs.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [props.locale, introText]);

  // A quiet half minute (no pointer, key, touch, wheel or scroll, no line of
  // hers): she says a line, picked as a tap on her would pick it. One
  // timer, re-armed only when it fires; the listeners only store a time.
  const idleOn = !!props.idleLines && running && !paused && !covered && !guided;
  useEffect(() => {
    if (!idleOn) return;
    const s = st.current;
    s.lastInteraction = performance.now();
    const touch = () => {
      s.lastInteraction = performance.now();
    };
    for (const ev of INTERACTIONS)
      window.addEventListener(ev, touch, { capture: true, passive: true });
    document.addEventListener("scroll", touch, {
      capture: true,
      passive: true,
    });
    let timer = 0;
    const arm = () => {
      const due = idleLineAt(s.lastInteraction, s.lastLineEnd);
      timer = window.setTimeout(fire, Math.max(250, due - performance.now()));
    };
    const fire = () => {
      const due = idleLineAt(s.lastInteraction, s.lastLineEnd);
      if (!s.speech && performance.now() >= due) {
        const picked = chooseLine(
          manifest.clips,
          "body",
          new Date(),
          mascotSession.memory,
        );
        mascotSession.memory = picked.memory;
        if (picked.id) sayClip(picked.id);
        else s.lastLineEnd = performance.now();
      }
      arm();
    };
    arm();
    return () => {
      window.clearTimeout(timer);
      for (const ev of INTERACTIONS)
        window.removeEventListener(ev, touch, { capture: true });
      document.removeEventListener("scroll", touch, { capture: true });
    };
    // sayClip reads everything through refs.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [idleOn]);

  // Her guide picture and an invisible or leaving figure never take taps.
  // While the live figure is up, taps resolve against the live skeleton (no poster fallback).
  const liveHits = !!st.current.painter?.regionAt;
  const fallbackHit = liveHits ? null : (fr.hit ?? null);
  useEffect(() => {
    const root = rootRef.current;
    if (!root || !ready || paused || covered || guided) return;
    if (props.leaving || (!liveHits && !fallbackHit)) return;
    const resolve = liveHits
      ? (u: number, v: number) => st.current.painter?.regionAt?.(u, v) ?? null
      : undefined;
    return watchFigureTaps(root, fr, tap, resolve);
    // Like the idle line, tap reads the live settings through refs.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [ready, paused, covered, guided, props.leaving, fr, liveHits]);

  // Re-apply the last live outline whenever the SVG element mounts (e.g. after unpause).
  useLayoutEffect(() => {
    if (!ready || paused || props.leaving || guided) return;
    if (st.current.hit) {
      st.current.hitViewBox = "";
      writeLiveHit(st.current.hit);
    }
  }, [ready, paused, props.leaving, guided]);

  // Room at the end of the scroll (--mascot-room, setup.css): the rows of her
  // silhouette that reach left of the column's right edge make a band from
  // that row down to the window's bottom; the page ends that far (plus a
  // margin) below its last control, so at the bottom of the scroll every
  // control sits above the band. Zero where she stands beside the column.
  const left = useMemo(() => maskLeft(fr.hit), [fr.hit]);
  const fallbackPath = useMemo(
    () => (guided || !fallbackHit ? null : (maskPath(fallbackHit) ?? null)),
    [guided, fallbackHit],
  );
  useLayoutEffect(() => {
    const root = rootRef.current;
    const sc = root?.closest<HTMLElement>(".setup-scroll");
    const app = sc?.querySelector<HTMLElement>(".app");
    const foot = app?.querySelector<HTMLElement>(".foot");
    const row = app?.querySelector<HTMLElement>(".tools-card .summary-row");
    const dock = sc?.querySelector<HTMLElement>(".start-dock");
    const hit = fr.hit;
    if (
      guided ||
      !ready ||
      !root ||
      !sc ||
      !app ||
      !foot ||
      !dock ||
      !left ||
      !hit
    )
      return;
    let room = 0;
    let clearance = 0;
    let tail: number | null = null;
    let pending = room;
    let raf = 0;
    // The room is padding inside the observed column: written from the
    // observer's callback it would resize what this and the scrollbar observer
    // watch within the same delivery (a ResizeObserver loop), so the callback
    // only measures and the write lands in the next animation frame.
    const apply = () => {
      raf = 0;
      if (pending === room) return;
      room = pending;
      sc.style.setProperty("--mascot-room", `${room}px`);
    };
    const measure = () => {
      const box = root.getBoundingClientRect();
      if (!box.height) return;
      // WebKit can report a stale top for a fixed box when a resize also
      // clamps scrollTop. Its height and bottom (including safe area) hold.
      const lift = dockClearance(
        hit,
        box,
        dock.getBoundingClientRect(),
        parseFloat(getComputedStyle(dock).bottom),
      );
      // The full-width setting rows end inside the card. A fingertip
      // grazing just its outer padding needs no extra scroll space.
      const colRight = (row ?? foot).getBoundingClientRect().right;
      let band = 0;
      for (let r = 0; r < hit.h; r++) {
        if (box.left + (left[r] / hit.w) * box.width < colRight) {
          band = lift + box.height * (1 - r / hit.h);
          break;
        }
      }
      // The hint follows every setting. Keep it readable too, excluding
      // only the room we added to the footer on the previous measurement.
      const footBottom = foot.getBoundingClientRect().bottom;
      const s = scroller(sc);
      const top = s === sc ? sc.getBoundingClientRect().top : 0;
      const next = mascotRoom(
        {
          band,
          lastBottom: footBottom - room,
          footBottom,
          // Where the page ends (viewport y at this scroll), the room included.
          pageEnd: top + s.scrollHeight - s.scrollTop,
          room,
        },
        tail,
      );
      // A fixed bottom changes no observed size. Move the shoes before
      // paint, even when the footer padding needs to wait a frame.
      if (lift !== clearance) {
        clearance = lift;
        root.style.setProperty("--dock-clear", `${lift}px`);
      }
      tail = next.tail;
      pending = next.room;
      if (pending !== room && !raf) raf = requestAnimationFrame(apply);
    };
    measure();
    const ro =
      typeof ResizeObserver === "function" ? new ResizeObserver(measure) : null;
    ro?.observe(app);
    ro?.observe(sc);
    ro?.observe(root);
    ro?.observe(dock);
    // In the browser the column stops growing at 720 px. Both the dock
    // and the figure can then move without either changing size.
    window.addEventListener("resize", measure);
    window.visualViewport?.addEventListener("resize", measure);
    return () => {
      ro?.disconnect();
      window.removeEventListener("resize", measure);
      window.visualViewport?.removeEventListener("resize", measure);
      if (raf) cancelAnimationFrame(raf);
      root.style.removeProperty("--dock-clear");
      sc.style.removeProperty("--mascot-room");
    };
  }, [left, fr.hit, guided, ready]);

  return (
    <div
      ref={rootRef}
      className={guided ? "mascot mascot-guide" : "mascot"}
      data-mascot
      data-state={paused ? "paused" : running ? "live" : "loading"}
      data-leaving={props.leaving || undefined}
      style={{ ["--mascot-ar" as string]: fr.css.w / fr.css.h }}
      onKeyDown={(e) => {
        // Escape from her or her controls closes her line.
        if (e.key === "Escape" && bubble !== null && !guided) {
          e.stopPropagation();
          endSpeech();
        }
      }}
    >
      {bubble !== null && !guided && (
        // Clicking the bubble closes it, so the two controls sit outside
        // the text beside her head.
        <div
          ref={slipRef}
          className="mascot-bubble"
          role="status"
          aria-live="polite"
          onClick={(e) => {
            e.stopPropagation();
            endSpeech();
          }}
        >
          <span className="mascot-bubble-text">
            <Typed
              text={bubble}
              lines={lines}
              count={typed}
              lang={props.locale}
            />
          </span>
        </div>
      )}
      {bubble !== null && !guided && (
        <div className="mascot-ctls">
          <button
            type="button"
            className="mascot-ctl mascot-bubble-voice"
            data-pointer-toggle=""
            aria-pressed={props.voice}
            aria-label={props.voiceLabel}
            title={props.voiceLabel}
            onClick={(e) => {
              e.stopPropagation();
              props.onVoice(!props.voice);
            }}
          >
            <svg viewBox="0 0 16 16" aria-hidden="true" focusable="false">
              <path className="fill" d="M2.5 6h2.6L8.6 3v10L5.1 10H2.5Z" />
              {props.voice ? (
                <path d="M10.9 5.7c.7.6 1.1 1.4 1.1 2.3s-.4 1.7-1.1 2.3M12.7 3.9c1.2 1.1 1.9 2.5 1.9 4.1s-.7 3-1.9 4.1" />
              ) : (
                <path d="m10.6 6 3.8 4M14.4 6l-3.8 4" />
              )}
            </svg>
          </button>
          <button
            type="button"
            className="mascot-ctl mascot-bubble-x"
            aria-label={props.closeLabel}
            title={props.closeLabel}
            onClick={(e) => {
              e.stopPropagation();
              endSpeech();
            }}
          >
            <svg viewBox="0 0 16 16" aria-hidden="true" focusable="false">
              <path d="m4 4 8 8M12 4l-8 8" />
            </svg>
          </button>
        </div>
      )}
      <div
        className="mascot-figure"
        // Beside the wizard she is a picture: a tap there plays nothing.
        role={guided ? "img" : "button"}
        // Without a picture (no WebGL) a stop here would have no visible ring.
        tabIndex={guided || !ready ? undefined : 0}
        aria-label={props.label}
        data-ready={ready || undefined}
        onKeyDown={(e) => {
          if (guided || (e.key !== "Enter" && e.key !== " ")) return;
          e.preventDefault();
          tap("body");
        }}
      >
        <canvas
          ref={canvasRef}
          className="mascot-canvas"
          width={0}
          height={0}
        />
        {ready &&
          !paused &&
          !props.leaving &&
          !guided &&
          (liveHits || (fallbackHit && fallbackPath)) && (
            <svg
              ref={hitSvgRef}
              className="mascot-hit"
              aria-hidden="true"
              focusable="false"
              viewBox={
                fallbackHit
                  ? `0 0 ${fallbackHit.w} ${fallbackHit.h}`
                  : undefined
              }
              preserveAspectRatio="none"
            >
              <path
                ref={hitPathRef}
                d={fallbackPath ?? undefined}
                fill="transparent"
                pointerEvents="all"
                onMouseDown={(e) => e.preventDefault()}
              />
            </svg>
          )}
      </div>
    </div>
  );
}
