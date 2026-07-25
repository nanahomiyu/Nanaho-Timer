# Apple (iOS / iPadOS / macOS)

The Apple app is aligned with the simplified Windows + Android UX and
has full localization (English / 繁體中文 / 简体中文 / 日本語). It still
cannot be compiled locally from a Windows box — use a Mac with Xcode for
local development, or GitHub Actions for CI builds and sideload
packaging. A manual workflow on the `macos-26` runner builds both apps
(see *GitHub Actions Build* below).

The `mobile/apple` project ships **two targets** from one shared source
tree (`project.yml`):

| Target | Platform | Bundle id | Live surface |
|--------|----------|-----------|--------------|
| `NanahoTimer` | iOS 16.0+ | `com.nanahotimer.app` | Picture-in-Picture + fullscreen |
| `NanahoTimerMac` | macOS 13.0+ | `com.nanahotimer.mac` | always-on-top floating overlay window |

The macOS target reuses the entire setup screen (`ContentView`) and the whole
sync / timer model verbatim; it only swaps the live surface. See the
**macOS app** section below.

**It is built against the iOS 26 SDK (Liquid Glass) with a 16.0
deployment target**, so one binary runs from iOS 16 through 26: iOS 26
devices get real Liquid Glass, iOS 16–25 fall back to frosted material.
CI must therefore use a runner with Xcode 26 — see *GitHub Actions Build*
below. (Building with an older Xcode / iOS 18 SDK will fail to compile the
`#available(iOS 26, *)` glass calls.)

## Layout

Source lives in [`mobile/apple/AllBTimer`](../mobile/apple/AllBTimer):

| File | Purpose |
|------|---------|
| `AllBTimerApp.swift` | `@main` scene |
| `ContentView.swift` | setup screen: title, top-right theme + language menus, sync chip, timezone tile, synced time tile, battle-time + PiP frame-rate pickers, show-ms toggle, Start PiP / Open Fullscreen, collapsible manual-calibration card (default 0) near the bottom |
| `TimerAppModel.swift` | setup view model |
| `Localization.swift` | `LocalizationManager` + `AppLocale` for live language switching |
| `ThemeManager.swift` | light / dark / system override persisted in `UserDefaults` |
| `SharedRemoteClock.swift` | ObservableObject singleton with the sync loop |
| `DisciplinedClock.swift` | Swift actor mirroring Python/Kotlin thresholds |
| `NTPClient.swift` | Parallel probes via `withTaskGroup`; regional pool keyed off `TimeZone.current` (`cn`/`hk`/`mo`/`jp`/`tw`/`my`/`au`/`us`), widening to the 8-server `auto` pool when fewer than 3 servers agreed |
| `SessionTimeline.swift` | phase math + centisecond-snapped `formatRemaining` |
| `PiPFrameRate.swift` | predefined PiP frame-rate presets (10 / 15 / 30 / 60 / 120 fps), defaulting to 10 fps on first launch |
| `FullscreenTimerView.swift` | landscape fullscreen, timer text only |
| `PiPTimerSheet.swift` + `PiPTimerController.swift` | PiP timer card |
| `SyncRegion.swift` | manual NTP pool override (detect/cn/hk/mo/jp/tw/my/au/us/global), persisted at `allbtimer.apple.sync-region.v1` |
| `FontLoader.swift` | registers bundled Inter Bold, else system fallback |
| `GlassStyles.swift` | `GlassPalette`, `AuroraBackground`, `GlassCardModifier` (real Liquid Glass on iOS 26, material fallback below), `PressableButtonStyle` |
| `AdaptiveGlass.swift` | `adaptiveGlass`/`adaptiveGlassCapsule` View helpers + `AdaptiveGlassGroup` — the single home of the `#available(iOS 26, *)` glass-vs-material branch |
| `{en,zh-Hant,zh-Hans,ja}.lproj/Localizable.strings` | translations |
| `Assets.xcassets/AppIcon.appiconset/*` | generated from `icon.png` |
| `Fonts/Inter-Bold.ttf` | bundled font |
| `Info.plist` | iOS: `CFBundleDisplayName=Nanaho Timer`, `CFBundleLocalizations`, `UIAppFonts` |
| `Info-Mac.plist` | macOS: same display name + localizations, `ATSApplicationFontsPath=Fonts`, no PiP/orientation keys |
| `macOS/NanahoTimerMacApp.swift` | macOS `@main` scene (`WindowGroup` hosting the shared `ContentView`) |
| `macOS/MacOverlayController.swift` | macOS floating-overlay `NSPanel` + self-driven render model + the dark timer card |

