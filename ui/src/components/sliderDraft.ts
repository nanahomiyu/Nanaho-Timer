/**
 * One slider gesture: the value being dragged (or stepped with the keys)
 * stays local and is saved once, when the gesture ends.
 *
 *  - `latest` is written in the same event as the move, so a fast press and
 *    release saves the snapped value even before React has drawn it.
 *  - The save compares with the value the gesture STARTED from, never the
 *    current prop: a preview may already have pushed the draft into it.
 *  - A cancelled pointer or Escape puts the start value back, unsaved, and
 *    ends the host's preview: the start value is never sent as a new one, as
 *    another window may have saved a newer value meanwhile.
 *  - So does a window lost in the middle of a drag (another one in front, a
 *    page put away): its release may never come.
 *  - WebKit also cancels a touch that ends normally when its value moved the
 *    thumb or the layout under the finger, then still sends the pointerup to
 *    whatever is there now, even outside the slider: that release saves. A
 *    real cancel (the page scrolls) has no pointerup.
 *  - After a save the draft stays until its own echo lands, so an older
 *    push cannot pull the thumb back.
 */
import {
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  type PointerEvent,
} from "react";
import type { PreviewField } from "@nanaho/shared/contracts";
import { clearPreview } from "../lib/gestureQueue";
import { plainEscape } from "../lib/shortcuts";
import { useDraft } from "./layers";

/** Live previews to the host, at most one per this many ms. */
const PREVIEW_MS = 33;
/** How long a save waits for its echo before the setting's value counts. */
const SETTLE_MS = 1_000;

export type { PreviewField };

/**
 * Drops the host's preview of `field`, so its latest saved value shows. A
 * host without that call (the desktop) previews by changing the live value:
 * there `restore` sends the old one.
 */
export function endPreview(field: PreviewField, restore: () => void): void {
  if (typeof window.pywebview?.api?.clear_preview === "function")
    clearPreview(field);
  else restore();
}

export interface SliderOptions {
  value: number;
  /** Applied to pointer moves only: keys and typed values stay exact. */
  snap?: ((value: number) => number) | undefined;
  /** Every step, for a local preview; null once the draft is gone unsaved. */
  onDraft?: ((value: number | null) => void) | undefined;
  /** Throttled, for a preview that leaves this window. */
  onPreview?: ((value: number) => void) | undefined;
  /** The gesture ended unsaved after a preview: drop it (`endPreview`).
   * `start` is the value the gesture started from. */
  onEndPreview?: ((start: number) => void) | undefined;
  /** `start`: the value the gesture started from (a preview may have pushed
   * the draft into `value`). */
  onCommit: (value: number, start: number) => void;
}

