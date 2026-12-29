/**
 * What her two hosts share (the setup screen's corner, MascotHost, and the
 * guide's figure, GuideFigure): where her files live, the manifest (fetched
 * once per window), and the window focus / width inputs of mascotPresence.
 * Part of her lazy chunks only.
 */
import { useEffect, useState } from "react";
import { pageVisible, watchVisibility } from "@nanaho/shared/mascot";
import { once } from "./assets";
import {
  MASCOT_MIN_WIDTH,
  isManifest,
  type MascotManifest,
} from "./mascotModel";

export const MASCOT_BASE = `${import.meta.env.BASE_URL}mascot/`;

// Pure: a build without her drops it with its only reader.
const manifest = /* @__PURE__ */ once(async (base) => {
  const r = await fetch(base + "manifest.json");
  const j: unknown = r.ok ? await r.json() : null;
  if (!isManifest(j)) throw new Error(`mascot: manifest ${r.status}`);
  return j;
});
/** Fetched once per window (about 38 KB of JSON); null when her files are
 * missing, and asked for again by the next host that needs it. */
export const loadManifest = (): Promise<MascotManifest | null> =>
  manifest(MASCOT_BASE).catch(() => null);

/** Whether the window is on screen (she pauses, in place, while it is not). */
export function useWindowVisible(): { visible: boolean } {
  const [visible, setVisible] = useState(pageVisible);
  useEffect(() => watchVisibility(setVisible), []);
  return { visible };
}

/** Whether the window has focus. On a desktop the setup window can stay
 * visible beside the game, so her own lines (greeting, idle line) wait for
 * focus; a phone browser has focus whenever it shows. */
export function useWindowFocused(): boolean {
  const read = () =>
    typeof document.hasFocus !== "function" || document.hasFocus();
  const [focused, setFocused] = useState(read);
  useEffect(() => {
    const on = () => setFocused(read());
    window.addEventListener("focus", on);
    window.addEventListener("blur", on);
    return () => {
      window.removeEventListener("focus", on);
      window.removeEventListener("blur", on);
    };
  }, []);
  return focused;
}

/** Room for her (a media query: no resize listener runs per frame); the
 * setup screen passes SETUP_FITS_QUERY, the guide keeps the width rule. */
export function useFits(query = `(min-width: ${MASCOT_MIN_WIDTH}px)`): boolean {
  const [fits, setFits] = useState(
    () => typeof matchMedia !== "function" || matchMedia(query).matches,
  );
  useEffect(() => {
    if (typeof matchMedia !== "function") return;
    const mq = matchMedia(query);
    const on = () => setFits(mq.matches);
    on();
    mq.addEventListener("change", on);
    return () => mq.removeEventListener("change", on);
  }, [query]);
  return fits;
}

export { clipFile } from "@nanaho/shared/mascot";
