/**
 * Calls `onChange` when the page's device pixel ratio changes (a move between
 * a 1x and a 2x monitor, a page zoom). A canvas needs it beside its
 * ResizeObserver, which says nothing while the CSS size stays the same. A
 * resolution query matches one ratio only, so each change arms the next one.
 */
export function watchDpr(
  onChange: () => void,
  view: Window = window,
): () => void {
  let stop = () => {};
  const arm = () => {
    if (typeof view.matchMedia !== "function") return;
    const ratio = view.devicePixelRatio || 1;
    // WebKit before 16 knows its own feature only.
    const query = view.matchMedia(
      `(resolution: ${ratio}dppx), (-webkit-device-pixel-ratio: ${ratio})`,
    );
    const changed = () => {
      stop();
      arm();
      onChange();
    };
    query.addEventListener("change", changed);
    stop = () => query.removeEventListener("change", changed);
  };
  arm();
  return () => stop();
}
