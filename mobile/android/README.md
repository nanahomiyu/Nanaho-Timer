# Android App

This folder contains the native Android overlay app for Nanaho Timer.
It mirrors the Windows and Apple timing contracts byte-for-byte (same
NTP pool, same falseticker thresholds, same centisecond snap).

## Setup screen

Jetpack Compose with Material 3 light + dark colour schemes. Top-right
header chrome carries:

- System / Light / Dark segmented theme switch (`ThemeSwitch.kt`, persisted)
- 🌐 - language picker drop-down (`English / 繁體中文 / 简体中文 / 日本語`)

Battle start uses typed number-pad hour and minute fields with an AM/PM
switch (`SetupTime.kt`). A "Re-sync" button triggers an immediate manual
NTP round.

**Overlay scale slider** (50-300 %) mirrors the Windows control.
`ConfigStore.overlayScale` (clamped int percent, default 100) +
`OverlayHudView.applyScale` scale text sizes AND padding together so the
box hugs the digits at every scale. Live resize goes through
`OverlayScaleBus` (in-process StateFlow); persists on release.

**Sync Region** picker (`SyncRegion.kt`) - manual UDP NTP pool override
(`detect` / `cn` / `hk` / `mo` / `jp` / `tw` / `my` / `au` / `us` /
`global`) for VPN / travel cases. Confines cold start (never widening),
steady-wide (> 18 ms), retry, and manual rounds to the chosen pool while
normal steady rounds (<= 18 ms) remain Cloudflare-only (`cloudflare-ntp`);
fires an immediate re-sync on change. NTP-pool-only - timer math always
uses the real OS timezone.

**Display group** mirrors the Windows and Apple setup screens:

- **Show milliseconds** toggle (default on). Off drops the `:CC` field for a
  compact `MM:SS`; the WRAP_CONTENT overlay re-anchors live through
  `OverlayShowMsBus`.
- **Overlay frame-rate cap** (10 / 15 / 30 / 60 / 120 fps presets, default
  10 fps). The cap throttles the `SharedRemoteClock` tick loop to save
  power.
- **Manual calibration** (collapsed, default 0) - a signed millisecond nudge
  to the displayed time, clamped to +-1 s in 5 ms steps. Phase boundaries
  never move. The default is zero on every device.

Persisted `battleTime` is parsed defensively - if the SharedPreferences
value is malformed (corruption, restore from older format) the picker
falls back to `defaultBattleTime()` instead of crashing first composition.

## Live timer surfaces

Two surfaces share a single `SharedRemoteClock` `nowUtcMs` `StateFlow`:

- **`OverlayService`** - narrow floating HUD via `TYPE_APPLICATION_OVERLAY`,
  `FLAG_NOT_FOCUSABLE` (plus `FLAG_NOT_TOUCHABLE` while locked; unlocked
  supports dragging and an in-game nudge pad via `OverlayNudgePad.kt` with
  per-orientation saved placement). Foreground service so Android doesn't
  kill it. Every start, a restart included, reads the saved battle time,
  offsets and the system zone, so a restart resumes on the latest choice.
- **`FullscreenTimerActivity`** - landscape full-screen mode for a
  second device.

Both surfaces register a `BroadcastReceiver` for
`Intent.ACTION_TIMEZONE_CHANGED`; on receipt the `SessionTimeline` is
rebuilt against `ZoneId.systemDefault()` so a mid-session zone change
(travel, OS settings edit) reinterprets the battle wall-clock against
the new zone.

## NTP sync

Every sync rule (NTP codec, sample filter, disciplined clock, pools, round
kinds, courtesy limits, warm-cache rules) runs in the shared Rust core through
`SyncEngine.kt` (JNI). `SyncDriver.kt` does only the I/O: one driver thread
calls the engine, probe threads send one datagram per engine Send (cached
addresses, other address family after a silent Send) and stamp the send and
receive instants; `SharedRemoteClock` publishes the status and the render
model and persists the warm-start cache.

## Build

Requires a JDK from 17 to 23 (17 recommended: AGP 8.7.3 needs 17+ and
Gradle 8.10.2 cannot run on JDK 24+, so the JBR 25 bundled with current
Android Studio does not work) and the Android SDK with
`platforms;android-36` + `build-tools;34.0.0`, plus `ndk;27.2.12479018`, Rust
(rustup) and cargo-ndk for the shared timer core the build compiles into
`libnanaho_jni.so`. See
[docs/android-build.md](../../docs/android-build.md) for the full build +
install commands on macOS, Linux and Windows.

## Key files

- `AndroidManifest.xml`: required permissions and service declarations
- `MainActivity.kt`: setup screen + permission flow + service launch
- `OverlayService.kt`: overlay HUD with timezone-change receiver
- `OverlayHudView.kt`: the rectangular HUD widget (scale-aware)
- `OverlayScaleBus.kt`: in-process StateFlow for live overlay scale changes
- `OverlayOffsetsBus.kt`: in-process StateFlow carrying live advanced-mode
  offset edits to a running overlay (empty list = advanced mode off)
- `OverlayBattleTimeBus.kt`: in-process StateFlow carrying live battle-time
  picker edits to a running overlay. The service reads the saved choice
  at startup.
- `OverlayShowMsBus.kt`: in-process StateFlow carrying live show-milliseconds
  toggles to a running overlay (re-anchors the WRAP_CONTENT box)
- `OverlayPositionBus.kt`: in-process StateFlow syncing lock and position
  edits between setup, notification actions and a running overlay
- `FullscreenTimerActivity.kt`: full-screen landscape surface with
  timezone-change receiver
- `SharedRemoteClock.kt`: single frame-grid-paced `nowUtcMs` `StateFlow`
  (10 / 15 / 30 / 60 / 120 fps cap, default 10 fps)
- `SyncEngine.kt` / `SyncDriver.kt`: the shared core's sync engine and its UDP / lifecycle driver
- `SessionTimeline.kt`: absolute-boundary phase math, defensive parser
- `SyncRegion.kt`: manual NTP pool override (detect/cn/hk/mo/jp/tw/my/au/us/global)
- `TimerConfig.kt`: the persisted user configuration (advanced mode +
  offsets drive the cross-platform corner readouts)
- `TimerLabelView.kt`: the live surfaces' main readout, fed from a reused
  char buffer only on a real change (nothing allocated per frame); draws
  tinted and tucked colons itself
- `ConfigStore.kt`: SharedPreferences wrapper (battle time, locale, theme,
  overlay scale, sync region, advanced mode + offsets, show-ms,
  overlay frame-rate cap, manual calibration, warm-start offset cache)
- `TimerTypefaces.kt`: loads `Inter-Bold.ttf` from APK `assets/fonts/` plus
  the seven non-Inter timer face subsets (`assets/fonts/timer/NanahoTimer-*.ttf`,
  copied from `assets/fonts/ttf/` at build time); `UiFonts.kt` loads the
  rounded UI faces (`assets/fonts/ui/NanahoUI-*.ttf`)
