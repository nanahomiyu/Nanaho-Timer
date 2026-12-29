import { dragged } from "@nanaho/shared/mascot";
import {
  figureRegion,
  type MascotManifest,
  type TapRegion,
} from "./mascotModel";

/** The SVG silhouette owns every pointer hit inside her outline at every width;
 * the original pointer stream decides whether a press was a tap without
 * blocking scrolls or forwarding events to controls behind her. */
export function watchFigureTaps(
  root: HTMLElement,
  box: MascotManifest["box"],
  tap: (region: TapRegion) => void,
  resolve?: (u: number, v: number) => TapRegion | null,
): () => void {
  const hitSvg = () => root.querySelector<SVGSVGElement>(".mascot-hit");
  const silhouette = () => root.querySelector(".mascot-hit path");
  let down: PointerEvent | null = null;

  function onFigure(target: EventTarget | null): boolean {
    const path = silhouette();
    return path !== null && target === path;
  }

  function region(e: PointerEvent) {
    const svg = hitSvg();
    const sr = svg?.getBoundingClientRect();
    const r =
      sr && sr.width > 0 && sr.height > 0 ? sr : root.getBoundingClientRect();
    if (!(r.width > 0 && r.height > 0)) return null;
    const u = (e.clientX - r.left) / r.width;
    const v = (e.clientY - r.top) / r.height;
    return resolve ? resolve(u, v) : figureRegion(box, u, v);
  }

  function cancel() {
    down = null;
  }

  function primary(e: PointerEvent) {
    return e.isPrimary && e.button === 0 && !e.defaultPrevented;
  }

  function start(e: PointerEvent) {
    down = primary(e) && onFigure(e.target) && region(e) ? e : null;
  }

  function move(e: PointerEvent) {
    if (down?.pointerId === e.pointerId && dragged(down, e)) down = null;
  }

  function end(e: PointerEvent) {
    const origin = down;
    down = null;
    if (
      !origin ||
      origin.pointerId !== e.pointerId ||
      !primary(e) ||
      dragged(origin, e)
    )
      return;
    // Touch has implicit capture: e.target may still be the element at down.
    const part = region(e);
    if (part && onFigure(document.elementFromPoint(e.clientX, e.clientY)))
      tap(part);
  }

  document.addEventListener("pointerdown", start, { passive: true });
  document.addEventListener("pointermove", move, { passive: true });
  document.addEventListener("pointerup", end, { passive: true });
  document.addEventListener("pointercancel", cancel, { passive: true });
  document.addEventListener("scroll", cancel, { capture: true, passive: true });
  document.documentElement.addEventListener("pointerleave", cancel);
  window.addEventListener("blur", cancel);
  return () => {
    document.removeEventListener("pointerdown", start);
    document.removeEventListener("pointermove", move);
    document.removeEventListener("pointerup", end);
    document.removeEventListener("pointercancel", cancel);
    document.removeEventListener("scroll", cancel, true);
    document.documentElement.removeEventListener("pointerleave", cancel);
    window.removeEventListener("blur", cancel);
    cancel();
  };
}
