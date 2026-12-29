/**
 * The setup screen's live preview: the real `TimerSurface` (same digits,
 * offsets, look and rhythm aids as the floating timer) over a CSS stand-in
 * for a bright game scene, so colour and transparency can be judged. It
 * runs a demo battle (never the real countdown) at the setup live rate and
 * stops with it.
 *
 * Size: the timer is laid out once at 100 % and drawn through one transform;
 * a small map of the screen beside it shows its true share. The geometry is
 * `previewSize` (@nanaho/shared/surface), the same on every platform.
 *
 * Once its slot's top reaches the top of the scrolling area, the same stage
 * stays pinned there as a strip through the last control and footer; the slot
 * keeps the full height. The scrolling area reserves the strip and its band
 * as top scroll padding, so a control that takes focus (Shift + Tab upward)
 * scrolls out from under it. A scroll only compares two positions: what
 * scrolls, and the strip's height, are read again after a layout change.
 *
 * Compact: previewDock.ts moves this stage above the sheet's scroller, where
 * setup.css sets its height.
 * Side (`side`, a wide setup screen): the same stage sits at
 * the top of the side column, sticky (setup.css), so it never pins.
 */
import {
  useCallback,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type CSSProperties,
} from "react";
import {
  previewDemoStart,
  previewSize,
  type PreviewSizeInput,
} from "@nanaho/shared/surface";
import { PIN_GAP, pinFor, type Pin } from "./previewPin";
import { useShownScale } from "./shownScale";
import { useSizeMotion } from "./sizeMotion";
import { utcNowMs } from "../../lib/clock";
import { AID, CFG, type StoredLook } from "../../lib/customization";
import { onTopEdge, topEdge } from "../../lib/topEdge";
import { usePrefersReducedMotion } from "../../lib/usePrefersReducedMotion";
import { TimerSurface } from "../../components/TimerSurface";

/** The floating timer's 100 % font size (OverlayWindow BASE_MAIN_FONT). */
const BASE_FONT = 34;
/** The pinned strip's height (a phone-width column: PIN_PX_PHONE). */
const PIN_PX = 112;
const PIN_PX_PHONE = 92;
/** The card-coloured band under the strip (setup.css `.stage[data-pinned]`:
 * 14 px down, 4 px spread). */
const PIN_BAND = 18;

/** The nearest ancestor that scrolls vertically, else the page. */
function scrollRoot(el: HTMLElement): HTMLElement | null {
  const { body } = el.ownerDocument;
  for (let n = el.parentElement; n && n !== body; n = n.parentElement) {
    const oy = getComputedStyle(n).overflowY;
    if ((oy === "auto" || oy === "scroll") && n.scrollHeight > n.clientHeight)
      return n;
  }
  return null;
}

/** Layout size with its fraction, whatever transform is on it. */
function layoutSize(el: HTMLElement): { w: number; h: number } {
  const style = getComputedStyle(el);
  return {
    w: parseFloat(style.width) || el.offsetWidth,
    h: parseFloat(style.height) || el.offsetHeight,
  };
}

/** What the hidden centiseconds would add to the timer's width: as much as the
 * seconds before them, less any room a wide offset rail already gives. */
function hiddenWidth(box: HTMLElement): number {
  const main = box.querySelector(".ts-main");
  const colon = main?.querySelector(".ts-c");
  const pair = colon?.nextElementSibling;
  const core = main?.closest(".ts-core");
  if (!main || !colon || !pair || !core || pair.nextElementSibling) return 0;
  const width = (el: Element) => {
    const style = getComputedStyle(el);
    return [style.width, style.marginLeft, style.marginRight].reduce(
      (sum, v) => sum + (parseFloat(v) || 0),
      0,
    );
  };
  return Math.max(0, width(main) + width(colon) + width(pair) - width(core));
}

type Measured = Required<Omit<PreviewSizeInput, "stageH" | "p">> & {
  sheetH: number;
};

/** Until the first measurement, which lands before the first paint. */
const UNMEASURED: Measured = {
  stageW: 348,
  sheetH: 100,
  faceW: 106.3,
  faceH: 36.6,
  shownW: 106.3,
  screenW: 1920,
  screenH: 1080,
};

