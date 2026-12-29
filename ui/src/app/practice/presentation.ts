import {
  DISTRACTION_EVENT_LEN,
  practiceCore,
} from "../../lib/practice/practiceCore";
import { ClipPlayer, unlockVoices } from "@nanaho/shared/mascot";
import { callAllowed, callFor, type CallGate } from "../../mascot/voiceRules";
import {
  clipFile,
  loadManifest,
  MASCOT_BASE,
} from "../../mascot/mascotRuntime";
import { elapsed, type Config } from "./round";

const hues = ["#9db9ff", "#ffaadc", "#ffd68c", "#c8a0ff"];
const REAL = 3;

/** The glow keyframes. Real draws a hot core with a hard edge, an instant
 * attack and most of the light gone by 30-45 % of the plan's duration (the
 * core's durations are kept: only the curve inside them is sharper). */
export function glowFrames(kind: number, opacity: number, real: boolean) {
  if (!real)
    return kind === 0
      ? [{ opacity }, { opacity: 0 }]
      : [{ opacity: 0 }, { opacity, offset: 0.35 }, { opacity: 0 }];
  return kind === 0
    ? [{ opacity }, { opacity: opacity * 0.3, offset: 0.3 }, { opacity: 0 }]
    : [
        { opacity: 0 },
        { opacity, offset: 0.12 },
        { opacity: opacity * 0.25, offset: 0.45 },
        { opacity: 0 },
      ];
}

// Advance one sorted plan with a single alarm. Expired glows are dropped
// after a stall, never flashed in a catch-up burst.
export function effects(config: Config, field: HTMLElement, reduced: boolean) {
  const plan = practiceCore.distractionPlan(
    config.seed,
    config.prefs.effects,
    config.prefs.minutes * 60000,
  );
  const real = config.prefs.effects === REAL;
  let index = 0;
  const loop = config.clock.loop(() => {
    const at = elapsed(config);
    while (index < plan.length) {
      const [kind, start, duration, x, y, size, hue, amplitude] = plan.subarray(
        index,
        index + DISTRACTION_EVENT_LEN,
      );
      const age = at - start;
      if (age < 0) return -age;
      index += DISTRACTION_EVENT_LEN;
      if (age >= duration) continue;
      if (kind === 2) {
        if (!reduced)
          field
            .closest(".practice")
            ?.querySelector(".pr-court")
            ?.animate(
              [
                { transform: "translateX(0)" },
                { transform: "translateX(3px)" },
                { transform: "translateX(-3px)" },
                { transform: "translateX(0)" },
              ],
              { duration, delay: -age },
            );
        continue;
      }
      const glow = document.createElement("i");
      const opacity =
        (kind === 0 ? amplitude * 0.0022 : real ? 0.7 : 0.58) *
        (reduced ? 0.35 : 1);
      const colour = kind === 0 ? "#ffffff" : hues[hue];
      Object.assign(glow.style, {
        left: x + "%",
        top: y + "%",
        width: (kind === 0 ? 42 : size) + "vmax",
        background: real
          ? `radial-gradient(closest-side,white 0 12%,${colour} 26%,${colour}00 68%)`
          : `radial-gradient(closest-side,${colour},transparent)`,
      });
      field.appendChild(glow);
      const frames = glowFrames(kind, opacity, real);
      const animation = glow.animate(frames, { duration, delay: -age });
      animation.onfinish = () => glow.remove();
      // Real: a white flash also lights the edges of the field.
      if (real && kind === 0) {
        const edge = document.createElement("i");
        edge.className = "pr-edge";
        field.appendChild(edge);
        edge.animate(frames, { duration, delay: -age }).onfinish = () =>
          edge.remove();
      }
    }
    return null;
  });
  // A light that starts while the round stands still would run by itself.
  if (!config.clock.still) loop.wake();
  return () => {
    loop.stop();
    field.replaceChildren();
  };
}

/** Only the start has a recorded call. Fetch the small manifest during the
 * countdown, check eligibility at Go, keep the timed text on decoder or
 * autoplay failure. Nothing is queued for replay on a later gesture. */
export function prepareCall(
  seed: number,
  locale: string,
  subtitle: (text: string) => void,
) {
  const manifest = loadManifest();
  let stopped = false;
  let voice: ClipPlayer | undefined;
  const lock = unlockVoices();
  const alarms: number[] = [];
  const stop = () => {
    stopped = true;
    for (const id of alarms) clearTimeout(id);
    voice?.stop();
    subtitle("");
  };
  window.addEventListener("blur", stop);
  return {
    async play(currentGate: () => CallGate | null) {
      const clips = (await manifest)?.clips;
      if (!clips || stopped) return;
      const gate = currentGate();
      if (!gate || !callAllowed(gate)) return;
      const id = callFor(clips, "start", seed);
      if (!id) return;
      const clip = clips[id];
      const pages = clip.pages?.[locale] ?? clip.pages?.en ?? [];
      pages.forEach((page, i) => {
        const delay = i ? (clip.turns?.[i - 1] ?? 0) * 1000 : 0;
        alarms.push(window.setTimeout(() => subtitle(page), delay));
      });
      alarms.push(
        window.setTimeout(() => subtitle(""), clip.duration * 1000 + 1200),
      );
      // Where it cannot sound, the subtitle carries the call.
      voice = new ClipPlayer(MASCOT_BASE + clipFile(clip));
      voice.play();
    },
    dispose() {
      window.removeEventListener("blur", stop);
      lock();
      stop();
    },
  };
}