**Per-target file membership** (set via `project.yml` `excludes`): the iOS
target excludes everything under `macOS/`; the macOS target excludes the iOS
`@main` (`AllBTimerApp.swift`), the PiP pipeline (`PiPTimerController.swift`,
`PiPTimerSheet.swift`), and the iPad-only `FullscreenTimerView.swift`. Shared
files that touch UIKit guard it behind `#if canImport(UIKit)` /
`#if os(iOS)` (`FontLoader.uiKitTimerFont`, `ContentView`'s `.fullScreenCover`
/ PiP sheet / `.keyboardType`, the action buttons).

## Build on a Mac

```bash
cd mobile/apple
xcodegen generate
open NanahoTimer.xcodeproj
```

Then select the `NanahoTimer` target, a real iPhone or iPad, and Run.

PiP requires a real device — the simulator does not run PiP reliably.

To run the macOS app, select the `NanahoTimerMac` target and `My Mac`.

## macOS app

The macOS build (`NanahoTimerMac`) mirrors the iOS app's setup screen and sync
model exactly, with one product difference: instead of Picture-in-Picture it
shows a **clean always-on-top floating overlay window**, the desktop analogue
of the Windows overlay. There is no order tracker (the Apple apps never had
one) and no second-screen fullscreen mode (the overlay covers that need on a
desktop, mirroring Windows).

- **Latest framework, backward compatible.** Built against the macOS 26 SDK
  (Liquid Glass). The shared `AdaptiveGlass` / `GlassStyles` helpers gate glass
  behind `#available(iOS 26, macOS 26, *)`, so macOS 26 gets real Liquid
  Glass and macOS 13–15 fall back to `.ultraThinMaterial`. One binary runs the
  full deployment range (macOS 13.0+).
- **Overlay window** (`MacOverlayController`): a borderless, non-activating
  `NSPanel` at `.floating` level with
  `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]`
  so it floats over full-screen games across every Space without stealing key
  focus. `isMovableByWindowBackground` lets the user drag it anywhere. The
  panel hugs the timer text and re-fits (anchored top-centre, like the Android
  `TOP | CENTER_HORIZONTAL` overlay) when the digit count changes (when
  the minute field grows past 99, `240:00:00`, or the show-ms toggle drops
  `:CC`) and when the overlay scale changes (below).
- **Overlay size** (`TimerAppModel.overlayScalePercent`, 50–300 %, default
  100 %, step 5): the desktop analogue of the Windows overlay-menu resize
  slider and the Android `OverlayScaleBus`, kept on the same 50–300 % span.
  The setup screen's macOS-only `OverlaySizeSection` slider both persists the
  preference (`setOverlayScale`) and pushes the live value to
  `MacOverlayController.updateScale`, so a running overlay rescales as the
  thumb moves. `MacOverlayModel.scale` drives every size in the card (font,
  kerning, padding, corner radius) together, so the box keeps hugging the
  digits at any scale; publishing the new scale re-lays the hosting view and
  the panel re-fits (top-centre anchored). Persisted in all four Apple
  `*.lproj` as `overlay_size_*`; inert on iOS, where the PiP card uses
  explicit Width/Height instead.
