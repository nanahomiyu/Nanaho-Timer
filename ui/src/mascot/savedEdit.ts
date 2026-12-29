/**
 * "The user saved this setting, here": said once by the control that saves
 * it, where it calls the host. A preview, a drag or an entry taken back, a
 * value equal to the stored one and an edit made in another window never get
 * that far, so nobody has to guess from the settings what happened.
 */
import { useEffect, useRef } from "react";
import type { MascotTopic } from "./mascotModel";

type Value = string | number | boolean;
export interface SavedEdit {
  topic: MascotTopic;
  /** Its stored value before and now. */
  from: Value;
  to: Value;
  /** False for an edit that turns the feature off (or back to how it always
   * was): it calls for no introduction and cancels a waiting one. */
  introduce?: boolean;
}
type Listener = (edit: SavedEdit) => void;

const listeners = new Set<Listener>();

export function savedEdit(edit: SavedEdit): void {
  if (edit.from !== edit.to) for (const on of listeners) on(edit);
}

export function useSavedEdits(on: Listener, listening = true): void {
  const latest = useRef(on);
  latest.current = on;
  useEffect(() => {
    if (!listening) return;
    const listener: Listener = (edit) => latest.current(edit);
    listeners.add(listener);
    return () => void listeners.delete(listener);
  }, [listening]);
}
