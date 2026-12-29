# Desktop WebView Architecture & Invariants (Tauri v2)

**Stack:** **Tauri v2** (`desktop/src-tauri/`, crate `nanaho-desktop`, bin
`NanahoTimer`, Rust `1.100.1`, Tauri `2.13.1`, WebView2 on Windows, GTK 3 +
WebKitGTK 4.1 on Linux, with bundled `gtk-layer-shell 0.10.1` and
`NanahoUI-*.ttf` GTK menu fonts in official release AppImages) hosting a unified
**Vite 8 (Rolldown + Oxc) + React 19.3.1 + TypeScript 5.9 + Radix UI** frontend
(`packages/shared` + `ui/`), single native Rust process directly linking
`core/crates/nanaho_core` (`#![no_std]`, `0` normal deps).

```
NanahoTimer (one native Rust process - Tauri v2)
├── Shared Rust core (core/crates/nanaho_core, directly linked)
│   └── timer math, NTP sync engine, look/rhythm rules, Battle Practice rules
├── Desktop Rust host (desktop/src-tauri/src/)
│   ├── lib / main             startup ordering, single-instance plugin, shutdown
│   ├── sync_driver            dedicated OS thread owning SyncEngine + publish worker
│   ├── probe                  async Tokio UDP NTP probe (one datagram per engine Send)
│   ├── time_source            continuous/awake monotonic + wall clocks, SleepWatch
│   ├── zone                   OS tz rules (Win32 registry + CLDR / Linux $TZ + localtime, jiff tzdb)
│   ├── schedule               authoritative battle boundaries (prep/battle/end UTC ms)
│   ├── settings               recoverable atomic store (.bak / .bad, blocked-session edits, previews)
│   ├── migration              per-field tolerant migration from earlier config formats
│   ├── orders                 authoritative order-stamp & prefs persistence
│   ├── placement              per-monitor logical top-centre overlay placement & clamping
│   ├── windows                serialized window-lifecycle controller (setup / overlay / orders / practice)
│   ├── menu                   native OS overlay context menu + system tray (localized)
│   ├── commands / dto / events  strict typed Tauri IPC commands & targeted pushes
│   └── platform::{windows,linux,stub}  Win32 (WS_EX_NOACTIVATE, DWM, tray) & Linux (layer-shell, X11, WebKitGTK)
└── Embedded WebView pages (ui/dist/desktop, built from packages/shared + ui/)
    ├── setup.html             framed setup window (Radix UI sheets, live preview, wizard, mascot)
    ├── overlay.html           frameless, non-activating always-on-top floating timer
    ├── orders.html            Legion Match order tracker window
    └── practice.html          standalone Battle Practice window (lazy practice WASM)
```

*(Both Windows and Linux use the native OS overlay context menu and system tray
built in `desktop/src-tauri/src/menu.rs`.)*

## Time authority - synchronous WASM ClockModel projection

The shared core's disciplined clock (`nanaho_core::sync::ClockModel`, driven by
`desktop/src-tauri/src/sync_driver.rs` on its own OS thread) is the **only**
time authority. The frontend never polls IPC every second:

1. `desktop/src-tauri/src/sync_driver.rs` polls `SyncEngine`, executes UDP NTP
   probes via the `probe` module, and publishes immutable `ClockModelSnapshot`
   records (`utc_ref`, `mono_ref`, `drift_ppm`, `slew_start`, `slew_end`,
   `slew_total`, `mono_ns`, `calibration_ms`, plus `source_revision`,
   `model_revision`, and `calibration_revision` counters).
2. `ui/src/desktop/desktopClock.ts` maintains two distinct pieces of state:
   - the WASM `core.ClockModel` instance constructed from the latest
     `ClockModelSnapshot` (evaluating the exact core drift and slew curve in
     process), and
   - the linear mapping between the renderer's `performance.now()` and the host
     monotonic clock (`mono_ns`), measured NTP-style by bracketing
     `get_clock_model` (3 probes on resume/change/confirm, 1 probe on the 10 s
     `WATCHDOG_MS` timer, paused completely when the window is hidden).
3. Every timer render loop (`packages/shared/src/timer/frameLoop.ts`, one
   `setTimeout` per core frame-grid slot) and every Battle Practice input event
   reads `clock.projector.utcAt(stamp)` / `rawUtcAt(stamp)` synchronously from
   the WASM `ClockModel` with zero per-frame IPC.