- **Live setup refresh** (`MacOverlayController.refresh`): the desktop
  analogue of the Windows live overlay and the iOS PiP `ConfigureOnInputChange`
  reconfigure. `ContentView`'s macOS-only `MacOverlayLiveRefresh` view modifier
  watches a composite key over every overlay-rendered setup input (battle time,
  show-ms, frame rate, advanced-mode offsets) and calls `refresh` on each
  change, so editing the setup screen updates the floating overlay in real time
  (an invalid battle-time mid-state is skipped so the overlay keeps its last
  good timeline). `refresh` is a **no-op while the overlay is hidden** (the next
  `show` adopts the current settings anyway), so it never pops a dismissed
  overlay back up. Scale rides its own `updateScale` path and calibration is
  folded into the shared clock, so neither routes through `refresh`.
- **Advanced-mode offsets** sit in the card's **bottom corners** (offset 1
  bottom-left, offset 2 bottom-right) over the timer's width, matching the
  Android `OverlayHudView` two-corner layout and the Windows two-row pack
  rather than a centred cluster. A lone offset stays pinned bottom-left.
- **Self-driven render** (`MacOverlayModel`): polls the shared
  `SharedRemoteClock.nowUtcMs` at the selected `PiPFrameRate` cap and only
  republishes when the formatted text changes, so a lower frame rate genuinely
  throttles redraws (the cross-platform "limit fps" contract). Manual
  calibration is folded into `nowUtcMs` centrally, so the overlay needs no
  calibration plumbing of its own. A `NSSystemTimeZoneDidChange` observer
  rebuilds the timeline on travel / OS-tz edits; same-zone DST is handled by
  the DST-aware `TimeZone`/`Calendar` inside `SessionTimeline`.
- **macOS-specific copy**: the PiP/fullscreen-flavoured `subtitle`,
  `footer_hint`, and `pip_frame_rate` strings are swapped for `mac_subtitle`,
  `mac_footer_hint`, and `overlay_frame_rate`; the action buttons read
  `start_overlay` / `stop_overlay`. All added to the four Apple
  `*.lproj/Localizable.strings` only (like the existing Apple-only
  `start_pip`), not the shared `core/i18n.py`.
- **Native pop-up chrome stripped from the setup menus.** `ContentView` is
  shared with iOS, where a SwiftUI `Menu` already renders as just its label.
  On macOS a `Menu` defaults to the bordered `NSPopUpButton` look (its own
  rounded border plus a tinted disclosure box), which double-draws over the
  app's custom `FieldValueLabel` glass field chrome (the fill, stroke, and
  `chevron.up.chevron.down` it already paints) and stretches the header
  globe/theme icon menus into wide pills instead of hugging the 34 pt glass
  circle. The `plainMenuChrome()` `View` helper (in `ContentView.swift`)
  applies `.menuStyle(.borderlessButton)` + `.menuIndicator(.hidden)` on
  macOS only, leaving just the custom label. The field selectors
  (battle-time hour/minute/meridiem, overlay frame rate, sync region) get
  `maxWidth: .infinity` so the borderless menu still fills the column as an
  even row; the two header icon menus pass `fixedSize: true` to hug their
  glass circle. The iOS path returns `self` (byte-identical no-op),
  preserving the invariant: only the native chrome is stripped, all
  selection behaviour is intact.

## GitHub Actions Build

The repo includes a single GitHub Actions workflow template,
`.github/workflows/apple-build.yml`, that builds **both** the iOS and macOS
apps. It is **manual-only** (`workflow_dispatch`) - it does not trigger
automatically on push. Fork the repo, enable Actions in your fork's
**Settings -> Actions -> General** page, then run it via the **Actions**
tab -> **Build iOS & macOS** -> **Run workflow**.

Both jobs run on the **`macos-26`** runner, the only image that ships
Xcode 26 (required to compile the `#available(iOS 26, *)` /
`#available(macOS 26, *)` Liquid Glass APIs). `macos-latest` maps to
macOS 15 / Xcode 16 (iOS 18 SDK), which cannot compile the Liquid Glass
APIs, so the runner is named explicitly.

