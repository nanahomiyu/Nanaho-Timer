import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";
import tailwindcss from "@tailwindcss/vite";
import { resolve } from "node:path";

// Multi-page build: one HTML entry per pywebview window. Each entry mounts
// the same React app with a hardcoded window role, so the Python side never
// has to smuggle routing state through URL fragments.
export default defineConfig({
  base: "./",
  plugins: [react(), tailwindcss()],
  build: {
    // The app only ever runs inside the evergreen WebView2 runtime, so pin an explicit modern target for deterministic output.
    target: "chrome120",
    // Built straight into the Python package so PyInstaller's datas entry
    // and the from-source dev path resolve the same directory.
    outDir: resolve(import.meta.dirname, "../src/allb_timer/webui/dist"),
    emptyOutDir: true,
    rolldownOptions: {
      input: {
        setup: resolve(import.meta.dirname, "setup.html"),
        overlay: resolve(import.meta.dirname, "overlay.html"),
        orders: resolve(import.meta.dirname, "orders.html"),
        menu: resolve(import.meta.dirname, "menu.html"),
      },
    },
  },
  server: {
    port: 5173,
    strictPort: true,
  },
});
