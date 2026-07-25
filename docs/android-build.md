# Android App

## Product Shape

**Nanaho Timer** on Android has one setup screen and two timer modes.

### Setup screen

- Built with **Jetpack Compose** + Material 3
- Localized title: `Nanaho Timer` / `七保計時器` / `七保计时器` / `七保タイマー`
- **Top-right header chrome**: sun/moon icon button (light / dark /
  system) and globe icon button (language picker). Both implemented as
  Compose `DropdownMenu` so the lists are always full — no
  `AutoCompleteTextView` filter bug.
- Current timezone + synced local time card
- Three compact battle-time pickers (Hour / Minute / AM-PM) built on
  `ExposedDropdownMenuBox` with `readOnly = true`. Each edit publishes the
  composed `"hh:mm AM/PM"` to `OverlayBattleTimeBus` (mirrors
  `OverlayOffsetsBus`), so a running overlay re-interprets its phase math
  live; `OverlayService` adopts the new battle time, rebuilds the
  `SessionTimeline` against the current zone, re-renders the timer +
  offset row, and `updateViewLayout`s the WRAP_CONTENT box (a far-out
  WAITING phase grows the minutes field). A picker mid-state that does not
  compose to a valid time is skipped (no publish); the launch Intent
  (`EXTRA_BATTLE_TIME`) stays the source of truth at start and across
  `START_REDELIVER_INTENT` restarts.
- **Overlay scale slider** (50–300 %) mirroring the Windows control.
  `ConfigStore.overlayScale` (clamped int percent, default 100) +
  `OverlayHudView.applyScale` scale text sizes AND padding together so
  the box hugs the digits at every scale; 100 % reproduces the legacy
  fixed geometry exactly. Live resize goes through `OverlayScaleBus`
  (in-process StateFlow) — the setup screen's slider publishes per
  drag frame and persists on release; `OverlayService` seeds from the
  pref in `onCreate` and collects the bus for live updates.
- **Sync Region** picker (`SyncRegion.kt`) — manual NTP pool override
  (`detect` / `cn` / `hk` / `mo` / `jp` / `tw` / `my` / `au` / `us` /
  `global`) for VPN / travel cases. Overrides the pool in cold start AND steady state AND
  the UNSYNCED retry; suppresses the cold-start widen-to-auto while
  forced; fires an immediate re-sync on change. NTP-pool-only — timer
  math always uses the real OS timezone.
- **Manual calibration** card (`CalibrationCard`) — collapsible, default
  0, lives near the bottom. A signed ms nudge (5 ms step, ±1 s clamp via
  `SessionTimeline.sanitizeCalibrationMs`) to the *displayed* time;
  dragging updates `SharedRemoteClock.setCalibrationMs` live and persists
  to `ConfigStore.calibrationMs` on release. Default 0 on every device —
  there is no emulator-specific seed or special compensation logic.
- **Overlay frame-rate cap** (`FrameRateSection`, inside the grouped
  `DisplayCard` — one Display card holds the scale slider, frame rate,
  and show-ms with hairline dividers) — an
  `ExposedDropdownMenuBox` picker, default *Smooth* (`0`). *Smooth* keeps
  the 100 Hz centisecond tick; presets `10 / 15 / 30 / 60 / 120` fps (via
  `SessionTimeline.sanitizeOverlayFps`) throttle `SharedRemoteClock`'s
  tick-loop delay (floored at the centisecond boundary) to save power.
  Applied live + persisted to `ConfigStore.overlayFps` on selection. The
  `SharedRemoteClock` singleton resets to `0` on a fresh service process,
  so **both `MainActivity` and `OverlayService` re-seed it from the pref
  in `onCreate`** (same pattern as calibration).
- **Show-ms toggle** (also inside `DisplayCard`) — a `Switch`, default on. Off →
  `SessionTimeline.formatRemaining(..., showCentiseconds = false)` drops
  the `:CC` field for a compact `MM:SS`. The overlay box is WRAP_CONTENT
  so it auto-hugs the shorter line; `OverlayService` seeds `showMs` from
  the pref in `onCreate` and collects `OverlayShowMsBus` (mirrors
  `OverlayScaleBus`) for live toggles, re-rendering AND calling
  `updateViewLayout` so the narrower box re-anchors centred
  (`TOP|CENTER_HORIZONTAL`). `FullscreenTimerActivity` reads the pref at
  launch. Persisted to `ConfigStore.showMs` + bus-published on change.
- **Advanced-mode offsets** card (`AdvancedModeCard`) — an enable toggle
  plus two offset fields. Toggling advanced mode or editing an offset
  publishes the *effective* offset list (empty = advanced off) to
  `OverlayOffsetsBus` (mirrors `OverlayShowMsBus`/`OverlayScaleBus`), so a
  running overlay updates its bottom-corner readouts live instead of waiting
  for the next "start overlay" Intent. `OverlayService` collects the bus,
  adopts the list into `offsetsMs`, re-renders the offset row, and calls
  `updateViewLayout` (enabling/disabling the row changes both the box height
  and the main-timer size, so the WRAP_CONTENT box must re-anchor centred).
  A mid-edit unparseable field is skipped (no publish), so the overlay keeps
  its last good readout. The launch Intent (`EXTRA_OFFSETS_MS`) remains the
  source of truth at start and across `START_REDELIVER_INTENT` restarts; the
  bus only carries live edits.
