import js from "@eslint/js";
import globals from "globals";
import tseslint from "typescript-eslint";
import reactHooks from "eslint-plugin-react-hooks";
import reactRefresh from "eslint-plugin-react-refresh";

// Flat config for ESLint 10. Composes:
//   - @eslint/js recommended (base JS rules)
//   - typescript-eslint recommended (TS-aware rules)
//   - eslint-plugin-react-hooks (rules-of-hooks + exhaustive-deps)
//   - eslint-plugin-react-refresh (fast-refresh boundary safety)
// The app is a browser-only multi-window React frontend, so browser globals
// are enabled and build artifacts are ignored.
export default tseslint.config(
  {
    ignores: ["dist", "public", "node_modules"],
  },
  {
    files: ["**/*.{ts,tsx}"],
    extends: [js.configs.recommended, ...tseslint.configs.recommended],
    languageOptions: {
      ecmaVersion: 2022,
      globals: globals.browser,
    },
    plugins: {
      "react-hooks": reactHooks,
      "react-refresh": reactRefresh,
    },
    rules: {
      ...reactHooks.configs.recommended.rules,
      "react-refresh/only-export-components": [
        "warn",
        { allowConstantExport: true },
      ],
      // eslint-plugin-react-hooks v7's `recommended` preset adds two new
      // heuristic rules that misfire on this codebase's intentional,
      // React-team-endorsed patterns:
      //   - `react-hooks/refs` flags (a) forwarding a `RefObject` prop into a
      //     child's `ref={}` (OverlayWindow/Timeline — that is NOT reading
      //     `.current` during render, just passing the object through) and
      //     (b) the documented "latest ref" sync `ref.current = latestProp`
      //     during render (OrdersWindow — react.dev's own pattern for reading
      //     fresh props inside stable effect callbacks).
      //   - `react-hooks/set-state-in-effect` flags the deliberate one-way
      //     latch `setSawSync(true)` in SetupWindow's sync effect — a single
      //     guarded transition, not a cascading-render loop.
      // rules-of-hooks and exhaustive-deps stay on. Disabled here rather than
      // sprinkling per-line eslint-disable comments across working code.
      "react-hooks/refs": "off",
      "react-hooks/set-state-in-effect": "off",
      // Honour the `_`-prefix convention for intentionally-unused bindings
      // (e.g. `isParkedSetupWindow`'s params, kept to preserve the shared
      // gate's signature even though nothing parks now - see visibility.ts).
      "@typescript-eslint/no-unused-vars": [
        "error",
        { argsIgnorePattern: "^_", varsIgnorePattern: "^_" },
      ],
    },
  },
);
