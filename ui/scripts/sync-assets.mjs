// Copy shared assets from the Python package into ui/public so the
// frontend is self-contained when served. Runs automatically before
// `npm run dev` / `npm run build` (see package.json pre-scripts).
// The copies are gitignored — src/allb_timer/assets stays the single
// committed source.
import { cpSync, mkdirSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const repo = resolve(here, "..", "..");
const assets = resolve(repo, "src", "allb_timer", "assets");
const pub = resolve(here, "..", "public");

mkdirSync(resolve(pub, "fonts"), { recursive: true });
cpSync(resolve(assets, "fonts", "Inter-Bold.ttf"), resolve(pub, "fonts", "Inter-Bold.ttf"));
mkdirSync(resolve(pub, "orders"), { recursive: true });
cpSync(resolve(assets, "orders"), resolve(pub, "orders"), {
  recursive: true,
  filter: (src) => !src.endsWith(".json"),
});
cpSync(resolve(assets, "icons", "nanaho_timer.png"), resolve(pub, "app-icon.png"));
console.log("ui/public assets synced from src/allb_timer/assets");
