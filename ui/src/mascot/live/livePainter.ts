/**
 * The clean-room Spine player loads figure.json and figure.webp on demand
 * and draws at up to 60 fps through one WebGL context.
 *
 * - Her animation advances on a 60 fps grid of her own clock (FigureActor:
 *   the authored clips through the animation state, no procedural bone
 *   motion), so a 120 Hz display draws no more pictures than a 60 Hz one.
 *   Pictures are paced: 30 fps while she only idles, 60 while a gesture plays, the gaze
 *   moves or she talks, and only when the picture or the face changed.
 *   Paused, the grid stops: the return carries on from the same picture.
 * - A line stages its motion (staging.ts, FigureActor `stage`): the intro,
 *   its loop while the line shows, its end on release. Between lines she
 *   stays in idle until the host starts another line.
 * - Gaze: she turns her head and eyes a little toward the pointer while it
 *   moves near her (the rig's own face-turn control, inside the range her
 *   clips key); no glances of her own.
 * - Reduced motion: one still pose, redrawn only when the face changes; no
 *   gestures, no gaze.
 * - A lost context (GPU reset, too many contexts): the picture goes (the
 *   stage drops her hit area so nothing invisible takes a click), the loop
 *   stops; on restore the program and the texture are rebuilt and she is
 *   back. Unmounting releases the context at once (WEBGL_lose_context), so
 *   showing and hiding her never piles up contexts.
 * - No WebGL at all: createPainter rejects; the stage runs her lines and
 *   bubble with no figure.
 */
import {
  FACES,
  blinkFace,
  easeGaze,
  gazeMoving,
  gazeToward,
  worldToPage,
  type Look,
  type MotionName,
} from "@nanaho/shared/mascot";
import {
  ClipOutline,
  FigureActor,
  IDLE_DRAW_EVERY,
  fitCanvas,
  hitTest,
  openSurface,
  pictureStep,
  textureAlpha,
  textureAlphaAsync,
  watchDpr,
  type View,
} from "@nanaho/shared/mascot/spine";
import { loadFigureFiles } from "../assets";
import { regionAt as rigRegionAt } from "../mascotModel";
import {
  GRID_FPS,
  type FaceFrame,
  type Painter,
  type PainterFactory,
} from "../painter";

/** Her canvas is her box times the device pixel ratio, capped (a 3x phone upscales 1.5x). */
const MAX_DPR = 2;
/** How far past her box the canvas reaches (fractions of the box: each side, above). */
const REACH_X = 0.12;
const REACH_TOP = 0.03;

/** Grid steps her animation may advance at once (a stall longer than this, 0.1 s, is not replayed). */
const MAX_STEPS = 6;

