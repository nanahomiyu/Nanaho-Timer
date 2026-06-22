# Apple (iOS / iPadOS)

The Apple app is aligned with the simplified Windows + Android UX and
has full localization (English / 繁體中文 / 简体中文 / 日本語). It still
cannot be compiled locally from a Windows box — use a Mac with Xcode for
local development, or GitHub Actions for CI builds and sideload packaging.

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
| `ContentView.swift` | setup screen: title, top-right theme + language menus, sync chip, timezone tile, synced time tile, battle-time + PiP frame-rate pickers, Start PiP / Open Fullscreen |
| `TimerAppModel.swift` | setup view model |
| `Localization.swift` | `LocalizationManager` + `AppLocale` for live language switching |
| `ThemeManager.swift` | light / dark / system override persisted in `UserDefaults` |
| `SharedRemoteClock.swift` | ObservableObject singleton with the sync loop |
| `DisciplinedClock.swift` | Swift actor mirroring Python/Kotlin thresholds |
| `NTPClient.swift` | Parallel probes via `withTaskGroup`; regional pool keyed off `TimeZone.current` (`cn`/`hk`/`jp`/`tw`/`au`), widening to the 8-server `auto` pool when fewer than 3 servers agreed |
| `SessionTimeline.swift` | phase math + centisecond-snapped `formatRemaining` |
| `PiPFrameRate.swift` | predefined PiP frame-rate presets (10 / 15 / 30 / 60 / 120 fps), defaulting to 10 fps on first launch |
| `FullscreenTimerView.swift` | landscape fullscreen, timer text only |
| `PiPTimerSheet.swift` + `PiPTimerController.swift` | PiP timer card |
| `SyncRegion.swift` | manual NTP pool override (detect/cn/hk/jp/tw/au/global), persisted at `allbtimer.apple.sync-region.v1` |
| `FontLoader.swift` | registers bundled Inter Bold, else system fallback |
| `GlassStyles.swift` | `GlassPalette`, `AuroraBackground`, `GlassCardModifier` (real Liquid Glass on iOS 26, material fallback below), `PressableButtonStyle` |
| `AdaptiveGlass.swift` | `adaptiveGlass`/`adaptiveGlassCapsule` View helpers + `AdaptiveGlassGroup` — the single home of the `#available(iOS 26, *)` glass-vs-material branch |
| `{en,zh-Hant,zh-Hans,ja}.lproj/Localizable.strings` | translations |
| `Assets.xcassets/AppIcon.appiconset/*` | generated from `icon.png` |
| `Fonts/Inter-Bold.ttf` | bundled font |
| `Info.plist` | `CFBundleDisplayName=Nanaho Timer`, `CFBundleLocalizations`, `UIAppFonts` |

## Build on a Mac

Fonts and icons ship pre-baked in the platform asset dirs
(`mobile/apple/AllBTimer/Fonts/`, `Assets.xcassets/AppIcon.appiconset/`),
so no font/icon generation step is needed.

```bash
cd mobile/apple
xcodegen generate
open NanahoTimer.xcodeproj
```

Then select the `NanahoTimer` target, a real iPhone or iPad, and Run.

PiP requires a real device — the simulator does not run PiP reliably.

## GitHub Actions Build

The repo includes a GitHub Actions workflow at
`.github/workflows/ios-build.yml`. It is **manual-only**
(`on: workflow_dispatch`); pushing to `main` or opening a pull request
does NOT trigger it. Fork the repo, enable Actions in your fork's
Settings → Actions → General page, then run it via the Actions tab →
**iOS Build** → **Run workflow**.

It runs on the **`macos-26`** runner (the only image that ships Xcode 26,
which is required to compile the `#available(iOS 26, *)` Liquid Glass
APIs). The brew-installed Xcode on the runner image is used directly; no
extra Xcode-selection step is needed. Actions are pinned to
`actions/checkout@v4` and `actions/upload-artifact@v4`.

What it does:

- generates the Xcode project via `xcodegen generate`
  (working-directory: `mobile/apple`)
- `xcodebuild archive -sdk iphoneos` with `CODE_SIGNING_ALLOWED=NO`,
  producing `build/NanahoTimer.xcarchive`
- packages `build/Payload/NanahoTimer.app` into
  `NanahoTimer-ios-sideload.ipa`
- uploads one artifact named `NanahoTimer-ios-sideload-ipa`

How to use it:

1. Fork the repo, enable Actions on the fork.
2. Go to the **Actions** tab → **iOS Build** → **Run workflow**.
3. Open the finished workflow run.
4. Download the `NanahoTimer-ios-sideload-ipa` artifact.
5. Extract the zip — it contains `NanahoTimer-ios-sideload.ipa`.
6. Sign and install with AltStore, Sideloadly, or your Apple Developer
   signing path. See `setup.md` for end-user install notes.

Available artifacts:

- `NanahoTimer-ios-sideload-ipa` — the unsigned `.ipa` for AltStore /
  Sideloadly sideload. This is the ONLY artifact the workflow produces.

Notes:

- This workflow does NOT build a simulator `.app` — it targets real
  devices (`iphoneos`). Simulator builds need a local Mac with Xcode.
- This workflow does NOT upload an `.xcarchive` or `xcodebuild` logs
  artifact. If you need them, run `xcodebuild` locally on a Mac.
- The generated `.ipa` is packaged without Apple signing; AltStore and
  Sideloadly sign it during install with your Apple ID.
- if you use a free Apple ID with AltStore or Sideloadly, Apple may enforce
  the normal sideloading limits such as periodic re-signing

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
half-circle button rewrites it; SwiftUI applies the resolved
`preferredColorScheme` to the entire view tree. Background gradients,
card colours, and pill colours all branch on the resolved `isDark` so
both modes look intentional. Default is `system`.

The declared locales in `Info.plist`:

```
CFBundleLocalizations = { en, zh-Hant, zh-Hans, ja }
CFBundleDevelopmentRegion = en
CFBundleDisplayName = Nanaho Timer
```

## Liquid Glass (iOS 26)

Real Liquid Glass on iOS 26, frosted material on iOS 16–25, from one
code path:

- **One `#available` home.** `AdaptiveGlass.swift` is the only file with
  the `if #available(iOS 26, *)` branch. `adaptiveGlass(in:interactive:)`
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
  Exhaustive research confirmed that the sample-buffer
  ContentSource route exposes no size/frame/aspectRatio property.
  The system enforces a device-dependent minimum (~120–160pt short
  edge). Three alternative paths were tried and rejected:
  - Video-call route (`AVPictureInPictureVideoCallViewController
    .preferredContentSize`): size control works but the route is too
    fragile (PiP stops when sheet dismisses, tap brings user back).
  - Private API KVC (`PGPictureInPictureProxy._preferredContentSize`):
    crashes on iOS 26 (ivar name likely changed, Swift can't catch
    the ObjC exception).
  - Fake PiP (custom `UIWindow`): full size control but background
    persistence is fragile and `CADisplayLink` doesn't fire in
    background.
  Do NOT re-attempt these paths without reading the experiment doc.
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
  that motivates this fix. The bottom-corner offset readouts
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