export function useSliderDraft(options: SliderOptions) {
  const { value } = options;
  const o = useRef(options);
  o.current = options;
  const [draft, setDraft] = useState<number | null>(null);
  const shown = draft ?? value;
  const from = useRef<number | null>(null);
  const latest = useRef<number | null>(null);
  const pointer = useRef<number | null>(null);
  const cancelled = useRef(false);
  /** The press that was cancelled while still down. */
  const dead = useRef<number | null>(null);
  /** What a pointercancel took back, until its press is known to be over. */
  const taken = useRef<{ id: number; start: number; last: number } | null>(
    null,
  );
  const saved = useRef<number | null>(null);
  const settle = useRef(0);
  const previewAt = useRef(-Infinity);
  const previewTimer = useRef(0);
  const previewed = useRef(false);

  const clear = () => {
    saved.current = null;
    window.clearTimeout(settle.current);
    setDraft(null);
  };
  const preview = () => {
    if (!o.current.onPreview || previewTimer.current) return;
    const send = () => {
      previewTimer.current = 0;
      previewAt.current = performance.now();
      previewed.current = true;
      if (latest.current !== null) o.current.onPreview?.(latest.current);
    };
    const wait = previewAt.current + PREVIEW_MS - performance.now();
    if (wait <= 0) send();
    else previewTimer.current = window.setTimeout(send, wait);
  };
  /** Ends the gesture; returns what it started from and ended on. */
  const end = () => {
    const gesture = { start: from.current, last: latest.current };
    window.clearTimeout(previewTimer.current);
    previewTimer.current = 0;
    from.current = null;
    latest.current = null;
    pointer.current = null;
    return gesture;
  };
  const undo = (start: number) => {
    clear();
    o.current.onDraft?.(null);
    if (previewed.current) o.current.onEndPreview?.(start);
    previewed.current = false;
  };

  const change = (raw: number) => {
    if (cancelled.current) return;
    const next =
      pointer.current !== null && o.current.snap ? o.current.snap(raw) : raw;
    if (from.current === null) from.current = shown;
    if (next === (latest.current ?? from.current)) return;
    latest.current = next;
    setDraft(next);
    o.current.onDraft?.(next);
    preview();
  };
  const commit = () => {
    const { start, last } = end();
    if (start === null || last === null) return;
    if (last === start) return undo(start);
    save(last, start);
  };
  const save = (last: number, start: number) => {
    previewed.current = false;
    saved.current = last;
    window.clearTimeout(settle.current);
    settle.current = window.setTimeout(clear, SETTLE_MS);
    setDraft(last);
    o.current.onCommit(last, start);
  };
  const cancel = () => {
    const live = pointer.current !== null;
    dead.current = pointer.current;
    const { start, last } = end();
    cancelled.current = live;
    if (start !== null && last !== null) undo(start);
    return live;
  };
  /** The cancelled press was released after all (WebKit): save its value. */
  const release = useRef((_id: number) => {});
  release.current = (id) => {
    const press = taken.current;
    if (press?.id !== id) return;
    taken.current = null;
    if (press.last === press.start) return;
    o.current.onDraft?.(press.last);
    save(press.last, press.start);
  };

  useEffect(() => {
    if (from.current !== null) return;
    if (saved.current === null || saved.current === value) clear();
  }, [value]);
  useDraft({ owns: () => pointer.current !== null, cancel });

  // Escape takes a drag back before any layer or window shortcut sees the
  // key, wherever the focus is.
  const cancelLatest = useRef(cancel);
  cancelLatest.current = cancel;
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (pointer.current === null || !plainEscape(e)) return;
      e.preventDefault();
      e.stopPropagation();
      cancelLatest.current();
    };
    const onUp = (e: globalThis.PointerEvent) => release.current(e.pointerId);
    const onLost = () => {
      if (pointer.current !== null) cancelLatest.current();
    };
    const onHidden = () => {
      if (document.hidden) onLost();
    };
    window.addEventListener("keydown", onKey, true);
    window.addEventListener("pointerup", onUp, true);
    window.addEventListener("blur", onLost);
    document.addEventListener("visibilitychange", onHidden);
    return () => {
      window.removeEventListener("blur", onLost);
      document.removeEventListener("visibilitychange", onHidden);
      window.removeEventListener("keydown", onKey, true);
      window.removeEventListener("pointerup", onUp, true);
    };
  }, []);

  // Removed mid-gesture: held keys were a finished edit, a drag was not.
  const leave = useRef(() => {});
  leave.current = () => {
    window.clearTimeout(settle.current);
    if (pointer.current !== null) cancel();
    else commit();
    window.clearTimeout(settle.current);
  };
  useEffect(() => () => leave.current(), []);

  /** Another pointer than the one dragging. */
  const foreign = (e: PointerEvent) =>
    pointer.current !== null && e.pointerId !== pointer.current;

  return {
    shown,
    /** A drag or a held key is under way. */
    active: () => from.current !== null,
    /** Saves a value picked beside the thumb (a mark, a typed number). It
     * shows at once, also over a drag's save still waiting for its echo. */
    pick: (next: number) => {
      commit();
      if (next !== (saved.current ?? value)) save(next, saved.current ?? value);
    },
    root: {
      value: [shown],
      onValueChange: ([next]: number[]) => {
        if (next !== undefined) change(next);
      },
      // Keys save when they are let go (onKeyUp), not once per repeat.
      onValueCommit: () => {
        if (pointer.current !== null) commit();
      },
      onPointerDown: (e: PointerEvent) => {
        // One finger, one button: any other press is not this gesture's.
        if (pointer.current !== null || e.button !== 0) {
          e.preventDefault();
          return;
        }
        // Radix gives the thumb the focus only when the press changes the
        // value. First: a number being typed beside it is saved by its blur.
        (e.currentTarget as HTMLElement)
          .querySelector<HTMLElement>('[role="slider"]')
          ?.focus({ preventScroll: true, focusVisible: false });
        commit();
        cancelled.current = false;
        dead.current = null;
        taken.current = null;
        pointer.current = e.pointerId;
        from.current = saved.current ?? shown;
      },
      // A browser captures every touch to the thing it lands on, so Radix
      // would follow a second finger whose press was refused above.
      onPointerMove: (e: PointerEvent) => {
        if (e.pointerId !== pointer.current) e.preventDefault();
      },
      onPointerUp: (e: PointerEvent) => {
        if (foreign(e)) return e.preventDefault();
        if (e.pointerId === dead.current) dead.current = null;
        if (e.pointerId === pointer.current) commit();
      },
      onPointerCancel: (e: PointerEvent) => {
        if (e.pointerId === pointer.current) {
          const [start, last] = [from.current, latest.current];
          cancel();
          if (start !== null && last !== null)
            taken.current = { id: e.pointerId, start, last };
        }
        if (e.pointerId === dead.current) dead.current = null;
      },
      onLostPointerCapture: (e: PointerEvent) => {
        if (foreign(e)) return e.preventDefault();
        if (e.pointerId === taken.current?.id) taken.current = null;
        if (e.pointerId === dead.current) dead.current = null;
        if (e.pointerId === pointer.current) commit();
      },
      onKeyDown: () => {
        taken.current = null;
        // A cancelled press that is still down keeps its moves ignored.
        if (pointer.current === null && dead.current === null)
          cancelled.current = false;
      },
      onKeyUp: () => {
        if (pointer.current === null) commit();
      },
      // Radix keeps a drag whose thumb lost the focus: its own end saves it.
      onBlur: () => {
        if (pointer.current === null) commit();
      },
    },
  };
}

