import {
  SURFACE_OVERLAY,
  resolveLook,
  type StoredLook,
} from "../../lib/customization";
import type { Translate } from "../../lib/i18n";
import { faceName, isDefaultLook } from "../../lib/look";
export { LookEditor } from "./LookControls";

/** Disclosure summary: "Default look", or face + opacity. */
export function lookSummary(look: StoredLook, t: Translate): string {
  if (isDefaultLook(look)) return t("look_default");
  const r = resolveLook(look, SURFACE_OVERLAY);
  return `${faceName(r.font, t)} · ${r.opacityPct}%`;
}
