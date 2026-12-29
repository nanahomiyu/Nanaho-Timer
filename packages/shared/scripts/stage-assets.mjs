// Validate all shared inputs before replacing any staged copies.
import { readFileSync, statSync } from "node:fs";
import { resolve } from "node:path";
import { fonts, icons, iconMaster, inter, notices, orders, practice } from "../../../ui/scripts/asset-paths.mjs";
import { mascotSource } from "../../../ui/scripts/mascot-source.mjs";
import { syncUiAssets } from "../../../ui/scripts/sync-assets.mjs";

function check(file) {
  const stat = statSync(file);
  if (!stat.isFile() || !stat.size) throw new Error("Missing or empty asset: " + file);
}

check(iconMaster);
check(inter);
check(notices);
for (const name of ["nanaho_timer.png", "nanaho_timer_96.webp"]) check(resolve(icons, name));
for (const name of ["court.webp", "NOTICE.md"]) check(resolve(practice, name));
const fontManifest = JSON.parse(readFileSync(resolve(fonts, "manifest.json"), "utf8"));
for (const name of ["timer-metrics.json", "NOTICE.md", ...Object.keys(fontManifest.licenses)]) {
  check(resolve(fonts, name));
}
for (const { files } of fontManifest.fonts) check(resolve(fonts, files.woff2.path));
const catalog = JSON.parse(readFileSync(resolve(orders, "orders.json"), "utf8"));
if (!catalog.length) throw new Error("No orders in the catalogue");
for (const { icon } of catalog) check(resolve(orders, icon));
for (const name of ["NOTICE.md", "TacticsIconM082.png", "TacticsIconM121.png"]) check(resolve(orders, name));

const mascot = mascotSource();
if (mascot) {
  const manifest = JSON.parse(readFileSync(resolve(mascot, "manifest.json"), "utf8"));
  for (const name of ["figure.json", "figure.webp", "staging.json", "NOTICE.md"])
    check(resolve(mascot, name));
  for (const clip of Object.values(manifest.clips)) {
    check(resolve(mascot, clip.file));
    check(resolve(mascot, clip.alt.file));
  }
}
syncUiAssets();
