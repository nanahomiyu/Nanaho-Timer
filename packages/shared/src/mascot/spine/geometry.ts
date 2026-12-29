/**
 * The clean-room Spine player: original implementation of the Spine 3.6 JSON
 * format, not derived from Esoteric runtimes. World-space vertices and
 * triangles of the visible attachments, bounds, and pixel-accurate hit
 * testing (for a host with no traced silhouette).
 */
import type { Attachment } from "./data";
import type { Skeleton, Slot } from "./skeleton";

/** Writes the slot's attachment vertices (x, y pairs, world units) into `out` at `offset`; returns the vertex count. */
export function slotVertices(
  skeleton: Skeleton,
  slot: Slot,
  out: Float32Array | Float64Array,
  offset = 0,
): number {
  const att = slot.attachment;
  if (!att) return 0;
  if (att.kind === "region") {
    const c = att.corners;
    const b = slot.bone;
    for (let i = 0; i < c.length; i += 2) {
      out[offset + i] = b.a * c[i] + b.b * c[i + 1] + b.worldX;
      out[offset + i + 1] = b.c * c[i] + b.d * c[i + 1] + b.worldY;
    }
    return c.length / 2;
  }
  const bones = skeleton.bones;
  const w = att.weights;
  let p = 0;
  for (let v = 0; v < att.vertexCount; v++) {
    let x = 0;
    let y = 0;
    for (let n = att.counts[v]; n > 0; n--, p += 4) {
      const b = bones[w[p]];
      const vx = w[p + 1];
      const vy = w[p + 2];
      const weight = w[p + 3];
      x += (b.a * vx + b.b * vy + b.worldX) * weight;
      y += (b.c * vx + b.d * vy + b.worldY) * weight;
    }
    out[offset + v * 2] = x;
    out[offset + v * 2 + 1] = y;
  }
  return att.vertexCount;
}

/** Triangle indices (into the attachment's own vertices). */
export const QUAD = Uint16Array.from([0, 1, 2, 2, 3, 0]);
export function trianglesOf(att: Attachment): Uint16Array {
  return att.kind === "region"
    ? att.corners.length
      ? QUAD
      : new Uint16Array(0)
    : att.triangles;
}

/** A slot draws when it has geometry and a visible colour. */
export function slotVisible(skeleton: Skeleton, slot: Slot): boolean {
  const att = slot.attachment;
  if (!att || (att.kind === "region" && att.corners.length === 0)) return false;
  return skeleton.color.a * slot.color.a * att.color.a > 0;
}

export interface Bounds {
  x: number;
  y: number;
  width: number;
  height: number;
}

/** Axis-aligned bounds of everything drawn in the current pose (world units). */
export function computeBounds(skeleton: Skeleton): Bounds {
  const buf = new Float64Array(skeleton.data.maxSlotVertices * 2);
  let minX = Infinity;
  let minY = Infinity;
  let maxX = -Infinity;
  let maxY = -Infinity;
  for (const slot of skeleton.drawOrder) {
    if (!slotVisible(skeleton, slot)) continue;
    const n = slotVertices(skeleton, slot, buf);
    for (let i = 0; i < n * 2; i += 2) {
      minX = Math.min(minX, buf[i]);
      maxX = Math.max(maxX, buf[i]);
      minY = Math.min(minY, buf[i + 1]);
      maxY = Math.max(maxY, buf[i + 1]);
    }
  }
  if (minX > maxX) return { x: 0, y: 0, width: 0, height: 0 };
  return { x: minX, y: minY, width: maxX - minX, height: maxY - minY };
}

/**
 * The topmost slot whose drawn pixel at world point (x, y) is opaque:
 * the point is located in each triangle (front to back), its texture
 * coordinate interpolated, and `alphaAt(u, v)` (0..255, the texture's
 * own alpha) compared with `threshold`. Null when nothing is hit.
 */
export function hitTest(
  skeleton: Skeleton,
  x: number,
  y: number,
  alphaAt: (u: number, v: number) => number,
  threshold = 40,
): Slot | null {
  const buf = new Float64Array(skeleton.data.maxSlotVertices * 2);
  const order = skeleton.drawOrder;
  for (let s = order.length - 1; s >= 0; s--) {
    const slot = order[s];
    if (!slotVisible(skeleton, slot)) continue;
    const att = slot.attachment!;
    const n = slotVertices(skeleton, slot, buf);
    // Cheap reject on the slot's bounding box.
    let minX = Infinity;
    let minY = Infinity;
    let maxX = -Infinity;
    let maxY = -Infinity;
    for (let i = 0; i < n * 2; i += 2) {
      minX = Math.min(minX, buf[i]);
      maxX = Math.max(maxX, buf[i]);
      minY = Math.min(minY, buf[i + 1]);
      maxY = Math.max(maxY, buf[i + 1]);
    }
    if (x < minX || x > maxX || y < minY || y > maxY) continue;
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
      if (den === 0) continue;
      const w0 = ((y1 - y2) * (x - x2) + (x2 - x1) * (y - y2)) / den;
      const w1 = ((y2 - y0) * (x - x2) + (x0 - x2) * (y - y2)) / den;
      const w2 = 1 - w0 - w1;
      if (w0 < 0 || w1 < 0 || w2 < 0) continue;
      const u = w0 * uvs[i0] + w1 * uvs[i1] + w2 * uvs[i2];
      const v = w0 * uvs[i0 + 1] + w1 * uvs[i1 + 1] + w2 * uvs[i2 + 1];
      if (alphaAt(u, v) >= threshold) return slot;
    }
  }
  return null;
}

/** An alpha lookup over a square mask (row-major, v down) sampled from the texture. */
export function maskSampler(
  mask: Uint8Array,
  size: number,
): (u: number, v: number) => number {
  return (u, v) => {
    const px = Math.min(size - 1, Math.max(0, Math.floor(u * size)));
    const py = Math.min(size - 1, Math.max(0, Math.floor(v * size)));
    return mask[py * size + px];
  };
}