export const createPainter: PainterFactory = async ({
  canvas,
  manifest,
  base,
  box: firstBox,
  onShown,
  onScale,
  onHit,
  signal,
}) => {
  let box = firstBox;
  const { figure: fig, image: img } = await loadFigureFiles(base);
  const actor = new FigureActor(fig);
  // Her box frames the idle (manifest view); a few gestures reach a little
  // past it with a hand, so the canvas extends REACH_X each side and REACH_TOP
  // above her box (it overlaps the page; taps and gaze still use her box).
  const fv = manifest.box.view;
  const view: View = {
    x: fv.x - fv.width * REACH_X,
    y: fv.y,
    width: fv.width * (1 + 2 * REACH_X),
    height: fv.height * (1 + REACH_TOP),
  };
  canvas.style.left = `${-REACH_X * 100}%`;
  canvas.style.width = `${(1 + 2 * REACH_X) * 100}%`;
  canvas.style.top = `${-REACH_TOP * 100}%`;
  canvas.style.height = `${(1 + REACH_TOP) * 100}%`;
  /** The backing store for her box (resizing it clears the picture). */
  const sizeCanvas = () =>
    fitCanvas(
      canvas,
      box.w * (1 + 2 * REACH_X),
      box.h * (1 + REACH_TOP),
      MAX_DPR,
      box.dpr || 1,
    );
  sizeCanvas();

  let alphaSampler: ((u: number, v: number) => number) | null = null;
  const alphaAt = () => (alphaSampler ??= textureAlpha(img));
  const alphaAtAsync = async () =>
    (alphaSampler ??= await textureAlphaAsync(img));
  const outline = new ClipOutline(fig.data, fig.idle.name, view, alphaAt, {
    loadAlphaAsync: alphaAtAsync,
  });
  const overhang = { x: REACH_X, top: REACH_TOP };

  // Pre-build texture alpha and the cached idle outline in small slices before she is shown.
  if (onHit) await outline.prepareIdle(signal);
  if (signal?.aborted) throw signal.reason ?? new Error("aborted");

  const surface = openSurface({
    canvas,
    image: img,
    onLost: () => {
      outline.reset();
      onHit?.(null);
      onShown(false);
    },
    onRestored() {
      drawn = "";
      outline.reset();
      onShown(true);
    },
  });
  let start = performance.now();
  let drawn = "";
  /** The grid frame her animation has advanced to. */
  let stepped = 0;
  /** Gaze: the pointer (box fractions), and the shown gaze (eased toward it or home). */
  let target: { x: number; y: number } | null = null;
  const look: Look = { dx: 0, dy: 0, w: 0 };
  /** The gaze is still easing (set by advance), and until when (her clock) she counts as talking. */
  let gazeMoves = false;
  let talkUntil = -Infinity;

  const frameMs = 1000 / GRID_FPS;
  const step = 1 / GRID_FPS;

  /** Where she looks: the pointer, else ahead (null: home). */
  function gazeTarget(): Look | null {
    if (!target) return null;
    const head = actor.headWorld();
    if (!head) return null;
    const at = worldToPage(
      { left: 0, top: 0, width: box.w, height: box.h },
      fv,
      head.x,
      head.y,
    );
    return gazeToward(target.x * box.w - at.x, at.y - target.y * box.h, box.h);
  }

  /** Advances her animation one grid step. */
  function tick(): void {
    actor.update(step);
    const want = gazeTarget();
    gazeMoves = gazeMoving(want, look);
    easeGaze(look, want, step);
  }

  const unwatch = watchDpr(onScale);
  const painter: Painter = {
    advance(now) {
      if (!surface.ready) return;
      const k = Math.floor((now - start) / frameMs);
      if (k <= stepped) return;
      // A stall longer than MAX_STEPS is skipped, not replayed (her clock moves on).
      for (let i = Math.max(stepped, k - MAX_STEPS); i < k; i++) {
        tick();
        // The next clip starts from the last one applied: every step counts.
        if (i < k - 1 && actor.moving) actor.state.apply(actor.skeleton);
      }
      stepped = k;
    },
    draw(now, f: FaceFrame, still) {
      if (!surface.ready) return -1;
      if (!still) painter.advance(now);
      const k = stepped;
      if (f.mouth !== 0) talkUntil = actor.now + 0.2;
      const lively = actor.moving || gazeMoves || actor.now < talkUntil;
      const shown = pictureStep(k, lively);
      const pic = `${still ? "s" : shown}${f.face}${f.cheek ? 1 : 0}${f.blink}${f.mouth}`;
      if (pic !== drawn) {
        drawn = pic;
        const face = FACES[f.face];
        const input = {
          face,
          cheek: f.cheek,
          eyes: blinkFace(face.eyes, f.blink),
          open: f.mouth,
          look,
        };
        if (still) actor.applyStill(input);
        else actor.apply(input);
        if (surface.draw(actor.skeleton, view) !== false && onHit) {
          const cur = actor.state.getCurrent(0);
          const hit = outline.forFrame(
            cur?.animation.name ?? fig.idle.name,
            cur?.trackTime ?? 0,
            cur?.loop ?? true,
            still,
          );
          if (hit) onHit({ mask: hit.mask, path: hit.path, overhang });
        }
      }
      const next = lively ? k + 1 : shown + IDLE_DRAW_EVERY;
      return still ? -1 : Math.max(1, start + next * frameMs - now);
    },
    stage(_now, motion: MotionName | null) {
      // At her clock's current grid step, so a motion is the same picture whenever it is drawn.
      actor.stage(motion);
    },
    cut(_now, motion: MotionName | null) {
      actor.cut(motion);
    },
    get moving() {
      return surface.ready && actor.moving;
    },
    get waiting() {
      // A lost context stops her clock: nothing waits for it.
      return surface.ready && actor.waiting;
    },
    get held() {
      return surface.ready && actor.held;
    },
    get open() {
      return actor.open;
    },
    regionAt(u, v) {
      if (!surface.ready || !(u >= 0 && u < 1 && v >= 0 && v < 1)) return null;
      const wx = view.x + u * view.width;
      const wy = view.y + (1 - v) * view.height;
      const slot = hitTest(actor.skeleton, wx, wy, alphaAt(), 12);
      return slot ? rigRegionAt(wx, wy) : null;
    },
    release() {
      actor.release();
    },
    settle() {
      actor.settle();
      target = null;
      look.w = 0;
      gazeMoves = false;
      talkUntil = -Infinity;
      drawn = ""; // the next draw repaints her
    },
    look(p) {
      target = p;
    },
    shift(ms) {
      start += ms;
    },
    resize(b) {
      if (b.w === box.w && b.h === box.h && b.dpr === box.dpr) return;
      box = b;
      sizeCanvas();
      drawn = ""; // the next draw repaints the cleared buffer
    },
    dispose() {
      unwatch();
      outline.reset();
      onHit?.(null);
      surface.dispose();
    },
  };
  return painter;
};
