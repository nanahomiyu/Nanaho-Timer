/**
 * What her live picture holds on the page: her texture, and one WebGL context
 * per mounted figure with the renderer on it. A lost context (GPU reset, too
 * many contexts) drops the renderer and asks for a restore; dispose frees the
 * GL objects and the context at once, never at GC.
 */
import type { HitMask } from "./hit";
import {
  SpineRenderer,
  bitsToMask,
  maskSampler,
  type Skeleton,
  type View,
} from "./spine/player";

/** Decoded before it is used, so its upload does not stall a frame. */
export function loadImage(url: string): Promise<HTMLImageElement> {
  return new Promise((resolve, reject) => {
    const img = new Image();
    img.decoding = "async";
    const done = () => resolve(img);
    img.onload = () => {
      if (typeof img.decode === "function") img.decode().then(done, done);
      else done();
    };
    img.onerror = () => reject(new Error("mascot: texture failed"));
    img.src = url;
  });
}

export async function loadJson(url: string): Promise<unknown> {
  const r = await fetch(url);
  if (!r.ok) throw new Error(`mascot: figure ${r.status}`);
  return r.json() as Promise<unknown>;
}

function readAlpha(
  source: CanvasImageSource,
  size: number,
): (u: number, v: number) => number {
  const canvas = document.createElement("canvas");
  canvas.width = canvas.height = size;
  const g = canvas.getContext("2d", { willReadFrequently: true });
  if (!g) return () => 255;
  g.drawImage(source, 0, 0, size, size);
  const px = g.getImageData(0, 0, size, size).data;
  const alpha = new Uint8Array(size * size);
  for (let i = 0; i < alpha.length; i++) alpha[i] = px[i * 4 + 3];
  return maskSampler(alpha, size);
}

/** The texture's own alpha (0..255), for `hitTest`; opaque where no 2D canvas can read it. */
export function textureAlpha(
  image: HTMLImageElement,
  maxSize = 512,
): (u: number, v: number) => number {
  const size = Math.min(image.naturalWidth || 0, maxSize);
  if (typeof document === "undefined" || !(size > 0)) return () => 255;
  return readAlpha(image, size);
}

/**
 * Reads the texture's alpha channel, offloading the image downscale via
 * `createImageBitmap` when available to reduce main-thread time on cold load.
 */
export async function textureAlphaAsync(
  image: HTMLImageElement,
  maxSize = 512,
): Promise<(u: number, v: number) => number> {
  const size = Math.min(image.naturalWidth || 0, maxSize);
  if (typeof document === "undefined" || !(size > 0)) return () => 255;
  if (typeof createImageBitmap === "function") {
    try {
      const bitmap = await createImageBitmap(image, {
        resizeWidth: size,
        resizeHeight: size,
      });
      try {
        return readAlpha(bitmap, size);
      } finally {
        bitmap.close();
      }
    } catch {
      // Fall back to synchronous image draw below.
    }
  }
  return readAlpha(image, size);
}

/**
 * Extracts a `HitMask` from a loaded poster image's alpha channel, preserving
 * transparent gaps (such as between legs). Returns null if the image has not
 * loaded or has no opaque pixels.
 */
export function imageHitMask(
  image: HTMLImageElement,
  gridH = 180,
  threshold = 40,
): HitMask | null {
  const nw = image.naturalWidth;
  const nh = image.naturalHeight;
  if (typeof document === "undefined" || !(nw > 0 && nh > 0)) return null;
  const h = Math.min(nh, gridH);
  const w = Math.max(1, Math.round((h * nw) / nh));
  const canvas = document.createElement("canvas");
  canvas.width = w;
  canvas.height = h;
  const g = canvas.getContext("2d", { willReadFrequently: true });
  if (!g) return null;
  g.drawImage(image, 0, 0, w, h);
  const px = g.getImageData(0, 0, w, h).data;
  const bits = new Uint8Array(w * h);
  for (let i = 0; i < bits.length; i++)
    if (px[i * 4 + 3] >= threshold) bits[i] = 1;
  const mask = bitsToMask(bits, w, h);
  return mask.rects.length ? mask : null;
}

const CONTEXT: WebGLContextAttributes = {
  alpha: true,
  premultipliedAlpha: true,
  antialias: false,
  depth: false,
  stencil: false,
  powerPreference: "low-power",
};

/** Where a figure's context comes from (a page with a cap on contexts brings its own). */
export interface ContextSource {
  claim(
    canvas: HTMLCanvasElement,
    attributes: WebGLContextAttributes,
  ): WebGLRenderingContext | null;
  release(gl: WebGLRenderingContext): void;
}

const ownContext: ContextSource = {
  claim: (canvas, attributes) => canvas.getContext("webgl", attributes),
  release: (gl) => gl.getExtension("WEBGL_lose_context")?.loseContext(),
};

export interface SurfaceOptions {
  canvas: HTMLCanvasElement;
  image: HTMLImageElement;
  context?: ContextSource;
  onLost: () => void;
  /** Drawable again; the picture is blank until the next draw. */
  onRestored: () => void;
  /** The context came back but cannot draw (the default: she stays away). */
  onDead?: (error: unknown) => void;
}

export interface Surface {
  /** False while the context is lost: nothing was drawn. */
  draw(skeleton: Skeleton, view: View): boolean;
  readonly ready: boolean;
  dispose(): void;
}

/** Throws when WebGL is not available. */
export function openSurface(o: SurfaceOptions): Surface {
  const { canvas } = o;
  const source = o.context ?? ownContext;
  const gl = source.claim(canvas, CONTEXT);
  if (!gl) throw new Error("mascot: no WebGL");
  const open = () => {
    const r = new SpineRenderer(gl);
    r.setTexture(o.image, { mipmaps: true });
    return r;
  };
  let renderer: SpineRenderer | null;
  try {
    renderer = open();
  } catch (error) {
    source.release(gl);
    throw error;
  }
  const lost = (e: Event) => {
    e.preventDefault(); // ask for a restore
    renderer = null; // its GL objects died with the context
    o.onLost();
  };
  const restored = () => {
    try {
      renderer = open();
    } catch (error) {
      o.onDead?.(error);
      return;
    }
    o.onRestored();
  };
  canvas.addEventListener("webglcontextlost", lost);
  canvas.addEventListener("webglcontextrestored", restored);
  let disposed = false;
  return {
    draw(skeleton, view) {
      if (!renderer || gl.isContextLost()) return false;
      renderer.draw(skeleton, view);
      return true;
    },
    get ready() {
      return renderer !== null;
    },
    dispose() {
      if (disposed) return;
      disposed = true;
      canvas.removeEventListener("webglcontextlost", lost);
      canvas.removeEventListener("webglcontextrestored", restored);
      renderer?.dispose();
      renderer = null;
      source.release(gl);
    },
  };
}
