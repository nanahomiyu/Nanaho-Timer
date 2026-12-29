/**
 * The host supplies clips and lines. The same rules select cues,
 * greetings and battle calls across platforms. Every battle call
 * passes through `callAllowed` before playback.
 */
/**
 * Tap rules distinguish special dates and seasons (ranked by `prio`),
 * general and hourly lines, and taps on the head or hair ornament.
 * Greetings depend on the local hour and calls on battle events.
 * An opening cue uses the line itself as its subtitle and needs no pages.
 */
export type LineRule =
  | { kind: "pool" }
  | { kind: "season"; months: number[]; prio: number }
  | { kind: "date"; date: string; prio: number }
  | { kind: "hour"; from: number; to: number }
  | { kind: "head"; order: number }
  | { kind: "ornament" }
  | { kind: "greet"; from: number; to: number }
  | { kind: "cue"; utter: string }
  | { kind: "call"; moment: string };
export interface ClipMeta {
  /** AAC-LC (every platform). */
  file: string;
  /** The same clip in Ogg Opus, for a browser engine without an AAC decoder. */
  alt?: { file: string };
  duration: number;
  /** Her mouth per 1/30 s (speech.ts mouthAt): "0" at rest, "1" to "3" the talking shape's openings. */
  track: string;
  /** Subtitle pages per locale (ja: her Japanese line as spoken, split into pages); none on a cue. */
  pages?: Record<string, string[]>;
  /** Second each page after the first turns. */
  turns?: number[];
  rule: LineRule;
}

/** `from` <= hour < `to` on the device's clock, wrapping past midnight (23 to 6). */
export function inHours(h: number, from: number, to: number): boolean {
  return from <= to ? h >= from && h < to : h >= from || h < to;
}

const byId = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0);

/** The clip that voices `utter` (rule kind "cue"), or null. */
export function cueClipFor(
  clips: Record<string, ClipMeta>,
  utter: string | null | undefined,
): string | null {
  if (!utter) return null;
  const hit = Object.entries(clips)
    .filter(([, c]) => c.rule.kind === "cue" && c.rule.utter === utter)
    .map(([id]) => id)
    .sort(byId);
  return hit[0] ?? null;
}

/**
 * Once a session on arrival, by local hour. The manifest's greeting windows
 * cover the whole day (06-11, 11-17, 17-23, 23-06) independently of tap rows.
 */
export function greetingFor(
  clips: Record<string, ClipMeta>,
  now: Date,
): string | null {
  const h = now.getHours();
  const hit = Object.entries(clips)
    .filter(
      ([, c]) => c.rule.kind === "greet" && inHours(h, c.rule.from, c.rule.to),
    )
    .map(([id]) => id)
    .sort(byId);
  return hit[0] ?? null;
}

/** A battle moment her recordings have a call for. */
export type CallMoment = "start";

/**
 * Pick a take by seed so the same event always plays the same call.
 * Practice uses the round seed and setup uses the local day number.
 */
export function callFor(
  clips: Record<string, ClipMeta>,
  moment: CallMoment,
  seed: number,
): string | null {
  const takes = Object.entries(clips)
    .filter(([, c]) => c.rule.kind === "call" && c.rule.moment === moment)
    .map(([id]) => id)
    .sort(byId);
  if (!takes.length) return null;
  const k = ((Math.trunc(seed) % takes.length) + takes.length) % takes.length;
  return takes[k];
}

/** Days since 1970-01-01 of the local date (the setup screen's call seed). */
export function localDayNumber(now: Date): number {
  return Math.floor(
    Date.UTC(now.getFullYear(), now.getMonth(), now.getDate()) / 86_400_000,
  );
}

/**
 * Only the start of a practice round triggers a battle call. Card use,
 * judgements and the end of the round stay silent.
 */
export const PRACTICE_EVENTS = [
  "roundStart",
  "call",
  "judged",
  "expired",
  "stray",
  "finished",
] as const;
export type PracticeEvent = (typeof PRACTICE_EVENTS)[number];
export const PRACTICE_CALLS: Readonly<
  Record<PracticeEvent, CallMoment | null>
