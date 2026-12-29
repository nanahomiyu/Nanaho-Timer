import { useCallback, useEffect, useRef, useState } from "react";
import { api } from "../lib/bridge";
import type { MascotTopic } from "./mascotModel";
import { useSavedEdits } from "./savedEdit";

/**
 * What she makes of a saved edit: its feature's introduction if that is still
 * due, else nothing. The introductions wait above the lazy stage: a
 * topic has one place in the queue, even while the figure loads or a short
 * window leaves her no room.
 */
export function useIntroQueue(
  enabled: boolean,
  seen: readonly MascotTopic[],
  /** Off while the guide has the screen: she answers no edit there. */
  listening: boolean,
  /** Her line about a Re-sync asks to wait for it: only while one runs. */
  resyncing: boolean,
) {
  const [pending, setPending] = useState<MascotTopic[]>([]);
  const introduced = useRef(new Set<MascotTopic>());
  useEffect(() => {
    if (!enabled) setPending([]);
  }, [enabled]);

  useEffect(() => {
    if (!resyncing)
      setPending((queue) =>
        queue.includes("resync")
          ? queue.filter((key) => key !== "resync")
          : queue,
      );
  }, [resyncing]);

  useSavedEdits(({ topic, introduce = true }) => {
    if (introduced.current.has(topic) || seen.includes(topic)) return;
    setPending((queue) => {
      if (!introduce) return queue.filter((key) => key !== topic);
      return queue.includes(topic) ? queue : [...queue, topic];
    });
  }, enabled && listening);
  const shown = useCallback((topic: MascotTopic) => {
    if (introduced.current.has(topic)) return;
    introduced.current.add(topic);
    setPending((queue) => queue.filter((key) => key !== topic));
    void api().then((bridge) => bridge.mascot_seen(topic));
  }, []);
  return {
    next: pending.find(
      (topic) => !seen.includes(topic) && (topic !== "resync" || resyncing),
    ),
    shown,
  };
}
