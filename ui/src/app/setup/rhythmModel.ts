import { RHYTHM_AIDS, type AidKey } from "@nanaho/shared/timer";
import { liveRhythm } from "./liveDraft";
import {
  IconAccent,
  IconBounce,
  IconBrackets,
  IconHighway,
  IconPulse,
} from "./icons";

export { rhythmSummary, type AidKey } from "@nanaho/shared/timer";

const ICONS: Record<AidKey, typeof IconAccent> = {
  accent: IconAccent,
  highway: IconHighway,
  brackets: IconBrackets,
  bounce: IconBounce,
  pulse: IconPulse,
};

/** The aids in display order (the wizard's rhythm step lists the same). */
export const AIDS = RHYTHM_AIDS.map((aid) => ({
  ...aid,
  Icon: ICONS[aid.key],
}));

/** The one rhythm setter (the setup card and the wizard): the core has
 * already sanitized `next` (`rhythmWith`). */
export function saveRhythm(next: Int32Array): void {
  liveRhythm.commit(next);
}
