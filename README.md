# Nanaho Timer (七保計時器 / 七保计时器 / 七保タイマー)

**Nanaho Timer** is a cross-platform synchronized overlay timer for mobile
games. One user flow, four native apps (Windows, Android, iOS, macOS), one
shared clock model, four UI languages.

- Remote-time sync on every device: regional NTP subset on cold start
  (`cn` / `hk` / `mo` / `jp` / `tw` / `my` / `au` / `us`), widening to a
  shared 8-server `auto` pool when fewer than three regional servers agreed
- User picks the daily battle start time once
- The live surface shows only the timer - sync state lives on the setup screen
- In-app language switcher: **English · 繁體中文 · 简体中文 · 日本語**
- Bundled Inter Bold with tabular digits so every platform renders the timer
  with pixel-comparable glyphs
- Optional manual **Sync Region** override on every platform (VPN / travel
  cases where the OS timezone points at the wrong NTP pool)
- Optional manual **display calibration** on every platform - a small signed
  millisecond nudge to the on-screen timer (default 0, normally untouched),
  in a collapsible section at the bottom of the setup screen
- Optional **overlay frame-rate cap** on every platform - pick a
  `10 / 15 / 30 / 60 / 120 fps` preset to throttle redraws and save power.
  Windows and Android add a "Smooth" default (native cadence); Apple keeps its
  existing presets (default 10 fps), shared by the iOS PiP card and the macOS
  floating overlay
- **Show-ms toggle** on every platform (default on) - turn the centisecond
  field off to render a compact `MM:SS`; the floating surface stays centred
  and hugs the shorter line

## Current user experience

### Universal header chrome

Every platform shows the same compact pair of buttons in the **top-right
corner** of the setup screen:

| Button | Mechanism |
|--------|-----------|
| 🌐 globe - language picker | Drop-down with `English / 繁體中文 / 简体中文 / 日本語` |
| ☀ / ☾ / ◑ - theme toggle  | Light / Dark / System (follows OS) |

Both selections persist across launches.

### Windows

Build the EXE with `scripts\build_windows_artifacts.ps1` (see
[`docs/windows-artifacts.md`](docs/windows-artifacts.md) for the full
flow), then double-click `NanahoTimer.exe`.

- **WebView2 UI** (pywebview + Vite 8 + React 19 + TypeScript 5.9) -
  a Chromium-rendered frontend. Architecture details in
  [docs/windows-webview-architecture.md](docs/windows-webview-architecture.md).
- **Top-right** theme button + globe-icon language drop-down
- Local timezone detected automatically (Windows display names like
  `中國標準時間` are translated to IANA via a `winreg` read of the
  English registry timezone key name; HK users are disambiguated from
  mainland CN by combining the Windows home region and display language).
  Mid-session zone changes (travel, DST, OS settings edit) refresh both
  the timer math and the displayed `UTC±HH:MM` tile within ~1 s.
- Cold-start probes a **regional NTP subset** keyed off the local
  timezone (`cn` / `hk` / `mo` / `jp` / `tw` / `my` / `au` / `us`), then
  widens to the universal 8-server `auto` pool if fewer than 3 servers
  agreed
- Steady-state sync uses Cloudflare primary + `auto` fallback
- Battle-time pickers (hour / minute / AM-PM) + **overlay scale slider**
  (50–300 %, soft-snapping to presets) - a single continuous control
  in place of the previous Small / Medium / Large segmented picker
- Floating timer: rectangular dark box, tabular-digit `MM:SS:CC`,
  drag to move, right-click opens a separate frameless menu window (pin
  toggle, scale slider, order tracker, exit). The setup window stays
  visible alongside the overlay and every edit streams to it live; the
  primary button toggles Start / Stop Floating Timer
- **Re-sync** button forces a fresh NTP round on demand
- **Manual calibration** slider (collapsed, default 0) at the bottom of the
  setup screen - a signed ms nudge to the displayed timer, applied live
- **Overlay frame-rate cap** picker (default *Smooth*) - *Smooth* runs the
  React overlay's `requestAnimationFrame` loop at the display refresh; a
  `10 / 15 / 30 / 60 / 120 fps` preset switches it to a self-scheduled
  `setTimeout` so a capped overlay genuinely sleeps the CPU between frames
- **Show-ms toggle** (default on) - off drops the centisecond field for a
  compact `MM:SS`; the React overlay unmounts the CC span and Python narrows
  the floating box so it hugs the shorter line (height unchanged)