/**
 * The saved value an open control edits, told apart from the echoes of its
 * own calls. A setting that changes to something this control did not send
 * was edited elsewhere (another tab or window): `adopt` takes it over. An
 * echo older than the last save is ignored, so quick steps never roll back.
 * Values are compared by `stored`, the setting as text.
 */
export function useRemoteEdits(options: {
  stored: string;
  adopt: () => void;
  /** A gesture is under way: its previews are not somebody's edit. */
  busy?: () => boolean;
}) {
  const o = useRef(options);
  o.current = options;
  /** The setting as this control last saved or adopted it. */
  const base = useRef(options.stored);
  const sent = useRef<{ value: string; commit: boolean }[]>([]);
  const timer = useRef(0);

  const take = () => {
    sent.current = [];
    base.current = o.current.stored;
    o.current.adopt();
  };
  // An echo can be skipped (two saves drawn at once) or look like somebody's
  // edit: once the calls have settled, the setting itself counts.
  const settle = () => {
    window.clearTimeout(timer.current);
    timer.current = window.setTimeout(() => {
      if (o.current.busy?.()) settle();
      else if (o.current.stored === base.current) sent.current = [];
      else if (!sent.current.some((call) => call.commit)) take();
    }, SETTLE_MS);
  };

  const { stored } = options;
  useLayoutEffect(() => {
    if (stored === base.current) {
      sent.current = [];
      return;
    }
    const echo = sent.current.findIndex((call) => call.value === stored);
    if (echo < 0) take();
    else sent.current.splice(0, echo + 1);
  }, [stored]);
  useEffect(() => () => window.clearTimeout(timer.current), []);

  /** Reports a value this control sends to the host. */
  return (value: string, commit: boolean) => {
    if (commit) base.current = value;
    sent.current.push({ value, commit });
    settle();
  };
}
