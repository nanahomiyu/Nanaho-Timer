/**
 * What the floating layers share (Modal, Sheet, Select, the menus,
 * the guide): where a nested layer mounts, when Escape and a backdrop press
 * may close one, and where the focus goes back to. Radix owns the focus
 * scope, the layer order and the placement.
 */
import {
  createContext,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  useSyncExternalStore,
  type PointerEvent as ReactPointerEvent,
  type MouseEvent as ReactMouseEvent,
} from "react";
import {
  DIALOG,
  heldSurfaces,
  holdSurface,
  imeKey,
  watchSurfaces,
} from "../lib/shortcuts";

/** The active modal's content: a list opened from inside it mounts there. */
export const PortalHost = createContext<HTMLElement | null>(null);

const PHONE = "(max-width: 599.98px)";

/** Phone width: a dropdown is a bottom sheet over a scrim. */
export function usePhone(): boolean {
  const [phone, setPhone] = useState(
    () => window.matchMedia?.(PHONE).matches ?? false,
  );
  useEffect(() => {
    const mq = window.matchMedia?.(PHONE);
    if (!mq) return;
    const on = () => setPhone(mq.matches);
    mq.addEventListener("change", on);
    return () => mq.removeEventListener("change", on);
  }, []);
  return phone;
}

/** Counts this layer as open for the window shortcuts. `sheet`: also hold
 * the page behind a phone sheet still (global.css `data-sheet-open`). */
export function useSurface(open: boolean, sheet = false): void {
  useLayoutEffect(() => (open ? holdSurface() : undefined), [open]);
  useLayoutEffect(() => {
    if (!open || !sheet) return;
    const root = document.documentElement;
    root.setAttribute("data-sheet-open", "");
    return () => root.removeAttribute("data-sheet-open");
  }, [open, sheet]);
}

/** How many layers are open over the page now (0: none). */
export const useOpenSurfaces = (): number =>
  useSyncExternalStore(watchSurfaces, heldSurfaces);

/* ------------------------------------------------------------- Escape */

/** An edit Escape takes back before it may close anything. */
interface Draft {
  /** The key is this draft's (its field has the focus, its drag is live). */
  owns: (target: EventTarget | null) => boolean;
  /** Restore the saved value; false when there was nothing to take back. */
  cancel: () => boolean;
}

const drafts = new Set<{ current: Draft }>();

/** Registers an edit in progress for as long as the control is mounted. */
export function useDraft(draft: Draft): void {
  const latest = useRef(draft);
  latest.current = draft;
  useEffect(() => {
    drafts.add(latest);
    return () => void drafts.delete(latest);
  }, []);
}

/** Takes back the edit that owns this key, if there is one. */
export function cancelDraft(target: EventTarget | null): boolean {
  return [...drafts]
    .reverse()
    .some(({ current: d }) => d.owns(target) && d.cancel());
}

const TEXT_FIELD =
  'textarea, input:not([type="radio"]):not([type="checkbox"]):not([type="color"])';

/**
 * Whether this Escape closes the active layer. Held, modified and composing
 * keys never do. An edit in progress takes the key first and `leaveField`
 * lets a focused field take it too (the wizard, where Escape means Skip).
 */
export function escapeCloses(e: KeyboardEvent, leaveField = false): boolean {
  if (imeKey(e) || e.repeat) return false;
  if (e.ctrlKey || e.metaKey || e.altKey || e.shiftKey) return false;
  const field =
    e.target instanceof HTMLElement && e.target.matches(TEXT_FIELD)
      ? e.target
      : null;
  if (cancelDraft(e.target)) {
    field?.blur();
    return false;
  }
  if (!field || !leaveField) return true;
  field.blur();
  return false;
}

/* ----------------------------------------------------------- backdrop */

/** A press that wandered further than this was a drag. */
const DRAG_PX = 10;

/**
 * Closes a layer from its backdrop: only a primary, unmodified press that
 * starts and ends on the backdrop itself, with one pointer and no drag. It
 * acts on the click, so nothing behind the backdrop ever receives one.
 */
export function useBackdropPress(onPress: () => void) {
  const press = useRef<{ id: number; x: number; y: number } | null>(null);
  const done = useRef(false);
  const drop = () => {
    press.current = null;
    done.current = false;
  };
  const moved = (e: ReactPointerEvent) =>
    press.current !== null &&
    Math.hypot(e.clientX - press.current.x, e.clientY - press.current.y) >
      DRAG_PX;
  return {
    onPointerDown(e: ReactPointerEvent) {
      const alone = press.current === null;
      drop();
      if (
        alone &&
        e.target === e.currentTarget &&
        e.isPrimary &&
        e.button === 0 &&
        !(e.ctrlKey || e.metaKey || e.altKey || e.shiftKey)
      )
        press.current = { id: e.pointerId, x: e.clientX, y: e.clientY };
    },
    onPointerMove(e: ReactPointerEvent) {
      if (e.pointerId === press.current?.id && moved(e)) drop();
    },
    onPointerUp(e: ReactPointerEvent) {
      done.current =
        e.pointerId === press.current?.id &&
        e.target === e.currentTarget &&
        !moved(e);
      press.current = null;
    },
    onPointerCancel: drop,
    onClick(e: ReactMouseEvent) {
      const ok = done.current && e.target === e.currentTarget;
      drop();
      if (e.target === e.currentTarget) e.stopPropagation();
      if (ok) onPress();
    },
  };
}

