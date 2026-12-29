// The manifest in assets/mascot or NANAHO_MASCOT_DIR enables the mascot.
// Without it the build skips the assets and Vite compiles out the mascot
// code (__NANAHO_MASCOT__ = false), so the app also runs without the folder.
import { cpSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";
import { mascot, repo } from "./asset-paths.mjs";

export function mascotSource() {
  const dir = process.env.NANAHO_MASCOT_DIR
    ? resolve(repo, process.env.NANAHO_MASCOT_DIR)
    : mascot;
  return existsSync(resolve(dir, "manifest.json")) ? dir : null;
}

/**
 * Her voice codec per build (NANAHO_VOICE): every clip is AAC-LC `.m4a` with
 * an Ogg Opus `.ogg` twin (`alt`). The browser build keeps both and picks by
 * `canPlayType`; a desktop build ships one: "aac" for WebView2 (Windows),
 * "opus" for the AppImage, whose WebKitGTK decodes with the host's GStreamer
 * (Opus and Ogg are in gst-plugins-base, which WebKitGTK needs; AAC needs
 * gst-libav or another plugin a distro may not install).
 */
export const VOICE_CODECS = ["both", "aac", "opus"];

export function voiceCodec(env = process.env) {
  const v = env.NANAHO_VOICE || "both";
  if (!VOICE_CODECS.includes(v)) {
    throw new Error(
      `NANAHO_VOICE must be one of ${VOICE_CODECS.join(", ")}, not ${v}`,
    );
  }
  return v;
}

/**
 * Copies her folder to `dest` (everything in it is read by the live stage),
 * with one voice codec when `codec` is "aac" or "opus": the other files stay
 * behind and each clip's `file` names the shipped one, with no `alt`.
 */
export function copyMascot(src, dest, codec = voiceCodec()) {
  const drop = { aac: ".ogg", opus: ".m4a" }[codec];
  cpSync(src, dest, {
    recursive: true,
    filter: (p) => !drop || !p.endsWith(drop),
  });
  if (!drop) return;
  const at = resolve(dest, "manifest.json");
  const manifest = JSON.parse(readFileSync(at, "utf8"));
  for (const clip of Object.values(manifest.clips)) {
    if (codec === "opus") {
      if (!clip.alt) throw new Error(`${clip.file} has no Opus twin`);
      clip.file = clip.alt.file;
      clip.sha256 = clip.alt.sha256;
    }
    delete clip.alt;
  }
  writeFileSync(at, JSON.stringify(manifest));
}
