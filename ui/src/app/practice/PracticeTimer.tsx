import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from "react";
import { TimerSurface } from "../../components/TimerSurface";
import type { SettingsSnapshot } from "../../lib/bridge";
import { CFG, defaultLook, windowGeometry } from "../../lib/customization";
import type { Locale, Translate } from "../../lib/i18n";
import { Phrased } from "../../components/Phrased";
import { BATTLE_DURATION_MS } from "../../lib/timer";
import type { Rect } from "@nanaho/shared/practice";
import { battleStart, roundDisplayNow, type Config } from "./round";
import {
  BROWSER_TOP,
  DESKTOP_SPOT_KEY,
  DESKTOP_TOP,
  WEB_OVERLAY_POS_KEY,
  layoutTimer,
  readSpot,
  writeSpot,
  type Spot,
} from "./timerPlace";

const held = (renderMs: number) => renderMs - BATTLE_DURATION_MS + 176400;
const target = (renderMs: number) => renderMs - BATTLE_DURATION_MS + 176000;
/** The intro's tap demo: one loop of DEMO_MS on the display clock, the tap
 * DEMO_TAP_MS into it, when the battle timer reads the centre of the player's
 * window in call 56 (02:56:85 for :90 to :80). */
export const DEMO_MS = 3000;
export const DEMO_TAP_MS = 950;
const DEMO_CALL_MS = 176000;
const mod = (n: number, m: number) => ((n % m) + m) % m;
function demoStart(rhythm: Int32Array, still: boolean) {
  const { centreMs } = windowGeometry(
    rhythm[CFG.window_start_cs],
    rhythm[CFG.window_end_cs],
  );
  const tap = DEMO_CALL_MS + centreMs - BATTLE_DURATION_MS;
  return still
    ? (renderMs: number) => renderMs + tap
    : (renderMs: number) =>
        renderMs + tap + DEMO_TAP_MS - mod(renderMs, DEMO_MS);
}
const HINT_FADE_MS = 240;
/** The overlay window's digit size at 100 % (OverlayWindow BASE_MAIN_FONT). */
const BASE_MAIN_FONT = 34;
/** Keyboard nudge: an arrow moves 1 px, as the in-game pad does; Shift 10. */
const STEP = 1;
const STEP_FAST = 10;
/** A press that travelled no further than this was a tap. */
const TAP_PX = 6;
/** Stable no-op anchor subscription: the round clock is monotonic-pinned,
 * so live NTP re-anchors never realign its frame grid or rhythm cues. */
const noAnchor = () => () => {};

export function TimerPicture({
  settings,
  rhythm,
  called,
  running = false,
  still = false,
}: {
  settings: SettingsSnapshot;
  /** The player's rhythm settings: the demo's tap is in their window. */
  rhythm: Int32Array;
  called: boolean;
  /** Run the demo loop at the overlay's rate (intro step 2, on screen). */
  running?: boolean;
  /** Reduced motion: the demo's tap instant, held. */
  still?: boolean;
}) {
  const demo = useMemo(
    () => (running || still ? demoStart(rhythm, still) : null),
    [rhythm, running, still],
  );
  return (
    <TimerSurface
      kind="practice"
      look={settings.appearance?.overlay ?? defaultLook()}
      showMs={settings.show_ms}
      fontPx={32}
      offsetsMs={[]}
      layout={0}
      tags={0}
      rhythm={null}
      fps={running && !still ? settings.overlay_fps : null}
      battleStartUtcMs={demo ?? (called ? target : held)}
    />
  );
}

interface Props {
  config: Config;
  settings: SettingsSnapshot;
  r0: number;
  /** The round stands still, and the timer with it. */
  paused: boolean;
  /** What lies over the stage (the HOME box, the turn message): a drag ends
   * when it comes or goes. */
  over: "box" | "turn" | null;
  /** The countdown is over: the drag hint gives way to the first calls. */
  go: boolean;
  locale: Locale;
  t: Translate;
  /** The box where the timer comes to rest, px on the stage: at first and
   * after every move, never during a drag. */
  onRest: (box: Rect) => void;
  /** A tap, not a drag, at this point: true when it pressed what is there. */
  onTap: (x: number, y: number) => boolean;
}