4. When a sync round updates the clock model or a resume/region event moves it,
   the host emits a targeted `clock-changed` event with the new revision
   counters; `desktopClock.ts` immediately runs a fresh 3-probe mapping round
   (dropping any in-flight probes from older generations) and dispatches
   `clockChanged` so `frameLoop.ts` and `cueLayer.ts` realign immediately.
   Calibration slider drags update the local draft immediately without waiting
   for an IPC round-trip.
5. Phase boundaries (`prepStartUtcMs` / `battleStartUtcMs` / `battleEndUtcMs` +
   tz label/offset) are computed **only in Rust** (the `schedule` and `zone`
   modules using `jiff`'s bundled tzdb) and pushed via `boundaries-changed` on
   battle-time or timezone changes; JS re-pulls via `get_boundaries` when
   extrapolated UTC passes `battleEndUtcMs`.

## Formatting & core contract - shared Rust + WASM

`packages/shared/src/timer/timer.ts` (re-exported by `ui/src/lib/timer.ts`) is
a thin wrapper over `core/bindings/wasm` compiled to WASM by
`packages/shared/scripts/build-core.mjs` (`wasm-bindgen 0.2.130` + pinned
Binaryen `wasm-opt -Oz`, embedded as base64 in `ui/src/lib/core/generated/` and
instantiated by `ui/src/lib/core.ts` before first render). Formatting, offsets,
phases, rollover, look/rhythm sanitization, and battle-time grammar live in the
shared core; the spec is `docs/core-contracts.md`.

`build-core.mjs app` builds two WASM modules for the desktop app:
- `nanaho_wasm` -> `ui/src/lib/core/generated/` (timer, frame grid,
  customization, rhythm `CueTrack`, and `ClockModel` projection)
- `nanaho_wasm_practice` -> `ui/src/lib/practice/generated/` (lazily loaded
  only when Battle Practice opens).

## IPC security, capabilities & Tauri bridge

- **Zero global Tauri exposure & local-only CSP.** `desktop/src-tauri/tauri.conf.json`
  sets `"withGlobalTauri": false`, embeds `ui/dist/desktop`, and enforces a
  strict CSP (`default-src 'self'`, `script-src 'self' 'wasm-unsafe-eval'`,
  `connect-src 'self' ipc: http://ipc.localhost`, `worker-src 'none'`,
  `object-src 'none'`, `frame-src 'none'`).
- **Strict per-role capabilities.** `desktop/src-tauri/capabilities/{setup,overlay,orders,practice}.json`
  and `permissions/{common,setup,overlay,orders,practice}.toml` restrict each window to
  the commands belonging to its own role (`Role::may_call`). Direct
  `plugin:event|emit`, `plugin:window|start_dragging`, and
  `plugin:webview|create_webview_window` calls from JS are denied.
- **Typed bridge adapter (`ui/src/desktop/tauriBridge.ts`).** The sole module
  importing `@tauri-apps/api/core` (`invoke`) and `@tauri-apps/api/event`
  (`listen`). It attaches role-scoped event listeners before calling
  `get_bootstrap`, buffers pre-bootstrap pushes, guards every stream with
  `newestGate` (`settings`, `schedule`, `overlay`, `persistence` revision
  counters), throttles live drag previews (`<= 30 IPC/s`, 35 ms trailing-edge
  cap) while keeping commits lossless, sends look and rhythm drafts through
  `preview_settings` (`ui/src/app/setup/liveDraft.ts`: the edited values only,
  at most one per overlay frame and 30/s, memory only on the host, heard by the
  overlay window alone), reports `window_ready` and
  `set_window_visible`, and exposes the shared `Bridge & OrdersBridge` contract
  to `ui/src/lib/bridge.ts` (`window.__nanaho.dispatch`).
- **One instance per user.** `tauri-plugin-single-instance` is registered first
  in `lib.rs`: a second launch brings the existing Setup window forward and
  exits without trusting any CLI arguments.

## Frontend workspace & Radix UI

Root `package.json` coordinates `packages/shared` and `ui` on Node 24 with
React `19.3.1`:
- **`packages/shared`** (`@nanaho/shared/*`): shared `contracts`, `timer`,
  `surface` (`TimerSurface`), `practice`, `orders` (Order Tracker engine),
  `i18n`, `mascot` (+ `mascot/spine`), and `design` (`tokens.css`, `fonts.css`).
- **`ui`**: Vite 8 + React 19 + TS 5.9 application consuming `@nanaho/shared`
  and **Radix UI across all 10 interactive primitives** (`alert-dialog`,
  `collapsible`, `context-menu`, `dialog`, `dropdown-menu`,
  `radio-group`, `select`, `slider`, `switch`, `visually-hidden`).

### Canonical i18n

`packages/shared/locales/{en,zh-Hant,zh-Hans,ja,meta}.json` is the canonical
locale catalogue. `desktop/src-tauri/build.rs` reads those JSON files at
compile time to generate localized native menu and close-dialog strings
(`menu_texts.rs`). Order names stay Japanese on every locale (proper nouns);
only chrome is localized.

## Setup screen, timer surface, mascot, wizard & Battle Practice

- **One shared timer surface.** `@nanaho/shared/surface` (`TimerSurfaceView.tsx`)
  renders the floating overlay and setup preview. Digits, up to 6 offsets (rail
  below or side columns, optional `+Ns` tags), and cue transforms write
  straight to the DOM on the core frame grid; React re-renders only on
  preference changes.
- **Ink-boxed digits.** `packages/shared/src/timer/timerMetrics.ts` reads
  `assets/fonts/timer-metrics.json` plus a baseline probe so all 8 timer faces
  share one compact even margin and centred colons.
- **Setup preview placement.** `PreviewStage` renders once through a portal
  moved by `PreviewDock` between the display card (< 960 px, pinning as a
  compact strip while editing display/look/offsets/rhythm) and a sticky side
  column (>= 960 px, Nanaho standing below it when height permits), never
  remounting across the breakpoint.
- **Rhythm aids (v2, core spec section 13).** `CueTrack` (WASM) plans keyframed
  segments; `packages/shared/src/timer/cueLayer.ts` drives them via compositor
  Web Animations with zero per-frame script. Window Accent is on by default.
  Enabled aids run every second in every phase regardless of sync state (the
  core ignores the legacy sync-void flag and clears legacy target lists into
  compatibility slots while keeping the editable centisecond window); reduced
  motion turns moving aids into Beat Pulse unless `allow_motion` is enabled.
  Out-of-flow `.cue-layer` keeps digits and offsets geometry unchanged.
  On Note Highway, `.cue-path` clips only the moving notes and windows at
  the two digit edges. Each note translates by a percentage of the distance
  from the far end to the bar and continues past it. The setup preview
  converts fixed lengths to the selected overlay scale with `--hw-px`,
  keeping the same layout and animation while the size slider moves.
  The judgement line and its light share a centred width of 12% of the
  lane height, capped at 3 CSS px times highway size and floored at one
  device pixel in the timer's own window. The pale target extends at least
  one device pixel to either side. Stars and diamonds need a width of at
  least 4 device pixels and 3 CSS px to keep both tips visible. Moving
  shapes retain their original dimensions. On a layout, scale or display
  change, `surface/highway.ts` rounds the line to device pixels. It snaps
  the contact to a pixel centre for odd widths and a pixel boundary for
  even widths. The pale target grows by whole pixels on both sides, with
  the same rule vertically. Target, line and light use equally sized
  transparent canvases at that shared origin to avoid independent rounding
  by the webview. The moving note uses the same contact and the adjusted
  travel. No canvas work runs on the animation clock.
- **Mascot (Nanaho).** `packages/shared/src/mascot/` + `ui/src/mascot/`
  lazy-load `MascotHost` only when `assets/mascot/manifest.json` exists
  (`__NANAHO_MASCOT__`, staged by `packages/shared/scripts/stage-assets.mjs`).
  Without `assets/mascot/`, the mascot code and header button are compiled out.
  Runs live on one WebGL canvas while setup is visible, pauses when hidden,
  unmounts when toggled off or narrow. Voice ships as `.m4a` (AAC) on Windows
  (`NANAHO_VOICE=aac`) and `.ogg` (Opus) on Linux (`NANAHO_VOICE=opus`).
- **First-run setup wizard.** `ui/src/app/wizard/` on `ui/src/guide/Guide.tsx`
  opens on launch while `wizard_seen` is `""` (short upgrader flow vs full new
  user walk decided once in `migration.rs`) and can be reopened from the setup
  footer (Bind Rune icon). Reuses setup controls directly.
- **Battle Practice (2.0.0).** On the desktop, Battle Practice opens in its own
  window (`practice.html`, `Role::Practice`, default 1080 x 680, min 820 x 440,
  free resize with landscape cover when taller than wide, remembered frame per
  session, one window only, strict `capabilities/practice.json` +
  `permissions/practice.toml`) leaving the Setup window untouched. While a round
  plays (`set_practice_round`), Setup's Nanaho silences her voice and disarms
  her battle-start call alarm (`practice-round-changed`), the floating overlay
  hides and parks its rendering (`overlay-covered-changed`, also carried in
  `get_bootstrap` so visibility restore recovers any missed uncover) while
  keeping its session and time sync active (restoring with current settings when
  the round ends for any reason unless stopped meanwhile or quitting, and
  publishing updated `OverlayState` if lock/pin restore fails), and losing
  window focus ends an active round cleanly. The host owns Practice's records
  (`get_practice_records` / `patch_practice_records` /
  `practice-records-changed`): the page sends every change immediately as a
  small validated camelCase patch (`preferences`, `appendRound`,
  `clearHistory`, `timerSpot`, or atomic `import`) carrying a per-page
  `clientId` and increasing `seq`, and displays the host's last state with its
  still-unconfirmed patches (`seq > ackedSeq`) applied in order. On startup
  Practice waits (bounded at 500 ms) for initial host hydration before choosing
  Intro vs Home so a fresh WebView2 profile does not flash the tutorial when
  saved settings already mark it seen. Rust applies patches in arrival order,
  merges and sorts imports once while appending later rounds (capped at the
  last 200 identically across readable and blocked files), deduplicates round
  ids, compacts blocked-session edits to bounded state on both sides (last
  value per preference and spot, up to 200 rounds preserving clear/import
  order), and drains every already-admitted patch before `Store::close` flushes
  on quit (edits still in memory and not yet on disk are lost if the process is
  killed), so closing Practice (Esc, HOME, Back, title-bar X, Alt+F4, or Quit)
  needs no page close handshake. Closing returns
  focus to a visible Setup window without unminimising a minimised one, and
  closing Setup while Practice is open asks whether to keep running or quit.
  The page loads `nanaho_wasm_practice` on demand, uses raw disciplined UTC
  (calibration stripped once before scoring via `rawUtcAtMs`), paints
  `assets/practice/court.webp` onto one sized canvas (`court.ts`) with outlined
  HUD text (`#0d1029` 3 px stroke), syncs settings live with Setup in both
  directions, and offers Calibration Undo (`before -> after`, persistent
  Applied, Undo) in the report and History views. The browser app keeps Practice
  in-page.

## Desktop host invariants

- **Serialized window controller off the main thread (the `windows` module).** One
  dedicated thread owns `Controller` and executes all native window operations
  so no lock is held across toolkit calls and no WebView2 is created on the
  Windows main thread (which deadlocks). Each window lifecycle carries a
  monotonic `incarnation` number (`WindowReady.incarnation`) so late commands
  from a closing window fail cleanly with `stale_window` / `stale_epoch`.
- **Reveal on first paint (`window_ready`).** Setup opens hidden until the page
  reports `window_ready` (or a 1 s fallback timer after `get_bootstrap`),
  preventing any first-paint white flash on Windows. A hidden WebView2 presents
  no new frames, so the overlay's page draws nothing (digits and ground
  see-through) until the host has answered its one size; then it is drawn and
  calls `window_ready` with no wait. The window comes up empty and its first
  frame reads its own size.