- **Legion Match order tracker** (Windows-only) - interactive real-time
  tracker for *Assault Lily Last Bullet* レギオンマッチ orders. Two
  palettes (自軍 / 敵軍), per-side live status cards, a vertical mirrored
  timeline, drag-to-reorder, undo/redo, ±1 s keyboard nudge. Full design
  in [docs/order-tracker.md](docs/order-tracker.md).

### Android

Build the APK with `gradlew.bat assembleDebug` (see
[`docs/android-build.md`](docs/android-build.md)) or open
[`mobile/android`](mobile/android) in Android Studio.

- **Jetpack Compose** setup screen, Material 3 light + dark colour schemes
- **Top-right** sun/moon button (light / dark / system) + globe button
  (language picker). The picker is a plain Compose `DropdownMenu`,
  which keeps the full four-locale list visible at all times.
- Hour / minute / AM-PM as Compose `ExposedDropdownMenuBox` pickers
- **Overlay scale slider** (50–300 %) mirroring the Windows control;
  `OverlayScaleBus` (in-process StateFlow) drives live resize, persists
  on release. 100 % is the default fixed geometry.
- Compact top-center overlay HUD - **solid rectangular box** with tight
  padding (8 dp horizontal / 3 dp vertical) so it hugs the digits
- Full-screen landscape timer mode
- Single shared remote-clock stream feeds both setup + both timer surfaces
- Overlay service uses `START_REDELIVER_INTENT` so a sticky restart
  preserves the user's selected battle time instead of falling back to
  a default
- Both timer surfaces register `ACTION_TIMEZONE_CHANGED` so a mid-
  session zone change rebuilds the timeline against the new zone
- **Sync Region** override (`SyncRegion.kt`) for VPN / travel cases
- **Manual calibration** (collapsed, default 0) at the bottom of the setup
  screen; default 0 on every device with no emulator-specific seed - use
  the calibration control if your emulator display looks late
- **Overlay frame-rate cap** (`FrameRateCard`, default *Smooth*) - *Smooth*
  keeps the 100 Hz centisecond tick; a `10 / 15 / 30 / 60 / 120 fps` preset
  throttles `SharedRemoteClock`'s tick-loop delay to save power
- **Show-ms toggle** (`ShowMsCard`, default on) - off drops the centisecond
  field for a compact `MM:SS`; the WRAP_CONTENT overlay re-anchors centred
  (top-center) live via `OverlayShowMsBus`

### Apple (iOS / iPadOS / macOS)

SwiftUI app under [`mobile/apple/AllBTimer`](mobile/apple/AllBTimer), shipping
**two targets from one shared source tree** (`project.yml`): `NanahoTimer`
(iOS 16.0+, `com.nanahotimer.app`) and `NanahoTimerMac` (macOS 13.0+,
`com.nanahotimer.mac`). Builds locally on a Mac via
`xcodegen generate && open NanahoTimer.xcodeproj`, or in GitHub Actions via the
**Build iOS & macOS** workflow (manual dispatch).

- Built against the **iOS 26 / macOS 26 SDK** with a **16.0 / 13.0 deployment
  target** - one binary per target runs iOS 16→26 / macOS 13→26. The latest
  OSes get real **Liquid Glass** (`.glassEffect`, gated on
  `#available(iOS 26, macOS 26, *)`); older OSes fall back to frosted
  `.ultraThinMaterial`. CI runs on the `macos-26` runner / Xcode 26.
- **Top-right** sun/moon `Menu` (light / dark / system) + globe `Menu`
  (language picker). SwiftUI's `Menu` never has the AutoComplete filter
  bug - list is always the full four locales.
- Background gradient and card colours adapt automatically to the
  resolved theme
- PiP timer card (floats over the game) with selectable `10 / 15 / 30 / 60 / 120 fps`
  presets; first launch defaults to `10 fps`, then the user's choice persists
- Fullscreen timer mode (for a second iPad beside the gameplay iPad)
- Inter Bold loaded via `CTFontManagerRegisterFontsForURL`
- Setup model observes `NSSystemTimeZoneDidChange` so a mid-session
  zone change refreshes timer math + the displayed timezone label;
  PiP card recaptures its rendering closure on `.onChange(of:)` so the
  floating window stays in sync
