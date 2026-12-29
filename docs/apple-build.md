# Apple (iOS / iPadOS / macOS)

The Apple app is aligned with the simplified Windows + Android UX and
has full localization (English / 繁體中文 / 简体中文 / 日本語). Build it on
a Mac with Xcode 26 or newer (see *Build on a Mac*), or without a Mac
through the manual GitHub Actions workflow template, which builds both
apps on the `macos-26` runner (see *GitHub Actions Build* below).

The `mobile/apple` project ships **two targets** from one shared source
tree (`project.yml`):

| Target | Platform | Bundle id | Live surface |
|--------|----------|-----------|--------------|
| `NanahoTimer` | iOS 16.0+ | `com.nanahotimer.app` | Picture-in-Picture + fullscreen |
| `NanahoTimerMac` | macOS 13.0+ | `com.nanahotimer.mac` | always-on-top floating overlay window |

The macOS target reuses the entire setup screen (`ContentView`) and the whole
sync / timer model verbatim; it only swaps the live surface. See the
**macOS app** section below.

**It is built against the 26+ SDKs (Liquid Glass) with 16.0 / 13.0
deployment targets**, so one binary per platform runs from iOS 16 /
macOS 13 up: OS 26+ gets real Liquid Glass, older releases fall back to
frosted material. Any Xcode 26 or newer builds it; an older Xcode / SDK
fails to compile the `#available(iOS 26, macOS 26, *)` glass calls, which
is why the workflow template names the `macos-26` runner (see *GitHub
Actions Build* below).

## Layout

Source lives in [`mobile/apple/AllBTimer`](../mobile/apple/AllBTimer):

| File | Purpose |
|------|---------|
| `AllBTimerApp.swift` | `@main` scene |
| `ContentView.swift` | setup screen (see *Setup screen* below): header (title, mascot slot, theme switch and language picker), sync chip, time-zone + synced-clock tiles, battle start, display, advanced, sync region, status + actions, practice entry, manual calibration (default 0), footer |
| `SetupTokens.swift` | `SetupPalette`, sizes, radii and motion of `packages/shared/src/design/tokens.json` |
| `KeyNavigation.swift` | whether the last input was a navigation key: our focus ring shows only then |
| `SetupControls.swift` | the shared HIG controls: native sheets, system colour well + hex + live contrast, segmented 5-rate FPS, one-tap Sync Region list, right-aligned calibration stepper, trailing switches, `AdaptiveRow`, link buttons |
| `SetupDock.swift` / `SetupEditors.swift` / `EditingFocus.swift` | Liquid Glass floating action dock (with PiP refusal reasons and unsupported-start dimming), native editor sheets with filled Done, and focus management |
| `BattleTimeField.swift` / `DigitField.swift` | typed battle time, UIKit and AppKit field adapters shared with the exact rhythm window |
| `SetupSections.swift` | the display / look / offsets / PiP-size sections, `OffsetsEditor` (one to six rows), and the mascot and wizard slots |
| `Wizard/WizardModel.swift` / `Wizard/WizardScreen.swift` | the first-run setup wizard (see *Setup wizard* below): steps, flows, persistence rule, guide layout and phrase cuts; the guide chrome, her typed line and her figure beside the page |
| `SetupRhythm.swift` | the Rhythm aids card (`RhythmCard`: aid rows with their settings, target window, moving-aid frame rate, reduced-motion note, reset) |
| `SetupPreview.swift` | the live preview stage (the real PiP card face, fullscreen face or macOS overlay card on a demo countdown) |
| `UIFaces.swift` | the rounded UI faces (`assets/fonts/ttf/NanahoUI-*.ttf`) per locale stack, with a Core Text cascade so every glyph lands in a Nanaho face (`.uiText` for words and `.uiNumber` for Inter Bold digits with locale UI face units); registered lazily |
| `TimerAppModel.swift` | setup view model (exposes draft look, rhythm, and PiP size for live previewing) |
| `Localization.swift` | `LocalizationManager` + `AppLocale` for live language switching |
| `ThemeManager.swift` | light / dark / system override persisted in `UserDefaults` |
| `AppDefaults.swift` | the one preferences store (`UserDefaults.standard`) |
| `SharedRemoteClock.swift` | ObservableObject singleton: the one disciplined clock (render model copy, sync status, warm-cache persistence, resume / zone / region hooks) |
| `ClockUse.swift` | iOS background NTP refcount (`SharedRemoteClock.use`): keeps the sync driver running continuously while PiP, fullscreen, or Battle Practice holds a token, parking only after 10 s of confirmed idle background time with zero holders |
| `IdleTimerHold.swift` | iOS process-wide keep-screen-awake refcount (`UIApplication.shared.isIdleTimerDisabled`) held by fullscreen stand-clock mode and Battle Practice |
| `SyncEngine.swift` | Swift facade over the shared core's sync engine (C ABI `nanaho_sync_*`): every sync decision, the disciplined clock and the status are the core's (`docs/core-contracts.md` section 10) |
| `SyncDriver.swift` | the I/O half: one driver thread polls the engine; each Send is one UDP datagram on a Network framework flow to one resolved IP literal (`NWConnection`, ready before t1 is stamped, t4 stamped in the receive callback; addresses from `getaddrinfo`, last answering address first, other address family after a silent Send, 500 ms late-send rule) |
| `SessionTimeline.swift` | phase math + centisecond-snapped `formatRemaining` |
| `PiPFrameRate.swift` | predefined PiP frame-rate presets (10 / 15 / 30 / 60 / 120 fps), defaulting to 10 fps on first launch |
| `FullscreenTimerView.swift` | landscape fullscreen stand-clock (timer text only, holds `IdleTimerHold` to keep the screen awake) |
| `PiPTimerController.swift` | PiP timer card: the self-driven sample-buffer renderer (its size and offset controls are on the setup screen) |
| `PiPCardLayout.swift` | shared PiP card geometry (`PiPCardLayout.compute(...)`) consumed by both `drawCard` and the setup preview; `#if canImport(UIKit)` |
| `CueTrack.swift` / `CueDriver.swift` / `CueRenderer.swift` / `CueSurface.swift` | rhythm aids (see *Rhythm aids* below): the held core cue plan, the cue frame host, the Core Graphics drawing and the SwiftUI cue layers |
| `PiPOffsetLayout.swift` | `auto` / `bottom` / `sides` placement of the advanced-mode offset readouts (`autoSideAspect = 3.2`) |
| `OffsetCache.swift` | warm-start NTP offset cache (`UserDefaults`) |
| `SyncRegion.swift` | manual NTP pool override (detect/cn/hk/mo/jp/tw/my/au/us/global), persisted at `allbtimer.apple.sync-region.v1` |
| `FontLoader.swift` | registers bundled Inter Bold, else system fallback |
| `GlassStyles.swift` | `GlassPalette`, `themeRebuildKey` |
| `AdaptiveGlass.swift` | `adaptiveGlass`/`adaptiveGlassCapsule` View helpers + `AdaptiveGlassGroup`, the only place that picks Liquid Glass or `MaterialGlass`, its fallback before 26 |
| `{en,zh-Hant,zh-Hans,ja}.lproj/Localizable.strings` | translations |
| `Mascot/` | Nanaho on the setup screen: the Spine 3.6 player and figure actor (`MascotSpine*`, `MascotFigure`), staging (`MascotStaging`), the Metal renderer and view, the director and live painter, the stage (`MascotStage`: size rule, corner, bubble, header button), the platform half (`MascotPlatform`: bundle, voice, wake, pointer watch), `MascotSettings` and `MascotMeasure` |
| `Assets.xcassets/AppIcon.appiconset/*` | generated from `icon.png` |
| `Fonts/Inter-Bold.ttf` | bundled font (copied to the bundle root, registered at runtime by `FontLoader`) |
| `Info.plist` | iOS: `CFBundleDisplayName=Nanaho Timer`, `CFBundleLocalizations`, `CADisableMinimumFrameDurationOnPhone`, `UIBackgroundModes`, `UILaunchScreen`, `UIAppFonts` |
| `Info-Mac.plist` | macOS: same display name + localizations, `ATSApplicationFontsPath`, no PiP/orientation keys |
| `macOS/NanahoTimerMacApp.swift` | macOS `@main` scene (`WindowGroup` hosting the shared `ContentView`, single Setup window with `Cmd+0` and Help menu guide reopen) |
| `macOS/SetupWindowCoordinator.swift` | `NSApplicationDelegate` keeping the session alive when Setup closes while the overlay floats and reopening Setup from the Dock icon or `Cmd+0` |
| `macOS/MacOverlayController.swift` | macOS floating-overlay `NSPanel`, self-driven render model, right-click context menu, and async multi-display drag persistence |

**Fonts load at runtime.** XcodeGen flattens the `Fonts` group, so
`Inter-Bold.ttf` lands at the iOS bundle root / macOS `Contents/Resources`,
and the plist font keys (`UIAppFonts = Fonts/Inter-Bold.ttf`,
`ATSApplicationFontsPath = Fonts`) match nothing. Inter is registered by
`FontLoader.registerBundledFonts()` (`CTFontManagerRegisterFontsForURL`,
process scope). Pointing the plist keys at the real path would make that
call fail with `kCTFontManagerErrorAlreadyRegistered` (105), and
`FontLoader` would switch the timer face to the system fallback.

