/**
 * Presentation helpers for the timer look (no rules: the core's
 * `resolveLook` decides every resolved value, timer/customization.ts wraps it).
 * Turns a resolved look into the CSS custom properties a live surface reads
 * (`--tf` face, `--tc` digits, `--tco` colons, `--toc` offsets, `--ttag`
 * tags, `--tg` ground with its effective alpha, `--tacc` cue accent).
 */
import type { Translate } from "../contracts";
import {
  DIGIT_PRESETS,
  GROUND_PRESETS,
  UNSET,
  type ResolvedLook,
  type StoredLook,
} from "./customization";

/** Timer faces in core order (`TIMER_FONT_IDS`): CSS family + display name.
 * A name with an i18n key is localized (CJK font names); the rest are the
 * fonts' own Latin names. */
export const TIMER_FACES: Readonly<
  Record<string, { family: string; name: string; nameKey?: string }>
> = Object.freeze({
  inter: { family: "Nanaho Timer Inter", name: "Inter" },
  flex: { family: "Nanaho Timer Flex", name: "Google Sans Flex" },
  chiron: {
    family: "Nanaho Timer Chiron",
    name: "Chiron GoRound",
    nameKey: "font_name_chiron",
  },
  atkinson: { family: "Nanaho Timer Atkinson", name: "Atkinson Mono" },
  b612: { family: "Nanaho Timer B612", name: "B612 Mono" },
  overpass: { family: "Nanaho Timer Overpass", name: "Overpass Mono" },
  jetbrains: { family: "Nanaho Timer JetBrains", name: "JetBrains Mono" },
  seg7: {
    family: "Nanaho Timer Seg7",
    name: "Seven-segment",
    nameKey: "font_name_seg7",
  },
});

/** CSS `font-family` value for a timer face id (unknown ids take Inter). */
export function timerFamily(id: string): string {
  const face = TIMER_FACES[id] ?? TIMER_FACES.inter;
  return `"${face.family}", "Nanaho Timer Inter", "Inter", ui-monospace, monospace`;
}

/** Preset names, in the core's preset order (i18n `color_<key>`). */
export const DIGIT_PRESET_KEYS = Object.freeze([
  "sky",
  "blush",
  "lilac",
  "lemon",
  "mint",
  "seal",
  "ink",
] as const);
export const GROUND_PRESET_KEYS = Object.freeze([
  "black",
  "navy",
  "slate",
  "plum",
  "forest",
  "crimson",
  "mist",
  "cloud",
] as const);

export const digitPresets = (): readonly { key: string; rgba: number }[] =>
  DIGIT_PRESET_KEYS.map((key, i) => ({ key, rgba: DIGIT_PRESETS[i] }));
export const groundPresets = (): readonly { key: string; rgba: number }[] =>
  GROUND_PRESET_KEYS.map((key, i) => ({ key, rgba: GROUND_PRESETS[i] }));

/** `0xRRGGBBAA` (unsigned, as the core stores it) to `#rrggbb`. */
export function rgbaHex(rgba: number): string {
  const rgb = Math.floor(rgba / 256) & 0xffffff;
  return `#${rgb.toString(16).padStart(6, "0")}`;
}

/** `#rrggbb` to an opaque `0xRRGGBBFF`, or UNSET for anything else. */
export function hexToRgba(hex: string): number {
  const m = /^#([0-9a-f]{6})$/i.exec(hex.trim());
  if (!m) return UNSET;
  return parseInt(m[1], 16) * 256 + 0xff;
}

/** `0xRRGGBBAA` to a CSS `rgb(r g b / a)` value. */
export function rgbaCss(rgba: number): string {
  const r = Math.floor(rgba / 0x1000000) & 0xff;
  const g = Math.floor(rgba / 0x10000) & 0xff;
  const b = Math.floor(rgba / 0x100) & 0xff;
  const a = (rgba & 0xff) / 255;
  return `rgb(${r} ${g} ${b} / ${Number(a.toFixed(3))})`;
}

/** Relative luminance (WCAG) of the RGB part, for picking a halo / accent. */
export function luminance(rgba: number): number {
  const ch = [
    Math.floor(rgba / 0x1000000) & 0xff,
    Math.floor(rgba / 0x10000) & 0xff,
    Math.floor(rgba / 0x100) & 0xff,
  ].map((c) => {
    const s = c / 255;
    return s <= 0.04045 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * ch[0] + 0.7152 * ch[1] + 0.0722 * ch[2];
}

/** True when the stored look is the built-in one (every field unset). */
export function isDefaultLook(look: StoredLook): boolean {
  return (
    look.font === "inter" &&
    look.digit_rgba === UNSET &&
    look.ground_rgba === UNSET &&
    look.opacity_pct === UNSET
  );
}

/** CSS custom properties for a resolved look. Custom digits pull the colon,
 * offset and tag colours from the digit colour (the core does not encode
 * them); the built-in digits keep the
 * periwinkle colon and muted offsets. */
export function lookVars(
  resolved: ResolvedLook,
  stored: StoredLook,
): Record<string, string> {
  const digits = rgbaCss(resolved.digitRgba);
  const ground = rgbaCss(resolved.groundRgba);
  const opaqueGround = rgbaCss(
    resolved.groundRgba - (resolved.groundRgba & 0xff) + 0xff,
  );
  const lightGround = luminance(resolved.groundRgba) > 0.4;
  const custom = stored.digit_rgba !== UNSET;
  return {
    "--tf": timerFamily(resolved.font),
    "--tc": digits,
    "--tco": custom
      ? `color-mix(in srgb, ${digits} 72%, ${opaqueGround})`
      : "var(--t-colon)",
    "--toc": custom
      ? `color-mix(in srgb, ${digits} 78%, ${opaqueGround})`
      : "var(--t-offset)",
    "--ttag": `color-mix(in srgb, ${custom ? digits : "var(--t-offset)"} 62%, ${opaqueGround})`,
    "--tg": ground,
    "--tg-opaque": opaqueGround,
    "--tacc": lightGround ? "var(--t-accent-light)" : "var(--t-accent-dark)",
    "--thalo":
      luminance(resolved.digitRgba) > 0.4
        ? "oklch(10% 0.03 266 / 0.9)"
        : "oklch(99% 0 0 / 0.9)",
  };
}

/** Offset tag text (`+8s`, `-1.5s`): what the readout is ahead of the timer. */
export function offsetTag(ms: number): string {
  const sign = ms < 0 ? "-" : "+";
  const s = Math.abs(ms) / 1000;
  const body = s.toFixed(2).replace(/\.?0+$/, "");
  return `${sign}${body}s`;
}

export function faceName(id: string, t: Translate): string {
  const face = TIMER_FACES[id] ?? TIMER_FACES.inter;
  return face.nameKey ? t(face.nameKey) : face.name;
}
