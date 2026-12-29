/**
 * A look or a rhythm edit on the running timer while the hand is still on it:
 * a drag, a held key, an open colour picker. A step is only drawn, at most
 * once per frame of the timer and never saved: in the browser the in-page
 * timer (popped out too) reads it from here, on the desktop the host shows it
 * on the overlay window (`preview_settings`, its values only, nothing on the
 * disk). The save ends it; `end` puts the saved one back.
 */
import { useSyncExternalStore } from "react";
import type { HostApi, SettingsPreview } from "@nanaho/shared/contracts";
import { api } from "../../lib/bridge";
import { rhythmToStored, type StoredLook } from "../../lib/customization";
import { gestureQueue } from "../../lib/gestureQueue";
import { heldWrites } from "../../lib/heldWrites";

/** The host is never sent more than this many ms apart. */
const LEAST_MS = 33;

let gestures = 0;

function liveChannel<T>(
  values: (value: T) => SettingsPreview["values"],
  save: (host: HostApi, value: T) => Promise<unknown>,
) {
  const writes = heldWrites<T>();
  let drawn: T | null = null;
  const listeners = new Set<() => void>();
  const draw = (next: T | null) => {
    if (next === drawn) return;
    drawn = next;
    for (const fn of listeners) fn();
  };
  const subscribe = (fn: () => void) => {
    listeners.add(fn);
    return () => void listeners.delete(fn);
  };

  /** The edit in progress, once a step of it has been drawn. */
  let live: { gesture: string; seq: number } | null = null;
  let waiting: T | null = null;
  let timer = 0;
  let sentAt = -Infinity;
  const send = gestureQueue<(host: HostApi) => Promise<unknown> | undefined>(
    async (run) => run(await api()),
  );
  const step = () => {
    window.clearTimeout(timer);
    timer = 0;
    if (waiting === null) return;
    const value = waiting;
    waiting = null;
    sentAt = performance.now();
    live ??= {
      gesture: `live-${Date.now().toString(36)}-${++gestures}`,
      seq: 0,
    };
    const preview = { ...live, seq: ++live.seq, values: values(value) };
    draw(value);
    send((host) => host.preview_settings?.(preview), false);
  };
  /** Nothing more of this edit is sent; what ends it on the host. */
  const close = () => {
    window.clearTimeout(timer);
    timer = 0;
    waiting = null;
    const last = live && { ...live, seq: live.seq + 1, values: {} };
    live = null;
    return last;
  };

  return {
    /** A step. `fps`: the timer's own frame rate. */
    preview(value: T, fps: number): void {
      waiting = value;
      if (timer) return;
      const wait = sentAt + Math.max(LEAST_MS, 1000 / fps) - performance.now();
      if (wait <= 0) step();
      else timer = window.setTimeout(step, wait);
    },
    /** The edit is over: saved, once, and shown until the setting has it. */
    commit(value: T): void {
      const last = close();
      if (last) draw(value);
      const sent = writes.hold(value);
      send(async (host) => {
        try {
          await sent(() => save(host, value));
        } catch (err) {
          if (last) await host.preview_settings?.(last);
          throw err;
        } finally {
          if (drawn === value) draw(null);
        }
      }, true);
    },
    /** The edit was taken back: the saved one shows again. */
    end(): void {
      const last = close();
      draw(null);
      if (last) send((host) => host.preview_settings?.(last), true);
    },
    /** The newest value sent, else the setting: what an edit builds on. */
    useNewest: writes.useNewest,
    /** What the in-page timer draws in place of the setting, or null. */
    useDrawn: () => useSyncExternalStore(subscribe, () => drawn),
  };
}

export const liveLook = liveChannel<StoredLook>(
  (look) => ({ appearance: { overlay: look } }),
  (host, look) => host.set_appearance(look),
);
export const liveRhythm = liveChannel<Int32Array>(
  (packed) => ({ rhythm: rhythmToStored(packed) }),
  (host, packed) => host.set_rhythm(rhythmToStored(packed)),
);
