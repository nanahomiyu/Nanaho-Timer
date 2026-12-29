import type { FocusEvent, MouseEvent, PointerEvent } from "react";

/** The field the press under way is about to give the focus. */
let entered: EventTarget | null = null;

/**
 * For a short number field: whatever gives it the focus takes the number, so
 * typing replaces it. WebKit takes the press that gave the focus for one on
 * marked text and puts the caret in when it ends, after `click`: that ending
 * is refused. A press on a field that has the focus places the caret, and a
 * drag keeps the part it marked.
 */
export const selectOnPress = {
  onPointerDown(e: PointerEvent<HTMLInputElement>) {
    const el = e.currentTarget;
    entered = el.ownerDocument.activeElement === el ? null : el;
  },
  onFocus(e: FocusEvent<HTMLInputElement>) {
    e.currentTarget.select();
  },
  onMouseUp(e: MouseEvent<HTMLInputElement>) {
    const el = e.currentTarget;
    if (
      entered === el &&
      el.selectionStart === 0 &&
      el.selectionEnd === el.value.length
    )
      e.preventDefault();
    entered = null;
  },
};