- **The first words are in the saved language (`first_paint`).** The address of
  Setup, the tracker and Battle Practice names the theme and the language
  (`setup.html?theme=dark&locale=ja`), as the macOS app does for its tracker, so
  the page loads that catalogue and sets `<html lang>` before it draws. Only a
  known tag counts. The host's settings win once they arrive, and the page keeps
  its address on the language in use (`markLocale`), so a page reloaded after a
  crash does not start in an older one. The overlay draws digits only and gets
  no language.
- **Windows non-activating overlay (`platform::windows`).** The overlay styles
  and initial show call Win32 directly: `WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW`
  (clearing `WS_EX_APPWINDOW`), `ShowWindow(hwnd, SW_SHOWNOACTIVATE)`, and
  `SetWindowPos(..., SWP_NOACTIVATE | SWP_NOOWNERZORDER)` for pinning
  (`HWND_TOPMOST` / `HWND_NOTOPMOST`), sizing, and positioning. Never mutate
  the visible overlay through tao style setters that call `ShowWindow(SW_SHOW)`
  and steal focus from fullscreen games. Click-through lock toggles
  `WS_EX_TRANSPARENT | WS_EX_LAYERED` atomically with `SWP_FRAMECHANGED`.
- **Remembered per-monitor overlay placement & fixed-envelope region sizing (`placement.rs`, `OverlayWindow.tsx`).**
  Both Windows and Linux store the overlay's **top-centre** in logical px
  relative to each monitor's work area (`Monitor.key` uses the Win32 device
  interface path on Windows so display ordering changes never swap monitors).
  On platforms with native clip regions (`overlayRegionAvailable`: Windows
  `SetWindowRgn`, Linux X11 and gtk-layer-shell `input_shape_combine_region`),
  the overlay window stays fixed at the 300 % envelope of the current look
  (measured with milliseconds and the battle's widest minutes, clamped to the
  monitor work area). Size (`overlay_scale`), `show_ms`, colour, opacity and
  theme edits never resize the window: the page draws at the exact anchor from
  `OverlayFrame` (`overlay-frame-changed`), clears the clip region
  (`set_overlay_region(null)`) before growing past a tight resting box, and
  tightens the region to the real box (+4 logical px ink bleed) after 400 ms of
  calm so transparent margin never steals game clicks; window resizes occur
  only when the 300 % envelope itself changes (font, offsets, layout, tags,
  rhythm aids, wider minutes, or display/DPI). Drag clamping and saved spots
  use the real box (`Placer::box_rect` and Linux `keep_visible_box`). Where
  clip regions are unavailable (plain Wayland), `OverlayWindow.tsx` falls back
  to exact-window sizing under the same level-triggered rule (150 ms calm
  shrink, 1.5 s hung-call timeout, 3 retries per unchanged mismatch, nothing at
  rest). On Windows, `place_overlay` runs one synchronous `SetWindowPos` on the
  HWND's UI thread; on Linux X11, `place_overlay` runs one atomic
  `gdk::Window::move_resize` with `GDK_GRAVITY_NORTH`; on Linux LayerShell,
  monitor and margins are set before resizing in the same GTK turn. Drags
  settle after 400 ms (`SETTLE`) and flush on teardown/exit; disconnected
  monitors clamp back onto the primary work area.
