import { flushSync } from "react-dom";

/**
 * Pointer-press rules installed once per window (`main.tsx`):
 *
 * 1. A press that starts on a button counts for that button. Pressing one
 *    while a text field has the focus would take the focus at once, and what
 *    the field then saves can grow the page (the preview gets its offsets)
 *    and move the button away before the release: no click comes, the field's
 *    old value stays. So the field keeps the focus for as long as the button
 *    is held, and saves right before the click, which still finds the button
 *    in its place. A press that slides off the button is no press: the field
 *    goes on.
 *
 * 2. After a control that turns into its opposite (`data-pointer-toggle`:
 *    Start / Stop, the floating timer's Stop, show / hide Nanaho, her voice,
 *    and Apply / Undo) is activated by mouse, pen or touch, Enter and Space
 *    do nothing (both keydown and keyup, including through the page-level
 *    Start shortcut) until the user moves focus by keyboard, presses
 *    somewhere else, or types in a field. An aborted, cancelled or
 *    released-elsewhere press leaves no trace, and a non-pointer activation
 *    (keyboard / screen reader, detail 0) always works.
 */
const FIELD =
  'textarea, input:not([type="radio"]):not([type="checkbox"]):not([type="color"]):not([type="range"]), [contenteditable=""], [contenteditable="true"]';
const TOGGLE = "[data-pointer-toggle]";
const NAV_KEY = /^(?:Tab|Arrow(?:Up|Down|Left|Right)|Home|End)$/;

/** The button a press lands on, by itself or by its row's label. */
function buttonAt(target: EventTarget | null): HTMLElement | null {
  if (!(target instanceof Element)) return null;
  const hit = target.closest<HTMLElement>("button, a[href], label");
  const button = hit instanceof HTMLLabelElement ? hit.control : hit;
  return button?.matches(FIELD) ? null : button;
}

function toggleAt(target: EventTarget | null): HTMLElement | null {
  return target instanceof Element ? target.closest<HTMLElement>(TOGGLE) : null;
}

const isToggleKey = (e: KeyboardEvent) =>
  !(e.ctrlKey || e.metaKey || e.altKey) && (e.key === "Enter" || e.key === " ");

export function trackPresses(): () => void {
  const off = new AbortController();
  let held: { field: HTMLElement; button: HTMLElement } | null = null;
  /** Toggle currently pressed by a primary pointer; cleared on abort/release elsewhere. */
  let pointerToggle: HTMLElement | null = null;
  /** Toggle activated by a pointer click; survives focus returning to the same control. */
  let armed: HTMLElement | null = null;
  /** True while a keyboard navigation key (Tab / arrows) is held; cleared on keyup, pointer press, or window blur. */
  let kbNav = false;
  /** Blocks Chromium's synthetic detail-0 click on keyup while `:active` lingers after touch,
   *  scoped strictly to the pressed toggle control. */
  let suppressKeyClickTarget: HTMLElement | null = null;
  const clearPointer = () => {
    pointerToggle = null;
  };
  const onBlur = () => {
    pointerToggle = null;
    kbNav = false;
  };

  window.addEventListener(
    "pointerdown",
    (e) => {
      kbNav = false;
      if (e.pointerType === "mouse" && e.button !== 0) {
        armed = null;
        pointerToggle = null;
        return;
      }
      const toggle = toggleAt(e.target);
      if (!toggle) {
        armed = null;
        pointerToggle = null;
      } else {
        pointerToggle = toggle;
      }
    },
    { capture: true, signal: off.signal },
  );
  window.addEventListener(
    "pointerup",
    (e) => {
      if (pointerToggle && toggleAt(e.target) !== pointerToggle)
        pointerToggle = null;
    },
    { capture: true, signal: off.signal },
  );
  window.addEventListener("pointercancel", clearPointer, {
    capture: true,
    signal: off.signal,
  });
  window.addEventListener("blur", onBlur, { signal: off.signal });
  window.addEventListener(
    "focusin",
    (e) => {
      if (kbNav) {
        armed = null;
        kbNav = false;
        return;
      }
      if (e.target instanceof Node) {
        if (pointerToggle?.contains(e.target)) return;
        if (armed?.contains(e.target)) return;
      }
      armed = null;
    },
    { capture: true, signal: off.signal },
  );
  window.addEventListener(
    "input",
    () => {
      armed = null;
      kbNav = false;
    },
    { capture: true, signal: off.signal },
  );
  window.addEventListener(
    "keydown",
    (e) => {
      pointerToggle = null;
      if (!armed) return;
      const target = e.target instanceof Element ? e.target : null;
      if (target?.matches(FIELD)) {
        armed = null;
        kbNav = false;
        return;
      }
      if (NAV_KEY.test(e.key)) {
        kbNav = true;
        return;
      }
      if (isToggleKey(e)) {
        e.preventDefault();
        e.stopImmediatePropagation();
      }
    },
    { capture: true, signal: off.signal },
  );
  window.addEventListener(
    "keyup",
    (e) => {
      if (NAV_KEY.test(e.key)) {
        kbNav = false;
        return;
      }
      if (!armed) return;
      const target = e.target instanceof Element ? e.target : null;
      if (target?.matches(FIELD)) {
        armed = null;
        return;
      }
      if (isToggleKey(e)) {
        e.preventDefault();
        e.stopImmediatePropagation();
        const blocked = armed;
        suppressKeyClickTarget = blocked;
        queueMicrotask(() => {
          if (suppressKeyClickTarget === blocked) suppressKeyClickTarget = null;
        });
      }
    },
    { capture: true, signal: off.signal },
  );

  // Not in the capture phase: a control that keeps the focus itself is done.
  document.addEventListener(
    "mousedown",
    (e) => {
      held = null;
      const field = document.activeElement;
      if (e.button !== 0 || e.defaultPrevented) return;
      if (!(field instanceof HTMLElement) || !field.matches(FIELD)) return;
      const button = buttonAt(e.target);
      if (!button) return;
      e.preventDefault();
      held = { field, button };
    },
    { signal: off.signal },
  );
  window.addEventListener(
    "click",
    (e) => {
      if (
        suppressKeyClickTarget &&
        e.detail === 0 &&
        e.target instanceof Node &&
        suppressKeyClickTarget.contains(e.target)
      ) {
        e.preventDefault();
        e.stopImmediatePropagation();
        return;
      }
      const press = held;
      held = null;
      if (
        press &&
        buttonAt(e.target) === press.button &&
        document.activeElement === press.field
      ) {
        // Drawn before the button's own handler reads what was saved.
        flushSync(() => {
          press.button.focus({ preventScroll: true });
          press.field.blur();
        });
      }
      const toggle = toggleAt(e.target);
      const byPointer =
        e.detail > 0 || (toggle !== null && toggle === pointerToggle);
      pointerToggle = null;
      if (toggle) armed = byPointer ? toggle : null;
      else if (byPointer) armed = null;
    },
    { capture: true, signal: off.signal },
  );
  return () => off.abort();
}
