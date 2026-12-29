/**
 * Cache the silhouette of a Spine rig in short slices.
 *
 * - Idle keeps one cached outline (small movement), built asynchronously in
 *   1-pose slices before she is shown (with optional async texture alpha read
 *   so the downscale stays off the main thread). The `t = 0` still pose for
 *   reduced motion is captured on the first slice at zero extra cost.
 * - Every non-idle clip builds short ~100 ms pieces (poses at start, middle
 *   and end of the piece), cached per `(clipName, pieceIndex)` and swapped
 *   only when a drawn frame enters a new piece (~10 Hz while moving, 0 work
 *   while idle, paused, or hidden).
 */
import { maskPath, type HitMask, type WorldRect } from "../hit";
import { applyTimeline } from "./animation";
import type { SkeletonData } from "./data";
import { slotVertices, slotVisible, trianglesOf } from "./geometry";
import { Skeleton } from "./skeleton";

export interface OutlineHit {
  mask: HitMask;
  path: string;
}

export interface OutlineOptions {
  /** Vertical cells in the mask grid (width scales by view aspect). */
  gridH?: number;
  /** Duration (seconds) of each non-idle outline piece (default 0.1 s). */
  pieceS?: number;
  /** Number of intervals sampled across the idle clip (default 10). */
  idleSamples?: number;
  /** Minimum texture alpha (0..255) counted as solid (default 40). */
  threshold?: number;
  /** Optional async texture alpha loader used during `prepareIdle`. */
  loadAlphaAsync?: () => Promise<(u: number, v: number) => number>;
}

const DEFAULT_GRID_H = 160;
const DEFAULT_PIECE_S = 0.1;
const DEFAULT_IDLE_SAMPLES = 10;
const DEFAULT_THRESHOLD = 40;

const nextSlice = (): Promise<void> =>
  new Promise((resolve) => setTimeout(resolve, 0));

/**
 * Converts a row-major 0/1 occupancy grid into vertically merged `[x, y, w, h]`
 * runs (`HitMask`), preserving transparent gaps such as between legs or arms.
 */
export function bitsToMask(
  bits: Uint8Array,
  gridW: number,
  gridH: number,
): HitMask {
  const rects: [number, number, number, number][] = [];
  let prev = new Map<number, [number, number, number, number]>();
  let next = new Map<number, [number, number, number, number]>();
  for (let y = 0; y < gridH; y++) {
    next.clear();
    const row = y * gridW;
    let x = 0;
    while (x < gridW) {
      while (x < gridW && !bits[row + x]) x++;
      if (x >= gridW) break;
      const start = x;
      while (x < gridW && bits[row + x]) x++;
      const w = x - start;
      const key = (start << 16) | w;
      const open = prev.get(key);
      if (open) {
        open[3]++;
        next.set(key, open);
      } else {
        const rect: [number, number, number, number] = [start, y, w, 1];
        rects.push(rect);
        next.set(key, rect);
      }
    }
    const tmp = prev;
    prev = next;
    next = tmp;
  }
  return { w: gridW, h: gridH, rects };
}

