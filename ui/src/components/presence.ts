/**
 * Enter / leave state for anything that animates in and out (disclosure
 * bodies, popovers).
 *
 *  - `mounted`: render the element (true while open and while leaving).
 *  - `shown`: the open styles. It flips one style pass AFTER the element is
 *    rendered: the layout effect forces a style flush on the closed state
 *    first, so the browser always has a "from" value and the transition
 *    runs. Flipping both in one pass skipped the open
 *    animation entirely.
 *  - `settled`: open and the enter transition finished (a disclosure body
 *    stops clipping its children, so focus and selection rings show).
 *
 * `ms` is the longest transition of the element (enter or leave).
 */
import { useLayoutEffect, useRef, useState, type RefObject } from "react";

export function usePresence<T extends HTMLElement>(
  open: boolean,
  ms: number,
): {
  ref: RefObject<T | null>;
  mounted: boolean;
  shown: boolean;
  settled: boolean;
} {
  const ref = useRef<T | null>(null);
  const [mounted, setMounted] = useState(open);
  const [shown, setShown] = useState(open);
  const [settled, setSettled] = useState(open);

  useLayoutEffect(() => {
    if (open) {
      if (!mounted) {
        setMounted(true);
        return;
      }
      if (!shown) {
        // Commit the closed styles of the freshly rendered element before
        // the open ones (see above).
        void ref.current?.getBoundingClientRect();
        setShown(true);
        return;
      }
      const t = window.setTimeout(() => setSettled(true), ms);
      return () => window.clearTimeout(t);
    }
    setSettled(false);
    setShown(false);
    if (!mounted) return;
    const t = window.setTimeout(() => setMounted(false), ms);
    return () => window.clearTimeout(t);
  }, [open, mounted, shown, ms]);

  return { ref, mounted, shown: open && shown, settled: open && settled };
}
