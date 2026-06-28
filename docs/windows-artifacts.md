# Windows App

## Main Build

The Windows release artifact is `NanahoTimer.exe`, produced by
`scripts\build_windows_artifacts.ps1`. Double-click to run.

There is no companion CLI build — the GUI EXE already covers every
supported entrypoint.

## Current Windows UI (WebView2 + React)

The Windows app is a **pywebview (WebView2/edgechromium) shell** hosting a
**Vite 8 (Rolldown + Oxc) + React 19 + TypeScript 5.9** frontend.
Python remains the single process and the sole authority for time, sync,
orders, settings, and i18n; JS renders at the monitor's refresh rate
against bridge-fetched clock anchors. Full architecture + invariants:
[windows-webview-architecture.md](windows-webview-architecture.md).

### Flow when you double-click `NanahoTimer.exe`

1. The app shows the current timezone automatically. Windows display
   names like `中國標準時間` are translated to IANA by reading the
   English registry key name (`HKLM\SYSTEM\CurrentControlSet\Control
   \TimeZoneInformation\TimeZoneKeyName`) via `winreg`, so the regional
   NTP pool actually fires; HK users on the shared "China Standard Time"
   zone are routed to the `hk` pool by combining the Windows home region
   (`GetUserDefaultGeoName`) and display language
   (`GetUserDefaultLocaleName`).
2. Remote time sync starts automatically. Cold-start probes a regional
   NTP subset keyed off the local timezone (`cn` / `hk` / `mo` / `jp` /
   `tw` / `my` / `au` / `us`) and widens to the universal 8-server `auto`
   pool if fewer than 3 servers agreed (or the round landed in `UNSYNCED`
   / `RED`). Steady-state then narrows to Cloudflare primary + `auto`
   fallback.
3. **Top-right header** has two small buttons:
   * Theme toggle (`☀ / ☾ / ◑`) — cycles light → dark → system.
   * Globe — picks the UI language (`English / 繁體中文 / 简体中文 / 日本語`).
   Both selections persist in `%USERPROFILE%\.nanaho_timer.json`.
4. You pick the battle start time via three pickers
   (hour / minute / AM-PM).
5. **Overlay scale slider** (50–300 %, soft-snapping to presets) — a
   continuous control in place of the previous Small / Medium / Large
   segmented picker. An existing `overlay_size` maps Small→100 /
   Medium→125 / Large→155 on first load.
6. You click **Start Floating Timer**.
7. A compact floating timer window shows the timer text only. The setup
   screen stays visible alongside it, and every edit (battle time,
   show-ms, fps, offsets, calibration, scale) streams to the overlay
   live.

### Sync Region override

When auto-detection is still wrong (a VPN, a mis-set region, a country
with no regional pool), the setup screen exposes a **Region** picker
backed by `AppSettings.sync_region`
∈ `{detect, cn, hk, mo, jp, tw, my, au, us, global}`. The override is
NTP-pool-only — timer / battle-time math always uses the real OS timezone.
A change persists, re-points the steady-state widen target, and triggers an
immediate re-sync against the chosen pool. Mirrored on iOS and Android.

### Legion Match order tracker (Windows-only)

Interactive, real-time tracker for *Assault Lily Last Bullet* レギオンマッチ
orders. Two palettes (自軍 / 敵軍), per-side live status cards, a vertical
mirrored timeline with drag-to-reorder, undo/redo, ±1 s keyboard nudge.
Full design: [order-tracker.md](order-tracker.md).

## Floating Timer Behavior

The floating timer is intentionally minimal:

- no phase label, no sync badge, no progress bar, no extra controls
- rectangular dark box, tabular-digit Inter Bold timer text (via
  `@font-face` + `font-feature-settings: "tnum"` — real OpenType tabular
  numerals, no six-separate-labels hack)
- fixed-width digit groups so digits never shift sideways while changing
- timer repainting is aligned to centisecond boundaries via
  `requestAnimationFrame`
- the growing minutes field (WAITING hours out → "421:44:12") scale-fits
  instead of truncating

Hidden interactions:

- right-click opens a **separate frameless menu window** (`menu.html`)
  with pin toggle, scale slider, order tracker, exit — the overlay box is
  too small to host a DOM menu. There is no "change time" item: the setup
  window stays visible, so battle time is edited there and streams to the
  overlay live.

## Error Logging

If the packaged GUI fails during startup, it writes:

- `%USERPROFILE%\NanahoTimer-error.log`

and also shows a Windows error dialog.

## Localization

The top-right globe drop-down writes the chosen locale to
`%USERPROFILE%\.nanaho_timer.json`. The app display name changes per
locale (`Nanaho Timer`, `七保計時器`, `七保计时器`, `七保タイマー`).
The locale catalogue is exported from `core/i18n.py` (single source of
truth) to `ui/src/locales/*.json`.

## Theme

The same JSON also stores the theme preference under the `theme` key
(`light` / `dark` / `system`, default `system`). The top-right
sun / moon / circle button cycles through the three values; the frontend
applies the theme via CSS custom properties + `prefers-color-scheme` for
instant re-skinning without window recreation.

## Build dependencies

Declared in `pyproject.toml`:

* `pywebview>=6.2` (WebView2/edgechromium backend — the Windows UI)
* `tzdata>=2023.3` (IANA timezone database for `ZoneInfo` DST-aware math)

`NanahoTimer.spec` bundles `webui/dist` (built frontend) plus hidden
imports for `webview` / `clr_loader` / `pythonnet` / `bottle`, and
excludes pywebview's unused Qt/GTK/CEF backends. The frontend is built
from `ui/` via `npm run build` before PyInstaller runs.
