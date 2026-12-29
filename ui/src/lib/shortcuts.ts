/**
 * Setup shows the start and stop shortcuts on the action button.
 *
 *  - Return starts the floating timer, Escape stops it; Cmd / Ctrl + .
 *    stops it too (the Mac "cancel" chord, also free on Windows / Linux).
 *  - Only from the page itself: never while a control has focus (a focused
 *    button, field, switch or dropdown keeps its own Return / Escape), never
 *    while a menu, sheet or dialog is open or another handler took the key
 *    first, and never for a key an IME is composing with. The stop chord
 *    also works from a focused button or switch (a click leaves the focus
 *    there), never from a text field (an IME's punctuation toggle).
 *  - The Stop button itself (`data-overlay-stop`) shows Escape as its key, so
 *    Escape works while it has the focus the Start click left there.
 */
export type ShortcutAction = "start" | "stop" | null;

export interface ShortcutKey {
  key: string;
  ctrlKey: boolean;
  metaKey: boolean;
  altKey: boolean;
  shiftKey: boolean;
  defaultPrevented: boolean;
  repeat?: boolean;
  isComposing?: boolean;
  keyCode?: number;
}

/** A key an IME takes while it composes (229: the engines that do not set
 * `isComposing` on keydown). */
export const imeKey = (e: Pick<ShortcutKey, "isComposing" | "keyCode">) =>
  e.isComposing === true || e.keyCode === 229;

/** Escape pressed on its own, not yet taken by anything: no modifier, not a
 * held key's repeat, not a key an IME composes with. */
export const plainEscape = (e: ShortcutKey) =>
  e.key === "Escape" &&
  !e.defaultPrevented &&
  !e.repeat &&
  !imeKey(e) &&
  !(e.ctrlKey || e.metaKey || e.altKey || e.shiftKey);

/** Elements that own Return / Escape themselves. */
const OWNS_KEYS =
  'input, textarea, select, button, a[href], [contenteditable=""], [contenteditable="true"], ' +
  '[role="button"], [role="combobox"], [role="listbox"], [role="option"], [role="menu"], ' +
  '[role="menuitem"], [role="menuitemradio"], [role="switch"], [role="radio"], ' +
  '[role="menuitemcheckbox"], [role="spinbutton"], [role="slider"], [role="dialog"], ' +
  '[role="alertdialog"], [aria-modal="true"], .pop';

/** Elements that take typed text, the stop chord included. */
const TAKES_TEXT =
  'input:not([type="checkbox"]):not([type="radio"]):not([type="range"]), textarea, select, ' +
  '[contenteditable=""], [contenteditable="true"], [role="combobox"], [role="spinbutton"], ' +
  '[role="dialog"], [role="alertdialog"], [aria-modal="true"], .pop';

export function overlayShortcut(
  e: ShortcutKey,
  target: Element | null,
  overlayActive: boolean,
  blocked: boolean,
): ShortcutAction {
  if (e.defaultPrevented || e.repeat || blocked || imeKey(e)) return null;
  const chord = (e.ctrlKey || e.metaKey) && !e.altKey && !e.shiftKey;
  if (chord && e.key === ".")
    return overlayActive && !target?.closest?.(TAKES_TEXT) ? "stop" : null;
  if (e.ctrlKey || e.metaKey || e.altKey || e.shiftKey) return null;
  if (
    e.key === "Escape" &&
    overlayActive &&
    target?.closest?.("[data-overlay-stop]")
  )
    return "stop";
  if (target?.closest?.(OWNS_KEYS)) return null;
  if (e.key === "Enter") return overlayActive ? null : "start";
  if (e.key === "Escape") return overlayActive ? "stop" : null;
  return null;
}

/** Every box that holds the keyboard: the layers' dialogs and the browser's
 * own (Practice and its questions). */
export const DIALOG = 'dialog[open], [role="dialog"], [role="alertdialog"]';

const held = new Set<symbol>();
const watchers = new Set<() => void>();

const SCROLL_KEYS = [
  " ",
  "ArrowUp",
  "ArrowDown",
  "ArrowLeft",
  "ArrowRight",
  "PageUp",
  "PageDown",
  "Home",
  "End",
];

/** The page behind an open layer keeps its scrollbar (global.css), so a key
 * that nothing in the layer takes would scroll it. */
function holdPage(e: KeyboardEvent): void {
  if (e.defaultPrevented || !SCROLL_KEYS.includes(e.key)) return;
  const target = e.target instanceof Element ? e.target : null;
  if (target?.closest("input, textarea, select, [contenteditable]")) return;
  if (e.key === " " && target?.closest("button, a, [role]:not([role$=dialog])"))
    return;
  for (let n = target; n && n !== document.body; n = n.parentElement)
    if (
      n.scrollHeight > n.clientHeight &&
      /auto|scroll/.test(getComputedStyle(n).overflowY)
    )
      return;
  e.preventDefault();
}

/** A layer reports itself open; the returned function reports it closed. */
export function holdSurface(): () => void {
  const layer = Symbol();
  if (!held.size) window.addEventListener("keydown", holdPage);
  held.add(layer);
  watchers.forEach((tell) => tell());
  return () => {
    held.delete(layer);
    if (!held.size) window.removeEventListener("keydown", holdPage);
    watchers.forEach((tell) => tell());
  };
}

/** How many layers report themselves open, and word of every change. */
export const heldSurfaces = (): number => held.size;
export function watchSurfaces(tell: () => void): () => void {
  watchers.add(tell);
  return () => void watchers.delete(tell);
}

/** A menu, list, sheet or dialog is open: the page's shortcuts wait for it to
 * close. The query
 * covers a layer that is still leaving the screen and native dialogs. */
export function surfaceOpen(doc: Document = document): boolean {
  return (
    held.size > 0 ||
    doc.documentElement.hasAttribute("data-sheet-open") ||
    doc.querySelector(`${DIALOG}, [role="listbox"], [role="menu"], .pop`) !==
      null
  );
}

/** How often a wait looks again (a layer may be one no hook reports). */
const SURFACE_POLL_MS = 50;

/** Resolves once `blocked` is false, at once when it already is. */
export async function whenClear(
  blocked: () => boolean = surfaceOpen,
): Promise<void> {
  while (blocked())
    await new Promise((done) => setTimeout(done, SURFACE_POLL_MS));
}
