/**
 * The clean-room Spine player: original implementation of the Spine 3.6 JSON
 * format, not derived from Esoteric runtimes. This module reads the
 * texture-atlas text that accompanies the skeleton (the libGDX atlas
 * layout: a page header, then one block per region).
 *
 * Supported, as this character's atlas uses: one page, unrotated regions,
 * whitespace stripping (orig / offset). Anything else fails loudly.
 */
import { SpineFormatError } from "./math";

export interface AtlasRegion {
  name: string;
  /** Texture coordinates of the packed rectangle (v grows downward, as in the image). */
  u: number;
  v: number;
  u2: number;
  v2: number;
  /** Packed size in atlas pixels. */
  width: number;
  height: number;
  /** Size of the image before whitespace was stripped. */
  originalWidth: number;
  originalHeight: number;
  /** Where the packed rectangle sits inside the original image: from the left, from the bottom. */
  offsetX: number;
  offsetY: number;
}

export interface Atlas {
  /** Declared page size in pixels: UVs are relative to it, so any texture resolution can be bound. */
  pageWidth: number;
  pageHeight: number;
  regions: Map<string, AtlasRegion>;
}

const pair = (value: string, what: string): [number, number] => {
  const m = /^\s*(-?\d+)\s*,\s*(-?\d+)\s*$/.exec(value);
  if (!m) throw new SpineFormatError(`atlas: ${what} "${value}" is not "a,b"`);
  return [Number(m[1]), Number(m[2])];
};

export function parseAtlas(text: string): Atlas {
  const lines = text.replace(/\r\n?/g, "\n").split("\n");
  let i = 0;
  while (i < lines.length && lines[i].trim() === "") i++;
  if (i >= lines.length) throw new SpineFormatError("atlas: empty");
  i++; // page image name (the texture is bound by the caller)

  let pageWidth = 0;
  let pageHeight = 0;
  const regions = new Map<string, AtlasRegion>();
  // Page fields: "key: value" lines right after the page name.
  for (; i < lines.length; i++) {
    const line = lines[i];
    const m = /^(\w+)\s*:\s*(.*)$/.exec(line);
    if (!m || /^\s/.test(line)) break;
    if (m[1] === "size") [pageWidth, pageHeight] = pair(m[2], "page size");
    else if (m[1] === "repeat" && m[2].trim() !== "none")
      throw new SpineFormatError("atlas: repeating pages are not implemented");
  }
  if (!(pageWidth > 0 && pageHeight > 0))
    throw new SpineFormatError("atlas: page without a size");

  let region: { name: string; fields: Map<string, string> } | null = null;
  const finish = () => {
    if (!region) return;
    const f = region.fields;
    const get = (k: string) => {
      const v = f.get(k);
      if (v === undefined)
        throw new SpineFormatError(
          `atlas: region "${region!.name}" has no ${k}`,
        );
      return v;
    };
    if ((f.get("rotate") ?? "false").trim() !== "false") {
      throw new SpineFormatError(
        `atlas: region "${region.name}" is rotated (not implemented)`,
      );
    }
    const [x, y] = pair(get("xy"), "xy");
    const [w, h] = pair(get("size"), "size");
    const [ow, oh] = f.has("orig") ? pair(get("orig"), "orig") : [w, h];
    const [ox, oy] = f.has("offset") ? pair(get("offset"), "offset") : [0, 0];
    regions.set(region.name, {
      name: region.name,
      u: x / pageWidth,
      v: y / pageHeight,
      u2: (x + w) / pageWidth,
      v2: (y + h) / pageHeight,
      width: w,
      height: h,
      originalWidth: ow,
      originalHeight: oh,
      offsetX: ox,
      offsetY: oy,
    });
    region = null;
  };

  for (; i < lines.length; i++) {
    const line = lines[i];
    if (line.trim() === "") {
      finish();
      // A blank line followed by more content would start a second page.
      if (lines.slice(i + 1).some((l) => l.trim() !== "")) {
        throw new SpineFormatError(
          "atlas: more than one page (one draw call needs one texture)",
        );
      }
      break;
    }
    const field = /^\s+(\w+)\s*:\s*(.*)$/.exec(line);
    if (field) {
      if (!region)
        throw new SpineFormatError(`atlas: field outside a region: "${line}"`);
      region.fields.set(field[1], field[2]);
    } else {
      finish();
      region = { name: line.trim(), fields: new Map() };
    }
  }
  finish();
  return { pageWidth, pageHeight, regions };
}