/** Rasterizes all visible slots of `skeleton` into `bits` (gridW x gridH, y down). */
function rasterizeSkeleton(
  skeleton: Skeleton,
  view: WorldRect,
  alphaAt: (u: number, v: number) => number,
  bits: Uint8Array,
  gridW: number,
  gridH: number,
  threshold: number,
  buf: Float64Array,
): void {
  const invW = gridW / view.width;
  const invH = gridH / view.height;
  const order = skeleton.drawOrder;
  for (let s = 0; s < order.length; s++) {
    const slot = order[s];
    if (!slotVisible(skeleton, slot)) continue;
    const att = slot.attachment!;
    const n = slotVertices(skeleton, slot, buf);
    for (let i = 0; i < n * 2; i += 2) {
      buf[i] = (buf[i] - view.x) * invW;
      buf[i + 1] = gridH - (buf[i + 1] - view.y) * invH;
    }
    const tris = trianglesOf(att);
    const uvs = att.uvs;
    for (let t = 0; t < tris.length; t += 3) {
      const i0 = tris[t] * 2;
      const i1 = tris[t + 1] * 2;
      const i2 = tris[t + 2] * 2;
      const x0 = buf[i0];
      const y0 = buf[i0 + 1];
      const x1 = buf[i1];
      const y1 = buf[i1 + 1];
      const x2 = buf[i2];
      const y2 = buf[i2 + 1];
      const den = (y1 - y2) * (x0 - x2) + (x2 - x1) * (y0 - y2);
      if (Math.abs(den) < 1e-6) continue;
      const minCol = Math.max(0, Math.floor(Math.min(x0, x1, x2)));
      const maxCol = Math.min(gridW - 1, Math.floor(Math.max(x0, x1, x2)));
      const minRow = Math.max(0, Math.floor(Math.min(y0, y1, y2)));
      const maxRow = Math.min(gridH - 1, Math.floor(Math.max(y0, y1, y2)));
      if (minCol > maxCol || minRow > maxRow) continue;
      const invDen = 1 / den;
      const dw0dx = (y1 - y2) * invDen;
      const dw0dy = (x2 - x1) * invDen;
      const dw1dx = (y2 - y0) * invDen;
      const dw1dy = (x0 - x2) * invDen;
      const u0 = uvs[i0];
      const v0 = uvs[i0 + 1];
      const u1 = uvs[i1];
      const v1 = uvs[i1 + 1];
      const u2 = uvs[i2];
      const v2 = uvs[i2 + 1];
      const du0 = u0 - u2;
      const du1 = u1 - u2;
      const dv0 = v0 - v2;
      const dv1 = v1 - v2;
      const dudx = dw0dx * du0 + dw1dx * du1;
      const dvdx = dw0dx * dv0 + dw1dx * dv1;
      for (let row = minRow; row <= maxRow; row++) {
        const cy = row + 0.5;
        const dx0 = minCol + 0.5 - x2;
        const dy0 = cy - y2;
        let w0 = dw0dx * dx0 + dw0dy * dy0;
        let w1 = dw1dx * dx0 + dw1dy * dy0;
        let u = u2 + w0 * du0 + w1 * du1;
        let v = v2 + w0 * dv0 + w1 * dv1;
        const rowOff = row * gridW;
        for (let col = minCol; col <= maxCol; col++) {
          if (!bits[rowOff + col]) {
            if (w0 >= -1e-4 && w1 >= -1e-4 && w0 + w1 <= 1.0001) {
              if (alphaAt(u, v) >= threshold) bits[rowOff + col] = 1;
            }
          }
          w0 += dw0dx;
          w1 += dw1dx;
          u += dudx;
          v += dvdx;
        }
      }
    }
  }
}

/**
 * Per-figure outline cache: one sliced-at-startup idle outline, plus lazy
 * cached ~100 ms pieces (start/mid/end poses) for every non-idle clip.
 */
export class ClipOutline {
  private readonly cache = new Map<string, OutlineHit>();
  private readonly skeleton: Skeleton;
  private readonly buf: Float64Array;
  private readonly bits: Uint8Array<ArrayBuffer>;
  private readonly gridW: number;
  private readonly gridH: number;
  private readonly pieceS: number;
  private readonly idleSamples: number;
  private readonly threshold: number;
  private readonly loadAlphaAsync:
    | (() => Promise<(u: number, v: number) => number>)
    | undefined;
  private sampler: ((u: number, v: number) => number) | null = null;
  private lastKey = "";

  constructor(
    private readonly data: SkeletonData,
    private readonly idleClip: string,
    private readonly view: WorldRect,
    private readonly loadAlpha: () => (u: number, v: number) => number,
    options: OutlineOptions = {},
  ) {
    this.gridH = options.gridH ?? DEFAULT_GRID_H;
    this.gridW = Math.max(
      1,
      Math.round((this.gridH * view.width) / view.height),
    );
    this.pieceS = options.pieceS ?? DEFAULT_PIECE_S;
    this.idleSamples = options.idleSamples ?? DEFAULT_IDLE_SAMPLES;
    this.threshold = options.threshold ?? DEFAULT_THRESHOLD;
    this.loadAlphaAsync = options.loadAlphaAsync;
    this.skeleton = new Skeleton(data);
    this.buf = new Float64Array(data.maxSlotVertices * 2);
    this.bits = new Uint8Array(this.gridW * this.gridH);
  }

  /** Number of cached outline entries (idle, still, and computed 100 ms pieces). */
  get size(): number {
    return this.cache.size;
  }

  /** Key of the last outline emitted by `forFrame` (empty after `reset`). */
  get activeKey(): string {
    return this.lastKey;
  }

  /** Clears the active-key latch so the next drawn frame re-emits its outline. */
  reset(): void {
    this.lastKey = "";
  }

  private samplePose(
    clipName: string,
    t: number,
    target: Uint8Array,
  ): void {
    const alphaAt = (this.sampler ??= this.loadAlpha());
    const clip = this.data.animations.get(clipName);
    this.skeleton.setToSetupPose();
    if (clip)
      for (const tl of clip.timelines)
        applyTimeline(tl, this.skeleton, t, 1, "setup");
    this.skeleton.updateWorldTransform();
    rasterizeSkeleton(
      this.skeleton,
      this.view,
      alphaAt,
      target,
      this.gridW,
      this.gridH,
      this.threshold,
      this.buf,
    );
  }

