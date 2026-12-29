// Check the production graph as well as strings: an embedded binding can
// survive tree shaking without leaving a .wasm file or a readable URL.
export function bundleGuard(target) {
  return {
    name: "nanaho-bundle-guard",
    apply: "build",
    writeBundle(_, bundle) {
      const chunks = Object.values(bundle).filter(
        (file) => file.type === "chunk",
      );
      const practice = chunks.find((chunk) => chunk.name === "Practice");
      if (target !== "mac" && !practice?.isDynamicEntry) {
        throw new Error("Practice must have a lazy entry");
      }
      for (const { fileName, code, modules, imports } of chunks) {
        const ids = Object.keys(modules).map((id) => id.replaceAll("\\", "/"));
        const reject = (reason) => {
          throw new Error(
            target + " bundle: " + fileName + " includes " + reason,
          );
        };
        if (
          target !== "web" &&
          (/\/api\/time|speed\.cloudflare\.com|nanaho_wasm_sync|syncclock_/i.test(
            code,
          ) ||
            ids.some((id) =>
              /\/src\/(browser\/|web\/(webSync|syncCore|webBridge)\.)/.test(id),
            ))
        )
          reject("browser sync");
        if (
          target !== "desktop" &&
          (/__TAURI|@tauri-apps|node:(?:fs|child_process)/.test(code) ||
            ids.some((id) => /@tauri-apps\/|vite-browser-external:/.test(id)))
        )
          reject("native desktop APIs");
        if (target === "web" && ids.some((id) => id.includes("/src/web/mac/")))
          reject("the Mac bridge");
        if (
          target === "mac" &&
          ids.some((id) =>
            /\/src\/(?:app\/|lib\/)?(?:practice|mascot)\//.test(id),
          )
        ) {
          reject("practice or mascot code");
        }
        if (practice && imports.includes(practice.fileName))
          reject("a static import of Practice");
        if (
          fileName !== practice?.fileName &&
          /nanaho_wasm_practice/.test(code)
        ) {
          reject("practice WASM outside the lazy entry");
        }
      }
      if (target === "desktop" && "app.html" in bundle)
        throw new Error("Browser page in desktop build");
      if (Object.keys(bundle).some((name) => name.endsWith(".wasm"))) {
        throw new Error("Unexpected external WASM file");
      }
    },
  };
}
