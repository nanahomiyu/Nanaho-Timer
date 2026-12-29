import { useEffect, useState } from "react";
import { warmAssets } from "./assets";
import type { MascotManifest } from "./mascotModel";
import { MASCOT_BASE, loadManifest } from "./mascotRuntime";

/**
 * Her manifest once she could appear (`wanted`): undefined until it is
 * known, null when it could not be loaded. That is no verdict for good: it is
 * asked for again when the page is shown again, and by the next host.
 */
export function useManifest(
  wanted: boolean,
  visible: boolean,
): MascotManifest | null | undefined {
  const [manifest, setManifest] = useState<MascotManifest | null | undefined>(
    undefined,
  );
  const known = !!manifest;
  useEffect(() => {
    if (!wanted || !visible || known) return;
    let live = true;
    warmAssets(MASCOT_BASE);
    void loadManifest().then((m) => live && setManifest(m));
    return () => {
      live = false;
    };
  }, [wanted, visible, known]);
  return manifest;
}
