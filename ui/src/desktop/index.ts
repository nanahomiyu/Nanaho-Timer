/**
 * The desktop host, when this page runs inside it. Only `tauriBridge.ts`
 * imports the host's API, as its own chunk, so any other page never loads it.
 */
import type { WindowReady } from "@nanaho/shared/contracts";

export type WindowRole = WindowReady["role"];

/** Install the host's bridge before the first render; returns its removal,
 * or null when another host (or none) serves this page. */
export async function installDesktopHost(
  role: string,
): Promise<(() => void) | null> {
  if (!("__TAURI_INTERNALS__" in window)) return null;
  if (
    role !== "setup" &&
    role !== "overlay" &&
    role !== "orders" &&
    role !== "practice"
  )
    return null;
  const { installTauriBridge } = await import("./tauriBridge");
  return installTauriBridge(role).dispose;
}