- Sync-quality chip
- Re-sync button
- Start overlay timer / Open full-screen timer / Stop overlay buttons

### Overlay mode

Overlay mode is intentionally minimal:

- **Solid** rectangular box (matches the Windows floating timer shape).
  Background is `#FF121927`, fully opaque — no transparency.
- Tight padding: 8 dp horizontal, 3 dp vertical, so the box hugs the
  digits with no extra air gap
- Centered at the top of the screen
- 22 sp Inter Bold timer text
- Timer text only — no phase label, no sync badge, no progress bar
- Tabular-digit Inter Bold so digits never shift sideways
- `OverlayService` returns `START_REDELIVER_INTENT` so a sticky restart
  after process death re-delivers the original `EXTRA_BATTLE_TIME`
  (the service never silently switches onto the default battle)
- The service registers `ACTION_TIMEZONE_CHANGED` so a mid-session zone
  change (traveller, DST, OS settings edit) rebuilds the `SessionTimeline`
  against the new zone without restarting the overlay. The
  `FullscreenTimerActivity` path does the same.

### Full-screen mode

- Landscape orientation
- Timer text only
- Monospaced digits

## Localization

The top-right globe `DropdownMenu` writes the chosen BCP-47 tag through
`AppCompatDelegate.setApplicationLocales(LocaleListCompat.forLanguageTags(...))`.
Android recreates the activity and the correct `values-*/strings.xml` is
picked up automatically. The tag is also stored in the app's
SharedPreferences (`nanaho_timer`) so a second launch restores the choice
even before Android's per-app language pref is consulted.

`res/xml/locales_config.xml` is referenced from the manifest as
`android:localeConfig="@xml/locales_config"` so the system-level
per-app-language UI also lists these four locales.

### Why a Compose `DropdownMenu` and not the Material `AutoCompleteTextView`

The previous `AutoCompleteTextView` adapter was filtering the option list
based on the displayed text. Tapping `繁體中文` set the field's value to
that string, then the adapter re-filtered on the next open and the menu
showed only one option (`繁體中文`). The Compose `DropdownMenu` always
renders the full `LANGUAGE_OPTIONS` list — no filter — so the bug is
gone by construction.

## Theme / dark mode

The top-right sun/moon button cycles light → dark → system. The choice
persists in `nanaho_timer` SharedPreferences as `themeMode` and is
applied via `AppCompatDelegate.setDefaultNightMode(...)`. Compose
`MaterialTheme` is wired with bespoke `lightColorScheme()` and
`darkColorScheme()` palettes so cards, text, pills, and dropdowns all
look intentional in either mode. Default is `system`.

## Sync Model

The Android app uses one shared remote clock for the setup screen, the
overlay timer, and the full-screen timer. The visible timer is snapped to
10 ms steps. The NTP path prefers `time.cloudflare.com` first with the
8-server `auto` family as fallback.

## Render / sync performance (overlay smoothness)

These are Android-only implementation details — none of them change the
cross-platform sync **contract** (server list, thresholds, cadence,
accuracy are all untouched). They exist because Android was the only
platform that exhibited a periodic 100–500 ms overlay "freeze" during NTP
bursts (worse at high uncertainty, when sync runs every 15 s with larger
bursts against the widened pool). Windows and iOS never showed it because
they drive their render clock on a thread physically separate from their
sync workers.

- **Dedicated clock-tick thread.** `SharedRemoteClock` runs `tickLoop()`
  on its own private single-thread dispatcher (`nanaho-clock-tick`,
  `THREAD_PRIORITY_DISPLAY`), **not** the shared kotlinx
  `Dispatchers.Default`/`IO` pool. A private thread prevents the tick
  continuation from being queued behind `syncLoop`'s blocking socket
  probes, avoiding visible clock stalls. The only remaining all-thread
  stall is an ART GC pause, addressed next.
- **DNS resolution cache.** `NtpSyncClient` caches each host's resolved
  `InetAddress` list for 5 minutes. `InetAddress.getAllByName` is a
  *blocking* system-resolver call; without caching every probe would
  issue it, so a high-uncertainty steady-state round (5 bursts × ~7 hosts)
  would perform ~35 blocking lookups + array allocations every 15 s — a
  prime GC/scheduler trigger, especially on an emulator routing DNS through
  the host NAT. Sample accuracy is unaffected: offset/delay come from the
  packet timestamps, not from which cached address answered. A transient
  resolver failure falls back to the stale cached addresses.
