/**
 * Crop assets/practice/court.webp consistently with both native hosts.
 * Narrow stages keep the horizontal view and add vertical overscan.
 * Wide stages keep the vertical view and add horizontal overscan.
 * Decode once per stage size and darken the same canvas for the round.
 */
export const COURT_WIDTH = 5200;
export const COURT_HEIGHT = 2080;
/** The tallest court on every host: a 1440p screen's own rows. */
export const MAX_ROWS = 1440;
/** Camera base aspect (1334 / 750) and focal length scaled to 3200 master rows. */
export const CAMERA_BASE_ASPECT = 1334 / 750;
export const CAMERA_BASE_VFOV_DEG = 10;
export const CAMERA_FOCAL_MASTER_PX = 12818.8133;
export const CAMERA_MASTER_HEIGHT = 3200;

/**
 * Shared [stop, opacity] pairs darken the court behind the top and
 * bottom rows while keeping the centre clear. Outside the round each
 * page draws its own veil over the plain court.
 */
export const SCRIM: readonly (readonly [number, number])[] = [
  [0, 0.75],
  [0.02, 0.66],
  [0.08, 0.47],
  [0.16, 0.26],
  [0.25, 0.06],
  [0.3, 0],
  [0.72, 0],
  [0.8, 0.11],
  [0.88, 0.32],
  [0.94, 0.54],
  [1, 0.75],
];

/** Darkens a painted court in place: one layer, no compositing per frame. */
export function darkenCourt(canvas: HTMLCanvasElement): void {
  const ctx = canvas.getContext("2d");
  if (!ctx) return;
  const g = ctx.createLinearGradient(0, 0, 0, canvas.height);
  for (const [at, alpha] of SCRIM) g.addColorStop(at, `rgba(0,0,0,${alpha})`);
  ctx.fillStyle = g;
  ctx.fillRect(0, 0, canvas.width, canvas.height);
}

export interface Crop {
  x: number;
  y: number;
  width: number;
  height: number;
}

/**
 * The centred camera-FOV source rect inside the overscan court image for the
 * stage's aspect (5:4 to 32:9 exact; extreme aspects clamp to the source bounds
 * while preserving the stage's aspect).
 */
export function coverCrop(
  srcW: number,
  srcH: number,
  dstW: number,
  dstH: number,
): Crop {
  if (!(srcW > 0 && srcH > 0 && dstW > 0 && dstH > 0))
    return { x: 0, y: 0, width: srcW, height: srcH };
  const r = dstW / dstH;
  const focal = CAMERA_FOCAL_MASTER_PX * (srcH / CAMERA_MASTER_HEIGHT);
  const vfovDeg =
    r < CAMERA_BASE_ASPECT
      ? (CAMERA_BASE_VFOV_DEG * CAMERA_BASE_ASPECT) / r
      : CAMERA_BASE_VFOV_DEG;
  let height = 2 * focal * Math.tan((vfovDeg * Math.PI) / 360);
  let width = height * r;
  if (width > srcW) {
    width = srcW;
    height = width / r;
  }
  if (height > srcH) {
    height = srcH;
    width = height * r;
  }
  width = Math.min(srcW, Math.max(1, width));
  height = Math.min(srcH, Math.max(1, height));
  return { x: (srcW - width) / 2, y: (srcH - height) / 2, width, height };
}

/**
 * Limit the canvas to the crop's resolution and at most `maxRows`.
 * Browsers may hold several copies of the backing store.
 */
export function courtPixels(
  crop: Crop,
  dstW: number,
  dpr: number,
  maxRows = Infinity,
): { width: number; height: number } {
  const scale = Math.min(1, (dstW * dpr) / crop.width, maxRows / crop.height);
  return {
    width: Math.max(1, Math.round(crop.width * scale)),
    height: Math.max(1, Math.round(crop.height * scale)),
  };
}

/**
 * Paints the court into `canvas` for its current CSS size. The source blob
 * stays in memory (1.5 MB compressed) for a later resize; the full decode is
 * transient and the bitmap is closed once drawn. `dark` is asked at that
 * moment: a round may have started meanwhile.
 */
export async function paintCourt(
  canvas: HTMLCanvasElement,
  source: () => Promise<Blob>,
  dpr: number,
  live: () => boolean,
  dark: () => boolean,
): Promise<void> {
  const { width, height } = canvas.getBoundingClientRect();
  if (width < 1 || height < 1) return;
  const crop = coverCrop(COURT_WIDTH, COURT_HEIGHT, width, height);
  const px = courtPixels(crop, width, dpr, MAX_ROWS);
  const blob = await source();
  if (!live()) return;
  const bitmap = await createImageBitmap(
    blob,
    Math.round(crop.x),
    Math.round(crop.y),
    Math.round(crop.width),
    Math.round(crop.height),
    { resizeWidth: px.width, resizeHeight: px.height, resizeQuality: "high" },
  );
  if (!live()) {
    bitmap.close();
    return;
  }
  canvas.width = px.width;
  canvas.height = px.height;
  const ctx = canvas.getContext("2d");
  // WebKit may ignore the resize options: drawImage scales what it got.
  ctx?.drawImage(bitmap, 0, 0, px.width, px.height);
  bitmap.close();
  if (dark()) darkenCourt(canvas);
}
