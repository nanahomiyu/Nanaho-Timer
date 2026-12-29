// Keep generated files next to their loaders. Desktop builds need only
// the timer and practice bindings, so sync is a separate target.
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = resolve(import.meta.dirname, "../../..");
const core = join(root, "core");
const target = "wasm32-unknown-unknown";
const profile = "wasm-release";
const modules = {
  app: {
    nanaho_wasm: "ui/src/lib/core/generated",
    nanaho_wasm_practice: "ui/src/lib/practice/generated",
  },
  sync: { nanaho_wasm_sync: "ui/src/web/core/generated" },
};

// rustup selects core/rust-toolchain.toml from cwd. A user-wide cargo cache
// must not redirect cargo away from the file passed to wasm-bindgen.
const env = { ...process.env, CARGO_TARGET_DIR: join(core, "target") };
function run(command, args) {
  execFileSync(command, args, { cwd: core, env, stdio: "inherit" });
}

function generate(crate, stage) {
  run("wasm-bindgen", [
    "--target",
    "web",
    "--out-dir",
    stage,
    "--remove-name-section",
    "--remove-producers-section",
    "--omit-default-module-path",
    join(env.CARGO_TARGET_DIR, target, profile, crate + ".wasm"),
  ]);
  const wasm = join(stage, crate + "_bg.wasm");
  // The exact Binaryen build comes from the lock, independent of PATH.
  run(process.execPath, [
    fileURLToPath(import.meta.resolve("binaryen/bin/wasm-opt")),
    "-Oz",
    "--enable-bulk-memory",
    "--enable-nontrapping-float-to-int",
    "--enable-sign-ext",
    "--enable-mutable-globals",
    "--strip-debug",
    "--strip-producers",
    wasm,
    "-o",
    wasm,
  ]);
  const bytes = readFileSync(wasm);
  if (!WebAssembly.validate(bytes)) throw new Error("Invalid WASM for " + crate);
  for (const ext of [".js", ".d.ts"]) {
    if (!readFileSync(join(stage, crate + ext)).length) throw new Error("Empty " + crate + ext);
  }
  // No fetch or runtime URL: also works in Node and on the Mac bundle scheme.
  writeFileSync(join(stage, "wasm_b64.js"), 'export default "' + bytes.toString("base64") + '";\n');
  writeFileSync(
    join(stage, "wasm_b64.d.ts"),
    "declare const wasmBase64: string;\nexport default wasmBase64;\n",
  );
  rmSync(wasm);
  rmSync(wasm + ".d.ts", { force: true });
  console.log("build-core:", crate, bytes.length, "bytes");
}

// Directory renames publish a complete set of glue, declarations and bytes.
// Windows cannot rename onto a populated directory, so retain a rollback copy.
function publish(stage, dest) {
  const backup = stage + ".old";
  const replace = existsSync(dest);
  if (replace) renameSync(dest, backup);
  try {
    renameSync(stage, dest);
  } catch (error) {
    if (replace) renameSync(backup, dest);
    throw error;
  }
  if (replace) rmSync(backup, { recursive: true });
}

export function buildCore(group) {
  if (!Object.hasOwn(modules, group)) throw new Error("Usage: build-core.mjs app|sync");
  const version = execFileSync("wasm-bindgen", ["--version"], { cwd: core, encoding: "utf8" }).trim();
  if (version !== "wasm-bindgen 0.2.130") {
    throw new Error("Expected wasm-bindgen 0.2.130, found " + version);
  }
  run("rustup", ["target", "add", target]);
  run("cargo", [
    "build",
    "--locked",
    "--profile",
    profile,
    "--target",
    target,
    ...Object.keys(modules[group]).flatMap((crate) => ["-p", crate]),
  ]);
  const pending = [];
  try {
    for (const [crate, path] of Object.entries(modules[group])) {
      const dest = join(root, path);
      mkdirSync(dirname(dest), { recursive: true });
      const stage = mkdtempSync(dest + ".stage-");
      pending.push({ stage, dest });
      generate(crate, stage);
    }
    for (const { stage, dest } of pending) publish(stage, dest);
  } finally {
    for (const { stage } of pending) rmSync(stage, { recursive: true, force: true });
  }
}

if (import.meta.main) buildCore(process.argv[2]);
