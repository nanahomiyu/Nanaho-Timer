/**
 * The clean-room Spine player: original implementation of the Spine 3.6 JSON
 * format, not derived from Esoteric runtimes. Evaluates one timeline at a
 * time and writes it into a skeleton.
 *
 * Every keyed value is relative to the setup pose (rotation and
 * translation add, scale multiplies). `alpha` blends the keyed value into
 * the skeleton from a `base`: the setup pose ("setup"), the value already
 * there ("current"), or, on a layered track, the value already there with
 * nothing reset before the first key ("layered"). Attachment and
 * draw-order keys switch, they never blend.
 */
import {
  CURVE_STRIDE,
  type AttachmentTimeline,
  type DrawOrderTimeline,
  type RotateTimeline,
  type Timeline,
  type VectorTimeline,
} from "./data";
import type { Skeleton } from "./skeleton";
import { wrapDeg } from "./math";

export type Base = "setup" | "current" | "layered";

/** Index of the last key at or before `time` (-1 before the first key). `stride` numbers per key, time first. */
export function keyAt(
  frames: Float32Array,
  stride: number,
  time: number,
): number {
  const n = frames.length / stride;
  if (time < frames[0]) return -1;
  if (time >= frames[(n - 1) * stride]) return n - 1;
  let lo = 0;
  let hi = n - 1;
  // Invariant: frames[lo] <= time < frames[hi].
  while (hi - lo > 1) {
    const mid = (lo + hi) >> 1;
    if (frames[mid * stride] <= time) lo = mid;
    else hi = mid;
  }
  return lo;
}

/** Eased progress through segment `segment` for linear progress `p` (0..1). */
export function curvePercent(
  curves: Float32Array,
  segment: number,
  p: number,
): number {
  const o = segment * CURVE_STRIDE;
  const type = curves[o];
  if (type === 0) return p;
  if (type === 1) return 0;
  p = p < 0 ? 0 : p > 1 ? 1 : p;
  let px = 0;
  let py = 0;
  for (let i = 1; i <= 9; i++) {
    const x = curves[o + 2 * i - 1];
    const y = curves[o + 2 * i];
    if (x >= p) return py + ((y - py) * (p - px)) / (x - px);
    px = x;
    py = y;
  }
  return py + ((1 - py) * (p - px)) / (1 - px);
}

/** Segment index and eased progress at `time` (time strictly inside the keys). */
function segmentAt(
  frames: Float32Array,
  stride: number,
  curves: Float32Array,
  time: number,
): [number, number] {
  const k = keyAt(frames, stride, time);
  const t0 = frames[k * stride];
  const t1 = frames[(k + 1) * stride];
  return [k, curvePercent(curves, k, (time - t0) / (t1 - t0))];
}

/**
 * The keyed rotation at `time` (degrees, relative to setup), or null
 * before the first key. Between keys it turns the short way.
 */
export function rotationAt(tl: RotateTimeline, time: number): number | null {
  const f = tl.frames;
  if (time < f[0]) return null;
  const last = f.length - 2;
  if (time >= f[last]) return f[last + 1];
  const [k, p] = segmentAt(f, 2, tl.curves, time);
  const from = f[k * 2 + 1];
  return wrapDeg(from + wrapDeg(f[k * 2 + 3] - from) * p);
}

/** The keyed x, y at `time`, or null before the first key. */
export function vectorAt(
  tl: VectorTimeline,
  time: number,
  out: [number, number],
): [number, number] | null {
  const f = tl.frames;
  if (time < f[0]) return null;
  const last = f.length - 3;
  if (time >= f[last]) {
    out[0] = f[last + 1];
    out[1] = f[last + 2];
    return out;
  }
  const [k, p] = segmentAt(f, 3, tl.curves, time);
  const o = k * 3;
  out[0] = f[o + 1] + (f[o + 4] - f[o + 1]) * p;
  out[1] = f[o + 2] + (f[o + 5] - f[o + 2]) * p;
  return out;
}

const scratch: [number, number] = [0, 0];

