/**
 * The shared timer surface on this window's clock (`lib/clock.ts`), with the
 * app's flat props.
 */
import {
  TimerSurface as SharedTimerSurface,
  type SurfaceSettings,
  type TimerSurfaceProps as SharedProps,
} from "@nanaho/shared/surface";
import type { BattleStart } from "@nanaho/shared/timer";
import { onAnchor, utcNowMs } from "../lib/clock";

export interface TimerSurfaceProps
  extends
    SurfaceSettings,
    Omit<
      SharedProps,
      "now" | "onAnchor" | "boundaries" | "settings" | "ownerDocument"
    > {
  /** Battle start (UTC ms); null renders a static `00:00:00`. */
  battleStartUtcMs: BattleStart | null;
  /** Window owning the frame loop's timers (Document PiP). */
  hostWindow?: Window | undefined;
  /** Clock override (default: this window's live disciplined clock).
   * Battle Practice supplies its own monotonic-pinned clock here. */
  now?: SharedProps["now"] | undefined;
  onAnchor?: SharedProps["onAnchor"] | undefined;
}

export function TimerSurface(props: TimerSurfaceProps) {
  const {
    battleStartUtcMs,
    hostWindow,
    now = utcNowMs,
    onAnchor: anchor = onAnchor,
    offsetsMs,
    showMs,
    fps,
    look,
    layout,
    tags,
    rhythm,
    ...rest
  } = props;
  return (
    <SharedTimerSurface
      {...rest}
      now={now}
      onAnchor={anchor}
      boundaries={battleStartUtcMs === null ? null : { battleStartUtcMs }}
      settings={{ offsetsMs, showMs, fps, look, layout, tags, rhythm }}
      ownerDocument={hostWindow?.document}
    />
  );
}