**iOS job** - regenerates the Xcode project with XcodeGen, archives the
`NanahoTimer` scheme for `iphoneos` (unsigned:
`CODE_SIGNING_ALLOWED=NO`), and packages a sideloadable
`NanahoTimer-ios-sideload-ipa` artifact.

**macOS job** - builds the `NanahoTimerMac` scheme `Release` for
`generic/platform=macOS` (unsigned), zips the resulting
`NanahoTimer.app`, and uploads it as the `NanahoTimer-macos-app`
artifact.

How to use the iOS sideload IPA:

1. Run the workflow manually (Actions -> **Build iOS & macOS** -> **Run
   workflow**).
2. Open the finished workflow run.
3. Download the `NanahoTimer-ios-sideload-ipa` artifact.
4. Extract the downloaded zip.
5. Use the `.ipa` with AltStore or Sideloadly (see `setup.md`).

How to use the macOS app:

1. Download the `NanahoTimer-macos-app` artifact and extract the zip.
2. Move `NanahoTimer.app` to **Applications**.
3. The `.app` is unsigned, so on first launch clear Gatekeeper
   quarantine: right-click -> **Open** -> **Open** again (or
   `xattr -dr com.apple.quarantine NanahoTimer.app` in Terminal).
4. Start the timer and click **Start Overlay** for the floating
   always-on-top window.

Notes:

- this does **not** require your own Mac if GitHub Actions is enabled
  for the repository, because the build runs on GitHub's macOS runner
- the generated `.ipa` is packaged in CI without Apple signing; AltStore
  and Sideloadly sign it during install with your Apple ID
- if you use a free Apple ID with AltStore or Sideloadly, Apple may
  enforce the normal sideloading limits such as periodic re-signing
- if you later want GitHub Actions to export a pre-signed development,
  ad-hoc, TestFlight, or App Store build, add Apple signing secrets and
  provisioning profiles in a follow-up workflow
- PiP / real-device validation still require a local Mac + a real device;
  this CI build only verifies the projects compile and packages
  sideloadable artifacts

## Localization

Strings live in four `*.lproj/Localizable.strings` files. The top-right
globe `Menu` calls `LocalizationManager.shared.setLocale(...)`, which
rewrites the stored tag in `UserDefaults` and resolves keys against the
matching bundle at render time — the UI updates live without an app
restart.

`Menu`-based pickers do not have the AutoComplete filter bug seen in the
old Android `AutoCompleteTextView`: the option list is always the full
four locales.

## Theme / dark mode

`ThemeManager.shared` keeps the chosen mode (`light` / `dark` / `system`)
in `UserDefaults` under `NanahoTimer.theme`. The top-right sun / moon /
half-circle button rewrites it. Background gradients, card colours, and
pill colours all branch on the resolved `isDark` so both modes look
intentional. Default is `system`.

How the override is applied differs per OS:

- **iOS**: SwiftUI applies the resolved `preferredColorScheme` to the
  entire view tree (`system` passes `nil` to defer to the OS).
  `applyUIKitAppearance()` additionally sets `overrideUserInterfaceStyle`
  on every connected window and recursively `setNeedsDisplay`s its view
  tree, one runloop turn deferred, so UIKit-drawn chrome repaints in the
  same pass. `preferredColorScheme` is kept on iOS - it covers future
  presentations declaratively.
- **Glass surfaces need identity rebuilds (both OSes)**: Liquid Glass
  resolves its light/dark rendering when the effect is CREATED and does
  not re-tint an existing effect on a theme flip - environment changes,
  trait swaps, and view-level dirty marking all leave it stale. Every
  glass/material surface therefore routes through `GlassCardModifier` or
  `AdaptiveGlassShapeModifier`, which append
  `.id(themeRebuildKey(isDark:colorScheme:))` - keyed on BOTH the in-app
  override (flips immediately) and the resolved environment scheme
  (settles authoritatively) so a rebuild can never capture a stale trait
  state. `AdaptiveGlassGroup` requires `isDark` and applies the same key
  to the container: a `GlassEffectContainer` owns the merged rendering of
  its children, so rebuilding the children alone leaves grouped glass
  updating lazily. No glass subtree holds local `@State`, so the identity
  reset is free; keep it that way when adding state or new glass
  surfaces.
