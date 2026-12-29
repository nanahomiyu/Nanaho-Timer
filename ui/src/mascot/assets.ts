/**
 * Her files, fetched and parsed once while she is shown on this window: the
 * wizard's figure, the corner's and every return from an overlay or a narrow
 * window mount a new stage, which only has to open its GL surface then.
 * Hiding her frees them (`forgetAssets`). A failed file is asked for again.
 */
import type { Figure } from "@nanaho/shared/mascot/spine";
import { loadStaging, type Staging } from "./staging";

export function once<T>(load: (base: string) => Promise<T>) {
  let kept: { base: string; value: Promise<T> } | null = null;
  const get = (base: string): Promise<T> => {
    if (kept?.base === base) return kept.value;
    const mine = { base, value: load(base) };
    kept = mine;
    mine.value.catch(() => {
      if (kept === mine) kept = null;
    });
    return mine.value;
  };
  return Object.assign(get, { forget: () => (kept = null) });
}

const staging = /* @__PURE__ */ once<Staging>(async (base) => {
  const r = await fetch(base + "staging.json");
  if (!r.ok) throw new Error(`mascot: staging ${r.status}`);
  return loadStaging(await r.json());
});

/** Without staging.json, every line falls back to the default pose. */
export const loadStagingTable = (base: string): Promise<Staging | null> =>
  staging(base).catch(() => null);

export interface FigureFiles {
  figure: Figure;
  image: HTMLImageElement;
}

/** Her parsed figure and decoded texture (read only: every actor poses its own skeleton). */
export const loadFigureFiles = /* @__PURE__ */ once<FigureFiles>(
  async (base) => {
    const spine = await import("@nanaho/shared/mascot/spine");
    const [raw, image] = await Promise.all([
      spine.loadJson(base + "figure.json"),
      spine.loadImage(base + "figure.webp"),
    ]);
    return { figure: spine.loadFigure(raw), image };
  },
);

/** Her painter (lazy: the Spine player is its own chunk). */
const painter = /* @__PURE__ */ once(() =>
  import("./live/livePainter").then((m) => m.createPainter),
);
export const loadPainter = () => painter("");

/** Everything a stage waits for, at once instead of one after the other. */
export function warmAssets(base: string): void {
  void loadStagingTable(base);
  void loadPainter().catch(() => {});
  void loadFigureFiles(base).catch(() => {});
}

export function forgetAssets(): void {
  staging.forget();
  loadFigureFiles.forget();
}
