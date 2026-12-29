# Android App

## Product Shape

**Nanaho Timer** on Android has one setup screen and two timer modes.

### Setup screen

The setup screen uses **Jetpack Compose + Material Design 3** following the
desktop / browser redesign section for section. `MainActivity` keeps the
platform work (edge-to-edge, locale and night mode, the permission flow, the
launch Intents); the UI is `SetupScreen` over one model, `SetupState`, which
persists every edit to `ConfigStore` and publishes it live to a running
overlay through the in-process buses. Files: `SetupScreen.kt` (sections),
`SetupControls.kt` (native M3 `ModalBottomSheet` editors,
`SingleChoiceSegmentedButtonRow` pickers for all 2-5 option choices incl. the
5-button frame-rate row, switches, sliders, chrome buttons), `SetupColor.kt`
(2D HSV saturation x value panel, hue bar, live swatch, editable hex,
contrast readout, two-column landscape layout), `SetupOffsets.kt`,
`SetupLook.kt` (preview stage + Timer look editor), `SetupTheme.kt`
(tonal M3 colours, motion, type), `UiFonts.kt`.

- **Type**: the rounded UI faces of the desktop app (`assets/fonts/ttf`,
  copied into the APK by the `copyUiFonts` Gradle task), one stack per
  locale (`UiFonts`: a `Typeface.CustomFallbackBuilder` chain per weight,
  Latin face first, then the locale's CJK face, then the system font). The
  language menu shows each endonym in its own face, loaded on first open.
- **Header chrome** shows the brand and version, Nanaho's round show / hide
  button when her art ships, the System / Light / Dark switch and the
  language menu (globe, all four endonyms). On a narrow phone the version
  goes under the name; the buttons move together to the next line only when
  that is not enough. Each 40 dp icon circle has a 48 dp
  target. A theme switch repaints in place (`configChanges="uiMode"`, no
  recreation): one window snapshot cross-fades over the new colours, so
  every element switches together (220 ms, skipped under reduce motion;
  the sync chip's state colour takes the new theme on the first frame too).
  A language switch is handled in place as well (`configChanges`
  `locale|layoutDirection`): the screen keeps its scroll and Nanaho's line
  re-reads itself in the new language; every word is typeset in the in-app
  language, whatever the phone's.
  "System" follows the system night mode, read from the system resources
  (the app's own configuration carries the in-app override).
- **Status**: one card with the synced local time, the time zone (its offset
  read at the synced clock, so summer time moves both), the sync chip and
  Re-sync, which reports the result of the round it asked for. The clock
  holds the request and its result, so both survive a rotation; the next
  round, a sleep or half a minute ends the result.
- **Battle start** uses the same number-pad fields in setup and the wizard
  (`SetupTime.kt`). Type the hour (01-12) and minute (00-59), then choose
  AM or PM. A complete hour focuses minutes. A first digit waits only
  while a second could follow. Leaving the field settles that digit,
  except that a lone hour zero keeps the saved hour. Up / Down and the
  wheel step a focused segment. A / P choose the period. Pasting a whole
  time uses `SessionTimeline.parseBattleInput` (the core grammar, including
  24-hour times). Each completed change saves once and publishes the
  composed `"hh:mm AM/PM"` to `OverlayBattleTimeBus`. `OverlayService`
  rebuilds its `SessionTimeline` against the current zone, re-renders and
  refits the overlay box around its top-centre anchor. Every overlay start,
  including a `START_REDELIVER_INTENT` restart, reads the saved config and
  system zone so a restart resumes on the latest edit.
- **Display** card: a live preview stage that draws the real `OverlayHudView`
  (the overlay's own view, at the chosen scale, look, offsets and show-ms;
  the full-screen look previews on a black stage and hides the overlay Size
  and Position cards); the size slider (50-300 %,
  `OverlayScaleBus` per drag frame, persisted on release); the 5-button M3
  segmented frame-rate row `10 / 15 / 30 / 60 / 120` (default 10,
  `SessionTimeline.sanitizeOverlayFps`, applied to `SharedRemoteClock` and
  persisted on selection); the show-ms switch (`OverlayShowMsBus`); and the
  native M3 **Timer look** editor sheet.
- **Preview size** (`PreviewSize.kt`). The stage lays the timer out once, at
  100 %, and only transforms it, so no size step moves the page. The floating HUD
  scales cue strokes, gaps and minimum widths along with the digits. Sizes that
  fit read in true proportion; past that the timer keeps growing a little and
  a small map of the screen with the percentage shows how much of it the timer
  takes. Hiding the milliseconds narrows the box and its bar, never the digits.
  The numbers are shared by every platform. The full-screen stage is the same picture inline and in
  the strip: the real full-screen face, scaled.
- **Preview while editing** (`PreviewPin.kt`). Scrolling past the preview
  keeps the same timer at the top while display or appearance controls,
  enabled offsets or expanded rhythm aids remain in view. The strip is
  92 dp tall on phones and 112 dp from 600 dp wide. It keeps the original
  column and slot height so a change in timer size leaves the controls in
  place. Focus scrolls clear of the strip. Short viewports give the editor
  priority, including when the keyboard opens. `PreviewFrames` binds each
  offset list only after the preview has configured the matching labels.
- **Wide side column** (`SetupColumns.kt`, `SideColumns` in `PreviewPin.kt`; the same
  rule as the desktop and Apple apps). From 960 dp of width inside the bars and cutouts the
  controls keep their column on the left (680 dp, giving way to 644 dp at 960) and the one
  preview stands at the top of a side column to its right (256 to 440 dp, a 12 dp gap, the
  pair centred): placed at the top of the viewport on every scroll (sticky, moved in
  placement, never pinned, no strip), and a drag over it scrolls the page. The display card
  then draws no stage. Below 960 dp nothing changes. Crossing 960 recreates the Activity on
  a rotation or resize (no `screenSize` in `configChanges`), so `ScrollKeep` saves the first
  section in view and its distance below the visible top (under the strip when one is
  pinned) and puts it back after the first layout. Nanaho stands in the side column below
  the tallest stage (232 dp), her slip keeps 140 dp above her chin (a taller line
  runs down in front of her) and stops 16 dp right of the controls; a window too short for
  a 180 dp figure there loses her, never the preview (`MascotLayout`).
- **Timer look** (per surface: floating / full screen): the eight timer
  faces (names only), digit and background swatches (built-in, presets,
  2D HSV custom color picker in `SetupColor.kt` with hue bar, live swatch,
  editable hex, contrast readout, and two-column landscape layout), an
  opacity slider for the floating timer (below 45 % the digits draw outlined;
  100 % = the built-in ground; on Android 12+ while locked, capped at the
  system's `maximumObscuringOpacityForTouch` limit with a hint line, keeping
  any higher saved opacity intact and matching the live overlay's ground alpha
  compensation) and a reset. A drag or an open
  colour picker shows in the preview and on a running overlay
  (`OverlayLookBus.draft`, at most once a frame) without storing; a release
  persists through `ConfigStore` and bumps `OverlayLookBus`, which the overlay
  re-reads, and a cancelled edit puts the stored look back. Every slider, the
  colour picker and the position map share one rule (`LiveDrag.kt`): only a real lift
  counts, at the lift's own place; a cancelled touch, a lost window focus, a paused
  screen or a closed editor puts the old value back on the page and on the running
  overlay. On a keyboard Right / Left move a focused slider
  one step (turned round in right-to-left), Page Up / Page Down ten, Home / End
  to the limits, each from the step shown and stored at once; Up / Down stay
  the focus's. Escape is Back in every menu, sheet and dialog, on the full-screen
  timer and in practice; a text field being edited takes its own first.
  Accessibility steps store as before. Only a deliberate pull on the handle or header
  dismisses a sheet by dragging. The body owns touch and mouse drags even at
  the ends of its scroll. The next press stops any fling and reaches its control. A note that a
  drag changes has the room of its longer words from the start, so the
  slider stays under the finger; every slider's thumb keeps its drag from
  the Back gesture (`ownsEdgeDrag`), the rest of the edge stays
  Back's.
- **Advanced mode**: up to six offset rows (`SessionTimeline.MAX_OFFSETS`),
  add / remove, each with its live seconds readout. Each field asks for the
  number pad (`KeyboardType.Number`, whole milliseconds); a +/- toggle
  beside it flips the sign, since many number pads have no minus key (a
  48 dp target read as "Sign of offset N" with its Negative / Positive
  state; it leaves the field focused, and on an empty row it types a lone
  minus and focuses the field, not flagged until the field loses focus).
  On narrow screens at large font scales the readout drops under the field
  so the sign stays in view. Every edit publishes the
  *effective* list (empty = advanced off) to `OverlayOffsetsBus`; an
  unparseable row publishes nothing (the overlay keeps its last good
  readout) and blocks Start, while the other settings are still stored
  with the last stored offsets; unsaved rows survive recreation, and beside
  a refused one the preview keeps what the running overlay shows. The saved
  config is the source of truth at every start. Readout
  placement (auto / below / sides) and offset tags (off by default) are
  shared settings, persisted and pushed to the overlay through
  `OverlayLookBus`.
- **Sync Region** picker (`SyncRegion.kt`): manual NTP pool override for VPN
  / travel cases, an immediate re-sync on change, NTP-pool-only (timer math
  always uses the real OS time zone).
- **Status body and actions**: the sync state in words (UNSYNCED says the
  timer keeps retrying), Start / Stop floating timer, Re-sync (fixed width;
  its outcome shows for a few seconds), Open Fullscreen Timer.
- **Floating timer position**: the lock switch (locked by default: touches
  pass through to the game) and Reset position, mirrored with the overlay
  notification's actions through `OverlayPositionBus`.
- **Battle practice** card (opens `PracticeActivity`) and the **Manual
  calibration** card (collapsible, default 0, 5 ms steps, +-1 s; live on
  `SharedRemoteClock`, persisted on release, no device-specific seed).
- **Rhythm aids** card (`SetupRhythm.kt`, see **Rhythm aids** below), in the
  desktop order between the Display card and the status body.
- **Nanaho** (`mascot/`): the live figure
  in the setup screen's corner, drawn by one `Canvas.drawVertices` view on her
  own 60 fps Choreographer grid. She stays visible and free to speak while
  the overlay runs, and pauses when the setup screen is hidden.
  The guide and corner read the saved show setting before loading
  the figure and share a single decode. Enabling her later loads it
  on demand. A start call checks the pause flag and live overlay at
  its deadline, including before the next frame after ON_STOP.
  Her header button shows / hides her. `-Pnanaho.noMascot` builds without her
  assets (her `assets/mascot` is 7,661,956 B in the APK). She guides the
  first-run wizard (*Setup wizard* below). Besides her lines on a tap she greets once a launch
  by the hour, plays a line's short cue, and says the start call at the real
  battle start (never while the overlay or the fullscreen timer is up) and in
  practice. Debug builds take `--ez mascotShown true|false` on `MainActivity`
  and log each clip they start under the `NanahoVoice` logcat tag.

Layout: one column up to 680 dp, wider padding from 600 dp. Rows switch
from side by side to stacked by their content's intrinsic width (labels
never break mid-word at font scale 2.0 on a 344 dp cover screen); the
content pads itself by the safe-drawing insets (bars, display cutout,
keyboard) and a scrim keeps the status bar readable over scrolled content.
Motion (expand / collapse, state changes, the theme cross-fade) uses the
system animator scale as it is now, so "Remove animations" turns it off, also
when it changes while the page waits (`rememberSystemMotion`). Accessibility:
every switch reads its label and state, every tap target is at least
48 dp, the cards carry heading semantics. TalkBack reaches every control
under Nanaho whole: her canvas has no semantics node and her own node (her
label, a click taps her head) is the lowest node of the page's scroll
content, read after the page. Hardware keyboard (ChromeOS, DeX, a tablet's
keyboard): Enter or numpad Enter starts the floating timer and Escape stops
it while the page itself has focus, never from a focused field, button or
switch, an open menu or the wizard, as on the desktop and the Mac; after a
touch, Android spends the first navigation key on leaving touch mode. A
mouse over a button, switch row, picker, segment or colour swatch shows the
same state layer as its keyboard focus and press.

A keyboard ring shows only after a key that moves the focus. Any touch,
click or wheel ends it, in every window: a dialog, a sheet and a menu watch
their whole window, the scrim included. The start button at the bottom
always has its words: the bar grows with the text size, and the page's end
and Nanaho follow its height.

Cost: the screen's live text follows the setup live rate (below), and the
preview collects the clock only while the screen is started. The UI
faces add about 1.3 MB to the release APK.

### Setup wizard

A first-run wizard in Compose (`wizard/`, her figure in `mascot/GuideStage.kt`
and `mascot/GuideFigure.kt`), the same walk as the desktop and browser apps.

- **Flows:** new users walk welcome, battle, sync, surface, look, offsets,
  rhythm, done; upgraders from 1.2.x walk what's new, look, rhythm, done.
  `ConfigStore.load` decides once, before any new setting is written, and stores
  `wizardSeen` / `wizardUpgrade`; `MainActivity` opens it on a fresh
  creation once per version. Closing it any way (Skip, system Back on the
  first page, Done, Start) stores the version (Back elsewhere is the
  previous page); the button after manual calibration reopens the full walk
  and gets the focus back on close.
- **Pages** reuse the setup screen's controls, and every control writes
  through `SetupState` (so `ConfigStore` and the live buses) at once. The
  surface step is the overlay / fullscreen choice; the overlay permission
  prompt comes with Start on the done page. While the number pad is open,
  the guide gives the page the footer's space and, on short screens, the
  top bar's space too. Both return when the keyboard closes. At large text
  sizes the Skip button can take its own line and languages stack to keep
  each name intact. The welcome card measures the available width before
  laying out the theme names, so they can stack on the first frame.
  The time editor scrolls its AM / PM switch into view with the digits
  when they stack. `MainActivity` uses `adjustResize` to keep both fields
  above the keyboard when focus advances to minutes on Android 10.
- **Preview** follows the surface, look and rhythm controls inside the
  scrolling page, clear of the header and navigation. The offsets page
  keeps its per-row readouts and adds the strip only after scrolling down
  to edit enabled offsets.
- **Her guide:** the line types at 25 ms a character (whole with animations
  off, a press shows the rest); the step's staging record is
  `staging.json` `lines[lineKey]`. Only the welcome line has a voice cue; the
  other steps are typed text, and there is no replay button. The typing waits
  for her figure (at most 200 ms), so no step starts with its whole text. She stacks
  above the page on phones and stands beside it on wide windows; she steps
  only while the screen is started and focused.
- **Cost**: each step stages a motion on her 60 fps grid while visible;
  when she is hidden or the app is in the background, the wizard draws no
  frames. After a close, nothing of the wizard is left.

### Overlay mode

Overlay mode is intentionally minimal:

- **Solid** rectangular box (matches the Windows floating timer shape) with
  no hardcoded border. Background is `@color/overlay_box` = `#FF0B0E15`
  (near-black neutral), fully opaque - no transparency (the built-in look; a
  custom look can set its own colour and opacity, see **Looks** below).
- Tight padding: 8 dp horizontal, 3 dp vertical, so the box hugs the
  digits with no extra air gap
- Placed by orientation (see **Position, drag, lock, in-game pad**
  below): top centre in portrait, over the game's clock strip in landscape
- 22 sp Inter Bold timer text
- Timer text only - no phase label, no sync badge, no progress bar
- Tabular-digit Inter Bold so digits never shift sideways
- `OverlayService` returns `START_REDELIVER_INTENT` and every start reads
  the saved battle time, offsets and the system zone, so a restart after
  process death resumes on the user's latest choice (never the launch-time
  values, never the default battle)
- The service registers `ACTION_TIMEZONE_CHANGED` so a mid-session zone
  change (traveller, DST, OS settings edit) rebuilds the `SessionTimeline`
  against the new zone without restarting the overlay. The
  `FullscreenTimerActivity` path does the same.
- With the display off (`ACTION_SCREEN_OFF`, seeded from
  `PowerManager.isInteractive`) the overlay takes no frames and its cues stop
  (a phone locked with music playing keeps the CPU awake); `ACTION_SCREEN_ON`
  renders the current grid frame at once, then follows the clock again. The
  service, its notification and the battle stay.
- The service watches the overlay app-op (`AppOpsManager.startWatchingMode` on
  `OPSTR_SYSTEM_ALERT_WINDOW`) and stops itself when "Display over other apps"
  is turned off while it runs: the system hides the box without telling it.
- The service is a user of the shared clock from creation to destruction
  (`ClockSeed.users`), like every started Activity: the NTP driver runs only
  while one exists and stops 10 s after the last
  (`docs/sync-architecture.md` 2.1).

**Looks.** `LiveLook.resolve` turns the stored `ConfigStore`
look (`look.*`) through the core `resolve_look` into what the overlay and
fullscreen paint: one of the eight timer faces (`TimerTypefaces`, the seven
non-Inter digit subsets from `assets/fonts/ttf` bundled as resources and
loaded lazily), digit and ground colour, opacity, and a halo outline below
the core 45 % threshold. With custom digits the colons, offset readouts and
offset tags are the digit colour mixed with the opaque ground at 72 / 78 /
62 % (the desktop `lookVars` rule). Every field unset keeps the 1.2.x colours
and Inter. Every look is boxed by its digits' ink (`TimerInk.kt`, the
`assets/fonts/timer-metrics.json` table): `TimerLabelView` measures to the
ink box with an even margin of 0.2 em (vertical) / 0.26 em (horizontal) of
the timer size, so every face sits centred (no face's tall ascent or missing
descent shows), the offset rail sits 0.36 em of the offset size under the
digits, and the fullscreen digits fill the window width (24dp per side,
capped at half the height). Per frame nothing is
allocated, changed frames included: `SessionTimeline.render` copies the
readout into a reused `CharArray` (`frameChars` / `frameTextLength`;
`frameText` builds a String only when read) and `TimerLabelView` (the
readout of both surfaces, a `TextView`) takes it through
`setText(char[], int, int)`, which keeps no copy. A colon-tinted look draws
its line in `TimerLabelView.onDraw` with the calls `TextLine` makes for a
span-coloured line (`drawTextRun` / `getRunAdvance`, whole-line context,
the layout's own line start), so it renders pixel for pixel what a
span-coloured `SpannableString` renders, with 0 B allocated per changed
frame (built-in and tinted, overlay and fullscreen).
The monospaced faces (Atkinson, B612, JetBrains, Overpass) tuck their
colons like the desktop `surface.css` `.ts-c` (0.9 em, lifted 0.04 em,
-0.12 em each side; B612 -0.3 em on the right only), converted to the
digits' em in `TimerLabelView.ColonStyle.forFace`: `onDraw` draws the
colon at the smaller size, raised, with the margins, and `onMeasure` /
`contentWidth` (the fullscreen fit) measure the tucked line. The other
faces and the built-in look keep the face's own colon.

**Offsets.** `OffsetReadouts` draws up to six readouts like the
desktop `packages/shared/src/surface/TimerSurfaceView.tsx`
(`ui/src/components/TimerSurface.ts`): a rail under the digits (up to three in one
row, four to six in two rows of ceil(n/2)) or two side columns (layout
`sides`), with `+Ns` tags in the body face when the core
`offset_tags_visible` says so. One or two readouts below the digits are the
1.2.x corners. `OverlayHudView.onMeasure` widens the box to the rail's natural
width so tagged rows are never clipped, and `OverlayFit` / `OverlayBox`
(`OverlayFit.kt`) caps the rendered scale cleanly against the screen's travel
bounds so narrow phones (such as 360 dp devices with 6 side or rail offsets at
high scale) never clip or overflow the overlay window, sharing the exact same
fitted pixel box with `OverlayPlacement` and the setup position map. A reconfigure reuses the value and
tag views, so `configure` detaches every one of them from its old parent and
sets each one's visibility. The live surfaces never mirror: the overlay box,
every `OffsetReadouts` container, the fullscreen root and `TimerLabelView`
(layout and text direction) are pinned LTR, so under an RTL system language
readout 1 stays on the left and the digits read left to right, as on the
desktop and in 1.2.x.

**Position, drag, lock, in-game pad (2.0.0).** One saved position per
orientation: top-centre shares (0..10000) of the usable area (`areaW x areaH`,
display minus cutout) in `overlayPosition.portrait.x/.y` and
`overlayPosition.landscape.x/.y` (`ConfigStore.overlayPosition(landscape)`),
mapped through the core `position_to_px` / `position_from_px` (with `box = 0`)
and `clamp_axis_px` by `OverlayPlacement` (shared by the service, its pad and
the setup card). Clamping happens only when drawing and never changes the saved
place, so size, font, ms, offset and aid edits grow the box evenly sideways and
downward only. The travel area is the whole display minus the display cutout's
safe insets (`PlacementScreen`): the game runs immersive, so the status-bar
strip is where its clock is, and a locked box (`FLAG_NOT_TOUCHABLE`) takes no
touch there. While our own full-screen `MainActivity` is resumed, top-resumed (not in
Recents), not in multi-window/PiP, and no software keyboard (IME) is open on
Android 14+ (API 34+, `OverlayEditHostBus`), `OverlayService` draws inside a
**single** constant-bounds horizontal strip window (`NanahoStage`, no proxy
window): locked keeps `FLAG_NOT_TOUCHABLE` at the `<= 0.8` system alpha limit,
while unlocked clears `FLAG_NOT_TOUCHABLE` (true `1.0` window alpha) and uses
`AttachedSurfaceControl.setTouchableRegion` to limit touches strictly to the
timer box rectangle so live size/font/ms/offset/aid edits render in one buffer
with zero WindowManager move. Leaving full-screen Setup (switching to a game or
other app, opening Recents, entering split screen, opening the IME, or entering
Practice) hands off atomically to the tight hugging window (`com.allbtimer.overlay`,
`TOP|LEFT`, explicit pixel bounds) via `SurfaceSyncGroup` (API 34+, attaching the
new window empty until its first frame commits, then flipping both surfaces in
one transaction with a bounded fallback) so every frame draws exactly one timer
with zero blank frame and zero opacity flash. Over games (and on Android 8–13 /
API 26–33, which always use the tight window without a stage), narrower natural
digit rollovers (`100:00:00 -> 99:59:59`) re-centre inside the existing wider
tight window without swapping or resizing until the next real change; a growing
box updates the one tight window in one step.

The tight window, stage and toolbar all disable WindowManager move animations
when their layout parameters are created, including those reused for handoffs.
`windowAnimations = 0` alone still allows a slide when a resize changes the
origin, even when only the toolbar's coordinate text changes width. Use
`setCanPlayMoveAnimation(false)` on API 34+. On API 26–33 the service tries
the equivalent non-SDK flag on its own parameters and keeps the platform
default if the fields are inaccessible.

Live system `fontScale` and `densityDpi` changes refresh SP/density metrics on
the running timer and toolbar immediately. With no saved position, landscape
centres the box horizontally in the usable area with its top at 0.8 % of the
usable height (`LANDSCAPE_TOP_PERMILLE = 8`, independent of box height) and
portrait keeps top centre at `max(top cutout, 12 dp, status bar)`, so a drag on
the setup screen stays clear of the shade; unlocking never moves the box. A
pixel origin round-trips exactly through the fractions for any usable span up
to 10,000 px, so a 1 px nudge always lands 1 px away. Lock defaults to ON,
which is 1.2.x exactly. Unlocked, dragging past touch slop moves the box by
exact deltas (clamped, saved where the finger lifts for the current orientation;
a cancelled drag goes back), while a tap on the timer without dragging hides or
shows the toolbar without moving the box (persisted in
`ConfigStore.overlayPadHidden` while unlocked across resizes, rotations and
restarts; unlocking always shows the toolbar again). The toolbar
(`OverlayNudgePad`, a second overlay window titled `NanahoPad` with
`windowAnimations = 0`, explicit pixel width and height from one final
measurement so WindowManager never re-wraps it onto the digits, completely
removed from `WindowManager` when hidden or locked so touches reach the window
below) sits under the box, above it when there is no room, or beside a box too
tall for either (re-measuring narrower against the side room when needed),
always clear of the box where the system puts it over an app that shows its
navigation bar (`OverlayPlacement.padOrigin`): four arrows (a tap = 1 px, a
hold repeats after 400 ms at 1, then 5, then 10 px per frame), minus and plus
(1 % per step from 50 to 300 %, repeating after 400 ms, sent live to the setup
slider and preview through `OverlayScaleBus` and saved once at press end), Centre
horizontally (X anchor to 5,000, Y unchanged), Reset position (orientation
default), the live "X, Y" and a lock button (48 dp touch targets, laying out in
1, 2, or 3 rows so narrow screens and large text stay clear and unclipped); it
is removed on lock, hide, stop and destroy. An arrow hold
moves the box on every step and stores the place once, when the press ends
(lift, cancel, the arrow disabled at the end of travel), or on lock, a turn
or stop; the setup card's arrows do the same, and its map drag is stored on a lift
only, both moving a running overlay through `OverlayPositionBus.draft` and never storing on each of a hold's up to 60 steps a
second. Rotation
re-reads the new orientation's slot, and so does every change of the
default display (`DisplayManager.DisplayListener`): turning between landscape and reverse
landscape is no configuration change, yet it moves the cutout and a side navigation bar to
the other edge. Only a real geometry change acts (size, rotation, cutout, status bar, a
side navigation bar): a display change also fires on a refresh-rate switch, which leaves a
drag and the box alone, and a rotation's two callbacks re-place once. The screen is read
once per gesture (a drag's start, a pad press), never per drag step or hold step. On every API level a visible
navigation bar on the left (reverse landscape) moves an overlay's layout
origin to its edge, so screen positions are converted (R+: the
navigation-bar inset; before R: `legacyLayoutOriginX`). Over an immersive
app the box reaches every corner of the display minus the cutout (y 0 in
landscape included, in both landscape rotations with gesture or three-button
navigation); over an app that shows its bars the window manager keeps the
box off a visible navigation bar (the stored place is unchanged and applies
again once the bars hide). The notification carries **Unlock to move** /
**Lock position** and **Reset position** (the current orientation's
default). The setup card ("Floating timer position") edits either
orientation: a Landscape | Portrait switch, a map of that screen to scale
(tap or drag to place), the same four-way pad, X / Y fields with their
valid range (a value moves and is stored when the edit ends, on Done or
when focus leaves the field, and Escape puts the old value back; the arrows,
Centre and the other field act on the place stored now, so also on a value
their own tap just saved; out-of-range or empty input shows the field
error, moves nothing and goes back to the box's value; the message scrolls into view
with its field, as an offset's does), Centre
horizontally and Reset (per orientation). The card follows the display's
rotation as well as the configuration (a turn to reverse landscape is no
configuration change but moves the cutout to the other edge). A running
overlay in the edited orientation moves with every edit and publishes its
place and box size on `OverlayPositionBus.live`, so the numbers follow a
drag; for the orientation the device is not in, the card predicts the
screen (sizes swapped, the cutout turned a quarter from the natural
orientation: a phone's landscape is taken as rotation 90, notch on the
left). The stored fractions are of the travel area, which follows the
notch, so they place the box at the same spot in either landscape; only the
card's pixel numbers assume rotation 90. In reverse landscape (rotation 270)
the same place shows exactly the notch's safe inset further left on screen
(x - inset, y unchanged): for example, with a 128 px cutout inset, a
saved left edge sits at x 128 in landscape and x 0 in reverse landscape. Which landscape the game
will use is unknown until the device turns, so the card does not guess;
while the device is in either landscape the card reads the real screen and
its numbers are exact. Setup edits and a practice move (the landscape slot)
signal `OverlayPositionBus.positionGeneration`, so a running service reads
the saved fractions again. On Android 12+ while locked (`FLAG_NOT_TOUCHABLE`),
`OverlayService` applies the system's `InputManager.maximumObscuringOpacityForTouch`
window alpha cap (default 0.8) and `OverlayOpacity` compensates the ground
buffer alpha (`effective / windowAlpha`) so 0..80 % reads accurately without
double-darkening; digits remain subject to the 0.8 window cap while locked,
and locking/unlocking updates the live overlay and Look slider cap immediately.
The setup preview always draws the chosen look without the window alpha. Applying
that alpha to the view would rasterize it before enlargement.

### Full-screen mode

- Landscape orientation, pure stand-clock (no tap-to-reveal toolbar or auto-dim)
- Keeps the screen awake via `WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON`
  and applies Android 15+ display-cutout safe padding
- Timer text only
- Monospaced digits
- The same looks and up to six offsets as the overlay (`FullscreenFace`):
  a rail along the bottom edge, the 1.2.x corners for one or two, or
  columns at the side edges; a two-row rail lowers the height cap so the
  centred digits stay clear, and with a note lane the centred box (digits
  plus lane) also fits clear of a one-row rail (a split-screen height). The window is opaque, so a see-through ground
  is composited over black.

### Rhythm aids

Cues that help a team act inside the same agreed window (core spec
`docs/core-contracts.md` section 13, vectors `core/vectors/custom.json`).
Window Accent is on by default and every other aid is off; the aids combine
freely, and no aid moves the digits or the offsets.

- **Setup**: the Rhythm aids card ports the desktop RhythmCard: one row per
  aid (Window accent, Note highway, Closing brackets, Bounce dot, Beat
  pulse) with a switch and its own fields (colour swatches, opacity, note
  shape, judgement-bar side, lane, approach, size, start), the team target
  window (presets, From / To centiseconds and a picture of the window), the
  moving-aids frame rate (30 / 60 / display), the reduced-motion note with
  Keep motion anyway, and Reset. Enabled aids run every second in every phase
  (legacy mode/target slots are cleared into compatibility slots by the core).
  Slider fields and custom colours show on a running overlay while they move
  (`OverlayRhythmBus.draft`) and are stored on release. Window accent has no
  size when it tints the digits.
  `SetupState.editRhythm` runs the core sanitizer, stores
  `ConfigStore.rhythm` and publishes to `OverlayRhythmBus`; a running
  overlay applies it at once (resize + `updateViewLayout`), the fullscreen
  reads the pref at launch.
- **Target window** uses two fixed `:SS` fields for centiseconds 00-99.
  Enter or leaving a field saves a pair only when `Rhythm.windowGeometry`
  keeps both endpoints (30-990 ms apart, counting down across zero).
  Up / Down steps and wraps. Two digits that make a valid pair are saved at
  once; Escape only takes back digits that are not saved yet. Each field
  selects its digits on focus. The error appears below both fields in reserved
  space, and the last valid pair stays live while the draft is invalid.
  The guide's rhythm page holds the same control (`WindowSection`) as its first card.
- **Surfaces**: `CueView` sits over the overlay box (`OverlayHudView`, the
  last child) and over the fullscreen root (`FullscreenFace`). It plans with
  the core into a reused array (`Customization.Rhythm.CuePlan`) and reads
  the flat plan per frame through `CueTrack` (the core's own segment
  evaluation at fractional display ms; within half a unit of the core
  sample).
- **Frame host**: a Choreographer callback runs only while a translate /
  scale or opacity ramp is moving; otherwise one delayed wake at the next
  step change or plan expiry, so Window Accent alone wakes about twice a
  second and never runs a vsync loop. The moving-aids cap draws every m-th
  vsync counted from the contact (m = ceil(hz / cap - 0.1) when the display
  is over 1.1 x the cap, and only when that grid repeats each second within
  0.25 ms). The clock is the frame time mapped onto the elapsed-realtime
  base, `SharedRemoteClock.authoritativeUtcNsAt` plus the calibration,
  unsnapped. It re-anchors after every sync round. Enabled aids run every
  second in every phase regardless of sync state (ignoring the legacy
  sync-void flag); only visibility / hidden state pauses frame drawing.
  Animator scale 0 (Remove animations) turns the moving aids into the beat
  pulse unless Keep motion anyway is on.
- **Geometry** (the desktop `applyGeometry`): the gutter left of the
  digits (beat pulse outermost, then the bounce dot) starts at the box's own
  padding edge, a below-digits highway lane sits between the digits and the
  offset rail (`digits -> note highway -> offsets`, while an above-digits lane
  sits in the top padding), the accent and the brackets anchor on the seconds pair. The cue layer
  lies behind the digits. The highway runs between the outer digit edges. Notes
  and windows cross the judgement bar at constant speed and are clipped at both
  ends of the line. The stationary target, light and far fade stay outside that
  clip. The line and light share the target's device-pixel centre. Round the
  overhang on each side to at least one pixel. The preview and screen fit pass
  their final transforms to `CueView.projectLane` before drawing. The box grows by the room the aids need (Window
  Accent alone needs none), a large approach circle above and below and the
  brackets' way in on both sides included (1.2 em at 100 % travel, 0.25 em without milliseconds); the fullscreen fits the digits plus
  that room. An underline ends at most 0.14 em below the digits. The "digits" accent style tints the seconds in
  `TimerLabelView`. Glows use `setShadowLayer` on API 28+ and are left out
  before.
- **Cost**: a cue frame allocates nothing (plan reads without boxing, the
  attach state in a field). A moving aid redraws at the display rate while
  it moves; Window Accent alone wakes only at its steps. The aids add
  about 36 KB to the release APK.

### Battle practice

Use the core's timed tap count for the average and spread in reports and
history. A call that expires without a tap counts as one miss and contributes
no timing sample. A tap more than 250 ms off is far off (core-contracts 14.5):
judged and scored, not timed; the report shows its count after the strays
(`calls - taps - no tap - row resting`, 0 for a round stored before 2.0.0)
and hatches the histogram's two edge bins.

Practice is landscape only. `sensorLandscape` holds a phone in landscape.
Android 16 (target API 36) documents that it ignores orientation locks on large
screens (smallest width 600 dp and up),
and split screen and freeform windows take any shape, so a practice window taller
than wide gets one message over every screen (`practice_landscape_rotate`,
`PracticeActivity.portrait` from the root's laid-out size; a square is
landscape): no round starts, a running round takes no input, announces
nothing and stands still as behind the HOME box, and Back steps out.
The pages keep clear of a status bar that split screen shows; the window's
ground and the bar icons follow the theme, also while it is open.

`PracticeActivity` (landscape, opened from the setup screen's "Battle
practice" card) is a battle-like screen where a second is called and the
player taps a card inside their window. Every rule is the Rust core's
(`docs/core-contracts.md` section 14) through `Practice.kt` and the host
wrapper `PracticeRound.kt`: card stream, rings, the whole-row 4 s rest
(switchable off), calls, scoring, report, recommendations and the
distraction plan. The host follows spec 14.4: the wake loop polls at the
core's wake instant (`EV_WAKE`), never at "now"; a tap is judged at its
input event's own instant (`MotionEvent` time, uptime base, moved onto the
disciplined clock's monotonic base and read through
`SharedRemoteClock.authoritativeUtcNsAt`), and a `Behind` tap drains the
poll and retries. A judged tap drains at its own instant too, since the
last tap can finish the round immediately. End and see report processes
every due wake through the End action, leaving any open call uncounted.
Completion saves the report once, before the 900 ms Time banner. The
banner delays only the transition to the report.

Judging uses raw disciplined UTC. The voice gate also checks the real
battle phase on raw UTC, so manual calibration cannot move the start of
PREP. A pending start call follows the remaining countdown on every clock
correction, even with all rhythm aids off. The player checks eligibility
and raw round time both when opening the clip and immediately before
playback. It may start from 0 ms through 899 ms of Go. Once started, the
clip and subtitle pages follow the recording.

- **Scene**: the real battle's screen, in our own drawing. `practiceLayout`
  (`PracticeLayout.kt`) is the one rule for every place and text size, the
  same as on the other platforms: one 1334 x 750 canvas, centred, with only the
  court going to the edges. Taller screens keep the top row at the top and the
  hand at the bottom; on wider ones a cutout lies in the empty side margin and
  moves the canvas only when it is wider than that. Cards are never under
  48 dp, HOME takes its whole corner.
- **Court** (`PracticeCourt.kt`): the court, `assets/practice/court.webp`
  (copied with its notice by `copyPractice`), cropped as the game's camera
  frames it and decoded straight to the stage's pixels off the main thread, at
  most 1440 rows (`ImageDecoder` from API 28, `BitmapRegionDecoder` on 26-27).
  The pages show it plain; for the round a second copy has the darkening at the
  top and bottom baked in. Both are hardware bitmaps, freed when the field
  detaches.
- **HUD** (`PracticeHud.kt`): HOME, the two legions (fixed names, in the
  Japanese face in every language), the score bar with its seam, the battle
  clock (red beat below 03:00), the pill with the level and the time left, the
  last calls, the hits ring, the streak (the core's `EV_STREAK`, spec 14.9), the
  early / late bar, the CALL panel and the chat line that repeats it. MENU,
  AUTO, the emblem and the bottom signs are only drawn: no press, no focus,
  hidden from TalkBack. Only the pill and the subtitle make room for the
  player's timer, when it comes to rest and never mid-drag.
- **Hand and motion** (`PracticeCardArt.kt`, `PracticeHandMotion.kt`,
  `PracticeScene.kt`): faces, badges and rings are bitmaps made once per size. A
  press lights its card; after 233 ms the row goes dark and opens clockwise
  until the core says ready, the used card fades, the row closes and a new card
  rises into the last place. A ring on a card that counts more stands still.
  The score bar follows 500 ms after its figures. Everything is a pure function
  of the elapsed instant. What moves has a small view of its own
  (`PracticeStage`), so a frame repaints only that and allocates nothing.
  Distractions follow the core plan (at most 3 flashes per second). Reduced
  motion cuts the moves to their ends and turns flashes into soft fades.
- **HOME box** (`PracticeHomeBox.kt`): HOME, Back and Escape unfold the game's
  own dialog (keep playing, end with report, quit) over the darkened scene, and
  Back or Escape folds it again; a press beside it does nothing. It is part of
  the stage, no window. The round stands still behind it and goes on at once
  with Keep playing: `PracticeBattle`, the one clock that calls, taps, timer,
  aids and scene read, leaves the time out, and until then no loop, timer or
  frame runs. A tap made before HOME but delivered after it still counts. End
  and see report ends at the instant of HOME. CALL, the early / late bar and
  the subtitle fade out, the cards and HOME are out of reach, the start call and
  its subtitle stop for good. Closing announces only a still-open call. The
  player's timer lies above the darkened field and under the box, so it covers no
  answer; beside the box a drag still moves it. Before the box is up, a tap on it
  over HOME presses HOME.
- **HUD text** draws like the web: words in the rounded UI face of the app
  language (`UiFonts.typeface`, a platform `Typeface` built once per stack and
  weight), numbers in Inter Bold (the web's `.num`), at the web's sizes.
- **Accessibility**: TalkBack reads each card of the row on its own
  (`PracticeRowView`'s virtual nodes: "Card 2 of 5: wind, ring lit,
  resting"), left to right; activating one taps it. Every setup and
  practice switch is one labelled control (row and switch toggle together).
  Every number field takes a hardware keyboard: focus selects the value, so
  typing replaces it, and Enter or the number pad's Enter goes to the next
  field, or ends the edit in the last one.
- **Timer** is the battle overlay: the production
  `OverlayHudView` with the selected face, colours, scale, offsets and rhythm
  aids, drawn at the overlay's own size. `PracticeTimerBox` measures the
  whole surface, including the note lane, gutter and up to six tags, and
  scales it down only when it would not fit the stage. Its place is the battle
  overlay's: the saved landscape position, else the overlay's landscape
  default (centred horizontally, top at 0.8 % of the usable height), which may cover
  anything of the scene, as in battle. A move goes over the battle overlay's
  travel (the display minus the cutout) and stores the overlay's own fractions of it
  (`ConfigStore.setOverlayPosition(landscape = true)` plus
  `OverlayPositionBus.positionChanged()`), measured with the overlay's box
  (the HUD before the fit), so a place lands on the same pixels in practice
  and in battle and the setup card and a running overlay follow; the fitted
  box stays inside. Opening practice stores nothing. Its lock is
  the overlay's (`overlayLocked`, on the bus): locked, the box refuses every
  touch so the cards under it get it (battle's `FLAG_NOT_TOUCHABLE`);
  unlocked, it drags, a tap toggles the in-game `OverlayNudgePad` visibility
  (`View.GONE` when hidden so touches pass through to the cards below, without
  moving the timer; HOME remains reachable when the timer sits over HOME), and
  the pad (1 px arrows and 1 % size steps, hold repeats, Centre horizontally, Reset position,
  "X, Y", and a padlock) stores the position once per press. The
  round has no lock control of its own: the padlock on the pad, the setup page
  and the notification have it. The drag hint shows only in the countdown,
  while the timer is unlocked and never placed.
- **One timer in a round.** While a round is on the screen a running overlay
  hides its box and pad and renders nothing; its service, notification and the
  sync go on. The round holds `PracticeCover` with a coroutine of its own
  screen, so a report, Home, Recents, an upright window or a dead process ends
  it and the overlay is back, where practice may have moved it. The
  notification's lock and Reset position act on the practice timer meanwhile.
- **Practice timing** starts with a `PracticeBattle` origin before the first
  frame. The calibrated digits follow the shared frame grid. The overlay's
  `CueView` uses the unsnapped calibrated clock. Practice works offline. The cue
  layer wakes at rollover and resolves the new battle through the core,
  even when the 10 fps digits still show the previous battle.
- **Reduced motion** follows the practice switch once it was set, either
  way; until then Android's Remove animations. The scene, the HOME box and
  the timer receive the same value. The core replaces moving aids with Beat
  Pulse unless Keep motion anyway is on. That override affects only the
  timer aids. Neither setting changes the other.
- **Screens** (`PracticeScreens.kt`, `PracticeIntroDemo.kt`, Compose):
  introduction (4 steps; its timer pictures are the real overlay surface; step 2 loops a
  call answered with a Perfect every 3 s on the synced display clock, step 3
  the row resting after a tap every 5.6 s, one still each under reduced
  motion; a picture under the text, on narrow screens or at large text, is never
  taller than the room that scrolls), home (Start is the one full-width action with the best line
  under it; length 2 / 3 / 5 min, battle effects, card rest, target window,
  reduce motion, bold rings; Japanese and Chinese texts break only between
  phrases, `wizard/Phrases.kt`; in Japanese a number keeps the particle after
  it),
  the report (grade,
  score, average, steadiness, in window, counts, histogram, one-tap
  suggestions for calibration, Note highway and its approach, window width
  up to 200 ms and the next effects level) and the history (personal best
  per length, last 12 rounds). In landscape
  each report panel stays on screen at every phone and tablet size (640 x
  360 dp up, large text included): a panel whose content is taller scrolls
  inside its frame, fading at the bottom edge. One Activity
  holds every screen over the persistent field, and one scrim fades for
  every change, so no white or black frame
  shows between screens in light or dark system themes. The portrait
  setup screen and the landscape practice screen cross-fade on the turn
  (`ROTATION_ANIMATION_CROSSFADE`) instead of rotating through a black
  letterbox.
- **Storage**: `PracticeStore` (prefs file `nanaho_practice`), history of
  the last 200 rounds on the device only. The target window is the shared
  rhythm config's team window. Window and highway changes use
  `OverlayRhythmBus`, and calibration updates the shared clock immediately.
  The report shows the `before -> after` calibration change after clamping,
  persists `"Applied"` across History views, and provides one-tap **Undo**.
  On return, setup refreshes these settings and the saved position without
  replacing other edits.
- **Leaving practice** discards only an unfinished round. The timer
  collector, cue wakes and scene frames stop on exit. Frame pacing is a
  `Choreographer` loop at 60 fps for moving parts and 30 fps for ring
  breathing alone; when nothing moves it sleeps to the next change. The
  digits stay on the frame grid at the user's fps. No vibration.

## Localization

The header's language menu writes the chosen BCP-47 tag through
`AppCompatDelegate.setApplicationLocales(LocaleListCompat.forLanguageTags(...))`.
The activity handles the configuration change in place and reads the
matching `values-*/strings.xml`. The app also stores the tag in
SharedPreferences (`nanaho_timer`) so a
second launch restores the choice even before Android's per-app language
pref is consulted. `NanahoApplication` applies the stored language and theme at
process start, so an activity restored first (practice, the fullscreen timer) or
the overlay service has them without the setup screen. On Android 13+ the system
keeps the language: the stored tag is offered to it once, right after the
application's `onCreate`, when the first activity is attached and can follow.

`res/xml/locales_config.xml` is referenced from the manifest as
`android:localeConfig="@xml/locales_config"` so the system-level
per-app-language UI also lists these four locales.

The menu always lists all four languages: an `AutoCompleteTextView` (the
1.2.0 picker) filtered its options on the displayed text, so after picking
`繁體中文` it showed only that one option.

## Theme / dark mode

The header and wizard share `ThemeSwitch.kt`. System (monitor) comes
first, followed by Light (sun) and Dark (moon). The header names the
options for screen readers and on long press. The wizard shows the names
beside the icons. The app saves `themeMode` in `nanaho_timer` and applies it
via `AppCompatDelegate.setDefaultNightMode(...)`, at process start
(`NanahoApplication`) and on every switch; `MainActivity` handles the
`uiMode` change itself, so the screen repaints in place and the setup
colours (`SetupTheme.kt`: `SetupLight` / `SetupDark`) switch with one
cross-fade. Each snapshot starts opaque on its first draw, even during
another fade. The window background and the bar icon colours follow the
same choice. Default is `system`.

## Sync Model

Start works on the device clock while SEARCHING. HOLDOVER takes precedence
over a previous successful manual check, including immediately after wake.

The Android app uses one shared remote clock for the setup screen, the
overlay timer, and the full-screen timer. The visible timer is snapped to
10 ms steps. Since v2.0.0 every sync rule runs in the shared Rust core
(`nanaho_core::sync`, spec `docs/core-contracts.md` section 10) through the
JNI binding: `SyncEngine.kt` wraps the engine, `SyncDriver.kt` is the I/O
driver (matching the desktop `desktop/src-tauri/src/sync_driver.rs`):

- One driver thread (`nanaho-sync`) alone calls the engine's `poll` /
  `onReply` / `onNoReply` under the engine lock, waiting until the engine's
  deadline (at most 60 s) or a wake. Probes run on a bounded pool
  (`nanaho-ntp`, 16 threads): one datagram per engine Send, addresses cached
  per host, the last answering address first, a local send failure falls
  through to the next address, a silent Send moves the next one to the other
  address family, the cache is re-resolved only after a resolve error or once
  every address went silent, and a Send that cannot leave within 500 ms of
  its poll is reported as no reply (also what a saturated pool degrades to).
- The render path never touches the engine: `SharedRemoteClock` republishes
  an immutable `ClockModel` (core `ClockModel`) after the warm-start seed and
  after every round, and each read is one primitive JNI call
  (`NanahoCore.clockUtcNs`) on `SystemClock.elapsedRealtimeNanos()`.
- Lifecycle: `ClockSeed` registers one application-context receiver.
  `ACTION_TIMEZONE_CHANGED` refreshes the cold-start pool (`setTimeZone`).
  `ACTION_SCREEN_ON` wakes the driver (its wait does not count deep sleep, so
  an overdue round starts at once) and, when the clock is HOLDOVER, requests
  a manual round. Before every poll the driver runs `SleepWatch`
  (`elapsedRealtimeNanos` against `uptimeMillis`): a deep sleep of 1 s or more
  goes to `engine.onResume`, which reads HOLDOVER with the sleep in the bound
  and queues a round at once (core-contracts 10.1); a glance at a freshly
  synced phone with no deep sleep costs nothing.
- Warm-start cache: same prefs keys as 1.2.x, now written as `Long` raw
  IEEE bits (doubles; the cache offset is the wall-clock offset, which can be
  hours). 1.2.x `Float` values still load.
- One `NanahoSync` logcat line per round (kind, pool, state, uncertainty,
  accepted servers, residual).

Pools, round kinds, cadence and courtesy limits are core rules. Full contract:
[`docs/sync-architecture.md`](sync-architecture.md).

## Render / sync performance (overlay smoothness)

These are Android-only implementation details - none of them change the
cross-platform sync **contract** (server list, thresholds, cadence,
accuracy are all untouched). They exist because Android was the only
platform that exhibited a periodic 100-500 ms overlay "freeze" during NTP
bursts (worse at high uncertainty, when sync runs every 15 s with larger
bursts against the widened pool). Windows and iOS never showed it because
they drive their render clock on a thread physically separate from their
sync workers.

- **Dedicated clock-tick thread.** `SharedRemoteClock` runs `tickLoop()`
  on its own private single-thread dispatcher (`nanaho-clock-tick`,
  `THREAD_PRIORITY_DISPLAY`), **not** the shared kotlinx
  `Dispatchers.Default`/`IO` pool. On the shared pool the tick
  continuation could queue behind the sync loop's blocking socket probes
  and stall the published clock for a visible beat; a private thread never
  queues behind sync (the sync driver and its probes have their own
  threads). The only remaining all-thread stall is an ART GC pause,
  addressed next. Each wake sleeps to its frame start counted from the
  clock read (`GridTicker`, given the `elapsedRealtimeNanos` stamp the read
  was taken at), so publishing never pushes a wake late.
- **Setup live rate.** The setup screen's live text follows the Windows /
  Apple rule (`setupClockSource`): the overlay rate while its window has
  focus, 1 Hz (`SharedRemoteClock.setupNowUtcMs`, the same tick loop) when
  visible but unfocused (split screen with the game focused), nothing while
  unfocused with the overlay up, and nothing when hidden. Unfocused, the
  preview's rhythm aids rest as a still picture, drawn with each of those
  frames at the middle of the target window, so every aid that is on is seen.
- **One seed for every surface.** `ClockSeed.seed` applies the warm-start
  cache, sync region, calibration lead and frame rate from the saved prefs
  for the setup screen, the overlay service and the fullscreen timer, so
  whichever surface Android restores first after killing the process runs
  with the user's settings.
- **Render change-detection (both live-timer surfaces).** Only real
  changes reach the views (`TextView.setText` re-measures/invalidates even
  for an identical value). The main readout uses the timeline's own check
  (`SessionTimeline.render` returns true when the readout bytes changed);
  the live show-ms / battle-time edits re-render through the same timeline
  (`OverlayService.renderTimerNow`) so the check stays in step with the
  label. The offset "SS" readouts change only once per second and are
  compared by identity (static "00".."99" table), so ~9 of every 10 offset
  re-renders are skipped on both surfaces.
- **One disciplined-clock read per tick.** `tickLoop()` reads
  `authoritativeUtcNs()` once and feeds both the published display value and
  the frame-delay/centisecond base from it through the pure file-level
  `displayUtcMs(rawUtcNs, displayLeadMs)` (the core `display_utc_ms`: floor
  ns to ms, add the lead, centisecond snap, so a negative reading floors like
  every host; also used by `currentDisplayUtcMs()`). The read takes no lock
  (an immutable model reference), and one read keeps boundary delay and
  published value mutually consistent. Matches Apple's single-read tick loop.

## Emulator Note

The Android Studio emulator display path adds its own rendering latency,
and its user-mode (slirp) networking inflates NTP uncertainty. Manual
calibration (the signed ms nudge setting) covers the display lag on any
device - set it yourself if your emulator looks late. The calibration
defaults to 0 everywhere and there is no emulator detection. Do not treat
the emulator as authoritative for cross-device sync quality - use a
physical device.

## Build Requirements

- **JDK 17** (any JDK from 17 to 23 works; 17 is recommended). AGP 8.7.3
  needs JDK 17+ and Gradle 8.10.2 cannot run on JDK 24+, so the JBR 25
  bundled with current Android Studio does not work. Install a separate
  JDK 17 (for example Eclipse Temurin 17, or `brew install openjdk@17` on
  macOS) and point both `JAVA_HOME` and Android Studio's Gradle JDK at it.
- **Android SDK** with `platforms;android-36`, `build-tools;34.0.0` and
  `platform-tools` (Android Studio > Settings > Languages & Frameworks >
  Android SDK, or `sdkmanager` from *Android SDK Command-line Tools*).
  compileSdk 36 is past AGP 8.7.3's API-35 ceiling on purpose;
  `android.suppressUnsupportedCompileSdk=36` in `gradle.properties` accepts
  it. No CMake is needed.
- **Rust core.** The timer rules live in the shared Rust crate under
  [`core/`](../core) and ship as `libnanaho_jni.so` (arm64-v8a,
  armeabi-v7a, x86, x86_64). Install the NDK, [rustup](https://rustup.rs) (the
  toolchain version is pinned by `core/rust-toolchain.toml` and installs
  itself on first use), the Android targets and cargo-ndk:

  ```bash
  sdkmanager "ndk;27.2.12479018"
  rustup toolchain install 1.100.1 --profile minimal
  rustup target add --toolchain 1.100.1 aarch64-linux-android armv7-linux-androideabi i686-linux-android x86_64-linux-android
  cargo install cargo-ndk --version 4.1.2 --locked
  ```

  The Gradle build runs cargo-ndk itself (task `cargoNdkBuild`) before the
  native libraries are packaged, calling `~/.cargo/bin/cargo` (set
  `CARGO_HOME` if yours lives elsewhere). `cargoNdkBuild` also checks every
  packaged library with the NDK's `llvm-nm`, and fails if a symbol is left
  unresolved or if any of the four ABIs is missing.

Default SDK locations:

| OS | SDK path |
|---|---|
| macOS | `~/Library/Android/sdk` |
| Linux | `~/Android/Sdk` |
| Windows | `%LOCALAPPDATA%\Android\Sdk` (`C:\Users\<you>\AppData\Local\Android\Sdk`) |

## Open In Android Studio

1. Choose **Open** and select [`mobile/android`](../mobile/android).
2. If Android Studio asks for an SDK, use the path from the table above. It
   writes `mobile/android/local.properties` (`sdk.dir=...`, gitignored).
3. Under **Settings > Build, Execution, Deployment > Build Tools > Gradle >
   Gradle JDK**, select your JDK 17, not the bundled JBR.
4. Wait for Gradle sync to finish. Decline the AGP Upgrade Assistant: AGP 9
   needs Gradle 9 + Kotlin 2.x, and this project pins Kotlin 1.9.25 with
   Compose Compiler 1.5.15.

## Build From Terminal

macOS / Linux, from the project root:

```bash
export JAVA_HOME="$(/usr/libexec/java_home -F -v 17)"   # Linux: e.g. /usr/lib/jvm/java-17-openjdk-amd64
export ANDROID_HOME="$HOME/Library/Android/sdk"      # Linux: $HOME/Android/Sdk
cd mobile/android
chmod +x gradlew                                     # only if your checkout lost the executable bit
./gradlew assembleDebug
./gradlew assembleRelease
```

Windows (PowerShell), from the project root:

```powershell
$env:JAVA_HOME='C:\Program Files\Eclipse Adoptium\jdk-17.0.x-hotspot'   # your JDK 17 install
$env:ANDROID_HOME="$env:LOCALAPPDATA\Android\Sdk"
$env:ANDROID_SDK_ROOT=$env:ANDROID_HOME
cd mobile\android
.\gradlew.bat assembleDebug
.\gradlew.bat assembleRelease
```

Outputs land in `mobile/android/app/build/outputs/apk/`:
`debug/app-debug.apk`, and `release/app-release.apk` when a signing
keystore is configured (otherwise `release/app-release-unsigned.apk`, which
Android refuses to install until it is signed). The R8-minified release build
is about 16.4 MB (including bundled mascot voice/figure, UI fonts, and
`libnanaho_jni.so` at 63-102 KB per ABI).

To sign release builds, create your own keystore and a
`mobile/android/keystore.properties` (both gitignored):

```properties
storeFile=release.keystore
storePassword=...
keyAlias=...
keyPassword=...
```

`storeFile` resolves relative to `mobile/android/`. An APK signed with your
key cannot update an install of the official release APK (or a build signed
with any other key); uninstall that first.

## Install On A Device

Enable USB debugging on the phone, then (with `platform-tools` on `PATH`):

```bash
adb devices
adb install -r mobile/android/app/build/outputs/apk/debug/app-debug.apk
```

Debug builds are signed with the building machine's own debug key
(`~/.android/debug.keystore`, Windows `%USERPROFILE%\.android\debug.keystore`),
so a debug build from another machine, or a release build, blocks the
update with `INSTALL_FAILED_UPDATE_INCOMPATIBLE`. Run
`adb uninstall com.allbtimer.overlay` first (this clears the app's
settings).

## First-Run Steps

1. Open **Nanaho Timer**.
2. (Optional) Tap the top-right globe to change the language.
3. (Optional) Tap the top-right sun/moon to switch theme.
4. Type the battle start time (hour and minute) and pick AM or PM.
5. Tap **Start Floating Timer** or **Open Fullscreen Timer**.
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
  Since v2.0.0 it also carries **Unlock to move** / **Lock position**
  (`ACTION_TOGGLE_LOCK`) and **Reset position** (`ACTION_RESET_POSITION`);
  both act on the running overlay only and are never re-delivered.
  Its words and the channel's name are in the app's chosen language on
  every API level (the service builds them from a context in that
  language), and an in-app language switch reposts it under the same id.
- `FullscreenTimerActivity` is fully immersive: system bars hidden via
  `WindowInsetsControllerCompat` with transient swipe reveal, so the
  corner offset labels never collide with the gesture pill in landscape.
- The fullscreen readout scales to fill the screen width (mirroring the
  iOS fullscreen surface) rather than using a fixed sp size, which would
  look tiny on tablets and emulators. `FullscreenFace.refit` measures the
  current text once at a reference size with a copy of the view's paint
  and scales linearly (tabular digits + em letter spacing make width
  linear in size - the pure math is the file-level `fitTimerTextSizePx`).
  Refits happen only on real window size changes, display-cutout inset
  changes, and digit-count changes (the WAITING minutes field
  growing/shrinking past 2 digits) - never per tick. Height is capped at half the window; 24dp side padding
  plus the cutout insets keep digits clear of landscape notches.
- The manifest opts into predictive back
  (`android:enableOnBackInvokedCallback="true"`); practice takes Back
  only where it does more than leave, so elsewhere the system animation just works.
