// Keep WOFF2 files in src/assets/fonts so Vite fingerprints the relative
// URLs in src/styles/fonts.css for the embedded desktop app. The desktop
// bundle includes THIRD_PARTY_NOTICES.txt for the fonts' OFL licences.
import { cpSync, mkdirSync, readdirSync, rmSync } from "node:fs";
import { resolve } from "node:path";
import {
  fonts,
  icons,
  inter,
  notices,
  orders,
  practice,
} from "./asset-paths.mjs";
import { copyMascot, mascotSource, voiceCodec } from "./mascot-source.mjs";

export function syncUiAssets(ui = resolve(import.meta.dirname, "..")) {
  const pub = resolve(ui, "public");
  const srcFonts = resolve(ui, "src", "assets", "fonts");

  for (const dir of ["fonts", "orders", "practice", "mascot"]) {
    rmSync(resolve(pub, dir), { recursive: true, force: true });
  }
  rmSync(resolve(pub, "app-icon.png"), { force: true });
  mkdirSync(resolve(pub, "fonts"), { recursive: true });
  cpSync(inter, resolve(pub, "fonts", "Inter-Bold.ttf"));
  cpSync(notices, resolve(pub, "THIRD_PARTY_NOTICES.txt"));
  rmSync(srcFonts, { recursive: true, force: true });
  mkdirSync(srcFonts, { recursive: true });
  for (const name of readdirSync(resolve(fonts, "woff2"))) {
    if (name.endsWith(".woff2"))
      cpSync(resolve(fonts, "woff2", name), resolve(srcFonts, name));
  }
  // Per-face timer metrics (ink boxes, line metrics): lib/timerMetrics.ts.
  cpSync(
    resolve(fonts, "timer-metrics.json"),
    resolve(srcFonts, "timer-metrics.json"),
  );
  mkdirSync(resolve(pub, "orders"), { recursive: true });
  cpSync(orders, resolve(pub, "orders"), { recursive: true });
  // Bundle the setup header's Nanaho button with the app.
  cpSync(
    resolve(icons, "nanaho_timer_96.webp"),
    resolve(ui, "src", "assets", "app-icon.webp"),
  );
  // The practice court (assets/practice): bundled from src/assets so Vite
  // fingerprints it into the lazy practice chunk's CSS (fetched only while
  // practice shows). Include the court's notice in the desktop bundle.
  const srcPractice = resolve(ui, "src", "assets", "practice");
  rmSync(srcPractice, { recursive: true, force: true });
  mkdirSync(srcPractice, { recursive: true });
  cpSync(resolve(practice, "court.webp"), resolve(srcPractice, "court.webp"));
  mkdirSync(resolve(pub, "practice"), { recursive: true });
  cpSync(resolve(practice, "NOTICE.md"), resolve(pub, "practice", "NOTICE.md"));
  // The Nanaho mascot (see mascot-source.mjs): copied only when present, and
  // removed otherwise so a stale copy never ships in a build without it.
  const mascot = mascotSource();
  const voice = voiceCodec();
  if (mascot) copyMascot(mascot, resolve(pub, "mascot"), voice);
  console.log(
    mascot
      ? `mascot assets synced (voice: ${voice})`
      : "no mascot assets: building without her",
  );
}

// Direct invocation stages the UI without rebuilding the core.
if (import.meta.main) syncUiAssets();