/* -------------------------------------------------------------- focus */

/** The control each open menu came from. */
const menuSource = new WeakMap<Element, HTMLElement>();

export function setMenuSource(menu: Element, source: HTMLElement): void {
  menuSource.set(menu, source);
}

/** Where a layer opening now returns the focus: the focused control, or the
 * source of the menu it was chosen from (the menu itself is about to go). */
export function focusOrigin(): HTMLElement | null {
  const active = document.activeElement;
  if (!(active instanceof HTMLElement) || active === document.body) return null;
  const menu = active.closest('[role="menu"]');
  return (menu && menuSource.get(menu)) ?? active;
}

/** Gives the focus back without scrolling, unless it already moved on. */
export function returnFocus(
  to: HTMLElement | null | undefined,
  from: EventTarget | null,
): void {
  const active = document.activeElement;
  const elsewhere =
    active !== null &&
    active !== document.body &&
    !(from instanceof Node && from.contains(active));
  if (!elsewhere && to?.isConnected) to.focus({ preventScroll: true });
}

const TABBABLE = "button, input, select, textarea, a[href], [tabindex]";

const takesFocus = (el: HTMLElement) =>
  el.isConnected &&
  el.tabIndex >= 0 &&
  !el.matches(":disabled, [data-radix-focus-guard]") &&
  !el.closest("[inert], [hidden], .pop") &&
  (el.checkVisibility?.() ?? true);

/** Where a control stands: what holds it, inside out, and the controls there. */
export interface FocusPlace {
  origin: HTMLElement;
  holders: HTMLElement[];
  controls: HTMLElement[];
}

export function focusPlace(origin: HTMLElement): FocusPlace {
  const holders: HTMLElement[] = [];
  const top = origin.closest(DIALOG) ?? document.body;
  for (let el = origin.parentElement; el; el = el.parentElement) {
    holders.push(el);
    if (el === top) break;
  }
  const controls = [
    ...(holders.at(-1)?.querySelectorAll<HTMLElement>(TABBABLE) ?? []),
  ];
  return { origin, holders, controls };
}

/** The place's own control, or the nearest one to it in the closest holder
 * that still has any to offer. */
function nearestControl(place: FocusPlace): HTMLElement | null {
  const { origin, holders, controls } = place;
  if (takesFocus(origin)) return origin;
  const at = controls.indexOf(origin);
  const far = (el: HTMLElement) => {
    const i = controls.indexOf(el);
    return i < 0 ? controls.length : Math.abs(i - at);
  };
  for (const holder of holders) {
    if (!holder.isConnected) continue;
    const near = [...holder.querySelectorAll<HTMLElement>(TABBABLE)]
      .filter(takesFocus)
      .sort((a, b) => far(a) - far(b))[0];
    if (near) return near;
  }
  return null;
}

/** Gives the focus back to a place, and moves it on if what the dialog was
 * answered takes the control away: that arrives later, from the host. It
 * watches until the next input or until the focus goes elsewhere. */
export function returnFocusTo(place: FocusPlace, from: EventTarget | null) {
  let at = nearestControl(place);
  returnFocus(at, from);
  if (!at || document.activeElement !== at) return;
  const watch = new MutationObserver(() => {
    if (at && takesFocus(at)) return;
    const active = document.activeElement;
    if (active !== at && active !== document.body) return stop();
    at = nearestControl(place);
    at?.focus({ preventScroll: true });
  });
  const inputs = ["pointerdown", "keydown"] as const;
  const stop = () => {
    watch.disconnect();
    for (const type of inputs) window.removeEventListener(type, stop, true);
  };
  for (const type of inputs) window.addEventListener(type, stop, true);
  watch.observe(document.body, {
    subtree: true,
    childList: true,
    attributeFilter: ["disabled", "hidden", "inert", "tabindex"],
  });
}

/** Tab out of a list: on to the control after (or before) its trigger,
 * wrapping inside the dialog that holds it. */
export function moveFocusFrom(trigger: HTMLElement, back: boolean): void {
  const dialog = trigger.closest<HTMLElement>(DIALOG);
  const stops = Array.from(
    (dialog ?? document.body).querySelectorAll<HTMLElement>(TABBABLE),
  ).filter((el) => el === trigger || takesFocus(el));
  const to = stops.indexOf(trigger) + (back ? -1 : 1);
  const next = stops[to] ?? (dialog ? stops.at(back ? -1 : 0) : trigger);
  (next ?? trigger).focus();
}
