/**
 * Order-tracker undo/redo key map. Ctrl (Windows) or Cmd (macOS) + Z =
 * undo; + Shift+Z or + Y = redo. A focused text input keeps the engine's
 * own text undo; a chord with Alt (AltGr) is not one of these.
 */

export type HistoryAction = "undo" | "redo";

export type HistoryKeyEvent = Pick<
  KeyboardEvent,
  "key" | "ctrlKey" | "metaKey" | "altKey" | "shiftKey" | "target"
>;

export function historyShortcut(e: HistoryKeyEvent): HistoryAction | null {
  // Alt is never part of the chord (Windows reports AltGr as Ctrl+Alt).
  if (
    !(e.ctrlKey || e.metaKey) ||
    e.altKey ||
    e.target instanceof HTMLInputElement
  ) {
    return null;
  }
  const key = e.key.toLowerCase();
  if (key === "z" && !e.shiftKey) return "undo";
  if (key === "y" || (key === "z" && e.shiftKey)) return "redo";
  return null;
}

/** Key names for the undo / redo hints (`navigator.platform`): Cmd on
 * Apple platforms, where Cmd+Z is the shortcut people press, else Ctrl. */
export function historyKeyLabels(platform: string): {
  undo: string;
  redo: string;
} {
  return /Mac|iPhone|iPad|iPod/.test(platform)
    ? { undo: "⌘Z", redo: "⇧⌘Z" }
    : { undo: "Ctrl+Z", redo: "Ctrl+Y" };
}