- **Native overlay context menu & system tray (`menu.rs`).** Right-clicking the
  overlay (when unlocked) pops the localized native OS menu with pin toggle,
  click-through lock (where supported), size presets (50-300 % + custom in
  Setup), Order Tracker, Reset position, and Stop. On Windows, `prior_focus` /
  `restore_focus` saves the foreground window before opening the menu and
  returns focus to the game if the user did not switch apps or open a window.
  A click (`overlay_released`) and the end of a drag give it back the same way:
  a press activates the overlay when another window of this app has the focus.
  The menu runs on a thread of its own with a hidden owner window made there
  (`open_menu`), never on the main thread: that one shares its input queue with
  WebView2's process, and a menu there sometimes never heard of the mouse. The
  owner hands the foreground to the overlay before it goes.
- **Windows subclass hooks (`platform::windows`).** `prepare_page` subclasses
  Setup, Orders and Practice windows to call WebView2 `SetIsVisible(!minimized)`
  on minimize/restore (parking the 10 s clock watchdog and status emitter
  cleanly), wake `sync_driver` on `WM_POWERBROADCAST`
  (`PBT_APMRESUMEAUTOMATIC` / `PBT_APMRESUMESUSPEND`), and trigger
  `zone::refresh` on `WM_TIMECHANGE`. `overlay_proc` forwards
  `WM_DISPLAYCHANGE`, `WM_SETTINGCHANGE`, `WM_DPICHANGED`,
  `WM_WINDOWPOSCHANGED`, and `WM_EXITSIZEMOVE` to `Controller`. `FineTimer`
  holds `timeBeginPeriod(1)` for crisp grid sleeps.
