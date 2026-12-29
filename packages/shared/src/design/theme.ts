/**
 * Theme resolution: `light`, `dark` or `system` becomes `data-theme` on <html>.
 * `system` follows `prefers-color-scheme` live (matchMedia listener).
 */

export type ThemeKey = "light" | "dark" | "system";

let media: MediaQueryList | undefined;
let currentPreference: ThemeKey = "system";

/** Looked up on first use: a page rendered on a server can import this file. */
function systemScheme(): MediaQueryList {
  if (!media) {
    media = window.matchMedia("(prefers-color-scheme: dark)");
    media.addEventListener("change", () => {
      if (currentPreference === "system") applyTheme("system");
    });
  }
  return media;
}

function resolved(pref: ThemeKey): "light" | "dark" {
  const dark = systemScheme().matches;
  if (pref === "light" || pref === "dark") return pref;
  return dark ? "dark" : "light";
}

export function applyTheme(pref: ThemeKey): void {
  currentPreference = pref;
  setThemeAttribute(resolved(pref));
}

/**
 * Every colour changes in the same frame. Buttons, chips and switches carry
 * colour transitions for hover / state; left on during a theme switch they
 * would trail the page by up to 240 ms. `data-theme-switching` turns them off
 * (global.css) for the switch, the style flush applies the new colours with
 * them off, and the attribute goes two frames later.
 */
function setThemeAttribute(theme: "light" | "dark"): void {
  const root = document.documentElement;
  if (root.dataset.theme === theme) return;
  root.setAttribute("data-theme-switching", "");
  root.dataset.theme = theme;
  void getComputedStyle(root).color;
  requestAnimationFrame(() =>
    requestAnimationFrame(() => root.removeAttribute("data-theme-switching")),
  );
}

/**
 * Whether `document.startViewTransition` is safe to invoke on this host.
 * WebKitGTK on Linux (especially with compositing disabled, the desktop app's
 * default) segfaults inside `startViewTransition` on visible theme changes, so
 * Linux WebKit hosts bypass it and apply the theme directly.
 */
export function supportsViewTransition(
  nav: Pick<Navigator, "userAgent" | "platform"> = navigator,
  doc: Document & { startViewTransition?: unknown } = document,
): boolean {
  if (typeof doc.startViewTransition !== "function") return false;
  if (doc.documentElement?.dataset?.noViewTransition === "1") return false;
  const ua = nav.userAgent ?? "";
  const plat = nav.platform ?? "";
  const isLinux = /\bLinux\b/i.test(ua) || /\bLinux\b/i.test(plat);
  const isWebKitOnly =
    /AppleWebKit\//.test(ua) && !/Chrome|Chromium|Edg|Android/i.test(ua);
  if (isLinux && isWebKitOnly) return false;
  return true;
}

/**
 * Switch theme with a short crossfade (View Transitions where the engine has
 * them and motion is welcome; an instant switch otherwise). The new theme is
 * applied locally at once; `request` persists it and the settings push that
 * follows re-applies the same value.
 */
export function transitionTheme(
  next: ThemeKey,
  request: () => Promise<unknown>,
): void {
  const doc = document as Document & {
    startViewTransition?: (update: () => void) => unknown;
  };
  const reduce = window.matchMedia?.(
    "(prefers-reduced-motion: reduce)",
  ).matches;
  const visible = resolved(next) !== resolved(currentPreference);
  if (supportsViewTransition(navigator, doc) && !reduce && visible) {
    doc.startViewTransition!(() => applyTheme(next));
  } else {
    applyTheme(next);
  }
  void request();
}