/**
 * Applies one timeline. `out` marks the side of a crossfade that is
 * leaving: blending from the setup pose, its attachment and draw-order
 * keys hand the slots back to the setup pose.
 */
export function applyTimeline(
  tl: Timeline,
  skeleton: Skeleton,
  time: number,
  alpha: number,
  base: Base,
  out = false,
): void {
  switch (tl.kind) {
    case "rotate": {
      const bone = skeleton.bones[tl.bone];
      const setup = bone.data.rotation;
      const r = rotationAt(tl, time);
      if (r === null) {
        if (base === "setup") bone.rotation = setup;
        else if (base === "current")
          bone.rotation += wrapDeg(setup - bone.rotation) * alpha;
        return;
      }
      if (base === "setup") bone.rotation = setup + r * alpha;
      else bone.rotation += wrapDeg(setup + r - bone.rotation) * alpha;
      return;
    }
    case "translate": {
      const bone = skeleton.bones[tl.bone];
      const sx = bone.data.x;
      const sy = bone.data.y;
      const v = vectorAt(tl, time, scratch);
      if (v === null) {
        if (base === "setup") {
          bone.x = sx;
          bone.y = sy;
        } else if (base === "current") {
          bone.x += (sx - bone.x) * alpha;
          bone.y += (sy - bone.y) * alpha;
        }
        return;
      }
      if (base === "setup") {
        bone.x = sx + v[0] * alpha;
        bone.y = sy + v[1] * alpha;
      } else {
        bone.x += (sx + v[0] - bone.x) * alpha;
        bone.y += (sy + v[1] - bone.y) * alpha;
      }
      return;
    }
    case "scale": {
      const bone = skeleton.bones[tl.bone];
      const sx = bone.data.scaleX;
      const sy = bone.data.scaleY;
      const v = vectorAt(tl, time, scratch);
      if (v === null) {
        if (base === "setup") {
          bone.scaleX = sx;
          bone.scaleY = sy;
        } else if (base === "current") {
          bone.scaleX += (sx - bone.scaleX) * alpha;
          bone.scaleY += (sy - bone.scaleY) * alpha;
        }
        return;
      }
      const tx = v[0] * sx;
      const ty = v[1] * sy;
      if (alpha === 1) {
        bone.scaleX = tx;
        bone.scaleY = ty;
        return;
      }
      const fx = base === "setup" ? sx : bone.scaleX;
      const fy = base === "setup" ? sy : bone.scaleY;
      bone.scaleX = fx + (tx - fx) * alpha;
      bone.scaleY = fy + (ty - fy) * alpha;
      return;
    }
    case "attachment":
      applyAttachment(tl, skeleton, time, base, out);
      return;
    case "drawOrder":
      applyDrawOrder(tl, skeleton, time, base, out);
      return;
  }
}

function applyAttachment(
  tl: AttachmentTimeline,
  skeleton: Skeleton,
  time: number,
  base: Base,
  out: boolean,
): void {
  const slot = skeleton.slots[tl.slot];
  const toSetup = () => {
    const name = slot.data.attachment;
    slot.attachment = name === null ? null : skeleton.attachment(tl.slot, name);
  };
  if (out && base === "setup") return toSetup();
  const k = keyAt(tl.times, 1, time);
  if (k < 0) {
    if (base === "setup") toSetup();
    return;
  }
  const name = tl.names[k];
  slot.attachment = name === null ? null : skeleton.attachment(tl.slot, name);
}

function applyDrawOrder(
  tl: DrawOrderTimeline,
  skeleton: Skeleton,
  time: number,
  base: Base,
  out: boolean,
): void {
  const toSetup = () => {
    for (let i = 0; i < skeleton.slots.length; i++)
      skeleton.drawOrder[i] = skeleton.slots[i];
  };
  if (out && base === "setup") return toSetup();
  const k = keyAt(tl.times, 1, time);
  if (k < 0) {
    if (base === "setup") toSetup();
    return;
  }
  const order = tl.orders[k];
  if (!order) return toSetup();
  for (let i = 0; i < order.length; i++)
    skeleton.drawOrder[i] = skeleton.slots[order[i]];
}