- **Render change-detection (both live-timer surfaces).** `OverlayService`
  skips `TextView.setText` when the formatted string is unchanged (it
  re-measures/invalidates even for an identical value). The main timer
  changes every centisecond (so this mainly spares the static DONE phase),
  but the offset "SS" readouts change only once per second, so ~9 of every
  10 offset re-renders plus their per-tick list allocation are skipped. The
  show-ms / offsets bus collectors seed the cache so live toggles still
  force an immediate re-render. `OverlayService` keeps these inline
  `lastTimerText` / `lastOffsetTexts` guards; `FullscreenTimerActivity` (no
  live buses — it reads show-ms / offsets once at launch) reaches the same
  discipline via one pure `TextChangeGate` per TextView
  (`TextChangeGate.kt`: `accept(value)` returns true only on a real change,
  first call always true). Both Android live-timer surfaces now guard.
- **One disciplined-clock read per tick.** `tickLoop()` reads
  `authoritativeUtcNs()` once and feeds both the published display value and
  the frame-delay/centisecond base from it through the pure file-level
  `snapDisplayUtcMs(rawNowUtcMs, displayLeadMs)` (= `(raw + lead + 5) / 10
  * 10`, also used by `currentDisplayUtcMs()`). The two-read pattern
  doubled acquisitions of the clock lock the sync thread needs (200/s →
  100/s at smooth 100 Hz) and split the two values across instants
  microseconds apart; a single read removes the contention and keeps
  boundary delay and published value mutually consistent. Matches Apple's
  already-single-read tick loop.

## Emulator Note

The Android Studio emulator display path adds its own rendering latency.
Manual calibration (the signed ms nudge setting) covers this on any
device — set it yourself if your emulator looks late. The calibration
defaults to 0 everywhere and there is no emulator detection. Do not treat
the emulator as authoritative for cross-device sync quality — use a
physical device.

## Open In Android Studio

1. Choose **Open** and select [`mobile/android`](../mobile/android).
2. If Android Studio asks for an SDK, use
   `%LOCALAPPDATA%\Android\Sdk` (typically
   `C:\Users\<you>\AppData\Local\Android\Sdk`).
3. Wait for Gradle sync to finish.

## Build From Terminal

From the project root, change into `mobile\android`:

```powershell
$env:JAVA_HOME='C:\Program Files\Android\Android Studio\jbr'
$env:ANDROID_HOME="$env:LOCALAPPDATA\Android\Sdk"
$env:ANDROID_SDK_ROOT=$env:ANDROID_HOME
.\gradlew.bat assembleDebug
.\gradlew.bat assembleRelease
```

The release APK the build produces is signed by the local keystore
described in `mobile/android/keystore.properties` (gitignored). For
unsigned local-and-test builds, use `assembleDebug`.

## Install On A Device

```powershell
$env:Path="$env:LOCALAPPDATA\Android\Sdk\platform-tools;" + $env:Path
adb devices
adb install -r mobile\android\app\build\outputs\apk\debug\app-debug.apk
```

## First-Run Steps

1. Open **Nanaho Timer**.
2. (Optional) Tap the top-right globe to change the language.
3. (Optional) Tap the top-right sun/moon to switch theme.
4. Pick the battle start time via the three pickers.
5. Tap **Start overlay timer** or **Open full-screen timer**.
6. If overlay permission is missing, a rationale dialog explains the
   "Display over other apps" redirect first; after allowing it in system
   settings, returning to the app **auto-continues the launch**
   (`awaitingOverlayPermission` one-shot flag checked in `onResume`).

## Notification & Fullscreen Behaviour

- The foreground-service notification is live: tapping it returns to
  `MainActivity` (`FLAG_ACTIVITY_SINGLE_TOP`), and a **Stop** action ends
  the overlay from the shade (`OverlayService.ACTION_STOP`, handled at
  the top of `onStartCommand`, returns `START_NOT_STICKY` so a stop
  Intent is never re-delivered as a phantom session). `setOngoing(true)`.
- `FullscreenTimerActivity` is fully immersive: system bars hidden via
  `WindowInsetsControllerCompat` with transient swipe reveal, so the
  corner offset labels never collide with the gesture pill in landscape.
- The fullscreen readout scales to fill the screen width (mirroring the
  iOS fullscreen surface) rather than using a fixed sp size, which would
  look tiny on tablets and emulators. `refitTimerText` measures the
  current text once at a reference size with a copy of the view's paint
  and scales linearly (tabular digits + em letter spacing make width
  linear in size — the pure math is the file-level
  `fitTimerTextSizePx`). Refits happen only on real window size changes,
  display-cutout inset changes, and digit-count changes (the WAITING
  minutes field growing/shrinking past 2 digits) — never per tick.
  Height is capped at half the window; 24dp side padding plus the cutout
  insets keep digits clear of landscape notches.
- The manifest opts into predictive back
  (`android:enableOnBackInvokedCallback="true"`); no activity overrides
  back, so the system animation just works.
