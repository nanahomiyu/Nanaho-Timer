# Nanaho Timer (七保計時器 / 七保计时器 / 七保タイマー)

**Nanaho Timer** is a cross-platform synchronized floating timer for coordinated
mobile games (built for *Assault Lily Last Bullet* Legion Match). One user
flow, native apps for **Windows, Linux, Android, iOS / iPadOS, and macOS** plus
an install-free **browser app**, one shared `#![no_std]` Rust core, and four UI
languages.

## Highlights (v2.0.0)

- **Shared `#![no_std]` Rust core** (`core/crates/nanaho_core`, spec
  `docs/core-contracts.md`): timer math, NTP sync engine, appearance rules,
  rhythm cue planning, and Battle practice rules run from one shared codebase
  across every platform.
- **Cross-region NTP sync**: cold start probes a regional NTP subset
  (`cn` / `hk` / `mo` / `jp` / `tw` / `my` / `au` / `us`) and widens to a
  six-operator `auto` pool when fewer than three regional servers agree, with
  warm-start caching, smooth holdover on disconnect, continuous sync while
  floating/fullscreen timers run, and an optional manual **Sync region**
  override (which never widens) for VPN or travel setups.
- **Synced frame grid & frame-rate cap**: pick `10 / 15 / 30 / 60 / 120 fps` on
  every platform, defaulting to **10 fps** to save power. Every render loop
  wakes on the shared UTC second + 5 ms grid so seconds flip together across
  devices.
- **Custom timer look & 8 timer faces**: Inter Bold plus 7 additional
  tabular-digit faces (`inter`, `flex`, `chiron`, `atkinson`, `b612`,
  `overpass`, `jetbrains`, `seg7`), custom digit and background colors,
  adjustable background opacity (with an automatic thin digit outline below
  45 % opacity; iOS PiP stays solid), compact ink-boxed margins, and bundled
  rounded per-locale UI fonts across all four languages.
- **Show-ms toggle** (default on): hide centiseconds for a compact `MM:SS`
  while keeping the floating surface centered and hugging the shorter text.
- **Up to 6 advanced-mode offsets**: live shifted-seconds readouts for your
  seconds caller, placed automatically, below the digits (1-2 rows), or at the
  sides, with optional `+Ns` tags (off by default).
- **Rhythm aids**: five combinable visual cues (**Window accent** on by
  default, **Note highway**, **Closing brackets**, **Bounce dot**, and
  **Beat pulse**) aligned to your team's customizable target window (presets or
  exact `:from` / `:to` range), running at their own smooth frame rate while
  the timer digits stay on their frame grid.
- **Battle practice**: interactive mock Legion Match timing drill on every
  platform using your own timer look, size, offsets, and rhythm settings, with
  2 / 3 / 5 min rounds, battle effects, optional 4 s card cooldown, scoring,
  tap-timing histogram, personal-best history, and one-tap suggestions
  (calibration with `before -> after` preview, persistent Applied state and
  **Undo**, window width, Note highway, and next effects level).
- **Legion Match Order Tracker** (Windows, Linux, macOS official releases, and
  browser app): real-time tracker for *Assault Lily Last Bullet* レギオンマッチ
  orders sharing the live battle clock, with Us / Enemy palettes, live status
  cards, a mirrored vertical timeline, drag-to-reorder, undo/redo, and ±1 s
  nudging.
- **Manual display calibration**: optional signed millisecond nudge
  (`±1,000 ms`, `5 ms` steps, default `0`) in a collapsible section at the
  bottom of the setup screen; phase boundaries never move.
- **First-run setup guide & Nanaho mascot**: a guided walkthrough for new users
  and upgraders, plus an optional animated Nanaho companion with recorded voice
  lines on the setup screen (remove `assets/mascot/` to build without her).
- **Four UI languages & three themes**: live switching between
  **English · 繁體中文 · 简体中文 · 日本語** and **System / Light / Dark**,
  persisted across launches.

## Platforms

### Shared setup experience

Every native app and the browser app share the same setup layout, compact
editor sheets, floating action dock, and top-right header controls:

| Control | Function |
|---------|----------|
| Nanaho portrait button | Show or hide Nanaho on the setup screen |
| System / Light / Dark switch | Follow OS appearance or pin Light / Dark |
| Globe language picker | Full four-locale list (`English / 繁體中文 / 简体中文 / 日本語`) |

The live timer surface shows only the timer and optional offsets or rhythm
cues; sync status lives on the setup screen.

### Windows