- **Lost pages.** When a window's web process ends by itself (`ProcessFailed`
  on Windows, `web-process-terminated` on Linux), `Controller::page_lost`
  loads that page again once, at its place, locked as before and without taking
  the focus (and clears an active Practice round). Lost again within 60 s, the
  overlay, Order Tracker or Practice window closes, and for Setup the error
  dialog shows and the app ends. A lost WebView2 browser process cannot be
  reloaded: the overlay closes first. Before the last dialog opens, the overlay,
  Order Tracker and Practice are closed and nothing new can start
  (`Controller::fatal`). A page loaded again in a minimised window starts
  parked. Known limit: a page that hangs without its process ending
  (`RENDER_PROCESS_UNRESPONSIVE`) is left alone, since WebView2 repeats that
  event and the page may recover.
- **Recoverable atomic settings (`settings.rs` + `migration.rs`).** One
  serialized `Store` owns all reads and writes (setup edits, offset cache,
  overlay placement, order prefs, practice records). Writes are atomic temp-file
  renames; a file that cannot be read (locked/permission error) puts the
  session in `blocked` mode (edits continue in memory, UI shows unsaved state,
  no clobbering); a corrupted file is preserved as `.bad` and recovered from
  `.bak`. `migration.rs` parses every field independently so older configs
  upgrade cleanly without losing valid fields.