**Per-target file membership** (set via `project.yml` `excludes`): the iOS
target excludes everything under `macOS/`; the macOS target excludes the iOS
`@main` (`AllBTimerApp.swift`), the PiP pipeline (`PiPTimerController.swift`), and the iOS-only `FullscreenTimerView.swift`. Shared
files that touch UIKit guard it behind `#if canImport(UIKit)` /
`#if os(iOS)` (`FontLoader.uiKitTimerFont`, `ContentView`'s `.fullScreenCover`
/ `.keyboardType`, the action buttons).

## Setup screen

iOS / iPadOS and macOS share one setup screen (`ContentView` and the
`Setup*.swift` files) in the information architecture and visual language of
the desktop / browser redesign (`ui/src/app/SetupWindow.tsx`):

- **Order:** header (app name + version, mascot button slot, theme switch,
  language picker), subtitle + sync chip, time-zone and synced-clock tiles,
  battle start, display (surface choice, live preview, PiP
  size, frame rate, show ms, timer look), advanced (offsets, readout
  placement, offset tags), rhythm aids, sync region, status line + actions
  (Start Floating Timer / Open Fullscreen Timer / Re-sync on iOS, Start /
  Stop overlay on macOS), battle practice entry, manual calibration,
  the setup guide's reopen button, footer. One centred column, at most 640 pt wide.
- **Mac keyboard and pointer.** The main button shows Return for Start
  and Esc for Stop. Its tooltip also gives Command-period for Stop.
  On macOS 14 and later the button is an explicit Tab stop. Space or
  the displayed key activates it when focused.
  `MacSetupShortcuts` handles only events for the active setup window.
  Text entry keeps all three keys. A focused control keeps Return and
  Escape, with Command-period still available. Pressable setup buttons
  highlight on hover, with the link pointer on macOS 15 and later: not
  behind a sheet or popover, in an inactive window or while the page scrolls.
- **Type and colour:** every word uses the rounded UI faces (`UIFaces`, per
  locale stack, Regular + Bold only); timer digits use the timer faces.
  Colours come from `SetupPalette`, picked once per theme at the root, so a
  theme switch re-resolves the screen in one pass (crossfade, skipped under
  Reduce Motion). Scrolling setup cards use crisp translucent surfaces from
  `SetupCardBackground`. Floating controls and standalone actions use interactive
  glass on iOS / macOS 26 and later. Keeping glass off the scrolling cards
  preserves contrast and avoids resetting card state on theme changes.
- **Appearance.** The header and the guide's first page share a segmented
  switch for System (monitor), Light (sun) and Dark (moon). The header
  uses icons with accessible names and tooltips. The guide also prints the
  names. The language and Nanaho buttons share a 40 pt circle in a 44 pt
  target. The circle clips her square portrait at the outer edge, with the
  ring over the artwork.
- **Battle Start.** Both the setup screen and the guide use the same
  hour and minute fields with an AM / PM switch. Type a digit from 2 to 9
  in the hour to advance to minutes immediately. A leading 0 or 1 waits
  for another digit. Minutes wait after 0 through 5. Leaving the field or
  pressing Return settles a single digit. A lone hour 0 keeps the previous
  hour. Backspace discards the pending digit. Paste a whole time in either
  field, for example `21:30` or `09:30 PM`. The core validates the paste,
  and the model publishes and saves the three parts together.
  Up / Down step and wrap, Left / Right move between fields, and A / P
  choose AM / PM. On the Mac the wheel steps the focused segment.
  The iPhone number pad has a Done key above the keyboard. In every sheet
  and page a field that takes the focus comes over the keyboard with its
  buttons and its error message (`fieldBlock()`, `PreviewReserve`).
- **iPad window buttons.** The top row of the setup page, the guide and
  practice begins beside the buttons iPadOS 26 puts over a window's corner
  (`WindowControls.swift`, from `containerCornerInsets`). On practice's
  play surface HOME keeps the game's place; where the buttons lie on it, it
  stands right under them (`PracticeLayout`, `controls`), and so does the
  player's timer. Nothing else of the court moves. The system reports only
  the folded buttons; opened by a press they cover 126 x 54 pt of the corner
  and take every press there. HOME, the timer and practice's Back stay clear
  of that measured reach (`WindowControls.opened`) at all times, so nothing
  jumps as they open. Rows that begin with plain text clear the folded ones.
- **Pickers.** Frame rate, sync region and language open a popover grid
  (`choicePopover`, kept a popover on iPhone with
  `presentationCompactAdaptation`, a medium sheet before iOS 16.4).
  Let the system choose the arrow edge so the language picker has room
  to open below the header. macOS uses the same buttons and popovers.
- **Offsets:** one to six rows (core `MAX_OFFSETS`), each with its live
  two-digit readout, a seconds hint and a remove button; add / remove; readout
  placement (auto / below / sides) and offset tags (off by default). Every
  valid list applies at once to the PiP card, the fullscreen timer and the
  macOS overlay. On iOS the field opens the number pad, which has no minus
  key, so a +/- button beside the field flips the sign (`toggledOffsetSign`)
  and, on iPhone, the keyboard carries a Done item. iPad shows its full
  keyboard (minus and dismiss keys included) and gets no keyboard toolbar:
  its full-width bar covered the focused row and swallowed taps on the +/-
  button. A row too narrow for the widest value moves its readout below the
  field. While a row is invalid or holds only a sign (still being typed: no
  error shown until Start), the live surfaces keep the last valid list and
  nothing is stored; Start never writes the offsets, so it can never erase the
  stored list.
- **Persistence:** every setting persists on its own edit, the battle-time
  fields and the frame rate included (an invalid composed time stores
  nothing); Start stores the battle time too, so an untouched default (it
  follows the launch hour) survives a relaunch.
- **Timer look** per surface (PiP / fullscreen on iOS, overlay on macOS):
  eight faces, digit and background swatches (no preset duplicating the
  built-in colour) plus a custom colour, opacity with the 45 % outline note
  (PiP has no opacity: the card is always opaque), reset.
