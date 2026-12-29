/**
 * Live overlays use one `renderSnapped` call per frame to snap the time,
 * classify the phase, format the digits and compute offsets. Fetch the
 * readout only when the core reports a change, then write each DOM field
 * only if its own text changed.
 *
 * `showMs` goes to the core, so with centiseconds hidden the readout text
 * (and the string copied out of WASM) changes once a second, not 100 times.
 * Offset readouts are read every frame from the core's frame (no string
 * crossing), independent of the main text's change flag: an offset that is
 * not a whole second ticks over between main-text changes.
 *
 * Rhythm aids are not drawn here: they run on the compositor
 * (`cueLayer.ts`), independent of the digits' frame grid. Nothing is
 * allocated per frame.
 */
import {
  createFrameRenderer,
  offsetLabel,
  snapUtcMsToCentisecond,
} from "./timer";

/** A daily battle is fixed. Practice rolls into another battle at zero. */
export type BattleStart = number | ((renderMs: number) => number);

export interface ReadoutSink {
  /** Minutes (two or more digits). `lengthChanged` when the digit count moved. */
  minutes(text: string, lengthChanged: boolean): void;
  seconds(text: string): void;
  /** Only called while centiseconds are shown. */
  centiseconds(text: string): void;
  offset(index: number, text: string): void;
}

export interface OverlayTicker {
  /** Render the frame at display "now" (calibration included, unsnapped). */
  tick(nowUtcMs: number): void;
  /** Frame grid (docs/core-contracts.md section 9): render the grid frame of
   * overlay rate `fps` containing display "now" (calibration included,
   * unsnapped, fractional ms fine) and return the ms (fractional) until the
   * next frame start. */
  tickGrid(nowUtcMs: number, fps: number): number;
  free(): void;
}

/** Split a core readout into fields: `MM:SS:CC`, or `MM:SS` without CC. */
export function readoutFields(
  text: string,
  showMs: boolean,
): { mm: string; ss: string; cc: string } {
  if (showMs) {
    return {
      mm: text.slice(0, -6),
      ss: text.slice(-5, -3),
      cc: text.slice(-2),
    };
  }
  return { mm: text.slice(0, -3), ss: text.slice(-2), cc: "" };
}

export function createOverlayTicker(
  battleStartUtcMs: BattleStart,
  offsetsMs: readonly number[],
  showMs: boolean,
  sink: ReadoutSink,
): OverlayTicker {
  const renderer = createFrameRenderer(offsetsMs);
  const offsetCount = offsetsMs.length;
  const offsetTexts: string[] = Array.from({ length: offsetCount }, () => "");
  let lastMm = "";
  let lastSs = "";
  let lastCc = "";
  let rollingStart = NaN;
  const write = (changed: boolean) => {
    if (changed) {
      const { mm, ss, cc } = readoutFields(renderer.text(), showMs);
      if (mm !== lastMm) {
        sink.minutes(mm, mm.length !== lastMm.length);
        lastMm = mm;
      }
      if (ss !== lastSs) {
        sink.seconds(ss);
        lastSs = ss;
      }
      if (showMs && cc !== lastCc) {
        sink.centiseconds(cc);
        lastCc = cc;
      }
    }
    for (let i = 0; i < offsetCount; i++) {
      const value = offsetLabel(renderer.offsetSeconds(i));
      if (value !== offsetTexts[i]) {
        sink.offset(i, value);
        offsetTexts[i] = value;
      }
    }
  };
  return {
    tick(nowUtcMs) {
      const start =
        typeof battleStartUtcMs === "number"
          ? battleStartUtcMs
          : battleStartUtcMs(snapUtcMsToCentisecond(nowUtcMs));
      write(renderer.renderSnapped(nowUtcMs, start, showMs));
    },
    tickGrid(nowUtcMs, fps) {
      if (typeof battleStartUtcMs === "function") {
        // The wake can be in a different battle from its grid frame: pick the
        // frame with the last start, then re-render only if its instant rolled
        // into another battle (no per-frame allocation).
        let changed = renderer.renderTick(nowUtcMs, fps, rollingStart, showMs);
        const renderMs = renderer.tickRenderMs();
        const start = battleStartUtcMs(renderMs);
        if (start !== rollingStart) {
          rollingStart = start;
          changed = renderer.render(renderMs, start, showMs) || changed;
        }
        write(changed);
        return renderer.waitMs();
      }
      write(renderer.renderTick(nowUtcMs, fps, battleStartUtcMs, showMs));
      return renderer.waitMs();
    },
    free() {
      renderer.free();
    },
  };
}
