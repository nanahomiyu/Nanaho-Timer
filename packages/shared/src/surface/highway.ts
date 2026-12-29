import type { NOTE_SHAPES } from "../timer/customization";

type Shape = (typeof NOTE_SHAPES)[number];

// All three fixed layers use the same physical grid. CSS boxes would be
// rounded separately *before* the stage transform (even at 2x on Chromium).
function paint(
  canvas: HTMLCanvasElement,
  w: number,
  h: number,
  bitmapWidth: number,
  bitmapHeight: number,
  colour: string,
  shape: Shape,
  unit: number,
  right: boolean,
) {
  const key = [
    w,
    h,
    bitmapWidth,
    bitmapHeight,
    colour,
    shape,
    unit,
    right,
  ].join("/");
  if (canvas.dataset.paint === key) return;
  canvas.width = bitmapWidth;
  canvas.height = bitmapHeight;
  const ctx = canvas.getContext("2d");
  if (!ctx) return;
  canvas.dataset.paint = key;
  const left = Math.floor((bitmapWidth - w) / 2),
    top = Math.floor((bitmapHeight - h) / 2);
  ctx.translate(left, top);
  ctx.fillStyle = colour;
  ctx.rect(0, 0, w, h);
  ctx.clip();
  ctx.beginPath();
  const x = w / 2,
    y = h / 2;
  const polygon = (points: number[][]) => {
    for (const [px, py] of points) ctx.lineTo(px * w, py * h);
    ctx.closePath();
  };
  switch (shape) {
    case "capsule":
    case "bar":
      ctx.roundRect(0, 0, w, h, shape === "bar" ? unit : x);
      break;
    case "ring":
    case "disc": {
      ctx.ellipse(x, y, x, y, 0, 0, 2 * Math.PI);
      const stroke = Math.max(1.5 * unit, w * 0.16);
      if (shape === "ring" && stroke < Math.min(x, y)) {
        ctx.moveTo(w - stroke, y);
        ctx.ellipse(x, y, x - stroke, y - stroke, 0, 0, 2 * Math.PI);
      }
      break;
    }
    case "diamond":
      polygon([
        [0.5, 0],
        [1, 0.5],
        [0.5, 1],
        [0, 0.5],
      ]);
      break;
    case "star":
      // The CSS star path stops at 91%. Centre its ink, not the spare space.
      ctx.scale(1, 1 / 0.91);
      polygon([
        [0.5, 0],
        [0.61, 0.35],
        [0.98, 0.35],
        [0.68, 0.57],
        [0.79, 0.91],
        [0.5, 0.7],
        [0.21, 0.91],
        [0.32, 0.57],
        [0.02, 0.35],
        [0.39, 0.35],
      ]);
      break;
    case "chevron":
      if (!right) {
        ctx.translate(w, 0);
        ctx.scale(-1, 1);
      }
      polygon([
        [0, 0],
        [0.55, 0],
        [1, 0.5],
        [0.55, 1],
        [0, 1],
        [0.45, 0.5],
      ]);
      break;
  }
  ctx.fill("evenodd");
  // Mirror coverage too: rasterizers can give opposite edges of a curve
  // slightly different antialiasing weights.
  if (shape !== "chevron" && w >= 2) {
    ctx.setTransform(1, 0, 0, 1, left, top);
    const half = Math.floor(x);
    ctx.clearRect(w - half, 0, half, h);
    ctx.translate(w, 0);
    ctx.scale(-1, 1);
    ctx.drawImage(canvas, left, top, half, h, 0, 0, half, h);
  }
}

export function alignHighway(lane: HTMLElement) {
  const view = lane.ownerDocument.defaultView;
  const box = lane.getBoundingClientRect();
  if (!view || !box.width || !box.height) return;
  const style = view.getComputedStyle(lane);
  const read = (name: string) => parseFloat(style.getPropertyValue(name));
  const dpr = view.devicePixelRatio || 1;
  const width = read("--row-w");
  const ratio = (dpr * box.width) / width;
  if (!Number.isFinite(ratio) || ratio <= 0) return;
  const unit = (read("--hw-px") || 1) * ratio;
  const k = read("--hw-k");
  const right = lane.dataset.side === "r";
  const target = lane.querySelector<HTMLCanvasElement>(".cue-recv");
  const bar = lane.querySelector<HTMLCanvasElement>(".cue-bar");
  const light = lane.querySelector<HTMLCanvasElement>(".cue-bar-acc");
  if (!target || !bar || !light) return;
  const shape = target.dataset.shape as Shape;
  const laneH = read("--lane-h") * ratio;
  const barW = Math.max(1, Math.round(Math.min(3 * k * unit, laneH * 0.12)));
  const barH = Math.max(1, Math.round(laneH));
  // An odd-width line is centred on a pixel, an even one between pixels.
  // Round the overhang, not the total width, to keep both sides identical.
  const pad = Math.min((box.width * dpr) / 4, Math.max(10 * unit, laneH * 0.9));
  const snap = (p: number, span: number) => Math.round(p - span / 2) + span / 2;
  const edge = (right ? box.right : box.left) * dpr;
  const centre = snap(edge + (right ? -pad : pad), barW);
  // Rounding must not lengthen the exit past the core's allowance.
  const inward =
    Math.abs(centre - edge) > (box.width * dpr) / 4 ? (right ? 1 : -1) : 0;
  const x = centre + inward - box.left * dpr;
  const y = snap((box.top + box.height / 2) * dpr, barH) - box.top * dpr;
  const diamond = shape === "diamond" ? Math.SQRT2 * 0.78 : 1;
  const naturalW = Math.max(
    read("--nw") * ratio * diamond,
    shape === "bar" ? 3 * k * unit : 0,
  );
  const pointed = shape === "diamond" || shape === "star";
  const minW = Math.max(barW + 2, pointed ? Math.max(4, 3 * unit) : 0);
  const targetW =
    barW +
    2 *
      Math.max(Math.ceil((minW - barW) / 2), Math.round((naturalW - barW) / 2));
  const targetH = Math.max(
    barH % 2 || 2,
    snap((read("--nh") * ratio * diamond) / 2, barH) * 2,
  );
  const px = (name: string, v: number) =>
    lane.style.setProperty(name, `${v / ratio}px`);
  px("--bar-x", x);
  px("--bar-y", y);
  px("--travel", right ? x : box.width * dpr - x);
  lane.style.setProperty("--hw-inverse", String(1 / ratio));
  lane.style.setProperty("--hw-blur", `${3 * unit}px`);
  const colour = style.getPropertyValue("--c-hw");
  // Transparent gutters keep the ink off the antialiased canvas boundary.
  // Whole groups of four map exactly even at 125% and 150% display scale.
  const W = Math.ceil((targetW + 4) / 4) * 4,
    H = Math.ceil((Math.max(targetH, barH) + 4) / 4) * 4;
  px("--img-x", x - Math.floor(W / 2) + (barW % 2) / 2);
  px("--img-y", y - Math.floor(H / 2) + (barH % 2) / 2);
  paint(
    target,
    targetW,
    targetH,
    W,
    H,
    colour,
    shape,
    shape === "ring" ? k * unit : unit,
    right,
  );
  paint(bar, barW, barH, W, H, colour, "capsule", unit, right);
  paint(
    light,
    barW,
    barH,
    W,
    H,
    style.getPropertyValue("--c-acc"),
    "capsule",
    unit,
    right,
  );
}