/** The real floating overlay over the stage: the same surface, size (the
 * overlay scale, shrunk only to fit), chrome, default and, in the browser,
 * the overlay's own saved place, dragged like the overlay (timerPlace.ts). A
 * move is stored by a real lift only; opening practice stores nothing. */
export function PracticeTimer({
  config,
  settings,
  r0,
  paused,
  over,
  go,
  locale,
  t,
  onRest,
  onTap,
}: Props) {
  // Run the surface on the round's own monotonic-pinned display clock so
  // `renderMs` and `battleStart(renderMs)` always come from one atomic read,
  // manual calibration and frame-grid snapping stay exact, and mid-round NTP
  // steps or slews move neither digits nor rhythm cues.
  const start = useMemo(
    () => battleStart(config.start, r0),
    [config.start, r0],
  );
  const roundNow = useCallback(() => roundDisplayNow(config), [config]);
  const field = useRef<HTMLDivElement>(null);
  const [room, setRoom] = useState({ w: 0, h: 0 });
  const [box, setBox] = useState({ w: 1, h: 1 });
  const size = useCallback((w: number, h: number) => setBox({ w, h }), []);
  // Browser practice shares the overlay's position. The desktop practice
  // window has its own. Opening either must never overwrite a saved spot.
  const web = document.body.dataset.web === "1";
  const key = web ? WEB_OVERLAY_POS_KEY : DESKTOP_SPOT_KEY;
  const defaultTop = web ? BROWSER_TOP : DESKTOP_TOP;
  const [spot, setSpot] = useState<Spot | null>(() => readSpot(key));
  // Capture can end before React paints a final pointermove. Commit the
  // gesture's latest coordinates even if that render is still pending.
  const latest = useRef(spot);
  latest.current = spot;
  function move(next: Spot) {
    latest.current = next;
    setSpot(next);
  }
  const [hint, showHint] = useState(() => readSpot(key) === null);
  const drag = useRef<{
    id: number;
    from: Spot | null;
    left: number;
    top: number;
    x: number;
    y: number;
    /** The way travelled at most, px. */
    way: number;
  } | null>(null);
  useLayoutEffect(() => {
    const el = field.current!;
    const measure = () => {
      // The live timer floats over a page whose scrollbar takes its own room.
      // Practice locks that page: the bar is the body's own meanwhile.
      const page = web ? document.body.clientWidth : 0;
      setRoom({
        w: Math.min(el.clientWidth, page || Infinity),
        h: el.clientHeight,
      });
    };
    measure();
    const ro = new ResizeObserver(measure);
    ro.observe(el);
    return () => ro.disconnect();
  }, [web]);
  // The hint belongs to the countdown: at Go it fades (CSS) and leaves.
  useLayoutEffect(() => {
    if (!go) return;
    const end = config.clock.now() + HINT_FADE_MS;
    const loop = config.clock.loop(() => {
      const left = end - config.clock.now();
      if (left > 0) return left;
      showHint(false);
      return null;
    });
    loop.wake();
    return loop.stop;
  }, [go, config.clock]);

  const fontPx = (BASE_MAIN_FONT * settings.overlay_scale) / 100;
  const place = (at: Spot | null) =>
    layoutTimer(at, room, box, defaultTop, web ? fontPx : null);
  const l = place(spot);
  // Before the surface has a size there is nothing to make room for.
  useLayoutEffect(() => {
    if (!drag.current && l.width > 1)
      onRest({ x: l.left, y: l.top, w: l.width, h: l.height });
  }, [onRest, l.left, l.top, l.width, l.height]);
  /** The spot for a box at (`left`, `top`), kept on the stage. */
  const at = (left: number, top: number): Spot => {
    const kept = place({ x: left, y: top, w: l.width });
    return { x: kept.left, y: kept.top, w: l.width };
  };
  const rhythm = config.rhythm[CFG.aids] ? config.rhythm : null;

  // Only a real lift keeps a drag. Whatever else ends it (a system gesture,
  // a lost capture, the window left, the stage covered) puts the timer back.
  function drop() {
    const d = drag.current;
    if (!d) return;
    drag.current = null;
    latest.current = d.from;
    setSpot(d.from);
  }
  useEffect(() => {
    window.addEventListener("blur", drop);
    return () => {
      window.removeEventListener("blur", drop);
      drop();
    };
  }, [over]);

  function commit(next: Spot) {
    showHint(false);
    move(next);
    writeSpot(key, next);
  }

  return (
    <div className="pr-travel" ref={field}>
      <div
        className="pr-timer"
        style={{
          width: l.width,
          height: l.height,
          transform: `translate(${l.left}px,${l.top}px)`,
        }}
        role="group"
        tabIndex={0}
        aria-label={t("practice_timer_a11y")}
        aria-keyshortcuts="ArrowUp ArrowDown ArrowLeft ArrowRight"
        onKeyDown={(e) => {
          if (e.altKey || e.ctrlKey || e.metaKey || drag.current) return;
          const step = e.shiftKey ? STEP_FAST : STEP;
          const dx =
            e.key === "ArrowLeft" ? -step : e.key === "ArrowRight" ? step : 0;
          const dy =
            e.key === "ArrowUp" ? -step : e.key === "ArrowDown" ? step : 0;
          if (!dx && !dy) return;
          e.preventDefault();
          commit(at(l.left + dx, l.top + dy));
        }}
        onPointerDown={(e) => {
          if (e.button !== 0 || drag.current) return;
          e.preventDefault();
          drag.current = {
            id: e.pointerId,
            from: spot,
            left: l.left,
            top: l.top,
            x: e.clientX,
            y: e.clientY,
            way: 0,
          };
          e.currentTarget.setPointerCapture(e.pointerId);
          showHint(false);
        }}
        onPointerMove={(e) => {
          const d = drag.current;
          if (!d || d.id !== e.pointerId) return;
          const dx = e.clientX - d.x;
          const dy = e.clientY - d.y;
          d.way = Math.max(d.way, Math.hypot(dx, dy));
          move(at(d.left + dx, d.top + dy));
        }}
        onPointerCancel={(e) => {
          if (drag.current?.id === e.pointerId) drop();
        }}
        onLostPointerCapture={(e) => {
          if (drag.current?.id === e.pointerId) drop();
        }}
        onPointerUp={(e) => {
          const d = drag.current;
          if (!d || d.id !== e.pointerId) return;
          // A tap that pressed something under the timer leaves it in place.
          if (d.way <= TAP_PX && onTap(d.x, d.y)) return drop();
          drag.current = null;
          if (!latest.current) return;
          writeSpot(key, latest.current);
          const { left, top, width, height } = place(latest.current);
          onRest({ x: left, y: top, w: width, h: height });
        }}
      >
        <TimerSurface
          kind="practice"
          now={roundNow}
          onAnchor={noAnchor}
          paused={paused}
          look={settings.appearance?.overlay ?? defaultLook()}
          offsetsMs={settings.advanced_mode_enabled ? settings.offsets_ms : []}
          showMs={settings.show_ms}
          fontPx={fontPx}
          layout={settings.offset_layout ?? 0}
          tags={settings.offset_tags ?? 0}
          fps={settings.overlay_fps}
          rhythm={rhythm}
          battleStartUtcMs={start}
          onSize={size}
          style={{
            transformOrigin: "top left",
            transform: `scale(${l.factor})`,
          }}
        />
        {hint && (
          <span
            className="pr-hint"
            data-gone={go || undefined}
            style={{
              maxWidth: room.w,
              left: l.left + l.width / 2 > room.w / 2 ? "auto" : 0,
              right: l.left + l.width / 2 > room.w / 2 ? 0 : "auto",
            }}
          >
            <Phrased text={t("practice_drag_hint")} lang={locale} />
          </span>
        )}
      </div>
    </div>
  );
}
