import type { Translate } from "../contracts/dto";
import { AID, CFG } from "./customization";

/** The rhythm aids in display order. `key` names their strings. */
export const RHYTHM_AIDS = [
  { bit: AID.ACCENT, key: "accent" },
  { bit: AID.HIGHWAY, key: "highway" },
  { bit: AID.BRACKETS, key: "brackets" },
  { bit: AID.BOUNCE, key: "bounce" },
  { bit: AID.PULSE, key: "pulse" },
] as const;
export type AidKey = (typeof RHYTHM_AIDS)[number]["key"];

/** The aids that are on, named in display order. */
export function rhythmSummary(packed: ArrayLike<number>, t: Translate): string {
  const aids = packed[CFG.aids];
  const on = RHYTHM_AIDS.filter((a) => aids & a.bit).map((a) =>
    t(`cue_${a.key}`),
  );
  return on.length ? on.join(" · ") : t("rhythm_off");
}
