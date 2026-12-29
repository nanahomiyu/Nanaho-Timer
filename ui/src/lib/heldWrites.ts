/**
 * The newest value this page has sent of a setting that is written whole (the
 * rhythm aids, the look, the offsets), until the host has published it. The
 * host publishes only once a write is on the disk, so a change made meanwhile
 * has to be built on what was sent: on the published value it would silently
 * undo the change before it. Whoever edits such a setting reads it through
 * `useNewest` and sends it through `hold`.
 */
import { useLayoutEffect, useSyncExternalStore } from "react";

type Answer = { ok?: boolean; code?: string } | null | undefined | void;

export function heldWrites<T>() {
  interface Write {
    value: T;
    sent: boolean;
    /** The setting moved since this was sent. */
    published: boolean;
    answered: boolean;
  }
  let held: Write | null = null;
  /** What was sent before `held`: its late echo is no news. */
  let older: string[] = [];
  const listeners = new Set<() => void>();
  const put = (next: Write | null) => {
    if (!next) older = [];
    else if (held) older.push(JSON.stringify(held.value));
    held = next;
    for (const fn of listeners) fn();
  };
  const subscribe = (fn: () => void) => {
    listeners.add(fn);
    return () => void listeners.delete(fn);
  };
  const published = (stored: T) => {
    if (!held?.sent) return;
    const text = JSON.stringify(stored);
    if (text !== JSON.stringify(held.value) && older.includes(text)) return;
    if (held.answered) put(null);
    else held.published = true;
  };

  return {
    /** `value` is the newest from now on. Returns what sends it, once its turn
     * has come; a write the host did not take gives way to the setting. */
    hold(value: T) {
      const mine: Write = {
        value,
        sent: false,
        published: false,
        answered: false,
      };
      put(mine);
      return async (send: () => Promise<unknown>): Promise<void> => {
        mine.sent = true;
        let taken = false;
        try {
          const answer = (await send()) as Answer;
          // Unsaved, the host still has it and writes it when it can.
          taken = answer?.ok !== false || answer.code === "settings_unsaved";
        } finally {
          mine.answered = true;
          if (held === mine && (!taken || mine.published)) put(null);
        }
      };
    },
    /** The newest value over `stored`, the published one (the same object as
     * long as it does not change). */
    useNewest(stored: T): T {
      const mine = useSyncExternalStore(subscribe, () => held);
      useLayoutEffect(() => published(stored), [stored]);
      return mine ? mine.value : stored;
    },
  };
}
