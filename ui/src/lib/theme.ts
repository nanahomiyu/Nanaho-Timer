/**
 * Theme resolution: `light` / `dark` / `system` → `data-theme` on <html>.
 * `system` follows `prefers-color-scheme` live (matchMedia listener).
 */

import type { ThemeKey } from "./bridge";

const media = window.matchMedia("(prefers-color-scheme: dark)");
let currentPreference: ThemeKey = "system";

function resolved(pref: ThemeKey): "light" | "dark" {
  if (pref === "light" || pref === "dark") return pref;
  return media.matches ? "dark" : "light";
}

export function applyTheme(pref: ThemeKey): void {
  currentPreference = pref;
  document.documentElement.dataset.theme = resolved(pref);
}

export function resolvedTheme(): "light" | "dark" {
  return resolved(currentPreference);
}

media.addEventListener("change", () => {
  if (currentPreference === "system") applyTheme("system");
});

/** Theme cycle order: light → dark → system. */
export function nextTheme(current: ThemeKey): ThemeKey {
  const order: ThemeKey[] = ["light", "dark", "system"];
  const idx = order.indexOf(current);
  return order[(idx + 1) % order.length];
}

/** Glyph for the theme button. */
export function themeGlyph(pref: ThemeKey): string {
  if (pref === "dark") return "☼"; // ☼ — switch to light
  if (pref === "light") return "☾"; // ☾ — switch to dark
  return "◑"; // ◑ — system
}
