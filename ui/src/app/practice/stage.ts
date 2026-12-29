import {
  useLayoutEffect,
  useMemo,
  useState,
  type CSSProperties,
  type RefObject,
} from "react";
import {
  practiceLayout,
  type PracticeLayout,
  type Rect,
} from "@nanaho/shared/practice";

/** An element's place on the stage. */
export const place = (r: Rect): CSSProperties => ({
  left: r.x,
  top: r.y,
  width: r.w,
  height: r.h,
});

interface Stage {
  w: number;
  h: number;
  left: number;
  right: number;
  top: number;
  bottom: number;
}
const same = <T extends object>(a: T | null, b: T) =>
  a !== null && (Object.keys(b) as (keyof T)[]).every((k) => a[k] === b[k]);

/** The scene's places for the stage as it is now. `probe` fills the stage and
 * has the browser's safe-area insets as its padding (play.css). The bottom one
 * is a home indicator: no bar of a browser lies on the page. */
export function useLayout(
  probe: RefObject<HTMLElement | null>,
  timer: Rect | null,
): PracticeLayout {
  const [stage, setStage] = useState<Stage>(() => ({
    w: window.innerWidth,
    h: window.innerHeight,
    left: 0,
    right: 0,
    top: 0,
    bottom: 0,
  }));
  useLayoutEffect(() => {
    const el = probe.current!;
    const measure = () => {
      const { clientWidth: w, clientHeight: h } = el;
      if (!w || !h) return;
      const css = getComputedStyle(el);
      const next = {
        w,
        h,
        left: parseFloat(css.paddingLeft) || 0,
        right: parseFloat(css.paddingRight) || 0,
        top: parseFloat(css.paddingTop) || 0,
        bottom: parseFloat(css.paddingBottom) || 0,
      };
      setStage((now) => (same(now, next) ? now : next));
    };
    measure();
    const ro = new ResizeObserver(measure);
    ro.observe(el);
    // Turned half around, the size stays and the cutout changes sides.
    const turn = window.screen.orientation as ScreenOrientation | undefined;
    turn?.addEventListener?.("change", measure);
    return () => {
      ro.disconnect();
      turn?.removeEventListener?.("change", measure);
    };
  }, [probe]);
  return useMemo(() => {
    const { w, h, left, right, top, bottom } = stage;
    const insets = { left, right, top, bottom: 0, indicator: bottom };
    return practiceLayout(w, h, insets, timer);
  }, [stage, timer]);
}

/** Where the timer rests; the same box again changes nothing. */
export function useRest(): [Rect | null, (box: Rect) => void] {
  const [timer, setTimer] = useState<Rect | null>(null);
  const [rest] = useState(
    () => (box: Rect) => setTimer((now) => (same(now, box) ? now : box)),
  );
  return [timer, rest];
}