  private finish(raw: Uint8Array): OutlineHit {
    const mask = bitsToMask(raw, this.gridW, this.gridH);
    return { mask, path: maskPath(mask) ?? "" };
  }

  private buildStill(): OutlineHit {
    const cached = this.cache.get("still");
    if (cached) return cached;
    this.bits.fill(0);
    this.samplePose(this.idleClip, 0, this.bits);
    const built = this.finish(this.bits);
    this.cache.set("still", built);
    return built;
  }

  private buildIdleSync(): OutlineHit {
    const cached = this.cache.get("idle");
    if (cached) return cached;
    const clip = this.data.animations.get(this.idleClip);
    this.bits.fill(0);
    if (!clip || clip.duration <= 0) {
      this.samplePose(this.idleClip, 0, this.bits);
      const built = this.finish(this.bits);
      this.cache.set("still", built);
      this.cache.set("idle", built);
      return built;
    }
    const n = this.idleSamples;
    for (let i = 0; i <= n; i++) {
      this.samplePose(this.idleClip, (i / n) * clip.duration, this.bits);
      if (i === 0 && !this.cache.has("still"))
        this.cache.set("still", this.finish(this.bits));
    }
    const built = this.finish(this.bits);
    this.cache.set("idle", built);
    return built;
  }

  /**
   * Pre-builds the texture alpha lookup, the `t = 0` reduced-motion still
   * outline, and the cached idle outline across small 1-pose slices so no
   * slice stalls the event loop (safe to abort if unmounted mid-load).
   */
  async prepareIdle(
    signal?: AbortSignal,
    yieldSlice: () => Promise<void> = nextSlice,
  ): Promise<OutlineHit> {
    const cached = this.cache.get("idle");
    if (cached) return cached;
    await yieldSlice();
    if (signal?.aborted) throw signal.reason ?? new Error("aborted");
    this.sampler ??= this.loadAlphaAsync
      ? await this.loadAlphaAsync()
      : this.loadAlpha();
    if (signal?.aborted) throw signal.reason ?? new Error("aborted");
    await yieldSlice();
    if (signal?.aborted) throw signal.reason ?? new Error("aborted");
    const clip = this.data.animations.get(this.idleClip);
    const acc = new Uint8Array(this.gridW * this.gridH);
    if (!clip || clip.duration <= 0) {
      this.samplePose(this.idleClip, 0, acc);
      const built = this.finish(acc);
      this.cache.set("still", built);
      this.cache.set("idle", built);
      return built;
    }
    const n = this.idleSamples;
    for (let i = 0; i <= n; i++) {
      this.samplePose(this.idleClip, (i / n) * clip.duration, acc);
      if (i === 0 && !this.cache.has("still"))
        this.cache.set("still", this.finish(acc));
      if (i < n) {
        await yieldSlice();
        if (signal?.aborted) throw signal.reason ?? new Error("aborted");
      }
    }
    const built = this.finish(acc);
    this.cache.set("idle", built);
    return built;
  }

  /**
   * Computes or fetches the outline for the pose just drawn on the canvas.
   * Returns null when the active piece has not changed since the previous call.
   */
  forFrame(
    clipName: string,
    trackTime: number,
    loop: boolean,
    still = false,
  ): OutlineHit | null {
    if (still) {
      if (this.lastKey === "still") return null;
      this.lastKey = "still";
      return this.buildStill();
    }
    if (!clipName || clipName === this.idleClip) {
      if (this.lastKey === "idle") return null;
      this.lastKey = "idle";
      return this.buildIdleSync();
    }
    const clip = this.data.animations.get(clipName);
    const dur = clip?.duration ?? 0;
    const t =
      dur > 0
        ? loop
          ? ((trackTime % dur) + dur) % dur
          : Math.max(0, Math.min(trackTime, dur))
        : 0;
    const maxIdx =
      dur > 0 ? Math.max(0, Math.ceil(dur / this.pieceS) - 1) : 0;
    const idx = dur > 0 ? Math.min(Math.floor(t / this.pieceS), maxIdx) : 0;
    const key = `${clipName}:${idx}`;
    if (key === this.lastKey) return null;
    this.lastKey = key;
    const cached = this.cache.get(key);
    if (cached) return cached;
    this.bits.fill(0);
    if (dur <= 0) {
      this.samplePose(clipName, 0, this.bits);
    } else {
      const t0 = idx * this.pieceS;
      const t1 = Math.min(dur, t0 + this.pieceS);
      const tMid = (t0 + t1) * 0.5;
      this.samplePose(clipName, t0, this.bits);
      this.samplePose(clipName, tMid, this.bits);
      if (t1 > t0) this.samplePose(clipName, t1, this.bits);
    }
    const built = this.finish(this.bits);
    this.cache.set(key, built);
    return built;
  }
}