- **macOS**: `ThemeManager` sets `NSApplication.shared.appearance`
  (`.aqua` / `.darkAqua` / `nil`) in `init` and on every `setMode`, and
  `preferredColorScheme` returns `nil` unconditionally. On macOS,
  `preferredColorScheme` only *requests* a window appearance and the
  window's `effectiveAppearance` re-resolves lazily: AppKit-backed
  backdrops (material / Liquid Glass cards) could keep a stale
  appearance after a dark-to-light switch until that view happened to
  redraw, and switching back to `system` did not take effect until the
  window lost and regained key status. The app-level `NSAppearance`
  override re-resolves every window (setup + floating overlay `NSPanel`)
  in one pass - the macOS analogue of Android's
  `AppCompatDelegate.setDefaultNightMode`. The apply is deferred one
  runloop turn (`Task { @MainActor in ... }` - `setMode` runs inside a
  SwiftUI update and a mid-update swap can leave part of the hierarchy on
  the old appearance) and then explicitly marks every window's view tree
  `needsDisplay`: appearance-sensitive backdrops resolve their colors at
  draw time, so a fully static view can keep a stale rendering until
  something forces a display pass. Keep `preferredColorScheme` `nil` on
  macOS; the two mechanisms racing is what caused the stale surfaces.

The declared locales in `Info.plist`:

```
CFBundleLocalizations = { en, zh-Hant, zh-Hans, ja }
CFBundleDevelopmentRegion = en
CFBundleDisplayName = Nanaho Timer
```

## Liquid Glass (iOS 26 / macOS 26)

Real Liquid Glass on iOS 26 / macOS 26, frosted material on iOS 16–25 /
macOS 13–15, from one code path:

- **One `#available` home.** `AdaptiveGlass.swift` is the only file with
  the `if #available(iOS 26, macOS 26, *)` branch. `adaptiveGlass(in:interactive:)`
  and `adaptiveGlassCapsule(interactive:)` apply `.glassEffect(...)` on
  26 and `.background(.ultraThinMaterial, in:)` below; `GlassStyles.swift`
  `GlassCardModifier` (the `glassCard` used by the picker card + info
  tiles + synced-clock tile) does the same for cards. Every other view
  calls these helpers, never `.glassEffect` directly.
