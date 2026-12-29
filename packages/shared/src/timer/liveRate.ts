/**
 * How often the setup window's live text (synced clock tile, offset
 * previews) redraws. It is a settings screen, not a timer surface, so it
 * never outpaces the overlay and backs off when nobody is looking at it:
 *
 * - focused: the overlay's own rate on the frame grid (10 fps by default);
 * - visible but not focused (the user is in the game): 1 Hz, or stopped
 *   while the overlay is up (the overlay is the timer then);
 * - hidden / minimised: stopped.
 *
 * `null` means stopped.
 */
import { useEffect, useState } from "react";

export const UNFOCUSED_LIVE_HZ = 1;

export function setupLiveRate(
  overlayFps: number,
  focused: boolean,
  visible: boolean,
  overlayActive: boolean,
  editorOpen = false,
): number | null {
  if (!visible) return null;
  if (focused || editorOpen) return overlayFps;
  return overlayActive ? null : UNFOCUSED_LIVE_HZ;
}

export function useSetupLiveRate(
  overlayFps: number,
  overlayActive: boolean,
  editorOpen = false,
): number | null {
  const read = () => ({
    focused: document.hasFocus(),
    visible: document.visibilityState === "visible",
  });
  const [state, setState] = useState(read);
  useEffect(() => {
    const update = () => setState(read());
    window.addEventListener("focus", update);
    window.addEventListener("blur", update);
    document.addEventListener("visibilitychange", update);
    return () => {
      window.removeEventListener("focus", update);
      window.removeEventListener("blur", update);
      document.removeEventListener("visibilitychange", update);
    };
  }, []);
  return setupLiveRate(
    overlayFps,
    state.focused,
    state.visible,
    overlayActive,
    editorOpen,
  );
}
