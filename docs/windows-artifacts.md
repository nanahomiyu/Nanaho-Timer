# Windows App

## Main Build

The Windows release artifact is `NanahoTimer.exe`, a standalone portable x64
Tauri v2 GUI executable (`desktop/src-tauri/`, crate `nanaho-desktop`, Rust
`1.100.1`, Tauri `2.13.1`, WebView2), produced on Windows by
`scripts\build_windows_artifacts.ps1`. Double-click to run; no installer and
no companion CLI or sidecar DLLs are required.

Requirements on a Windows x64 build machine:

- Visual Studio Build Tools (MSVC x64)
- Node 24 (`npm@11.x`)
- [rustup](https://rustup.rs) (toolchain pinned by `core/rust-toolchain.toml`
  and `desktop/src-tauri/rust-toolchain.toml`), the `wasm32-unknown-unknown`
  target, and `wasm-bindgen-cli 0.2.130`

Run `scripts\build_windows_artifacts.ps1` from the repository root. It runs a
clean `npm ci`, builds `ui\dist\desktop` via `npm run build:desktop` with
`NANAHO_VOICE=aac`, compiles the portable EXE via
`npm run tauri -- build --ci --no-bundle -- --locked`, verifies that the binary
is a standalone x64 PE32+ GUI image (no console window and no DLL imports
matching the four rejected prefixes `python*`, `webview2loader*`, `vcruntime*`,
or `msvcp*`), and prints its SHA-256.

The timer, sync, customisation, rhythm, and Battle Practice rules come from
`core/crates/nanaho_core`: the desktop host links `nanaho_core` directly in
Rust, and `packages/shared/scripts/build-core.mjs` compiles the frontend WASM
modules (`nanaho_wasm`, `nanaho_wasm_practice`) embedded into `ui/dist/desktop`.

## Current Windows UI (Tauri v2 + WebView2 + React)

The Windows app is a single **Tauri v2 Rust process** (`desktop/src-tauri/`)
hosting a **Vite 8 (Rolldown + Oxc) + React 19 + TypeScript 5.9 + Radix UI**
frontend (`packages/shared` + `ui/`). Rust is the sole authority for NTP time
sync, OS timezone rules, battle schedule boundaries, recoverable atomic
settings, window placement, native menus, and single-instance locking; the
frontend projects the disciplined clock synchronously in WASM (`core.ClockModel`
with a 10 s watchdog) and renders on the core frame grid. Full architecture and
invariants: [windows-webview-architecture.md](windows-webview-architecture.md).

### Flow when you double-click `NanahoTimer.exe`

1. The app detects the current timezone automatically (the `zone` module in
   `desktop/src-tauri/src/`). Windows registry key names
   (`HKLM\SYSTEM\CurrentControlSet\Control\TimeZoneInformation\TimeZoneKeyName`)
   map to IANA zones via the bundled Unicode CLDR table
   (`desktop/src-tauri/src/windows_zones_data.rs`) and `jiff`'s bundled tzdb
   (`tzdb-bundle-always`); `DynamicDaylightTimeDisabled` handles fixed-offset
   DST-off mode, and HK/CN users on "China Standard Time" are disambiguated
   using `GetUserDefaultGeoName` and `GetUserDefaultLocaleName`. `WM_TIMECHANGE`
   and the 1 Hz zone watch trigger live mid-session refresh.
2. Remote NTP time sync starts automatically on a dedicated Rust driver thread
   (the `sync_driver` and `probe` modules in `desktop/src-tauri/src/`).
   Cold-start probes a regional NTP subset keyed off the local timezone
   (`cn` / `hk` / `mo` / `jp` / `tw` / `my` / `au` / `us`) and widens to the
   six-operator `auto` pool when fewer than 3 regional servers agree (or on
   `UNSYNCED` / `RED`). Steady-state narrows to Cloudflare primary + `auto`
   fallback. `WM_POWERBROADCAST` wakes the driver immediately on resume from
   sleep.
3. **Top-right header** holds Nanaho's show/hide portrait button (when mascot
   assets are present), the System / Light / Dark segmented theme toggle, and
   the globe language picker (`English / 繁體中文 / 简体中文 / 日本語`). All
   settings persist atomically in `%USERPROFILE%\.nanaho_timer.json` (with
   `.bak` / `.bad` recovery if damaged).
