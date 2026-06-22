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
  `ExposedDropdownMenuBox` with `readOnly = true`
- **Overlay scale slider** (50–300 %) mirroring the Windows control.
  `ConfigStore.overlayScale` (clamped int percent, default 100) +
  `OverlayHudView.applyScale` scale text sizes AND padding together so the
  box hugs the digits at every scale; 100 % is the default fixed
  geometry. Live resize goes through `OverlayScaleBus`
  (in-process StateFlow) — the setup screen's slider publishes per
  drag frame and persists on release; `OverlayService` seeds from the
  pref in `onCreate` and collects the bus for live updates.
- **Sync Region** picker (`SyncRegion.kt`) — manual NTP pool override
  (`detect` / `cn` / `hk` / `jp` / `tw` / `au` / `global`) for VPN /
  travel cases. Overrides the pool in cold start AND steady state AND
  the UNSYNCED retry; suppresses the cold-start widen-to-auto while
  forced; fires an immediate re-sync on change. NTP-pool-only — timer
  math always uses the real OS timezone.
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

## Emulator Note

The Android Studio emulator display path adds its own rendering latency.
The app applies emulator-only presentation compensation; real devices do
not use that bias. Do not treat the emulator as authoritative for
cross-device sync quality — use a physical device.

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
6. If overlay permission is missing, Android opens the permission screen —
   return to the app and tap **Start overlay timer** again.
