# Android App

This folder contains the native Android overlay app for Nanaho Timer.
It mirrors the Windows and Apple timing contracts byte-for-byte (same
NTP pool, same falseticker thresholds, same centisecond snap).

## Setup screen

Jetpack Compose with Material 3 light + dark colour schemes. Top-right
header chrome carries:

- ☀ / ☾ / ◑ -- light / dark / system theme toggle (persisted)
- 🌐 -- language picker drop-down (`English / 繁體中文 / 简体中文 / 日本語`)

Battle-time pickers are `ExposedDropdownMenuBox` (hour / minute / AM-PM).
A "Re-sync" button triggers an immediate manual NTP round.

**Overlay scale slider** (50-300 %) mirrors the Windows control.
`ConfigStore.overlayScale` (clamped int percent, default 100) +
`OverlayHudView.applyScale` scale text sizes AND padding together so the
box hugs the digits at every scale. Live resize goes through
`OverlayScaleBus` (in-process StateFlow); persists on release.

**Sync Region** picker (`SyncRegion.kt`) -- manual NTP pool override
(`detect` / `cn` / `hk` / `mo` / `jp` / `tw` / `my` / `au` / `us` /
`global`) for VPN / travel cases. Overrides the pool in cold start AND steady state; fires
an immediate re-sync on change. NTP-pool-only -- timer math always uses
the real OS timezone.

**Display group** mirrors the Windows and Apple setup screens:

- **Show milliseconds** toggle (default on). Off drops the `:CC` field for a
  compact `MM:SS`; the WRAP_CONTENT overlay re-anchors live through
  `OverlayShowMsBus`.
- **Overlay frame-rate cap** (default *Smooth*, plus 10 / 15 / 30 / 60 /
  120 fps presets). Smooth renders at the native cadence; a cap throttles
  the `SharedRemoteClock` tick loop to save power.
- **Manual calibration** (collapsed, default 0) - a signed millisecond nudge
  to the displayed time, clamped to +-1 s in 5 ms steps. Phase boundaries
  never move. There is no emulator-specific seed; dial one in by hand if a
  device looks late.

Persisted `battleTime` is parsed defensively -- if the SharedPreferences
value is malformed (corruption, restore from older format) the picker
falls back to `defaultBattleTime()` instead of crashing first composition.

## Live timer surfaces

Two surfaces share a single `SharedRemoteClock` `nowUtcMs` `StateFlow`:

- **`OverlayService`** -- narrow top-center HUD via `TYPE_APPLICATION_OVERLAY`,
  `FLAG_NOT_FOCUSABLE | FLAG_NOT_TOUCHABLE`. Foreground service so Android
  doesn't kill it. Returns `START_REDELIVER_INTENT` so a sticky restart
  re-delivers the original `EXTRA_BATTLE_TIME` rather than falling back
  to a default.
- **`FullscreenTimerActivity`** -- landscape full-screen mode for a
  second device.

Both surfaces register a `BroadcastReceiver` for
`Intent.ACTION_TIMEZONE_CHANGED`; on receipt the `SessionTimeline` is
rebuilt against `ZoneId.systemDefault()` so a mid-session zone change
(travel, OS settings edit) reinterprets the battle wall-clock against
the new zone.

## NTP sync

`NtpSyncClient` and `DisciplinedClock` mirror the Python `core.sync`
implementation. Cold start probes a regional pool keyed off
`ZoneId.systemDefault()` (`cn` / `hk` / `mo` / `jp` / `tw` / `my` / `au`
/ `us`); widens to the universal `auto` pool when fewer than 3 servers
agreed. Per-address
NTP probe regenerates the transmit timestamp inside the
`InetAddress.getAllByName` loop so dual-stack hosts don't get the IPv4
fallback's `delay` inflated by the IPv6 attempt's timeout.

## Build

See [docs/android-build.md](../../docs/android-build.md) for the
full build + install commands.

## Key files

- `AndroidManifest.xml`: required permissions and service declarations
- `MainActivity.kt`: setup screen + permission flow + service launch
- `OverlayService.kt`: overlay HUD with timezone-change receiver
- `OverlayHudView.kt`: the rectangular HUD widget (scale-aware)
- `OverlayScaleBus.kt`: in-process StateFlow for live overlay scale changes
- `OverlayOffsetsBus.kt`: in-process StateFlow carrying live advanced-mode
  offset edits to a running overlay (empty list = advanced mode off)
- `OverlayBattleTimeBus.kt`: in-process StateFlow carrying live battle-time
  picker edits to a running overlay (re-interprets the phase math; the
  launch Intent stays the source of truth at start)
- `OverlayShowMsBus.kt`: in-process StateFlow carrying live show-milliseconds
  toggles to a running overlay (re-anchors the WRAP_CONTENT box)
- `FullscreenTimerActivity.kt`: full-screen landscape surface with
  timezone-change receiver
- `SharedRemoteClock.kt`: single 100 Hz `nowUtcMs` `StateFlow`
- `DisciplinedClock.kt` / `NtpSyncClient.kt`: NTP discipline mirroring Python
- `SessionTimeline.kt`: absolute-boundary phase math, defensive parser
- `SyncRegion.kt`: manual NTP pool override (detect/cn/hk/mo/jp/tw/my/au/us/global)
- `TimerConfig.kt`: the persisted user configuration (advanced mode +
  offsets drive the cross-platform corner readouts)
- `TextChangeGate.kt`: suppresses redundant `setText` on the live surfaces
  (the shared clock republishes at up to 100 Hz)
- `ConfigStore.kt`: SharedPreferences wrapper (battle time, locale, theme,
  overlay scale, sync region, advanced mode + offsets, show-ms,
  overlay frame-rate cap, manual calibration, warm-start offset cache)
- `TimerTypefaces.kt`: Inter Bold loader from `assets/fonts/`
