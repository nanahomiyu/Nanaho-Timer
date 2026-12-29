import { useEffect, useState } from "react";

/**
 * Battle practice is landscape only (the game is never portrait). A
 * viewport taller than wide covers practice with one message and holds it: no
 * round starts, a running round stands still (as under the HOME box). A square viewport is landscape (unlike CSS
 * `orientation: portrait`, which counts a square as portrait); the same
 * strict rule on Android, iOS and the Mac.
 */
export function isPortrait(width: number, height: number): boolean {
  return height > width;
}

/** The viewport is portrait now; follows resizes and turns. */
export function usePortrait(): boolean {
  const read = () => isPortrait(window.innerWidth, window.innerHeight);
  const [portrait, setPortrait] = useState(read);
  useEffect(() => {
    const on = () => setPortrait(read());
    on();
    window.addEventListener("resize", on);
    return () => window.removeEventListener("resize", on);
  }, []);
  return portrait;
}

/** "Make the window wider" with a mouse (the hover rule's own split), "turn
 * your device sideways" on a touch screen. */
export function landscapeMessage():
  | "practice_landscape_widen"
  | "practice_landscape_rotate" {
  return window.matchMedia?.("(hover: hover) and (pointer: fine)").matches
    ? "practice_landscape_widen"
    : "practice_landscape_rotate";
}