export function PreviewStage(props: {
  look: StoredLook;
  offsetsMs: readonly number[];
  showMs: boolean;
  layout: number;
  tags: number;
  rhythm: Int32Array | null;
  scalePct: number;
  rate: number | null;
  caption: string;
  /** The overlay frame rate as the fps picker names it. */
  rateLabel?: string;
  /** In the wide setup screen's side column: sticky there, never pinned. */
  side?: boolean;
  /** In a sheet: setup.css sets the stage's height. */
  compact?: boolean;
}) {
  const { side = false, compact = false } = props;
  const slotRef = useRef<HTMLDivElement>(null);
  const stageRef = useRef<HTMLDivElement>(null);
  const fitRef = useRef<HTMLDivElement>(null);
  const [pinAt, setPin] = useState<Pin | null>(null);
  const pin = side || compact ? null : pinAt;

  // Pin / unpin on scroll, resize and layout changes (rAF-coalesced).
  useLayoutEffect(() => {
    const slot = slotRef.current;
    if (!slot || side || compact) return;
    const doc = slot.ownerDocument;
    const win = doc.defaultView ?? window;
    let raf = 0;
    let known: { root: HTMLElement | null; height: number } | null = null;
    let padded: HTMLElement | null = null;
    const check = () => {
      raf = 0;
      known ??= {
        root: scrollRoot(slot),
        height: win.matchMedia?.("(max-width: 599.98px)").matches
          ? PIN_PX_PHONE
          : PIN_PX,
      };
      const { root, height } = known;
      const areaTop = root?.getBoundingClientRect().top ?? topEdge();
      const next = pinFor(slot.getBoundingClientRect(), areaTop, height);
      const pad = next ? (root ?? doc.documentElement) : null;
      if (padded && padded !== pad) padded.style.scrollPaddingTop = "";
      const under = root ? 0 : areaTop;
      const room = `${under + PIN_GAP + height + PIN_BAND}px`;
      if (pad && pad.style.scrollPaddingTop !== room)
        pad.style.scrollPaddingTop = room;
      padded = pad;
      setPin((cur) =>
        cur &&
        next &&
        cur.top === next.top &&
        cur.left === next.left &&
        cur.width === next.width &&
        cur.height === next.height
          ? cur
          : next,
      );
    };
    const later = () => {
      if (!raf) raf = win.requestAnimationFrame(check);
    };
    const changed = () => {
      known = null;
      later();
    };
    const scrolled = (e: Event) => {
      // Something else around the preview scrolls now.
      const at = e.target === doc ? null : (e.target as HTMLElement);
      if (known && at !== known.root && (at?.contains(slot) ?? true))
        known = null;
      later();
    };
    doc.addEventListener("scroll", scrolled, { capture: true, passive: true });
    win.addEventListener("resize", changed);
    const offEdge = onTopEdge(later);
    const ro =
      typeof ResizeObserver === "function" ? new ResizeObserver(changed) : null;
    ro?.observe(slot.closest("main, .guide-grid") ?? doc.body);
    later();
    return () => {
      if (raf) win.cancelAnimationFrame(raf);
      if (padded) padded.style.scrollPaddingTop = "";
      setPin(null);
      doc.removeEventListener("scroll", scrolled, { capture: true });
      win.removeEventListener("resize", changed);
      offEdge();
      ro?.disconnect();
    };
  }, [side, compact]);

  const { look, offsetsMs, showMs, layout, tags, rhythm, rate } = props;
  // Keep the same repeating demo clock across aid edits, starting in PREP at 2:30.
  const [anchor] = useState(() => Math.floor(utcNowMs() ?? Date.now()));
  const start = useCallback(
    (nowMs: number) => previewDemoStart(anchor, nowMs),
    [anchor],
  );

  const [measured, setMeasured] = useState(UNMEASURED);
  const measure = useCallback(() => {
    const slot = slotRef.current;
    const stage = stageRef.current;
    const box = fitRef.current?.firstElementChild as HTMLElement | null;
    if (!slot || !stage || !box) return;
    const face = layoutSize(box);
    const screen = (slot.ownerDocument.defaultView ?? window).screen;
    // The game is played in landscape, however a phone is held here.
    const long = Math.max(screen.width, screen.height);
    const short = Math.min(screen.width, screen.height);
    setMeasured((was) => {
      const now: Measured = {
        stageW: layoutSize(slot).w || was.stageW,
        sheetH: layoutSize(stage).h || was.sheetH,
        faceW: face.w ? face.w + hiddenWidth(box) : was.faceW,
        shownW: face.w || was.shownW,
        faceH: face.h || was.faceH,
        screenW: short ? long : was.screenW,
        screenH: short || was.screenH,
      };
      return (Object.keys(now) as (keyof Measured)[]).every(
        (key) => now[key] === was[key],
      )
        ? was
        : now;
    });
  }, []);
  useLayoutEffect(() => {
    if (typeof ResizeObserver !== "function") return;
    const ro = new ResizeObserver(measure);
    if (slotRef.current) ro.observe(slotRef.current);
    if (stageRef.current) ro.observe(stageRef.current);
    // The border box: rhythm aids grow the timer through its padding alone.
    const box = fitRef.current?.firstElementChild;
    if (box) ro.observe(box, { box: "border-box" });
    return () => ro.disconnect();
  }, [measure]);
  // Anything that changes the timer's box or the stage's place is measured
  // before it is painted.
  useLayoutEffect(measure, [
    measure,
    side,
    compact,
    look,
    offsetsMs,
    showMs,
    layout,
    tags,
    rhythm,
  ]);

  const pct = useShownScale(props.scalePct);
  const p = useSizeMotion(pct / 100, usePrefersReducedMotion());
  const { sheetH, ...room } = measured;
  const page = previewSize({ ...room, stageH: null, p });
  const g = compact
    ? previewSize({ ...room, stageH: sheetH, p })
    : pin
      ? previewSize({ ...room, stageW: pin.width, stageH: pin.height, p })
      : page;

  const surface = useMemo(
    () => (
      <TimerSurface
        kind="preview"
        battleStartUtcMs={start}
        offsetsMs={offsetsMs}
        showMs={showMs}
        fps={rate}
        look={look}
        layout={layout}
        tags={tags}
        rhythm={rhythm}
        fontPx={BASE_FONT}
      />
    ),
    [start, offsetsMs, showMs, rate, look, layout, tags, rhythm],
  );
  // The preview lays out at 100 %. A fixed pixel on the live highway
  // therefore occupies 100/pct pixels here, before the stage fits it.
  const highwayPixel =
    rhythm && rhythm[CFG.aids] & AID.HIGHWAY
      ? { "--hw-px": `${100 / pct}px` }
      : undefined;
  const stageStyle: CSSProperties = {
    ...(compact ? {} : { height: g.height }),
    ...(pin ? { top: pin.top, left: pin.left, width: pin.width } : {}),
  };
  return (
    <div
      ref={slotRef}
      className="stage-slot"
      style={compact ? undefined : { height: page.height }}
    >
      <div
        ref={stageRef}
        className="stage"
        data-strip={g.strip || undefined}
        data-pinned={pin ? "" : undefined}
        style={stageStyle}
      >
        <div
          ref={fitRef}
          className="stage-fit"
          style={{
            ...highwayPixel,
            transform: `translate(${g.centre.x}px, ${g.centre.y}px) translate(-50%, -50%) scale(${g.scale})`,
          }}
        >
          {surface}
        </div>
        <div
          className="stage-map"
          aria-hidden="true"
          style={{
            left: g.map.x,
            top: g.map.y,
            width: g.map.w,
            height: g.map.h,
          }}
        >
          <i
            style={{
              left: g.bar.x - g.map.x,
              top: g.bar.y - g.map.y,
              width: g.bar.w,
              height: g.bar.h,
            }}
          />
        </div>
        <span
          className="stage-meter num"
          style={
            g.strip
              ? {
                  left: g.map.x + g.map.w / 2,
                  top: g.map.y + g.map.h + 4,
                }
              : undefined
          }
        >
          {pct}%
          {props.rateLabel && (
            <>
              <span className="unit"> · </span>
              {/* the digits stay in the timer face, the words do not */}
              {props.rateLabel.split(/([0-9]+)/).map((part, i) =>
                i % 2 ? (
                  part
                ) : (
                  <span key={i} className="unit">
                    {part}
                  </span>
                ),
              )}
            </>
          )}
        </span>
        {!g.strip && (
          <span className="stage-caption" style={{ maxWidth: g.map.x - 24 }}>
            {props.caption}
          </span>
        )}
      </div>
    </div>
  );
}
