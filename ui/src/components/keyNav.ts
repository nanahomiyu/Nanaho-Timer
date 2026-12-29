import { DIALOG } from "../lib/shortcuts";

/**
 * Whether the keyboard is moving the focus: `data-keys` on <html>, which the
 * one focus ring in global.css asks for. A press, a tap or the wheel takes it
 * off, so a control that was clicked, or that gets its focus back from a
 * closed layer, never shows a ring; so does leaving the window or the tab.
 */
const MOVES = /^(?:Tab|Arrow(?:Up|Down|Left|Right)|Home|End|PageUp|PageDown)$/;
const CARET = /^(?:Arrow|Home$|End$)/;
const TEXT =
  'textarea, input:not([type="radio"]):not([type="checkbox"]):not([type="color"]):not([role="spinbutton"])';

const STOPS = "a[href], button, input, textarea, [tabindex]";

/** Safari walks the buttons with Option + Tab, which the dialogs' own focus
 * loop does not know: past the last stop the focus would leave the box. */
function wrapOptionTab(e: KeyboardEvent) {
  if (e.key !== "Tab" || !e.altKey || e.ctrlKey || e.metaKey) return;
  const at = e.target as HTMLElement;
  const box = at.closest?.(DIALOG);
  if (!box) return;
  const stops = [...box.querySelectorAll<HTMLElement>(STOPS)].filter(
    (el) =>
      el.tabIndex >= 0 &&
      !el.matches(":disabled, [inert] *") &&
      el.getClientRects().length > 0 &&
      getComputedStyle(el).visibility !== "hidden",
  );
  const beyond = e.shiftKey
    ? Node.DOCUMENT_POSITION_FOLLOWING
    : Node.DOCUMENT_POSITION_PRECEDING;
  if (stops.some((el) => el.compareDocumentPosition(at) & beyond)) return;
  e.preventDefault();
  stops.at(e.shiftKey ? -1 : 0)?.focus();
}

export function trackKeyNav(): () => void {
  const root = document.documentElement;
  const off = new AbortController();
  const stop = () => root.removeAttribute("data-keys");
  const on = { capture: true, passive: true, signal: off.signal };
  window.addEventListener("keydown", wrapOptionTab, {
    capture: true,
    signal: off.signal,
  });
  window.addEventListener(
    "keydown",
    (e) => {
      if (e.ctrlKey || e.metaKey || !MOVES.test(e.key)) return;
      // Safari walks the buttons with Option + Tab.
      if (e.altKey && e.key !== "Tab") return;
      // These move the caret there, not the focus.
      if (
        CARET.test(e.key) &&
        e.target instanceof Element &&
        e.target.matches(TEXT)
      )
        return;
      root.toggleAttribute("data-keys", true);
    },
    on,
  );
  for (const type of ["pointerdown", "wheel"] as const)
    window.addEventListener(type, stop, on);
  // Not in the capture phase: there every control's own blur passes too.
  window.addEventListener("blur", stop, { signal: off.signal });
  document.addEventListener("visibilitychange", stop, { signal: off.signal });
  return () => {
    off.abort();
    stop();
  };
}
