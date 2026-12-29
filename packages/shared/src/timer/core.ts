/**
 * packages/shared/scripts/build-core.mjs embeds core/bindings/wasm as
 * base64, avoiding a file fetch and MIME requirements. Asynchronous
 * `WebAssembly.instantiate` avoids the main-thread size limit. Top-level
 * await keeps the timer facade synchronous once its imports resolve.
 */
import init, * as wasm from "../../../../ui/src/lib/core/generated/nanaho_wasm.js";
import wasmBase64 from "../../../../ui/src/lib/core/generated/wasm_b64.js";
import { decodeBase64 } from "./decodeBase64";

await init({ module_or_path: decodeBase64(wasmBase64) });

export const core = wasm;
export type FrameRenderer = wasm.FrameRenderer;