4. Pick the battle start time, adjust the **overlay scale slider** (50-300 %,
   soft-snapping to presets), timer look, offsets (up to 6), or rhythm aids.
5. Click **Start Floating Timer**.
6. A compact, non-activating, always-on-top floating timer window opens over
   games without stealing focus (`WS_EX_NOACTIVATE` / `SW_SHOWNOACTIVATE` /
   `SWP_NOACTIVATE`), remembers its dragged position per monitor across
   restarts, and supports click-through locking (`WS_EX_TRANSPARENT |
   WS_EX_LAYERED`). The setup window stays visible alongside it and streams
   every edit live.

### Sync Region override

When auto-detection is wrong (VPN, mis-set region, country without a regional
pool), the setup screen exposes a **Sync Region** picker backed by
`Settings.sync_region` in `{detect, cn, hk, mo, jp, tw, my, au, us, global}`.
The override applies to the NTP pool only - battle-time math always uses the
real OS timezone. A change persists and triggers an immediate re-sync against
the forced pool (never widening). Mirrored on iOS and Android.

### Legion Match Order Tracker

Interactive, real-time tracker for *Assault Lily Last Bullet* レギオンマッチ
orders sharing the synced battle clock, with Us / Enemy palettes, live status
cards, mirrored vertical timeline, drag-to-reorder, undo/redo, and +-1 s
keyboard nudging. Full design: [order-tracker.md](order-tracker.md).

## Floating Timer Behavior

The floating timer is intentionally minimal:

- no phase label, no sync badge, no progress bar, no extra controls
- ink-boxed timer surface (`assets/fonts/timer-metrics.json`) with tabular
  Inter Bold or any of the 7 additional bundled timer faces (`tnum`), custom
  colours and opacity (automatic digit outline below 45 %)
- fixed-width digit groups so digits never shift sideways while changing
- repainting runs on the core frame grid (`10 / 15 / 30 / 60 / 120 fps`,
  default 10 fps) locked to the synced second via synchronous WASM `ClockModel`
  projection
- growing minutes field (WAITING hours out -> `421:44:12`) fits cleanly
  without truncating
- dragged position persists per connected monitor across restarts; lock toggle
  enables click-through; right-click opens the **native OS context menu**
  (`desktop/src-tauri/src/menu.rs`, also mirrored on the system tray) with pin
  toggle, click-through lock, size presets (50-300 % + custom in Setup), Order
  Tracker, reset position, and stop.

## Error Logging

If startup fails before the UI is reachable, the host writes:

- `%USERPROFILE%\NanahoTimer-error.log`

and shows a native Windows error dialog.

## Localization

The top-right globe picker writes the chosen locale to
`%USERPROFILE%\.nanaho_timer.json`. The app display name changes per locale
(`Nanaho Timer`, `七保計時器`, `七保计时器`, `七保タイマー`). The canonical
JSON catalogues live in `packages/shared/locales/*.json`.

## Theme

The same JSON stores `theme` (`system` / `light` / `dark`, default `system`).
The frontend applies CSS custom properties + `prefers-color-scheme` for instant
re-skinning, and the host updates the native Windows titlebar via
`DwmSetWindowAttribute`.

## Build dependencies

Declared in root `package.json`, `desktop/src-tauri/Cargo.toml`, and
`core/Cargo.toml`:

- **Rust `1.100.1`** (`desktop/src-tauri/rust-toolchain.toml` and
  `core/rust-toolchain.toml`), `wasm32-unknown-unknown` target, and
  `wasm-bindgen-cli 0.2.130`
- **Node 24** (`npm@11.x`) and Visual Studio Build Tools (MSVC x64)
- **Tauri `2.13.1`** (`tauri`, `tauri-build 2.8.1`,
  `tauri-plugin-single-instance 2.5.5`), **`windows-sys 0.101.0`**, and
  **`jiff 1.1.1`** with `tzdb-bundle-always` (bundled IANA tzdb)
- **Bundled CLDR data**: `desktop/src-tauri/src/windows_zones_data.rs`, Unicode
  CLDR's windowsZones table (with Unicode License v3 text)
- **Frontend bundle**: `ui/dist/desktop` (embedded into the Tauri binary),
  built with `NANAHO_VOICE=aac` (`build_windows_artifacts.ps1` sets it so the
  Windows build ships AAC voice files only; Ogg Opus twins are for Linux and
  the browser app).