> = {
  roundStart: "start",
  call: null,
  judged: null,
  expired: null,
  stray: null,
  finished: null,
};

/** The real battle timeline's phase (the core timer model). */
export type RealPhase = "WAITING" | "PREP" | "BATTLE" | "DONE";

export interface CallGate {
  /** Her screen (the setup screen, or practice) is the foreground window. */
  foreground: boolean;
  /** Her voice switch (and practice's own sound, where it has one). */
  voice: boolean;
  /** The device is silenced (iOS silent switch under a session that obeys it, Android ringer not normal). */
  silenced: boolean;
  /** A surface (overlay, PiP, fullscreen) shows the real battle timer. */
  realSurface: boolean;
  /** The real timeline's phase now. */
  realPhase: RealPhase;
}

/**
 * Whether a battle call may play: never while a surface shows the real
 * battle timer during the real battle (prep or battle), never silenced,
 * never in the background, never with her voice off.
 */
export function callAllowed(g: CallGate): boolean {
  const realBattle =
    g.realSurface && (g.realPhase === "PREP" || g.realPhase === "BATTLE");
  return g.foreground && g.voice && !g.silenced && !realBattle;
}

/* -------------------------------------------------------------- playback */

/** A voice stopped while it sounds fades out over this long (ms): no click. */
export const VOICE_FADE_MS = 150;
const FADE_STEPS = 10;
/** A voice that has not begun to sound this long (ms) after `play` never does: its line goes on as text. */
export const VOICE_LATE_MS = 1500;

/**
 * The two media elements every clip plays on: the one that fades out and the
 * next one. Safari lets an element sound outside a press only once a press has
 * loaded it, so no clip ever gets an element of its own (`unlockVoices`).
 */
interface Deck {
  readonly audio: HTMLAudioElement;
  user: ClipPlayer | null;
  unlocked: boolean;
}
/** The one claimed longest ago first. */
let made: Deck[] | null = null;
const decks = (): Deck[] =>
  (made ??= [0, 1].map(() => ({
    audio: new Audio(),
    user: null,
    unlocked: false,
  })));

function claim(player: ClipPlayer): Deck {
  const all = decks();
  const deck =
    all.find((d) => !d.user) ?? all.find((d) => d.user!.stopped) ?? all[0];
  deck.user?.evict();
  all.push(...all.splice(all.indexOf(deck), 1));
  deck.user = player;
  return deck;
}

/** The events that carry a user's press in every engine. */
const PRESSES = ["pointerup", "touchend", "click", "keydown"] as const;

/** Unlocks both elements at the user's next press, wherever it lands. Returns its undo. */
export function unlockVoices(): () => void {
  const off = () => {
    for (const type of PRESSES) window.removeEventListener(type, press, true);
  };
  const press = () => {
    if (navigator.userActivation?.isActive === false) return;
    for (const d of decks())
      if (!d.user && !d.unlocked) {
        d.audio.load();
        d.unlocked = true;
      }
    if (decks().every((d) => d.unlocked)) off();
  };
  for (const type of PRESSES)
    window.addEventListener(type, press, { capture: true, passive: true });
  return off;
}

/** This engine decodes AAC (a WebKitGTK may not: it gets the Ogg Opus twins). Asked once. */
let aacOk: boolean | null = null;
export function playsAac(): boolean {
  if (aacOk === null) {
    try {
      aacOk =
        decks()[0].audio.canPlayType('audio/mp4; codecs="mp4a.40.2"') !== "";
    } catch {
      aacOk = true;
    }
  }
  return aacOk;
}

/** The file this engine plays: AAC-LC everywhere it decodes, else the clip's Ogg Opus twin. */
export const clipFile = (clip: Pick<ClipMeta, "file" | "alt">): string =>
  playsAac() || !clip.alt ? clip.file : clip.alt.file;

export interface ClipHooks {
  /** Its sound started, or resumed after a pause. */
  onPlaying?: () => void;
  /** It played through (its element is already free). */
  onEnded?: () => void;
  /** It cannot play (codec, network, too late, or the browser's autoplay rule: a NotAllowedError). */
  onFailed?: (error: unknown) => void;
}