Download `NanahoTimer-<ver>.exe` from
[GitHub Releases](https://github.com/nanahomiyu/Nanaho-Timer/releases) and
double-click it (building from source: see [Building](#building)).

- **Tauri v2 native desktop app** (`desktop/src-tauri/`, Rust + WebView2)
  hosting the **Vite 8 + React 19 + TypeScript 5.9 + Radix UI** frontend
  (`packages/shared` + `ui/`). Architecture details in
  [docs/windows-webview-architecture.md](docs/windows-webview-architecture.md).
- Automatic local timezone detection via Win32 registry (`TimeZoneKeyName` /
  `DynamicDaylightTimeDisabled`) + bundled CLDR `windowsZones` + `jiff`
  bundled tzdb (with HK/CN disambiguation via `GetUserDefaultGeoName` and
  `GetUserDefaultLocaleName`) and live mid-session refresh for travel, DST, or
  OS settings edits.
- Always-on-top, non-activating floating timer (`WS_EX_NOACTIVATE`) with
  **remembered per-monitor placement** across restarts, click-through lock
  toggle, DWM dark/light titlebars, native right-click menu and system tray,
  `10 / 15 / 30 / 60 / 120 fps` frame-grid rendering (default 10 fps), and
  show-ms toggle. Setup edits stream live.
- Recoverable atomic settings store (`%USERPROFILE%\.nanaho_timer.json`),
  **Battle practice**, and **Legion Match Order Tracker** in its own window
  sharing the synced battle clock. Full design in
  [docs/order-tracker.md](docs/order-tracker.md).

### Linux

Download `NanahoTimer-<ver>-x86_64.AppImage` (or `-aarch64.AppImage` for ARM)
from [GitHub Releases](https://github.com/nanahomiyu/Nanaho-Timer/releases),
mark it executable (`chmod +x`), and run it. Official release AppImages ship
the full **Tauri v2** desktop app (setup screen, floating timer, Rhythm aids,
Battle practice, Order Tracker, and Nanaho mascot) on GTK 3 + WebKitGTK 4.1
with bundled `gtk-layer-shell 0.10.1` (linked as the first `DT_NEEDED` library)
and bundled `NanahoUI-*.ttf` GTK menu fonts. (Self-built AppImages from this
source omit those release-packaging extras and use X11/XWayland fallback; see
[Building](#building).)

- **Requirements**: glibc 2.35 or newer (Ubuntu 22.04, Debian 12, Fedora 36 and
  later) and FUSE (`fuse3`, on
  nearly every desktop; without it run with `--appimage-extract-and-run`).
  Everything else is inside the release AppImage. A graphics driver, where
  there is one, stays the system's own.
- **Floating timer above fullscreen games** in official release AppImages on
  GNOME (through XWayland), KDE Plasma, Sway, Hyprland, and other wlroots
  compositors (via bundled `gtk-layer-shell 0.10.1`), plus X11 desktops. Drag
  to move (position remembered per monitor); right-click for native menu (pin,
  timer size, Order Tracker, reset position, and stop) plus system tray where
  supported.
- Settings live in `$XDG_CONFIG_HOME/NanahoTimer/settings.json` (default
  `~/.config/NanahoTimer/settings.json`), startup error logs in
  `$XDG_STATE_HOME/NanahoTimer/error.log` (default
  `~/.local/state/NanahoTimer/error.log`).

### Android

Build the APK with `./gradlew assembleDebug` in `mobile/android`
(`gradlew.bat` on Windows; JDK 17 plus the Android NDK, Rust, and cargo-ndk
for the shared core, see [`docs/android-build.md`](docs/android-build.md)) or
open [`mobile/android`](mobile/android) in Android Studio.

- **Jetpack Compose + Material Design 3** setup screen with native M3 editor
  sheets, 2D HSV custom color picker, 5-button segmented FPS selector, floating
  dock, typed battle-time fields, live preview, first-run setup guide, and
  Nanaho mascot.
- **Ink-boxed compact floating timer** with live **50-300 % scale slider**
  (`OverlayScaleBus`) and automatic narrow-screen 6-offset scale capping, live
  **1-6 offset** updates (`OverlayOffsetsBus`), live **show-ms** re-anchoring
  (`OverlayShowMsBus`), **8 timer faces** and custom look, and **Rhythm aids**
  rendered on their own smooth loop.
- **Floating timer position controls** (`OverlayPositionBus`): per-orientation saved
  placement, interactive screen map + 1 px nudge pad, lock/unlock toggle
  (taps pass through to the game when locked), and quick unlock/lock/reset
  actions on the floating timer notification.
- **Fullscreen landscape timer** (screen kept awake, display-cutout safe
  padding) and **Battle practice** (landscape mock battle sharing your
  landscape timer placement, lock, and settings, with calibration undo).
- Single shared remote-clock stream, `START_REDELIVER_INTENT` restart safety,
  live `ACTION_TIMEZONE_CHANGED` refresh on both timer surfaces, **Sync region**
  override, **Manual calibration** (default 0 on every device, emulators
  included), and `10 / 15 / 30 / 60 / 120 fps` frame-grid rendering (default
  10 fps).

### Apple (iOS / iPadOS / macOS)

SwiftUI app under [`mobile/apple/AllBTimer`](mobile/apple/AllBTimer), shipping
**two targets from one shared source tree** (`project.yml`): `NanahoTimer`
(iOS 16.0+, `com.nanahotimer.app`) and `NanahoTimerMac` (macOS 13.0+,
`com.nanahotimer.mac`). Build locally on a Mac via
`core/scripts/build_xcframework.sh` (requires Rust), then
`xcodegen generate && open NanahoTimer.xcodeproj` inside `mobile/apple`, or in
GitHub Actions via the manual **Build iOS & macOS** workflow on `macos-26`.

- Requires **Xcode 26 or later** (iOS / macOS 26+ SDK) with **iOS 16.0 /
  macOS 13.0** deployment targets, following **Apple HIG** and **iOS 26 /
  macOS 26 Liquid Glass** (native sheets with system color well + hex + live
  contrast, segmented 5-rate FPS, one-tap Sync region list, frosted
  `.ultraThinMaterial` fallback below OS 26).
- Continuous NTP sync while any live surface is active (`ClockUse` keeps
  background sync active throughout PiP, fullscreen, and practice).
- **iOS / iPadOS (`NanahoTimer`)**:
  - **One-tap Picture in Picture** directly from the floating dock's Start /
    Stop button, plus direct Width / Height sliders, offset size, layout
    (Auto / Below / Sides), and "Fit to digits" controls in setup and the PiP
    sheet.
  - **Fullscreen landscape mode** (screen kept awake via `IdleTimerHold`) for a
    second device beside your game screen.
  - **Battle practice** in landscape mode (60 Hz motion cap matching the real
    game, calibration undo, iPad portrait cover, automatic PiP by default with
    in-scene fallback card).
- **macOS (`NanahoTimerMac`)**:
  - Borderless, non-activating always-on-top **floating timer (`NSPanel`)**
    that floats over fullscreen games across every Space without stealing focus,
    remembers its dragged position and display, re-fits around its top-center
    anchor, offers a right-click context menu, and scales live from 50-300 %.
  - Single Setup window reopened from the Dock icon or `Cmd+0` while the timer
    keeps floating.
  - **Legion Match Order Tracker** in a dedicated native WKWebView window in
    official GitHub Releases (self-built macOS apps from this source omit the
    bundled web tracker folder and hide the button; see
    [`docs/apple-build.md`](docs/apple-build.md)).
  - **Battle practice** in a resizable native window sharing the timer
    panel's appearance and saved position.
  - Setup keyboard shortcuts (`Return` to start, `Esc` / `Cmd+.` to stop).

### Browser app

Open <https://nanaho-timer.arisu.tw/app> in any modern desktop or mobile
browser for the synced clock, floating timer (with Document Picture-in-Picture
pop-out where supported), 8 timer faces, up to 6 offsets, Rhythm aids, Battle
practice, Legion Match Order Tracker, and Nanaho mascot with zero installation.

## Languages

| Locale | App display name |
|--------|------------------|
| `en` | Nanaho Timer |
| `zh-Hant` | 七保計時器 |
| `zh-Hans` | 七保计时器 |
| `ja` | 七保タイマー |

Every user-facing string is translated across all platforms, and the selected
language persists across launches.

## Building

Release binaries for every platform are published on
[GitHub Releases](https://github.com/nanahomiyu/Nanaho-Timer/releases). To
build from source, every platform requires [Rust](https://rustup.rs) for the
shared core in [`core/`](core) (the toolchain version is pinned by
`core/rust-toolchain.toml` and `desktop/src-tauri/rust-toolchain.toml`; rustup
installs it on first use):

- **Windows EXE** - Node 24, Visual Studio Build Tools (MSVC x64),
  `wasm32-unknown-unknown` target, `wasm-bindgen-cli 0.2.130`, then run
  `scripts\build_windows_artifacts.ps1`. See
  [`docs/windows-artifacts.md`](docs/windows-artifacts.md).
- **Linux desktop / AppImage** - Node 24, `rustup target add --toolchain
  1.100.1 wasm32-unknown-unknown`, `wasm-bindgen-cli 0.2.130`, and the Linux
  build packages (`build-essential`, `pkg-config`, `libgtk-3-dev`,
  `libwebkit2gtk-4.1-dev`, `libayatana-appindicator3-dev`, `librsvg2-dev`,
  `libssl-dev`, `libxdo-dev`, `libfontconfig1-dev`, `patchelf`, `file`), then
  `npm ci && NANAHO_VOICE=opus npm run build:desktop && npm run tauri -- build --bundles appimage -- --locked`.
  Note: unlike the official GitHub Release AppImages, self-built AppImages omit
  the bundled `gtk-layer-shell 0.10.1` first-`DT_NEEDED` link and bundled
  `NanahoUI-*.ttf` GTK menu fonts, so Wayland sessions fall back to X11 /
  XWayland overlay placement and system GTK fonts.
- **Android APK** - install the four Android Rust targets on the pinned
  toolchain (`rustup target add --toolchain 1.100.1 aarch64-linux-android armv7-linux-androideabi i686-linux-android x86_64-linux-android`),
  then run `./gradlew assembleDebug`
  / `assembleRelease` in `mobile/android` (`gradlew.bat` on Windows; JDK 17,
  Android NDK 27.2.12479018, cargo-ndk). See
  [`docs/android-build.md`](docs/android-build.md).
- **iOS sideload IPA + macOS .app** - on a Mac with Xcode 26+, see
  [`docs/apple-build.md`](docs/apple-build.md). Without a Mac, fork the repo
  and run the **Build iOS & macOS** workflow on GitHub Actions (manual dispatch
  only). It produces an unsigned `NanahoTimer-ios-sideload-ipa` artifact (sign
  and install via AltStore or Sideloadly) and a `NanahoTimer-macos-app`
  artifact holding the zipped ad-hoc signed (not notarized) `.app`. See
  [`.github/workflows/apple-build.yml`](.github/workflows/apple-build.yml).

End-user install instructions in Traditional Chinese: [`setup.md`](setup.md).

## Docs

- [`docs/core-contracts.md`](docs/core-contracts.md) - shared Rust core spec (timer, sync, customisation, rhythm, practice)
- [`docs/sync-architecture.md`](docs/sync-architecture.md) - NTP time-sync architecture
- [`docs/android-build.md`](docs/android-build.md) - Android build and install
- [`docs/apple-build.md`](docs/apple-build.md) - Apple (iOS / iPadOS / macOS) build and internals
- [`docs/windows-artifacts.md`](docs/windows-artifacts.md) - Windows packaging
- [`docs/windows-webview-architecture.md`](docs/windows-webview-architecture.md) - Tauri v2 + WebView2 UI architecture
- [`docs/order-tracker.md`](docs/order-tracker.md) - Legion Match Order Tracker

## Repo layout

```
core/                       # shared #![no_std] Rust core (timer, sync, custom, rhythm, practice) + host bindings & vectors
desktop/src-tauri/          # Tauri v2 Rust desktop host (Windows & Linux)
packages/shared/            # @nanaho/shared workspace: canonical locales/*.json, timer, surface, practice, orders, mascot, design
ui/                         # desktop frontend (Vite 8 + React 19 + TS 5.9 + Radix UI)
packaging/linux/            # Linux desktop entry (nanaho-timer.desktop)
assets/
    fonts/                  # bundled OFL UI subsets + 8 timer faces + ink metrics
    icons/                  # shared app icons
    mascot/                 # Nanaho's built art and voice (see NOTICE.md; remove folder to build without her)
    orders/                 # order catalogue and icons
    practice/               # Battle practice court backdrop
mobile/android/             # native Kotlin / Jetpack Compose Material Design 3 app
mobile/apple/               # native SwiftUI app (Xcode on a Mac, or the Build iOS & macOS workflow)
scripts/                    # Windows build helper
icon.png                    # single source for every platform icon
```

## License

The code of Nanaho Timer is under the [MIT License](LICENSE). The fonts and libraries, and the game
art and voice, keep their own terms, listed below.

## Third-party notices

[`THIRD_PARTY_NOTICES.txt`](THIRD_PARTY_NOTICES.txt) has the licences of the fonts, data and
libraries the apps contain; every package carries a copy. The game art and voice have their own
`NOTICE.md` in `assets/mascot/`, `assets/orders/` and `assets/practice/`.
