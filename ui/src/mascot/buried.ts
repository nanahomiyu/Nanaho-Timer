import { useEffect, useState } from "react";

/** Every layer that can lie over the setup screen. */
const PANELS = ".sheet-panel, .pop, .modal";

/**
 * An open layer lies over the whole of her canvas (a phone's tall sheet):
 * nothing of her can be seen, so nothing of her is drawn. A panel slides in,
 * so it is measured again as it arrives; while any of her shows, dimmed or
 * not, she lives on. `surfaces`: how many layers are open; `here`: her canvas
 * is mounted (she may arrive behind an open one).
 */
export function useBuried(surfaces: number, here: boolean): boolean {
  const [buried, setBuried] = useState(false);
  useEffect(() => {
    const panels = surfaces ? [...document.querySelectorAll(PANELS)] : [];
    const her = here ? document.querySelector(".mascot-canvas") : null;
    if (!panels.length || !her) return;
    const measure = () => {
      const h = her.getBoundingClientRect();
      // What shows of her ends at the page's own edge: a classic scrollbar
      // is inside innerWidth, not inside clientWidth.
      const right = Math.min(h.right, document.documentElement.clientWidth);
      const bottom = Math.min(h.bottom, innerHeight);
      setBuried(
        panels.some((panel) => {
          const p = panel.getBoundingClientRect();
          return (
            p.left <= h.left &&
            p.right >= right &&
            p.top <= h.top &&
            p.bottom >= bottom
          );
        }),
      );
    };
    measure();
    const ro = new ResizeObserver(measure);
    for (const el of [her, ...panels]) ro.observe(el);
    for (const p of panels) p.addEventListener("animationend", measure);
    window.addEventListener("resize", measure);
    return () => {
      ro.disconnect();
      for (const p of panels) p.removeEventListener("animationend", measure);
      window.removeEventListener("resize", measure);
      setBuried(false);
    };
  }, [surfaces, here]);
  return buried;
}