/**
 * One clip on one of the two shared elements: play, pause, resume, then
 * exactly one end (played through, failed, or stopped by the host, which hears
 * nothing more). Every end releases the decoder and its buffers.
 */
export class ClipPlayer {
  private readonly deck: Deck;
  private readonly audio: HTMLAudioElement;
  private readonly hooks: ClipHooks;
  private over = false;
  /** Where it was when it was over (its element then serves another clip). */
  private last = 0;
  /** It is to play, or wait. */
  private wanted = false;
  /** The newest play or pause: what an older play() settles to is nothing. */
  private attempt = 0;
  /** It has sounded (a play() still pending is silent). */
  private heard = false;
  private late: ReturnType<typeof setTimeout> | undefined;
  private fade: ReturnType<typeof setTimeout>[] = [];

  constructor(url: string, hooks: ClipHooks = {}, offset = 0) {
    this.hooks = hooks;
    this.deck = claim(this);
    const { audio } = this.deck;
    this.audio = audio;
    audio.preload = "auto";
    audio.src = url;
    if (offset > 0) audio.currentTime = offset;
    audio.addEventListener("ended", this.onEnd);
    audio.addEventListener("error", this.onError);
  }

  private readonly onEnd = () => {
    if (this.over) return;
    this.finish();
    this.free();
    this.hooks.onEnded?.();
  };
  private readonly onError = () => this.fail(this.audio.error);

  /** Seconds into the clip. */
  get time(): number {
    return this.over ? this.last : this.audio.currentTime;
  }

  /** Playing now (a play() still pending counts). */
  get playing(): boolean {
    return !this.over && !this.audio.paused;
  }

  /** The host is done with it (it may still fade). */
  get stopped(): boolean {
    return this.over;
  }

  /** Fetches it now, to play when her body is ready. */
  load(): void {
    this.audio.load();
  }

  play(): void {
    if (this.over) return;
    this.wanted = true;
    const id = ++this.attempt;
    clearTimeout(this.late);
    if (!this.heard)
      this.late = setTimeout(
        () => this.fail(new Error("too late")),
        VOICE_LATE_MS,
      );
    this.audio.play().then(
      () => {
        if (this.over) return;
        if (id === this.attempt) {
          clearTimeout(this.late);
          this.heard = true;
          this.hooks.onPlaying?.();
        } else if (!this.wanted) this.audio.pause(); // resolved after our pause
      },
      (error: unknown) => {
        if (id === this.attempt) this.fail(error);
      },
    );
  }

  pause(): void {
    if (this.over) return;
    this.wanted = false;
    this.attempt++;
    clearTimeout(this.late);
    this.audio.pause();
  }

  /** Over now for the host; what sounds fades out first (iOS lets no page set the volume: there it stops). */
  stop(): void {
    if (this.over) return;
    this.finish();
    const { audio } = this;
    const from = audio.volume;
    if (this.heard && !audio.paused) {
      const to = (i: number) => (audio.volume = from * (1 - i / FADE_STEPS));
      to(1);
      if (audio.volume !== from) {
        const at = (i: number, run: () => void) =>
          this.fade.push(setTimeout(run, (i * VOICE_FADE_MS) / FADE_STEPS));
        for (let i = 2; i < FADE_STEPS; i++) at(i, () => to(i));
        at(FADE_STEPS, () => this.free());
        return;
      }
    }
    this.free();
  }

  /** Another clip needs its element now. */
  evict(): void {
    if (this.over) return this.free();
    this.finish();
    this.free();
    this.hooks.onFailed?.(new Error("replaced"));
  }

  private finish(): void {
    this.last = this.audio.currentTime;
    this.over = true;
    clearTimeout(this.late);
  }

  private free(): void {
    if (this.deck.user !== this) return;
    for (const t of this.fade) clearTimeout(t);
    const { audio } = this;
    audio.removeEventListener("ended", this.onEnd);
    audio.removeEventListener("error", this.onError);
    audio.pause();
    audio.removeAttribute("src");
    audio.load();
    audio.volume = 1;
    this.deck.user = null;
  }

  private fail(error: unknown): void {
    if (this.over) return;
    this.finish();
    this.free();
    this.hooks.onFailed?.(error);
  }
}
