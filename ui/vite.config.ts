import { defineConfig } from "vite";
import { bundleGuard } from "./scripts/bundle-guard.mjs";
import { firstPaint } from "./src/lib/firstPaint.ts";
import react from "@vitejs/plugin-react";
import tailwindcss from "@tailwindcss/vite";
import { existsSync } from "node:fs";
import { resolve } from "node:path";

// Multi-page build: one HTML entry per desktop window. Each entry mounts
// the same React app with a hardcoded window role, so the host never has to
// smuggle routing state through URL fragments.
// The Nanaho mascot ships only when scripts/sync-assets.mjs copied her art
// and voice into public/mascot; otherwise her code is compiled out.
const mascot = existsSync(
  resolve(import.meta.dirname, "public/mascot/manifest.json"),
);

export default defineConfig({
  base: "./",
  resolve: { dedupe: ["react", "react-dom"] },
  plugins: [firstPaint, react(), tailwindcss(), bundleGuard("desktop")],
  define: {
    __NANAHO_MASCOT__: JSON.stringify(mascot),
  },
  build: {
    // WebView2 on Windows and WebKitGTK on Linux share this bundle.
    target: ["chrome120", "safari16"],
    // Font files stay files: an inlined face would ride in the CSS every
    // window parses, overlay included, instead of loading on demand.
    assetsInlineLimit: (file: string) =>
      file.endsWith(".woff2") ? false : undefined,
    // Consumed directly by desktop/src-tauri/tauri.conf.json (frontendDist).
    outDir: resolve(import.meta.dirname, "dist/desktop"),
    emptyOutDir: true,
    rolldownOptions: {
      input: {
        setup: resolve(import.meta.dirname, "setup.html"),
        overlay: resolve(import.meta.dirname, "overlay.html"),
        orders: resolve(import.meta.dirname, "orders.html"),
        practice: resolve(import.meta.dirname, "practice.html"),
      },
    },
  },
  server: {
    port: 5173,
    strictPort: true,
  },
});
