/**
 * How the preview follows the size: a drag, a key or a stepper in the same
 * frame; a jump (a tap on the track, a typed value, a preset) in one short
 * eased move. Another jump takes it over where it stands; a step ends it.
 */
import { useEffect, useLayoutEffect, useRef, useState } from "react";

const JUMP = 0.1;
const JUMP_MS = 180;
/** A press that moved this far is a drag. */
const DRAG_PX = 2;

/** cubic-bezier(0.2, 0, 0, 1). */
export function sizeEase(x: number): number {
  if (x <= 0) return 0;
  if (x >= 1) return 1;
  let lo = 0;
  let hi = 1;
  for (let i = 0; i < 24; i++) {
    const t = (lo + hi) / 2;
    if (0.6 * (1 - t) * (1 - t) * t + t * t * t < x) lo = t;
    else hi = t;
  }
  return 3 * (1 - lo) * lo * lo + lo * lo * lo;
}

/** The factor to draw for `target` now. */
export function useSizeMotion(target: number, instant: boolean): number {
  const [moving, setMoving] = useState<number | null>(null);
  const drawn = useRef(target);
  const last = useRef(target);
  const dragging = useRef(false);

  useEffect(() => {
    let from: number | null = null;
    const down = (e: PointerEvent) => {
      const slider = (e.target as Element | null)?.closest?.(".scale-slider");
      from = slider ? e.clientX : null;
      dragging.current = false;
    };
    const move = (e: PointerEvent) => {
      if (from !== null && Math.abs(e.clientX - from) > DRAG_PX)
        dragging.current = true;
    };
    const up = () => {
      from = null;
      dragging.current = false;
    };
    document.addEventListener("pointerdown", down, true);
    document.addEventListener("pointermove", move, true);
    document.addEventListener("pointerup", up, true);
    document.addEventListener("pointercancel", up, true);
    return () => {
      document.removeEventListener("pointerdown", down, true);
      document.removeEventListener("pointermove", move, true);
      document.removeEventListener("pointerup", up, true);
      document.removeEventListener("pointercancel", up, true);
    };
  }, []);

  // Before paint: a jump's first frame still shows where it starts.
  useLayoutEffect(() => {
    const from = drawn.current;
    // The size of the input, not what is left of a jump that still runs.
    const step = Math.abs(target - last.current);
    last.current = target;
    if (instant || dragging.current || step <= JUMP + 1e-9) {
      setMoving(null);
      return;
    }
    setMoving(from);
    let start: number | null = null;
    let raf = requestAnimationFrame(function frame(now) {
      start ??= now;
      const x = (now - start) / JUMP_MS;
      setMoving(x < 1 ? from + (target - from) * sizeEase(x) : null);
      if (x < 1) raf = requestAnimationFrame(frame);
    });
    return () => cancelAnimationFrame(raf);
  }, [target, instant]);

  const now = moving ?? target;
  useLayoutEffect(() => {
    drawn.current = now;
  }, [now]);
  return now;
}
