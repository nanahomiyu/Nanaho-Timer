// The desktop entry point defaults to the timer and practice bindings.
import { buildCore } from "../../packages/shared/scripts/build-core.mjs";
buildCore(process.argv[2] ?? "app");