- **Rhythm aids** (`RhythmCard`, desktop `RhythmCard.tsx` / Android order):
  a disclosure whose summary names the aids on; one row per aid (glyph,
  name, one-line description, switch), the open aid's settings under it
  (colour, opacity, size, timing sliders, the accent style and ready lead,
  the highway's lane, judgement side and note shape, the approach circle),
  the note when the bounce dot and the beat pulse share the gutter, the
  target window (five presets or an exact :from / :to range with a live
  strip), the moving aids' frame rate (30 / 60 / display, default 60), the
  Reduce Motion note with its allow-motion switch, and Reset. Enabled aids
  run every second in every phase regardless of sync state (legacy mode and
  target list slots are compatibility fields cleared by the core). Edits
  persist at once (`rhythm.v1`) and reach a running PiP card or macOS
  overlay.
  The two exact window fields show a colon and up to two digits each.
  Typing replaces the selected value. Up / Down step and wrap from 00 to
  99. The core checks each edit. A valid pair applies on Return, a step,
  or leaving the field. An invalid pair keeps its error below the fields
  and the live timer keeps its last valid window. Escape restores the
  saved pair. Selecting a preset replaces the draft.
- **Floating timer size** (iOS PiP) lives on the setup screen: width,
  height, offset size, "Fit to digits" and the window size the system reports
  while floating. Start floats the card at once, with no sheet between, and a
  floating card follows every edit.
- **Layout at every size:** rows keep a 100 pt text column beside their
  control (`AdaptiveRow`) and stack at accessibility text sizes. AM / PM
  wraps below the time when necessary. The version can sit under the name,
  then the header controls can move above both. Wrapped labels keep their height, and
  the sync chip keeps one line while it fits and wraps otherwise (a chip that
  never wrapped widened the whole column past a 375 pt screen at AX5).
  At the accessibility sizes a slider's value goes under its label and a
  segmented choice stacks its options when a title cannot stay whole.
- **Slots:** the mascot's show / hide button goes in the header beside the
  theme switch (`MascotHeaderSlot`: none in a build without her or in a
  frozen snapshot screen), the setup guide's reopen button after manual
  calibration (`WizardSectionSlot`). Her
  corner is an overlay. The scrolling column adds bottom padding from
  `MascotScene` so the last controls scroll clear and the full window
  stays clickable. `BalancedSlip` measures the actual SwiftUI text to
  balance the lines in her bubble. Her manual Re-sync topic intro fires only
  on an explicit Re-sync tap; automatic foreground sync recovery from HOLDOVER
  publishes `isResyncing` without emitting a Re-sync intro.
- **Preview while editing.** The setup screen and the guide move the same
  preview to the top of the scrolling area as soon as its own top edge
  gets there, so nothing of it is cut off first. It stays there while display or look controls, enabled
  offsets or expanded rhythm aids are visible. The guide uses this on its
  display, look and rhythm pages. Its step and navigation bars stay clear.
  The strip is 92 pt high below 600 pt and 112 pt on wider screens, in the
  original column. An opaque band fills the 8 pt gap above and 18 pt below.
  If a keyboard leaves less than 44 pt for editing below the band, the
  controls take priority. The demo continues as the strip moves. Changing
  an aid restarts its demonstration immediately. The strip is drawn over
  the content and never changes the layout or the scroll view's insets,
  so pinning and releasing leave the content where it is, at rest or in
  the middle of a fling. A text field that takes focus under the strip (a
  tap that opens the keyboard, Tab or Shift+Tab onto it) scrolls out from
  under it afterwards, never below the keyboard (`PreviewReserve`, the
  web's `scroll-padding-top`). A SwiftUI-drawn control reached by keyboard
  focus gets only the system's own reveal, which can leave it under the
  strip.
- **Wide screens (side column).** From 960 pt of setup width (iPad in
  landscape, the 13-inch iPad upright, a Mac window dragged that wide;
  iPhones stay below it) the controls keep their 640 pt column on the left
  and the same preview stands at the top of a column beside them (up to
  440 pt, the pair centred). It sits outside the scroll view, so it never
  scrolls away and never pins; it takes no presses and holds no keyboard
  focus. `SetupColumns` is the one rule for the screen and for Nanaho,
  who stands below the preview with room for her longest line, her bubble
  inside that column; on a window too short for both she gives way. Crossing 960 moves the preview between the display card
  and the side (its demo restarts) and keeps the first section in view at
  the same height (`ScrollKeep`). The guide keeps one column: its pages
  stack the preview above their controls, with her figure at the side.
- **Preview size** (`PreviewSizePlan`, one rule on every host). The timer face is laid out once, at a fixed
  scale, and the size moves one transform: a close-up that reaches the edge
  of its room at 300 %, beside a small map of the screen with the timer at
  its true share. The stage's height never follows the slider. On the Mac
  `MacCardSize` knows the card's size before it is drawn, so no frame shows
  it unscaled. The close-up is set by the longest readout (`00:00:00`), the
  map by the one on screen. iPhone and iPad never show or compute a screen
  map in any PiP state, every PiP preview scales the real system PiP window's
  continuous corner radius (`PiPCardLayout.windowCornerRadius(shortSide:)`
  fitted to iPad PiP windows, scaled by
  `previewCornerRadius(for:window:)` against the reported window while PiP is
  up or the default opened window size otherwise), and the fullscreen page
  shows the same landscape phone on the page and pinned. Reset
  and a far tap ease over 180 ms; a drag or a step lands in its own frame and
  ends a running ease. Show-ms changes the card's width and the map's bar,
  never the digits or the stage.
- **Status bar (iOS):** on iOS 26+ unpinned content uses the native soft top
  scroll-edge effect; while pinned (and on iOS 16-25), `SetupScrollEdge`
  covers the top safe-area strip with a non-interactive overlay copy of
  `SetupBackground` clipped to `TopBand(height: topInset)` rather than a
  dynamic `.clipShape` on `ScrollView`, so scrolled cards never show under the
  status bar and `UIScrollView.adjustedContentInset` never drifts. iPhone
  landscape has no status bar.
- **Live text cost:** only the leaves that show live values observe the clock
  (`LiveSyncedClockTile`, `SetupPreviewStage`, `OffsetPreviewText`), at the
  setup rate (`LiveClock.setupRate`). Their size never depends on the value,
  so a tick does not measure the page again.

For profiling, a Debug launch can supply the rate with
`-allbtimer.apple.pip-frame-rate.v1 120`. The argument domain contains
text; the model parses the requested preset there without rewriting the
saved integer or changing the default. A Debug launch also accepts
`-measureStartMs` with a UTC start instant in milliseconds, so a slow
launch across a minute boundary keeps the correct battle time.

### Setup wizard

The upgrade screen keeps the saved 10, 15, 30, 60 or 120 fps selection.
Both Apple apps save rate changes immediately. The iOS full-screen timer
now follows the floating timer's rate too. The Smooth migration applies
only to other platforms.

The first-run wizard of the desktop and browser apps, in SwiftUI for iOS,
iPadOS and macOS.

- **Flows:** new users walk welcome, battle, sync, surface, look, offsets,
  rhythm, done; upgraders from 1.2.x walk what's new, look, rhythm, done.
  `TimerAppModel.init` decides once, before any new setting is written, from the keys
  1.2.x wrote and the 2.0.0 markers (`WizardModel.decide`), and stores
  `allbtimer.apple.wizard-seen.v1` / `-upgrade.v1`. It opens from the first
  frame once per `WizardModel.version`; closing it any way (Skip, Escape on
  the Mac, Done, Start) stores the version. The reopen button at the bottom
  of the setup screen always opens the full new walk and gets the
  accessibility focus back on close.
- **Pages** take the setup screen's place in `ContentView` while open and
  reuse its controls and setters, so every control writes through
  `TimerAppModel` at once. Start on the done page closes the wizard, then
  opens PiP or the fullscreen timer (iOS) or the floating overlay (macOS).
- **Her guide** (`WizardScreen`, `GuideFigureView`, `MascotDirector.step`):
  the step's line types at 25 ms a character and a press shows the rest.
  The step's staging record comes from `staging.json`
  `lines[lineKey]`; only the first page's line has a cue, played once per run at its start
  under her voice switch, and there is no voice or replay button. Her bubble fades in
  with the first picture as the line starts. Only the bubble waits, at most
  2.5 s, and a known failure ends the wait immediately. With Reduce Motion,
  VoiceOver or no figure the full line appears at once. She stands beside the
  page on iPad and the Mac and stacks above it on phones; without her assets,
  hidden, or under her minimum size the bubble shows alone. Her figure moves
  only while the scene is active / the window key; her guide stage is created
  on open and released on close.
- **Cost**: wizard open with her adds modest overhead; when she is hidden
  or the app is in the background, no animation frames are drawn. Closed,
  nothing of it is left.

## Build on a Mac

Requirements: Xcode 26 or newer, XcodeGen (`brew install xcodegen`) and
[rustup](https://rustup.rs). The Xcode project is generated from
`project.yml`; the font and the app icon set ship pre-baked. The timer rules
live in the shared Rust crate under [`core/`](../core), linked as a static
XCFramework that you build first (the toolchain version is pinned by
`core/rust-toolchain.toml`; the script adds the Apple targets itself):

```bash
core/scripts/build_xcframework.sh
cd mobile/apple
xcodegen generate
open NanahoTimer.xcodeproj
```

Pick the `NanahoTimer` scheme with a real iPhone or iPad, or
`NanahoTimerMac` with `My Mac`, and Run. PiP requires a real device - the
simulator does not run PiP reliably.

A device run needs a signing team: select it under the target's
**Signing & Capabilities** (a free Apple ID works; its installs expire
after 7 days, at most 3 sideloaded apps per device, and the bundle id must
be unique across all teams, so change `com.nanahotimer.app` if Xcode
reports it as unavailable). Enable Developer Mode on the device first.
`xcodegen generate` rewrites the project and resets that choice. To build
the same packages the workflow produces (unsigned IPA, ad-hoc signed macOS
app), run the `xcodebuild`
steps from `.github/workflows/apple-build.yml` inside `mobile/apple`.

Nanaho's assets: both app targets run a "Nanaho assets" script phase
(`project.yml`) that copies her built assets from `assets/mascot` into
`<resources>/Mascot` (`figure.json`, `figure.webp`, `manifest.json`,
`staging.json`, `NOTICE.md`, `voice/v*.m4a`, and the 96 px app icon as
`icon.webp` for the header button). The build setting `NANAHO_MASCOT`
(default `YES`) switches it: `xcodebuild ... NANAHO_MASCOT=NO` builds without
her (no header button, no corner); a checkout without `assets/mascot` builds
without her too.

## macOS app

The macOS build (`NanahoTimerMac`) mirrors the iOS app's setup screen and sync
model exactly, with one product difference: instead of Picture-in-Picture it
shows a **clean always-on-top floating overlay window**, the desktop analogue
of the Windows overlay. The order tracker window needs a bundled
tracker folder that a build from this source does not carry (see "Order
tracker window" below; iOS has none), and there is no
second-screen fullscreen mode (the overlay covers that need on a
desktop, mirroring Windows).

- **Latest framework, backward compatible.** Built against the macOS 26+ SDK
  (Liquid Glass). The shared `AdaptiveGlass` / `GlassStyles` helpers gate glass
  behind `#available(iOS 26, macOS 26, *)`, so macOS 26 gets real Liquid
  Glass and macOS 13–15 fall back to `.ultraThinMaterial`. One binary runs the
  full deployment range (macOS 13.0+).
- **Overlay window** (`MacOverlayController`): a borderless, non-activating
  `NSPanel` at `.floating` level with
  `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]`
  so it floats over full-screen games across every Space without stealing key
  focus. `isMovableByWindowBackground` lets the user drag it anywhere; the
  drag is its place (`MacOverlayPlace`: the top centre as shares of the
  screen's visible frame, `allbtimer.apple.mac-overlay-x/y.v1`), read at the
  next launch and shared with the practice card both ways (none saved: top
  centre, 48 pt under the menu bar). **Lock position** (`MacOverlayLock`,
  `allbtimer.apple.mac-overlay-locked.v1`, off by default as on Windows) sets
  the panel's `ignoresMouseEvents`: clicks, right clicks and scrolls go to what
  is under it. The panel's own menu can then only be opened again after an
  unlock in Setup or the Window menu; both also have Reset position, which
  works while locked. Unlocking puts a new panel in the old one's place: AppKit
  stops passing clicks through clear corners once the property was ever set. The
  panel hugs the timer text and re-fits (anchored top-centre, like the Android
  `TOP | CENTER_HORIZONTAL` overlay) when the digit count changes (when
  the minute field grows past 99, `240:00:00`, or the show-ms toggle drops
  `:CC`) and when the overlay scale changes (below).
- **Overlay size** (`TimerAppModel.overlayScalePercent`, 50–300 %, default
  100 %, step 5): the desktop analogue of the Windows overlay-menu resize
  slider and the Android `OverlayScaleBus`, kept on the same 50–300 % span.
  The setup screen's macOS-only `MacOverlaySizeRow` slider previews live
  through `MacOverlayController.updateScale` while dragging and commits to
  `setOverlayScale` on release, so a running overlay rescales smoothly as the
  thumb moves. `MacOverlayModel.scale` drives every size in the card (font,
  kerning, padding, corner radius) together, so the box keeps hugging the
  digits at any scale; publishing the new scale re-lays the hosting view and
  the panel re-fits (top-centre anchored). Persisted as
  `overlay-scale.v1`; its strings (`overlay_size_*`) live in the four Apple
  `*.lproj` only. Inert on iOS, where the PiP card uses explicit
  Width/Height instead.
- **Live setup refresh** (`SetupWindowCoordinator` + `MacOverlayController.refresh`):
  the desktop analogue of the Windows live overlay and the iOS PiP
  `PiPTimerController.follow` Combine subscription.
  `SetupWindowCoordinator` (`mobile/apple/AllBTimer/macOS/SetupWindowCoordinator.swift`)
  subscribes to `TimerAppModel` via Combine and diffs `MacOverlayInputs`
  (battle time, show-ms, frame rate, advanced-mode offsets, look, rhythm,
  and scale) - staying active even while the Setup window is closed - and
  calls `refresh` / `updateScale` on each change (an invalid battle-time
  mid-state is skipped so the overlay keeps its last good timeline).
  `refresh` is a **no-op while the overlay is hidden** (the next `show`
  adopts the current settings anyway), so it never pops a dismissed overlay
  back up. Calibration is folded into the shared clock centrally.
- **Advanced-mode offsets** sit in the card's **bottom corners** (offset 1
  bottom-left, offset 2 bottom-right) over the timer's width, matching the
  Android `OverlayHudView` two-corner layout and the Windows two-row pack
  rather than a centred cluster. A lone offset stays pinned bottom-left.
- **Self-driven render** (`MacOverlayModel`): a `FrameGridScheduler` wakes
  on the frame grid at the selected `PiPFrameRate` cap on its own queue
  (`SharedRemoteClock.frameTickSource`, the thread-safe clock snapshot) and
  hands the frame to the main thread, which only republishes when the
  formatted text changes, so a lower frame rate genuinely throttles redraws
  (the cross-platform "limit fps" contract). Manual calibration is folded
  into the frame tick centrally, so the overlay needs no calibration plumbing
  of its own. A `NSSystemTimeZoneDidChange` observer
  rebuilds the timeline on travel / OS-tz edits; same-zone DST is handled by
  the DST-aware `TimeZone`/`Calendar` inside `SessionTimeline`.
- **macOS-specific copy**: the PiP/fullscreen-flavoured `footer_hint` and
  `pip_frame_rate` strings are swapped for `mac_footer_hint` and
  `overlay_frame_rate`; the action buttons read `start_overlay` /
  `stop_overlay`. All live in the four Apple
  `*.lproj/Localizable.strings` only (not in `packages/shared/locales/*.json`).
- **Apple HIG chrome (v2.0.0):** the setup screen and editor sheets follow
  modern Apple HIG with Liquid Glass on floating chrome (`SetupDock`, header
  buttons, presented sheets), native trailing switches, a segmented 5-rate
  FPS control, a one-tap Sync Region list, a system colour well paired with
  swatches, hex entry, and live contrast, and a right-aligned calibration
  stepper. On macOS, `SetupWindowCoordinator` keeps the overlay running when
  the Setup window closes and reopens Setup on Dock clicks or `Cmd+0`; the
  overlay carries a right-click context menu and persists both its dragged
  position and display identity across restarts.

### Order tracker window

`OrdersTrackerController.swift` shows the Legion Match order tracker in a
WKWebView window when the app bundle carries an `OrdersTracker/` resource
folder (the setup screen hides the **Order Tracker** button otherwise; a
build from this source has none). The page is served from that folder by a
`WKURLSchemeHandler` that never leaves it, with a non-persistent data store,
navigation confined to the scheme and the order wiki as the only external
link. It shares the app's synced clock and battle timeline through one
`WKScriptMessageHandlerWithReply`, and closing the window removes the
handlers and releases the web view, so its WebKit processes exit.
The app remembers the layout, decks and recent orders in `UserDefaults`
(`orders-prefs.v1`), and keeps the running match in memory from one tracker
window to the next.

## GitHub Actions Build

The repo includes a single GitHub Actions workflow template,
`.github/workflows/apple-build.yml`, that builds **both** the iOS and macOS
apps. It is **manual-only** (`workflow_dispatch`) - it does not trigger
automatically on push. Fork the repo, enable Actions in your fork's
**Settings -> Actions -> General** page, then run it via the **Actions**
tab -> **Build iOS & macOS** -> **Run workflow**.

Both jobs run on the **`macos-26`** runner, which ships Xcode 26
(required to compile the `#available(iOS 26, macOS 26, *)` Liquid Glass
APIs), so the runner is named explicitly.

**iOS job** - regenerates the Xcode project with XcodeGen, archives the
`NanahoTimer` scheme for `generic/platform=iOS` (unsigned:
`CODE_SIGNING_ALLOWED=NO`), and uploads `NanahoTimer-sideload.ipa` as the
`NanahoTimer-ios-sideload-ipa` artifact.

**macOS job** - builds the `NanahoTimerMac` scheme `Release` for
`generic/platform=macOS` (universal, ad-hoc signed), verifies the
signature, zips `NanahoTimer.app` with `ditto` into
`NanahoTimer-macos.zip`, and uploads it as the `NanahoTimer-macos-app`
artifact.

How to use the iOS sideload IPA:

1. Run the workflow manually (Actions -> **Build iOS & macOS** -> **Run
   workflow**).
2. Open the finished workflow run.
3. Download the `NanahoTimer-ios-sideload-ipa` artifact.
4. Extract the downloaded zip.
5. Use the `.ipa` with AltStore or Sideloadly (see `setup.md`).

How to use the macOS app:

1. Download the `NanahoTimer-macos-app` artifact, extract it, then extract the `NanahoTimer-macos.zip` inside (the inner zip keeps the bundle's symlinks and permissions).
2. Move `NanahoTimer.app` to **Applications**.
3. The `.app` is ad-hoc signed, not notarized, so Gatekeeper blocks the
   first launch: on macOS 13-14 right-click -> **Open** -> **Open**
   again; on macOS 15 and later open it once, then System Settings ->
   **Privacy & Security** -> **Open Anyway**. If macOS reports the app as
   damaged, run `xattr -dr com.apple.quarantine /Applications/NanahoTimer.app`
   in Terminal.
4. Start the timer and click **Start Floating Timer** for the floating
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

## Battle practice (iOS, iPadOS and macOS)

Open **Battle practice** between the setup actions and manual calibration.
It is landscape only: the iPhone turns to landscape and stays there (the
mask; iPhone never locks `prefersInterfaceOrientationLocked`, returning
`false`). iPadOS ignores the mask of an app that supports multitasking, so an
iPad held upright, or a portrait Split View or Stage Manager window, gets
the landscape message (`practice_landscape_rotate`) over every practice
screen until it is turned; on iPadOS 26 and later, practice locks
`prefersInterfaceOrientationLocked` only after the orientation gate arms and
the effective scene orientation is landscape (honoured while the scene fills
the screen). The Mac runs it in one resizable native window
that shows `practice_landscape_widen` while taller than wide. Under the
message no round starts and a running one is held as under the HOME box
(`PracticeController.portrait`, fed by the stage size); every way back
(Escape, a swipe, `Cmd+[`, VoiceOver's scrub) does what the message's own button
does: practice closes. The same `PracticeController` runs the round on
all three. The player sees a called second and tries to use a
card in the team's target window.

`PracticeRound` and `Practice.swift` use the Rust rules in
`docs/core-contracts.md` section 14 for draws, rings, the optional 4 s
whole-row rest, calls, scoring, effects, reports and recommendations.
The one-shot poll timer advances to the core's wake instant. A press
carries its own uptime (`UITouch.timestamp` or `NSEvent.timestamp`),
mapped to the continuous monotonic clock and read through
`SharedRemoteClock.utcNs(mono:)`. A `Behind` result drains the due calls
and retries the same press. A judged press polls again at its own instant
because it may have finished the round. End drains scheduled wakes through
the action time, leaving an open call uncounted. Completion saves the
report and releases the session immediately. The 900 ms Time banner
delays only the transition to the report.

Judgement uses raw disciplined time. `PracticeClock` asks the core which
battle contains each calibrated display instant. Digits use the frame grid.
Rhythm aids use their own cue times, work offline and replan at the wrap
through 15:00, even if the next digit frame is still some time away.

- **Mac window.** `MacPracticeWindow` hosts the stage and SwiftUI screens
  without opening a browser or a second floating panel. Press a card or
  its numbered keycap, or use keys 1-5 (the physical top-row and keypad
  keys on any layout: AZERTY, JIS kana). Each press counts on down. The
  key handler is local to the key window and ignores text editing,
  shortcuts with modifiers and auto-repeat. Escape opens or dismisses
  the HOME box, goes back on other pages (History back to the report it was
  opened from) and closes practice from home. So do `Cmd+[` and two fingers
  to the right (`trackSwipeEvent`, where the system lets them swipe between
  pages), never out of a round. On iPhone and iPad a swipe from the left edge
  does it (`PracticeViewController.backEdge`, off during a round: there the
  edge belongs to the timer and the cards, and HOME asks), and VoiceOver's two
  finger scrub, which in a round asks as HOME does. The page follows the
  fingers (`PracticeBackSwipe`); with reduced motion it only fades. One step at
  a time: a second swipe under the first is ignored, and a page that changes
  meanwhile ends it. On the Mac only the window in front takes the swipe. Losing
  key focus, minimising, sleeping or closing abandons an unfinished
  round without saving. The real battle overlay stays independent.
  During the countdown, play and the HOME box, the setup figure stays visible,
  yields her current audio and holds her own lines and start alarm.
  The idle interval restarts after the round. Input in any app window
  counts for idle, and only the setup window supplies gaze coordinates.
- **Mac timer.** The floating overlay panel's card (`MacOverlayCard`) with
  the panel's window shadow, in the overlay face, colours, scale, offsets,
  layout, tags and frame rate, at the panel's own saved
  place (`PracticeStore.overlayPlace` = `MacOverlayPlace`: the same shares of
  the field as of the screen; an open panel follows a practice move), else
  the panel's default, top centre 48 pt down. It may cover anything, as over
  the game: score and clock never move away, only the time pill and her
  subtitle look for free room. A re-fit keeps its top edge and horizontal
  centre through the panel's own `refitFrame` (`MacPracticeTimerPlace`).
  Locked with the panel, it cannot be dragged and a click on it reaches the
  card, HOME or button under it.
- **Start call.** `MascotPracticeVoice` shares the audio and subtitle
  schedule across Apple platforms. The alarm waits out the remaining
  countdown and adjusts after a clock correction. The call can start only
  during Go, from 0 through 899 ms of raw round time. An early wake waits
  again and a late one skips the line. The call requires focus and voice
  enabled. On Mac, the active overlay's real phase at raw UTC blocks it
  throughout preparation and battle, regardless of display calibration.
  On iOS a pending or active PiP session silences the call.
- **Places.** `PracticeLayout.swift` is the Swift port of
  `packages/shared/src/practice/layout.ts` and the only code that computes a
  place. The HUD is the game's 1334 x 750 canvas,
  centred; only the court reaches the edges. The canvas keeps clear of a cutout
  and stands in the middle of what is left, banners included. The bottom row may
  lie beside the home indicator; nothing that takes a press does.
- **Scene** (`PracticeStage.swift`, `PracticeStageView.swift`,
  `PracticeArt.swift`, `PracticeHud.swift`, `PracticeScene.swift`): Core
  Animation layers with pictures drawn once per size: a glass disc and a diamond
  badge per element with a line drawing, abstract shapes over the court
  (`PracticeCourt.swift`, `<resources>/practice/court.webp` and its notice, a
  folder reference in both targets). The field is one image: the centred cover
  crop of one uncached ImageIO decode, drawn once at the stage's pixels (at most
  1440 rows; ImageIO's WebP thumbnail decodes the whole court and scales, a
  higher peak) with the game's shade baked in, decoded off the main thread per
  size (a Mac window keeps the old one, aspect-filled, through a live resize),
  released with the stage. Each HUD figure is a small still picture of its own
  (`PracticeTile`), drawn again only when what it shows changes. A pressed card
  goes white with a pale ring; at 233 ms every other card goes dark and opens
  clockwise, the used one fades, at 533 ms the row closes to the left and the
  new card rises from below. Distractions follow the core plan (at most 3
  flashes per second); reduced motion (the in-app switch, the system setting
  only its default) turns flashes into soft fades, drops shake, breathing and
  slides, and keeps the battle clock white. No haptics. A frame only sets layer
  properties (`PracticeSprite` writes a value only when it changed).
- **Names.** The two legions are バシャンドレ and クエレブレ in every language,
  in the Japanese UI face. HOME and MENU read the same in every language; MENU
  is drawn, not pressable, like AUTO and the bar icons.
- **HOME box** (`PracticeHomeBox.swift`): HOME, Escape and Back ask before the
  round is left: keep playing, end with report, quit without saving. The round
  stands still; CALL, the hit bar and the subtitle stand back. The field darkens under the
  player's timer and the box lies over it, so no answer is ever covered; beside the box the
  timer can still be moved. It opens and closes as
  one scale and two opacities, takes no press while it closes, and grows only
  in height for a small screen or large text.
- **Play feedback** (2.0.0, the same look and rules as the browser app):
  a judged tap, a stray tap or an expired call puts
  one word on a dark plate at the centre of the field (tone colour, the
  offset under it; in 90 ms, out by 700 ms; never once the round is
  finished, the Time banner owns the centre). A tap rings out from the
  used card in its element colour (two rings on a hit, one grey ring
  otherwise). The streak ring after card 5 counts in-window hits in a row (a
  judged hit +1, any other closed call resets, a stray tap leaves it; the core's
  `EV.streak`, core-contracts 14.9). The score figures change at once; the bar
  follows 500 ms later with a light at its seam. The battle clock blinks red
  from 02:59 to 00:00. The effects level and the round's time stand in their own
  pill, 00:00 at Time. Banners fit the field 16 pt clear of
  each side at their 1.17 entry scale, drawn in a deep ink `#211642` with a pale `#f5eaff` halo
  on the court's bright middle, clear of the shade (7.7:1 at worst; white reads under 4.5:1).
  At Real, flashes get a hot core, an
  instant attack and an edge vignette; bursts a hot core and a faster
  decay. The drag hint shows during the countdown only and fades at Go.
  Reduced motion fades the word in place, keeps one still ring and drops
  the glint, the pops and the pulse. Practice text in Japanese and Chinese
  breaks only between phrases (`Phrases.phrased`), the intro included; in
  Japanese a number keeps the particle after it (「56 になったら」). Intro steps 2 and 3
  loop short Core Animation demos (`PracticeIntroDemo.swift`; step 2 on
  the display clock with the player's own timer; on the Mac its clock
  stops while the window is off screen, `WindowVisibilityReader`); reduced motion shows
  one still.
- **Accessibility**: VoiceOver reads each card of the row as its own
  element (`PracticeCardElement` or `MacPracticeCard`: "Card 2 of 5: wind, ring lit, resting"),
  left to right, with direct interaction kept for timed taps; activating
  one taps it. HOME is a button. The HOME box is modal: it hides the stage from VoiceOver, and the round
  stands still. Returning announces the call still open, if any.
- **iOS timer.** The real Picture in Picture window is the practice timer
  by default (`PracticeStore.usePictureInPicture`, key
  `use-pip.v2`, default on): the first round starts it from the Start tap and
  later rounds follow the remembered choice. The `use-pip.v2` preference is
  written only by the player's own PiP choices (never by automatic starts,
  refusals, or round-end teardowns). Where PiP cannot float (unsupported, the
  iPhone simulator, another card floating, the start refused) the in-field
  card stands in, with the PiP window's rounded corners and shadow. AVKit's
  controller is prepared on the practice home and report screens
  (`preparePiP`, a provisional clock), and practice home/report pre-warm the
  `.playback` audio session while Practice PiP is enabled (released on
  dismiss, background, or toggling Practice PiP off): made at round start
  without pre-warm, PiP is not yet possible at the Start tap and a late start
  no longer counts as user-initiated, so nothing floats. At the round's end
  the Time
  banner stops the card (not counted as the player's Stop), so its window
  returns to the app during the banner; the report, after the banner or
  the HOME box's End with report, waits for AVKit's didStop (at most 1.5 s), so the
  window's last frame never lands on it. Both the draggable card
  and Picture in Picture use the
  player's PiP face, colours, size, offset layout and scale, frame rate
  and rhythm settings. Both draw with `PiPCardGlyphs` and `CueRenderer`
  using the same `cardFit` and cue geometry. A note lane can add height
  while the stored dimensions and 60-180 % pinch setting stay unchanged.
  The in-scene card rests on the left under HOME. Pinching alone keeps that
  automatic place. Dragging snaps to either side and saves the position; like
  the real window it may cover anything, and a tap where it covers HOME still
  opens HOME. A small button on the card floats it as the real window, where the
  system supports it.
  A start request leaves the in-scene timer live until the window floats.
  A floating battle timer is borrowed in place. Only the visible timer
  runs its grids. On return and before each round, check AVKit's
  `isPictureInPictureActive` before choosing the timer. A late close
  brings back the in-scene timer without changing `use-pip.v2`.
- **Leaving Battle Practice.** Home, switching apps and locking the screen
  all end the round on background entry. Release the round's wake hold,
  voice and session pre-warm. For a practice-owned window, request Stop
  under a finite UIKit background task. Keep the same layer drawing the
  user's real battle time, with playback and clock held, until AVKit closes
  it. If the window survives, Setup controls that same live timer through
  `PiPTimerController.BattleWindow`. The next round borrows it in place.

  | Exit or return | Result |
  |---|---|
  | Countdown, play, HOME box or portrait cover | Discard the unfinished round and return to Practice home. |
  | Time banner or report waiting for PiP | Keep the saved result and show the report once. |
  | Start pending or queued | Cancel it. A late float follows the same stop and handoff as an active card. |
  | Borrowed battle timer | Give it back immediately without asking it to close. |
  | PiP off | Leave it off. There is no window to close. |
  | System close, restore or card killed while away | Release the card's playback and clock when inactive. Keep the practice preference. |
  | App icon, quick replay or repeated Home | Borrow the surviving window or show the scene timer until a new float succeeds. |
  | Leave Practice immediately | Setup offers Stop for a surviving card and Start after closure. |

- **HUD text** draws like the web: words in the rounded UI face of the app
  language (`PracticeText.wordFont` / `chatFont` over `UIFaces.ctFont`),
  numbers in Inter Bold (the web's `.num`), at the web's sizes.
- **Screens** (`PracticeScreens.swift`, SwiftUI over the stage in
  `UIHostingController` or `NSHostingView`): introduction (4 steps; its timer pictures are the real ink-boxed card),
  home (length 2 / 3 / 5 min, battle effects, card rest, target window,
  reduce motion), the report (grade, score, average, steadiness, in window,
  counts (far-off presses, more than 250 ms off and not timed, counted
  after the strays), histogram (its two edge bins hatched), one-tap
  suggestions for calibration, note highway,
  window width up to 200 ms and next effects level) and the history (personal best per length,
  last 12 rounds). Side by side, each panel stays on screen and scrolls
  inside, fading at the bottom, when its content is taller (the report on a
  small phone); the history's date cell wraps before the time instead of
  shrinking. One scrim fades for every change, so no white or black
  frame shows between screens. On iOS the presentation cross-dissolves and the
  window behind is night-coloured while practice is up, so the turn into
  landscape shows no white corners in light or dark.
- **Storage**: `PracticeStore` (`UserDefaults`, keys
  `allbtimer.apple.practice.*`), history of the last 200 rounds on the
  device only. The target window is the shared rhythm config's team window.
  The core's `taps` field counts timed presses. Its `miss` count already
  includes expired calls and misses during rest. Calibration advice shows
  the `before -> after` change after clamping, keeps `"Applied"` across
  History views, and offers one-tap **Undo**. Highway advice reads the actual
  enable flag and approach time, and applies through the shared rhythm
  settings.
- **60 Hz Practice & background NTP continuity:** Practice caps motion at
  **60 Hz** on iPhone (matching the real game; ring-rest cooldown drops to
  30 fps after 1.25 s) and holds a `ClockUse` token (`SharedRemoteClock.use`)
  so NTP sync stays active across PiP and fullscreen handoffs. Backgrounding
  parks the iOS sync worker only after 10 s of confirmed idle background time
  with zero active surface holders. `FullscreenTimerView` and Practice
  acquire `IdleTimerHold` (`isIdleTimerDisabled`) to keep the display awake.
- **Foreground only.** Backgrounding discards an unfinished round but
  keeps a report already earned during the Time banner. Practice stops
  when closed. A
  `CADisplayLink` (one-shot timer on macOS 13) runs at 60 fps for moving
  parts and 30 fps for ring
  breathing alone; when nothing moves it stops and a one-shot timer wakes
  at the next change.

## Rhythm aids

The core plans every cue (`docs/core-contracts.md` section 13); the Apple
hosts sample and draw it with the desktop / Android rules: Window Accent on
by default and every other aid off; the digits keep their own frame grid
and fps while the aids run at their own cue cap (30, 60 by default, or the
display rate), counted from each contact, only while something moves, and
sleep otherwise (one delayed wake per step edge); enabled aids run every
second in every phase regardless of sync state (ignoring the legacy
sync-void flag; only visibility / rendering-rate gating pauses drawing); the
bounce dot and the beat pulse share the gutter with the pulse outermost.

- **`CueTrack`** holds one flat plan (`nanaho_cue_plan` into a buffer
  reserved once), re-plans when it runs out or an input changes, and
  samples it per frame with no allocation. **`CueDriver`** is the frame
  host (the Android `CueView` loop): display-link frames only inside motion
  spans, decimated to the cue cap, otherwise one timer to the next edge.
  iOS uses `CADisplayLink`, macOS 14+ `NSView.displayLink`, macOS 13 a
  timer; the pump follows the display's rate.
- **`CueRenderer`** draws every element with Core Graphics in top-left
  points: colours set as components (no `CGColor` per fill), rounded paths
  built in the context, glow steps and the fade gradient made once, the
  accent digits' line cached per seconds pair. The highway target window is
  a rounded box, radius `min(laneH * 0.16, zoneW / 2)` as on every platform.
  The plan holds up to four copies of a note. Travel spans the far digit
  edge to the bar, whose inset is at most a quarter of the row width.
  The note and window continue at the same speed past the bar. Only their
  moving ink is clipped to the digit edges. The target and bar stay whole,
  and the far 14% of the lane fades into the ground. On translucent Mac
  cards a gradient mask fades just the lane, leaving the card and anything
  behind it untouched. Practice uses the same clip.
  The judgement line and its light use the smaller of 3 pt times the lane
  size and 12% of lane height, rounded to at least one display pixel. The
  pale target extends at least one pixel on each side. Both share one
  pixel-aligned centre, including after preview, practice or PiP scaling.
- **Previews** use the PiP card's 3x halo scale and fullscreen's composited
  ground for the far fade. On macOS, the clock subscription that advances the
  demo also supplies its seconds to the accent. The fixed reference string
  measures the card only.
- **PiP:** the card draws the aids into the pool buffer after the digits;
  the render cache includes the cue generation and skips identical frames.
  The gutter aids (pulse, bounce) reserve
  room inside the card's width (`PiPCardLayout.CueReserve`), so with them on
  width-bound digits shrink (every aid: 53 -> 38 pt on a 260x135 card). The
  note lane never costs digit size: where the card lacks room for it (a "Fit
  to digits" card, a wide strip) the buffer grows in HEIGHT by the shortfall
  only (`PiPCardLayout.laneGrowth`, `PiPTimerController.cardFit`); the
  offsets keep their size and their place against the card's edges, the size
  panel keeps the user's numbers, and the 260x135 / 235x145 defaults never
  grow (the lane fits their slack). The width never grows: iPadOS appears
  to keep the floating window's width once it has reached its maximum, so a
  wider buffer would only make the window shorter, and a wide enough one
  could pin it at that maximum. The growth is computed on a reference readout and recomputed
  only on a configure, a drawn-aids change or a new readout shape, never per
  frame. Window Accent and the brackets leave the card exactly as with aids
  off, unless its own padding is smaller than the brackets' way in: then the
  digits give way (`CueReserve.wayEm`; `reachEm` for the approach circle,
  whose missing height grows the card like the lane).
- **iOS fullscreen and the macOS overlay** host the aids in three
  `CALayer` regions (gutter, lane, seconds) over the SwiftUI readout
  (`CueSurface.swift`: the readout publishes its ink box through
  `CueRowKey`, `CueOverlay` places the layers), redrawn on driver frames
  with no SwiftUI state per cue frame. The fullscreen readout reserves the
  room in its fit like PiP; the macOS overlay adds it to its padding, so the
  digits and offsets keep their exact size and the panel grows.

## Localization

Strings live in four `*.lproj/Localizable.strings` files. The top-right
language picker calls `LocalizationManager.shared.setLocale(...)`, which
rewrites the stored tag in `UserDefaults` and resolves keys against the
matching bundle at render time - the UI updates live without an app
restart.

The picker's popover lists the four endonyms, each in its own UI face; the
list is never filtered.

## Theme / dark mode

`ThemeManager.shared` keeps the chosen mode (`system` / `light` / `dark`)
in `UserDefaults` under `NanahoTimer.theme`. The header and the guide
both update it. Background gradients, card colours, and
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
  glass/material surface therefore routes through
  `AdaptiveGlassShapeModifier`, which appends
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

The name under the icon follows the device language: `<locale>.lproj/InfoPlist.strings`
holds `CFBundleDisplayName` per language. The Mac's `NanahoTimer.app` keeps its file name.

## Liquid Glass (iOS 26 / macOS 26)

Real Liquid Glass on iOS 26 / macOS 26, frosted material on iOS 16–25 /
macOS 13–15, from one code path:

- **Custom controls** use `adaptiveGlass(in:isDark:tint:)` or
  `adaptiveGlassCapsule(isDark:tint:)`. Both apply interactive regular glass
  on 26 and later. Earlier releases keep the dock and action fills and
  `MaterialGlass` on the header and Skip. `ActionButton` preserves the
  original sizes, palette, focus ring, hover and shortcuts.
- **What scrolls under the dock is the refraction source.** Glass needs a
  varied backdrop to read; the page's own cards provide it.
- **System controls auto-adopt glass** (Menus, sheets, `fullScreenCover`)
  just by building against the iOS 26 SDK - no per-control code. Do **not**
  add `UIDesignRequiresCompatibility` to `Info.plist` (it opts the app
  back out of the redesign and is removed in Xcode 27).
- **Reduce Transparency / Increase Contrast** are handled automatically by
  the native `.glassEffect` API. `MaterialGlass` draws the strong hairline
  itself under Increase Contrast.
- **PiPTimerController is untouched.** Glass is a SwiftUI/UIKit compositor
  effect and cannot composite into the `CVPixelBuffer` Core Text path; the
  PiP card stays the existing opaque black render. Its layer stays
  behind the opaque setup background (below).

### Control inventory on OS 26 and later

The glass sits directly on the padded label, inside the button. The label
defines its hit shape before the effect. A separate glass background can
steal taps in the empty padding or obscure the label on macOS. Neighbours
share an `AdaptiveGlassGroup` with spacing below their gap. See
[Apple's custom glass guidance](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views).
Older systems retain their earlier material and palette fills.

A short drag on the globe or an action stays with that button.
`setupButton` attaches a simultaneous drag gesture to the **button**,
leaving release to the native button and ordinary page swipes to the
scroll view. A solid button keeps its full hit shape as its fill shrinks.
The language popover accepts another press immediately after dismissal.
On Mac, only the matching mouse-up of the click that closed it is ignored.

| Control | Previous | Current | Reason |
|---|---|---|---|
| Header portrait, language, theme | Static glass | Interactive circles and a single interactive theme track | Each segment still owns its own tap. |
| Start/Stop, Fullscreen, Order Tracker | Static tinted glass | Interactive tinted glass | Floating dock. Unsupported Start remains solid and disabled. |
| Voice, close beside Nanaho | Plain icons | Interactive circles | Separate floating controls, unchanged 32 pt targets. |
| Guide Skip, Back, Next, Finish, launch actions | Static glass Skip and filled pills | Interactive glass | Navigation and final actions. |
| Editor Done | iOS glass prominent, Mac filled pill | iOS glass prominent, Mac interactive pill | The existing Return and Escape commands stay. Editors save immediately and have no Cancel button. |
| Editor Reset, Add offset, Fit to digits | Quiet pills | Interactive tinted pills | Independent editor actions. |
| Practice Back, How to play, History, Clear, Done, Skip, Next, Got it, Start, Play again, Apply and Undo | Filled pills | Interactive tinted pills | Navigation and independent actions outside gameplay. |
| Re-sync, practice entry, position reset and reopen guide | Filled buttons in setup cards | Same | Inline card controls scroll with their content. Additional glass here costs a pass over the scrolling column. |
| Disclosures, region and language options, face tiles, swatches, note shapes, segment choices, offset sign and remove, stepper halves | Row, item, tile, plain, segment or quiet fills | Same | Cells and parts of fields keep a single selection surface. |
| Switches, sliders, colour wells, text and time fields, keyboard Done, confirmation including Cancel, Mac application and overlay menus | Native controls | Same | The system provides the interactions. |
| In-round Home, cards, PiP, timer drag, game confirmation art, live timer | Drawn controls and gestures | Same | Part of the game or timer. |
| Tracker window content | Embedded web controls | Same | The Mac launch button belongs to the dock. The tracker uses the shared web UI. |

## PiP / Fullscreen internals

Gotchas learned the hard way - if you touch these files, keep the
invariants below or the live timer surfaces silently break.

- **No side effects in view-body computed properties.**
  `TimerAppModel.composedBattleTime` is a pure function. The button
  handlers call `commit()` and stash the returned `String` in the
  `@State var presentedBattleTime` inside `ContentView`. The
  `.fullScreenCover` body only reads that state; it never calls
  `commit()` during body evaluation (the PiP card then follows the
  time fields through its controller, which reads the pure
  `composedBattleTime` off the body path). Regressing this causes
  "Publishing changes from within view updates" runaway re-renders and
  a watchdog crash after ~1–2 s.
- **Twelve-hour parsing must not round-trip through `DateFormatter` +
  UTC `Calendar`.** That combination parses the string in the device's
  local timezone but reads hour/minute in UTC, so outside UTC the
  returned hour is offset by the UTC delta (e.g. `"04:45 PM"` on UTC+8
  became `hour=8`, and a 1-minute countdown rendered as 237 minutes).
  `NanahoCore.parseBattleTime(text:)` parses the string directly in the shared
  Rust core.
- **PiP frames must be IOSurface-backed.**
  `PiPTimerController.makeSampleBuffer` sets
  `kCVPixelBufferIOSurfacePropertiesKey: [:]` on every `CVPixelBuffer`.
  Without it the in-app `AVSampleBufferDisplayLayer` still draws (memory
  direct read), but the system PiP window is rendered by a separate
  process that can only sample IOSurface-backed frames, and the floating
  card shows up empty.
- **The sample-buffer layer must be in a visible view hierarchy.**
  `PiPBackdropHost` hosts `PiPTimerController.sampleBufferDisplayLayer`
  via the `SampleBufferLayerView` `UIViewRepresentable`. PiP refuses to
  start against an orphan layer.
- **PiP frame rate is user-selectable.**
  `PiPFrameRate` defines the manual-test presets (10 / 15 / 30 / 60 /
  120 fps). `TimerAppModel` persists the user's choice, the controller's
  model follower passes it into `PiPTimerController.configure`, and the controller
  uses that preset for the digits. Cue motion has its own cap. The
  default digit rate is 10 fps.
- **Show-ms toggle keeps the PiP buffer fixed.**
  `TimerAppModel.showMs` (default on, persisted immediately via
  `setShowMs`) flows into the PiP card (a `PiPCardInputs` field, so a
  toggle re-issues `configure`) and `FullscreenTimerView`. Off →
  `SessionTimeline.formatRemaining(..., showCentiseconds: false)` returns
  `MM:SS`. The PiP buffer size (`renderSize`: per-idiom default 260×135
  phone / 235×145 iPad, or the user's Width / Height override) does not
  change with show-ms - `drawCard` recentres the shorter line in the same
  buffer.
- **Every live surface boxes its digits by their ink.** `TimerInk.swift`
  holds the `assets/fonts/timer-metrics.json` table. `PiPCardLayout` places each readout's ink box
  (line origin = ink centre minus half the ink box, shifted by the face's
  left bearing and ascent of ink) for the card, its glyph cache and the
  setup preview; the timer fills the card on its tighter axis with an even
  margin of 0.2 em (vertical) / 0.26 em (horizontal). The iOS fullscreen and
  the macOS overlay card use the `inkBoxed` modifier (kerning 0): the
  fullscreen fills the width up to the side padding (capped at half the
  height), the macOS card pads 0.2 / 0.26 em of the digit size with a
  0.36 em offset gap.
- **PiP size panel.** Width and Height sliders (10-1000, step 5, persisted
  as `pip-width.v1` / `pip-height.v1`, sanitized, per-device default), a
  read-only "Floating card W × H" readout of the window size the system
  reports through `didTransitionToRenderSize` (shown only while floating;
  the system fits the buffer's aspect into window limits it does not
  publish, so the app never clamps to guessed limits), and "Fit to digits"
  (`PiPCardLayout.fittedHeight`: the smallest height on the slider grid at
  which the digits keep the size the width allows). Every step of
  the three sliders shows the time, every offset and every aid that is on
  (`showsAll`; `cardFit` measures the aids' room at the digits the card
  really has). The ends of a side slider follow from the other side and the
  offsets' size, never from the side being dragged (`sideRange`); the
  offsets' size runs from the least at which every number is on the card to
  the last at which they still grew (`offsetRange`). A saved card that breaks
  the rule is drawn as the nearest that keeps it (`TimerAppModel.pipCard`,
  read by every surface: first another offsets' size, then a larger card) and
  is saved so only when a slider moves. Automatic takes the other place for
  the offsets on a card whose usual one loses a number. Offset
  tags give way first: under 4 pt they are left out. Numbers and tags keep
  clear of the floating window's rounded corners at the size it is shown
  (`PiPCardLayout.Corner`). The PiP look never
  offers an opacity (`Customization.Surface.offersOpacity` is false for
  `.pip`; the sample buffer is opaque).
- **System controls hidden via `controlsStyle` KVC.**
  `PiPTimerController.configure` calls
  `controller.setValue(1, forKey: "controlsStyle")` (guarded by
  `responds(to:)`) to hide the system progress bar + play/pause + skip
  buttons on the floating PiP card. This is a private KVC trick shipped
  by CaiWanFeng/PiP, Agora, and khanhduytran0/FrontBoardAppLauncher.
  Use `controlsStyle=1` (NOT `2`): `controlsStyle=2` (iOS 16+) hides
  ALL controls including the close (X) button - tapping the PiP card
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
  The PiP card (`PiPCardInputs.timeline`, `SessionTimeline.cached`) and
  `FullscreenTimerView` build `SessionTimeline` once per configuration
  and reuse it when formatting each tick. Rebuilding the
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
  Pro Max in landscape reports `.regular` - exactly the device
  that motivates this sizing. The bottom-corner offset readouts
  scale alongside (36 → 26 pt) so the corners do not crowd the
  centred main timer at the phone's smaller line height.
- **VoiceOver on the fullscreen timer.** The timer is one element: label "Battle
  timer", value the readout on screen (updates frequently), hint "Double-tap to
  exit". Its default action closes the timer (VoiceOver's double-tap, which the
  hint names) and so does the two-finger scrub (`accessibilityAction(.escape)`):
  the sighted exits, a double tap anywhere and a vertical swipe, are gestures
  VoiceOver never sends. The setup preview draws the same face without them.
- **No CGContext flip on the CVPixelBuffer-backed context.**
  `context.draw(cgImage:in:)` already lands the `CGImage` right-side up
  in a `CVPixelBuffer`-backed context. A `translateBy` + `scaleBy(y:-1)`
  transform - correct only when using `UIImage.draw(in:)` via
  `UIGraphicsPushContext` - double-flips a direct `context.draw` call
  and renders the PiP card upside-down.
- **PiP video timing.** The setup screen only hosts the layer. While floating,
  one `FrameGridScheduler` wakes on the core grid on its user-interactive
  queue. It coalesces refill requests on the main actor. The card reads
  `frameNow` next to the layer's media time, skips missed slots and enqueues
  changed samples in presentation order. The next digit deadline is
  `wait_ns` from that read. Every subsequent slot uses `frame_tick` at
  the intended calibrated instant and draws its `render_ms`. A future
  sample carries the corresponding future timestamp on the rate-one
  timebase. Never set DisplayImmediately or add a calibration constant.
  The 120 preset still gives 100 digit frames per second.
- **One video producer.** PiP samples `CueDriver(pump: nil)` on the same
  60 Hz grid as 60 fps digits while an aid moves, with the normal motion
  cap counted from contact. Step edges, plan changes and practice wraps
  keep their own deadlines. Slower digits remain on their own grid even
  during motion. A held cue and identical digits cost no draw. Keep the
  display-link pumps for the foreground surfaces.
- **Short stalls.** Each refill considers up to three upcoming slots
  within 50 ms (25 ms at the 120 preset), or the next slow digit deadline
  when idle. This is a limit, never a guarantee of presentation. A busy
  layer, a longer stall or system compositing can still miss frames. The
  debug `-pipAudioLog 1` probe logs cumulative submissions, backpressure,
  pool misses and layer recoveries plus the current queued lead in ms.
  Submissions are not a measurement of on-screen fps.
- **The floating card follows the model, not the sheet.**
  `PiPTimerController.follow(model, battleTime:)` (called when the sheet
  appears) subscribes to `TimerAppModel.objectWillChange` with Combine and,
  one main-queue turn later, rebuilds `PiPCardInputs` (battle time from the
  fields, with the previous time kept during an incomplete edit, zone, offsets,
  show-ms; size; offset size and placement; look; rhythm aids; frame rate)
  and reconfigures the card when they changed. A Combine sink keeps running
  in the background, so a battle-time edit made above the half-height sheet
  and a zone change while the game is in front (`adoptTimeZone`) both reach
  the floating card; a SwiftUI `.onChange` would not. The sheet's preview
  draws the inputs the card last applied.
- **The audio session is `.playback` while PiP is starting, floating, or
  pre-warmed for Battle Practice.** `configure` never touches the session. A
  Start request (`startRequested`) takes and activates `.playback` every time
  (an interruption may have deactivated it while the category stayed) and draws
  the current frame for AVKit's transition. Battle Practice home and report
  also pre-warm `.playback` while Practice PiP (`use-pip.v2`) is enabled so
  cold-start auto-PiP is ready on the Start tap, releasing it on dismiss,
  background, or toggling Practice PiP off. It stays `.playback` while the
  card floats, with the app in front or not: a real device ends a floating
  card the moment the category leaves `.playback`. The card's stop, a failed
  start (AVKit's `failedToStartPictureInPictureWithError`), a refused start,
  or releasing the Practice pre-warm gives it back to Nanaho's `.ambient`
  once no holder remains. A Start asks AVKit
  at once when `isPictureInPicturePossible` is true; otherwise it observes the
  property and starts when it turns true, and counts as refused only after a
  1.5 s grace with no float (while another app's card holds PiP a request
  floats nothing and nothing calls back). A didStart, didStop, failure, new
  request or Stop ends the wait
  (`PiPTimerController.holdingPlayback`: a card is starting or floating). A
  refused Start shows `pip_busy` instead of the ready hint; the button stays
  enabled. Her voice counts as silenced exactly while the session is
  `.playback` (`PiPTimerController.sessionIsPlayback`): with a card
  floating her unprompted lines show as text only. Every
  move to `.playback` (`willHoldPlayback`) first stops any current setup
  audio, preserving the subtitle clock and voice preference, and practice's
  start call. The setup sheet leaves the figure live. Removing the corner
  stops its cover watch. A Stop during a pending Start (practice ending its
  round or leaving the foreground) makes the late didStart stop the card at
  once instead of floating the ended round.
- **Bounded buffers and recovery.** Keep the IOSurface pool minimum at
  three. Limit each pool to 6-10 buffers based on row stride and height,
  targeting 64 MiB of pixels (six at 1800 square can take about 75 MiB).
  Admit one bounded batch on a ready wake. The layer can report busy
  immediately after one enqueue. Retry on the next grid wake if the layer
  was busy at entry or the pool limit prevented filling the whole batch.
  Foreground entry requests a refill without flushing a healthy layer.
  A failed layer or `requiresFlushToResumeDecoding` needs `flush()`.
  A configuration edit, clock realignment or stop also discards any
  pending future samples. Preserve the displayed image until its replacement
  arrives. Start and configure still seed one current frame while idle.
- **Card text must fit the render size.**
  All card geometry comes from `PiPCardLayout.compute(...)`, shared by
  `drawCard` and the setup preview: the timer grow-fits via
  `scaledMonoFontToFit(allowGrow: true)` (monospaced-digit variant for both
  measure and draw, 0.12 width floor, 0.99 height budget), so a 10-char
  WAITING readout like `1437:00:00` shrinks instead of clipping at
  `minPipWidth`, and advanced-mode offsets get a reserved band first.
- **No allocation per changed frame on the app side.** The PiP card draws
  from `PiPCardGlyphs`: each line is shaped once per configuration (size,
  look, offset layout, readout shape) and a changed frame only swaps digit
  glyph ids in reserved arrays before `CTFontDrawGlyphs` (one call per line,
  two for tinted colons). It draws byte-identical to the from-scratch Core
  Text card for every face. The SwiftUI
  surfaces split the readout into small-string slots (`TimerReadoutSegments`,
  no heap) instead of joining `Text` values per frame.
- **Tucked colons on the monospaced faces (desktop parity).** Atkinson,
  B612, JetBrains and Overpass draw the colon in a full digit cell, so like
  the desktop `surface.css` `.ts-c` it is set at 0.9 em, lifted 0.04 em and
  pulled in by -0.12 em each side (B612 -0.3 em on the right only):
  `ColonStyle.forFace` (`LiveSurfaceViews.swift`, same table as Android).
  The PiP card measures and draws one attributed string for it
  (`PiPTimerController.readoutString`: colon font, baseline offset, kerning),
  the glyph cache draws colons in their own font, and the SwiftUI surfaces
  and the PiP setup preview pass the colon font, lift and margins to
  `TimerReadoutText`. Every other face and the built-in look are unchanged.
- **Looks and up to six offsets on every live surface.**
  `LiveLook.resolve` turns the stored look (`look-pip.v1`,
  `look-fullscreen.v1`, `look-overlay.v1`) through the core `resolve_look`
  once per settings change, never per frame: one of the eight timer faces
  (`FontLoader.timerFont`, the seven non-Inter digit subsets from
  `assets/fonts/ttf` bundled as resources and registered lazily on first
  use), digit and ground colour, opacity, and a halo below the core 45 %
  threshold. With custom digits the colons, offsets and tags are the digit
  colour mixed with the opaque ground at 72 / 78 / 62 % (the desktop
  `lookVars` rule, same as Android). An all-unset look keeps each
  surface's 1.2.x drawing path unchanged. PiP is always opaque (the sample
  buffer has no alpha, so the core never outlines it) and draws three to
  six offsets in `drawCard` from `PiPCardLayout` (side columns, or a
  bottom rail of one or two rows sharing one fitted size); the fullscreen
  cover and the macOS overlay use `OffsetReadoutGrid`
  (`LiveSurfaceViews.swift`), the rail / side-column layout of the desktop
  `packages/shared/src/surface/TimerSurfaceView.tsx`
  (`ui/src/components/TimerSurface.ts`), with `+Ns` tags when the core `offset_tags_visible`
  allows. The PiP card draws the same tags (`PiPCardLayout.tagged`). The macOS panel re-fits to the new content. The
  fullscreen window is opaque, so a see-through ground is composited over
  black. The setup screen edits all six. Per frame the offset
  labels travel as `OffsetReadoutTexts` (up to six small strings stored
  inline, no heap), and the side columns index into them rather than
  slicing new arrays; the macOS overlay model publishes through a stored
  `ObservableObjectPublisher` (a `@Published` set allocates in Combine on
  every changed frame).
