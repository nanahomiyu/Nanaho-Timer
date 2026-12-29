import { useLayoutEffect, useRef } from "react";
import { setTopEdge } from "../lib/topEdge";

/** Changes that are not saved: stands at the top edge, in view from any scroll
 * position, and takes its height off it. */
export function TopNotice({ text }: { text: string | undefined }) {
  const ref = useRef<HTMLParagraphElement>(null);
  useLayoutEffect(() => {
    const el = ref.current!;
    const measure = () => setTopEdge(Math.ceil(el.offsetHeight));
    const size = new ResizeObserver(measure);
    size.observe(el, { box: "border-box" });
    measure();
    return () => {
      size.disconnect();
      setTopEdge(0);
    };
  }, []);
  return (
    // aria-live, said again: an open dialog hides everything else but such.
    <p ref={ref} className="top-notice" role="alert" aria-live="assertive">
      {text}
    </p>
  );
}