- **Order Tracker engine (`packages/shared/src/orders/` + `desktop/src-tauri/src/orders.rs`).**
  Match state, queueing, drag-to-reorder (free drop, half-overlap adjacent
  rotation swap, flush dock), undo/redo (200-step stack), and modifier
  indicators run in the single shared TypeScript engine (`ordersController.ts`
  + `@nanaho/shared/orders`), while Rust provides authoritative raw UTC
  activation timestamps (`order_stamp`, epoch-checked) and atomic `order_prefs`
  persistence (`save_order_prefs`). The running match outlives
  the orders window: the host keeps the page's own snapshot of it in memory,
  unread (`keep_order_match`, `docs/order-tracker.md`).
- **Sync policy stays in `nanaho_core::sync`.** The `sync_driver` and `probe`
  modules are strictly I/O: one dedicated OS thread drives the engine and sleeps
  up to 60 s between deadlines (woken immediately on replies, resume,
  region/zone changes, or shutdown), while a separate delivery thread emits
  Tauri events so UI/disk work never delays NTP receive stamps.

## Build & packaging

- **Desktop frontend:** `npm ci && npm run build:desktop` runs `prepare:app`
  (`packages/shared/scripts/build-core.mjs app` + `stage-assets.mjs`) and
  `npm run build -w ui` (`tsc -p tsconfig.desktop.json && vite build`),
  emitting `ui/dist/desktop/{setup,overlay,orders,practice}.html` + hashed assets.
  `desktop/src-tauri/tauri.conf.json` points `frontendDist` at
  `../../ui/dist/desktop`.
- **Windows EXE:** `scripts\build_windows_artifacts.ps1` builds the frontend
  with `NANAHO_VOICE=aac`, runs `npm run tauri -- build --ci --no-bundle -- --locked`,
  verifies the portable PE image, and writes `NanahoTimer.exe`. See
  [windows-artifacts.md](windows-artifacts.md).
- **Linux AppImage:** install the Linux build prerequisites (`build-essential`,
  `pkg-config`, `libgtk-3-dev`, `libwebkit2gtk-4.1-dev`,
  `libayatana-appindicator3-dev`, `librsvg2-dev`, `libssl-dev`, `libxdo-dev`,
  `libfontconfig1-dev`, `patchelf`, `file`), then run
  `NANAHO_VOICE=opus npm run build:desktop` followed by
  `npm run tauri -- build --bundles appimage -- --locked`. Note: unlike the
  official release AppImages, a self-built AppImage omits the bundled
  `gtk-layer-shell 0.10.1` first-`DT_NEEDED` link and bundled `NanahoUI-*.ttf`
  GTK menu fonts, so Wayland sessions fall back to X11 / XWayland overlay
  placement and system GTK fonts.

### Toolchain

- **Vite 8** (Rolldown bundler + Oxc transformer; **no esbuild**), **React
  19.3.1**, and **TypeScript 5.9**.
- `ui/vite.config.ts` uses `build.rolldownOptions` (4 HTML inputs: `setup`,
  `overlay`, `orders`, `practice`), `import.meta.dirname`, `base: "./"`,
  `build.target: ["chrome120", "safari16"]` (covering both evergreen WebView2
  on Windows and WebKitGTK 4.1 on Linux), and `assetsInlineLimit` keeping
  `.woff2` files separate so the overlay never parses UI fonts.