- **Glass is the navigation/control layer only** (Apple HIG): the header
  theme/language circles, the re-sync pill, the Open-Fullscreen secondary
  button, and the card surfaces are glass; **timer digits, body text, and
  field fills are not**. Controls *inside* the glass picker card keep a
  plain material fill — never glass-on-glass (it can't sample itself).
  The single tinted emphasis per screen stays the gradient **Start PiP**
  primary button.
- **Adjacent glass is grouped.** The two header circles sit in an
  `AdaptiveGlassGroup` (a `GlassEffectContainer` on 26) so they share one
  sampling region. `AdaptiveGlassGroup` needs an explicit
  `@ViewBuilder` init — a synthesized memberwise init will not treat the
  trailing closure as a builder.
- **`AuroraBackground` is the refraction source.** Glass needs a varied
  backdrop to read; the layered gradient + aurora blobs already provide
  it on every glass surface.
- **System controls auto-adopt glass** (Menus, sheets, `fullScreenCover`)
  just by building against the iOS 26 SDK — no per-control code. Do **not**
  add `UIDesignRequiresCompatibility` to `Info.plist` (it opts the app
  back out of the redesign and is removed in Xcode 27).
- **Reduce Transparency / Increase Contrast** are handled automatically by
  the native `.glassEffect` API — no manual environment branching.
- **PiPTimerController is untouched.** Glass is a SwiftUI/UIKit compositor
  effect and cannot composite into the `CVPixelBuffer` Core Text path; the
  PiP card stays the existing opaque black render. The in-sheet preview's
  opaque cover invariant (below) is unchanged.

## PiP / Fullscreen internals

Gotchas learned the hard way — if you touch these files, keep the
invariants below or the live timer surfaces silently break.

- **No side effects in view-body computed properties.**
  `TimerAppModel.composedBattleTime` is a pure function. The button
  handlers call `commit()` and stash the returned `String` in the
  `@State var presentedBattleTime` inside `ContentView`. The `.sheet`
  and `.fullScreenCover` bodies only read that state; they never call
  `composedBattleTime` during body evaluation. Regressing this causes
  "Publishing changes from within view updates" runaway re-renders and
  a watchdog crash after ~1–2 s.
- **Twelve-hour parsing must not round-trip through `DateFormatter` +
  UTC `Calendar`.** That combination parses the string in the device's
  local timezone but reads hour/minute in UTC, so outside UTC the
  returned hour is offset by the UTC delta (e.g. `"04:45 PM"` on HKT
  became `hour=8`, and a 1-minute countdown rendered as 237 minutes).
  `SessionTimeline.parseTwelveHour` parses the string directly.
- **PiP frames must be IOSurface-backed.**
  `PiPTimerController.makeSampleBuffer` sets
  `kCVPixelBufferIOSurfacePropertiesKey: [:]` on every `CVPixelBuffer`.
  Without it the in-app `AVSampleBufferDisplayLayer` still draws (memory
  direct read), but the system PiP window is rendered by a separate
  process that can only sample IOSurface-backed frames, and the floating
  card shows up empty.
- **The sample-buffer layer must be in a visible view hierarchy.**
  `PiPTimerSheet` hosts `PiPTimerController.sampleBufferDisplayLayer`
  via the `SampleBufferLayerView` `UIViewRepresentable`. PiP refuses to
  start against an orphan layer.
- **PiP frame rate is user-selectable.**
  `PiPFrameRate` defines the manual-test presets (10 / 15 / 30 / 60 /
  120 fps). `TimerAppModel` persists the user's choice, `PiPTimerSheet`
  passes it into `PiPTimerController.configure`, and the controller
  derives both its dispatch-timer cadence and its sample-buffer timing
  from that preset. If there is no saved value yet, the default preset
  is 10 fps.
- **Show-ms toggle keeps the PiP buffer fixed.**
  `TimerAppModel.showMs` (default on, persisted immediately via
  `setShowMs`) flows into `PiPTimerSheet` (used in `timerText` +
  `cardTextProvider`, added to `ConfigureOnInputChange` so a toggle
  re-issues `configure`) and `FullscreenTimerView`. Off →
  `SessionTimeline.formatRemaining(..., showCentiseconds: false)` returns
  `MM:SS`. The PiP buffer stays **420×180** — `drawCard` recentres the
  shorter line automatically rather than shrinking width, because PiP's
  min-area limit would raise the height instead.
- **System controls hidden via `controlsStyle` KVC.**
  `PiPTimerController.configure` calls
  `controller.setValue(1, forKey: "controlsStyle")` (guarded by
  `responds(to:)`) to hide the system progress bar + play/pause + skip
  buttons on the floating PiP card. This is a private KVC trick shipped
  by CaiWanFeng/PiP, Agora, and khanhduytran0/FrontBoardAppLauncher.
  Use `controlsStyle=1` (NOT `2`): `controlsStyle=2` (iOS 16+) hides
  ALL controls including the close (X) button — tapping the PiP card
  with no close button brings the user back to the app, which is
  undesirable during gameplay. `controlsStyle=1` keeps the close button
  reachable and also makes the floating window slightly smaller (less
  system chrome to render).
- **PiP floating window size is NOT controllable via public API.**
  The sample-buffer ContentSource route exposes no size/frame/aspectRatio
  property. The system enforces a device-dependent minimum (~120–160pt
  short edge). Three alternative paths are known to not work:
  - Video-call route (`AVPictureInPictureVideoCallViewController
    .preferredContentSize`): size control works but the route is too
    fragile (PiP stops when sheet dismisses, tap brings user back).
  - Private API KVC (`PGPictureInPictureProxy._preferredContentSize`):
    crashes on iOS 26 (ivar name likely changed, Swift can't catch
    the ObjC exception).
  - Fake PiP (custom `UIWindow`): full size control but background
    persistence is fragile and `CADisplayLink` does not fire in
    background.
  Do NOT re-attempt these paths.
- **Cache `SessionTimeline` per presented timer surface.**
  `PiPTimerSheet` and `FullscreenTimerView` construct `SessionTimeline`
  once in `init` and reuse it when formatting each tick. Rebuilding the
  timeline inside the PiP text-provider closure adds avoidable
  `normalizeBattleTime` / timezone work on the main thread and can
  distort higher-FPS PiP stress tests.
- **Fullscreen timer scales by device idiom, not size class.**
  `FullscreenTimerView` branches font (180 pt iPad / 120 pt phone),
  kerning (4 / 2), and horizontal padding (24 / 12) on
  `UIDevice.current.userInterfaceIdiom == .phone`. The 8-character
  `MM:SS:CC` readout at 180 pt + kerning(4) is ~820 pt wide with
  Inter Bold's monospaced digits, which overflows iPhone Pro Max
  landscape (~852 pt available width minus safe areas) and clips
  the centiseconds to an ellipsis. `minimumScaleFactor(0.5)` is
  kept as the safety net for portrait-orientation phones but does
  not reliably account for `.kerning` so the baseline size itself
  must fit. `horizontalSizeClass` is unsuitable here: iPhone Pro /
  Pro Max in landscape reports `.regular` — exactly the device
  that motivates this sizing. The bottom-corner offset readouts
  scale alongside (36 → 26 pt) so the corners do not crowd the
  centred main timer at the phone's smaller line height.
- **No CGContext flip on the CVPixelBuffer-backed context.**
  `context.draw(cgImage:in:)` already lands the `CGImage` right-side up
  in a `CVPixelBuffer`-backed context. A `translateBy` + `scaleBy(y:-1)`
  transform — correct only when using `UIImage.draw(in:)` via
  `UIGraphicsPushContext` — double-flips a direct `context.draw` call
  and renders the PiP card upside-down.
- **PiP rendering is self-driven, not SwiftUI-driven.**
  `PiPTimerController` owns a `DispatchSourceTimer` on the main queue
  that fires at the selected preset cadence and calls
  `renderFrame(text:)` using the closure passed into `configure`. The
  hosting sheet deliberately does NOT wire `.onChange(of: remote.nowUtcMs)`
  to the controller. SwiftUI stops re-evaluating `.onChange` when the app
  is backgrounded or the sheet is no longer on screen (which is exactly
  what happens once PiP pops the card out), so SwiftUI-driven rendering
  freezes the floating card the moment the user switches apps. The
  `picture-in-picture` background mode keeps the main queue alive, so the
  dispatch timer continues to fire while PiP is floating. Because the
  shared clock publishes at 100 Hz, the 60 / 120 fps presets may ask for
  timer text more often than `nowUtcMs` changes; those presets are for
  render stress-testing, so the provider closure must stay cheap.
- **`PiPCard` text must fit the render size.**
  The render size is 420 × 180 and the text is a fixed 8-character
  `MM:SS:CC` readout. `PiPCard` uses `font(size: 80)` plus
  `lineLimit(1)` and `minimumScaleFactor(0.5)`; without those modifiers
  a wider font face collapses the centiseconds into a trailing `...`
  ellipsis instead of rendering the digits.