- **Sync Region** override (`SyncRegion.swift`) for VPN / travel cases
- **Manual calibration** card (collapsed, default 0) at the bottom of the
  setup screen - a signed ms nudge to the displayed timer, applied live
- **PiP size** controls (collapsible, default-collapsed) - direct **Width +
  Height** sliders over a wide range that resize the floating card live, with
  "Reset to recommended" restoring the per-device default
- **Show-ms toggle** (default on) - off drops the centisecond field for a
  compact `MM:SS`; the PiP buffer keeps its size and `drawCard`
  recentres the shorter line automatically

The **macOS** target (`NanahoTimerMac`) mirrors the iOS setup screen and sync
model exactly, with one product difference: it replaces Picture-in-Picture with
a **clean always-on-top floating overlay window** (the desktop analogue of the
Windows overlay). There is no order tracker (the Apple apps never had one) and
no second-screen fullscreen mode (the overlay covers that on a desktop).

- **Start Overlay / Stop Overlay** buttons in place of the iOS PiP / fullscreen
  actions; the borderless, non-activating `NSPanel` floats over full-screen
  games across every Space without stealing key focus, and is draggable anywhere
- Self-driven render polls the shared clock at the selected frame-rate cap and
  only redraws on text change, so a lower cap genuinely throttles redraws
- The overlay hugs the timer text and re-fits (anchored top-centre) when the
  digit count changes - minutes past 99 (`240:00:00`) or show-ms dropping `:CC` -
  and when the overlay-size slider changes
- **Overlay size slider** (50-300 %, default 100 %) mirroring the Windows
  control and the Android `OverlayScaleBus`; drags rescale a running overlay
  live (font, padding, corner radius scale together so the box keeps hugging
  the digits) and persist immediately. iOS uses the explicit PiP Width/Height
  controls instead
- Advanced-mode offset readouts sit in the overlay card's bottom corners
  (offset 1 bottom-left, offset 2 bottom-right), matching the Android
  two-corner layout
- Mid-session timezone changes refresh the live overlay via an
  `NSSystemTimeZoneDidChange` observer

## Languages

| Locale  | App display name |
|---------|------------------|
| `en`    | Nanaho Timer |
| `zh-Hant` | 七保計時器 |
| `zh-Hans` | 七保计时器 |
| `ja`    | 七保タイマー |

Every user-facing string is translated on all three platforms. The active
language survives app restarts.

## Building

- **Windows EXE** - `scripts\build_windows_artifacts.ps1`. See
  [`docs/windows-artifacts.md`](docs/windows-artifacts.md).
- **Android APK** - `gradlew.bat assembleDebug` / `assembleRelease`. See
  [`docs/android-build.md`](docs/android-build.md).
- **iOS sideload IPA + macOS .app** - run the **Build iOS & macOS**
  workflow on GitHub Actions (`macos-26` runner, manual dispatch only).
  It produces an unsigned `NanahoTimer-ios-sideload-ipa` artifact (sign
  and install via AltStore or Sideloadly) and a zipped unsigned
  `NanahoTimer-macos-app` artifact. See
  [`.github/workflows/apple-build.yml`](.github/workflows/apple-build.yml)
  and [`docs/apple-build.md`](docs/apple-build.md).

End-user install instructions in Traditional Chinese: [`setup.md`](setup.md).

## Docs

- [`docs/sync-architecture.md`](docs/sync-architecture.md) - how NTP sync works
- [`docs/android-build.md`](docs/android-build.md) - Android build + install
- [`docs/apple-build.md`](docs/apple-build.md) - Apple build instructions
- [`docs/windows-artifacts.md`](docs/windows-artifacts.md) - Windows packaging
- [`docs/windows-webview-architecture.md`](docs/windows-webview-architecture.md) - WebView2 UI architecture
- [`docs/order-tracker.md`](docs/order-tracker.md) - Legion Match order tracker

## Repo layout

```
src/allb_timer/             # Python package (internal name kept stable)
    core/                   # clock, NTP, i18n, timer math, orders
    windows/                # WebView2 UI settings helpers (no UI imports)
    webui/                  # CURRENT Windows UI: pywebview/WebView2 shell
    assets/                 # bundled fonts, icons, and order data
ui/                         # Windows frontend (Vite + React + TS)
mobile/android/             # native Kotlin app
mobile/apple/               # SwiftUI app (local Mac dev + GitHub Actions CI)
scripts/                    # Windows build helpers
icon.png                    # single source for every platform icon
```
