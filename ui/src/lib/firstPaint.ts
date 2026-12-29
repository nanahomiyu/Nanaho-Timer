import { createHash } from "node:crypto";

// A blocking head script is shared by every themed entry. It runs before
// the stylesheet (whose default palette is light), the modules or the
// asynchronous host bootstrap. The overlay has its own native ground.
const pageStyle = `<style>
  html { color-scheme: light; background: var(--bg, #edf4fe); }
  @media (prefers-color-scheme: dark) {
    html:not([data-theme]) { color-scheme: dark; background: #070e22; }
  }
  html[data-theme="dark"] { color-scheme: dark; background: var(--bg, #070e22); }
</style>`;

const nativePreference =
  'globalThis.__NANAHO_THEME__ ?? new URLSearchParams(location.search).get("theme")';
const browserPreference =
  'JSON.parse(localStorage.getItem("nanaho.web.settings.v1"))?.theme';

export function firstPaintHtml(html: string): string {
  if (html.includes('data-window="overlay"')) return html;
  const preference = html.includes('data-web="1"')
    ? browserPreference
    : nativePreference;
  const script = `{
    let theme;
    try { theme = ${preference}; } catch {}
    document.documentElement.dataset.theme =
      theme === "dark" || theme === "light" ? theme :
      matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
  }`;
  // The bundled WKWebView permits exactly this inline script.
  if (html.includes("FIRST_PAINT_HASH")) {
    const hash = createHash("sha256").update(script).digest("base64");
    html = html.replace("FIRST_PAINT_HASH", `sha256-${hash}`);
  }
  return html.replace(
    "<title>",
    `${pageStyle}\n<script>${script}</script>\n<title>`,
  );
}

export const firstPaint = {
  name: "first-paint",
  transformIndexHtml: firstPaintHtml,
};
