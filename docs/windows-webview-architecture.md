# Windows WebView2 UI — architecture & invariants

**Stack:** pywebview 6 (WebView2/edgechromium backend) hosting a
Vite 8 (Rolldown + Oxc) + React 19 + TypeScript 5.9 frontend, single
Python process. See the *Build & packaging* section below for
build/lint/CI specifics.

```
NanahoTimer.exe (one process)
├── Python "brain" (authoritative — UNCHANGED core)
│   ├── core/sync.py          DisciplinedClock + NTP (all contracts intact)
│   ├── core/simple_timer.py  phase math, MM:SS:CC formatting (reference impl)
│   ├── core/orders.py        Legion Match order model (reference impl)
│   ├── core/i18n.py          translation catalogue (single source of truth)
│   ├── windows/settings.py   AppSettings + SettingsBus (single-writer lock)
│   └── webui/                pywebview orchestration
│       ├── app.py            windows, boundaries, tz watcher, push channel
│       ├── bridge.py         JS→Python API (validates ALL inputs)
│       ├── sync_service.py   the launcher's sync loop, UI-free
│       └── orders_service.py order-tracker session state
└── WebView2 windows (render-only)
    └── webui/dist            built from ui/ by `npm run build`
        ├── setup.html        framed settings window
        ├── overlay.html      frameless, on_top, focus=False floating timer
        ├── orders.html       order tracker
        └── menu.html         overlay right-click popup menu (frameless)
```

## Time authority — the anchor protocol

Python's `DisciplinedClock` is the **only** time authority. The frontend
never owns clock state beyond one anchor:

1. `ui/src/lib/clock.ts` brackets `api.get_clock_utc_ms()` with
   `performance.now()` readings (NTP-style), anchors at the half-RTT
   midpoint, keeps the best-RTT of 3 samples, re-anchors at 1 Hz, and
   rejects rounds whose RTT is 4× worse than the current anchor (unless
   the anchor is > 10 s stale).
2. Every render loop (`requestAnimationFrame`) extrapolates
   `utc = anchor.utc + (performance.now() - anchor.perf)`, snaps to the
   centisecond, classifies the phase against Python-supplied absolute
   boundaries, and formats locally.
3. Phase boundaries (`prepStart/battleStart/battleEnd` UTC ms + tz
   label/offset) are computed **only in Python**
   (`WebUIApp.boundaries_payload`, ZoneInfo DST-aware, cached on
   `(battle_time, local_tz)` with next-day-rollover invalidation) and
   pushed on battle-time change and tz change; JS re-pulls when its
   extrapolated now passes `battleEndUtcMs`.

Measured against `clock.authoritative_utc_ns()`: overlay readout agrees
within 0–2 cs (sampling jitter included), comfortably inside the 4.17 ms
presentation bound.
`performance.now()` and `time.monotonic()` are both QPC-backed on
Windows, so inter-anchor drift is negligible — the 1 Hz re-anchor
tracks the disciplined clock's slew, not QPC.

## Formatting contract

`ui/src/lib/timer.ts` ports `format_timer_centiseconds`,
`format_offset_seconds`, `format_seconds_clock`. The Python
reference implementation in `src/allb_timer/core/simple_timer.py` is
the single source of truth; `core/orders.py` adds
`format_seconds_clock`. Any contract change goes Python
(+Kotlin+Swift) first, then mirror in `timer.ts`.

## i18n — exported, never hand-copied

`core/i18n.py`'s catalogues are dumped to
`ui/src/locales/*.json` (+ `meta.json`). The frontend's `formatMessage` mirrors the
%-format subset the catalogue uses (`%s`, `%d`, `%.0f`, `%.1f`).
Order names stay Japanese on every
locale (proper nouns); only chrome is localised.

## Invariants (don't regress these)

- **`bridge.api()` must gate on a bridge METHOD being callable, not on
  `window.pywebview.api` merely existing.** pywebview makes the `api`
  object truthy (and can fire `pywebviewready`) a few ms before it
  finishes attaching the Python methods to it. Resolving on object
  presence let the one-shot bootstrap pull (`useAppCore` →
  `get_bootstrap()`) fire in that gap, throw `get_bootstrap is not a
  function`, reject silently, and leave `boundaries` null — so the
  overlay tick loop never started and the timer **froze at `00:00:00`**.
  The 1 Hz clock loop only survived because it re-anchors and swallows
  per-sample errors. `api()` now polls (20 ms, self-clearing) until
  `window.pywebview.api.get_clock_utc_ms` is a function before resolving,
  and `useAppCore` `.catch`es the bootstrap so a future failure logs
  instead of vanishing. This bit only under the Vite 8 / React 19
  execution timing — older builds happened to win the race. The poll
  runs once at startup and clears on first ready, so steady-state cost is
  unchanged (overlay-active Python CPU stays 0.00 %, ≤2 cs clock
  agreement).
- **`webview.screens` / `GetSystemMetrics` / `GetCursorPos` return
  PHYSICAL pixels, but `create_window` x/y/width/height are LOGICAL.**
  Mixing them placed the overlay half off-screen at 200 % DPI. Use
  `app._logical_screen_size()` / `app._logical_cursor_pos()` for
  placement math.
- **pywebview's `create_window` defaults `min_size=(200, 100)` and
  subtracts frame decorations from the creation size even for
  FRAMELESS windows** (requesting 172×62 yields a 159×26 client on the
  winforms backend). The overlay passes an explicit tiny `min_size`
  AND re-asserts its box via `window.resize(...)` in the `shown` event
  (`resize()` is exact); the menu window does the same. Without both,
  the compact overlay is silently clamped/shrunk.
- **Overlay sizing is one scale axis.** `AppSettings.overlay_scale`
  (50–300 %, `_sanitize_overlay_scale`, an existing `overlay_size` maps
  Small→100 / Medium→125 / Large→155 on first load) drives BOTH the
  Python window box (`OVERLAY_BASE_*` × scale, `+18` base px when the
  advanced-mode offsets row is visible) and the frontend font sizes —
  box and glyphs stay proportional. `set_overlay_scale(value, commit)`
  supports live drag: `commit=False` resizes without a JSON write; the
  slider commits on release. The slider (`ScaleSlider.tsx`) soft-snaps
  within ±6 % of presets.
- **The overlay context menu is its own window** (`menu.html`,
  frameless, on_top, positioned at the cursor). The overlay box is far
  too small to host a DOM menu — the old in-DOM `ContextMenu` visibly
  cropped. The menu closes on blur, Escape, or selection; Python also
  closes it in `open_settings` (overlay teardown).
- **Controlled-component event values must be read synchronously.**
  React restores a controlled `<select>`/`<input>` to its prop value
  right after the handler returns, so reading `e.target.value` inside
  an `api().then(...)` callback sees the OLD value — this silently
  broke the language picker (every pick reverted). Capture the value
  into a local before any `await`/`.then`.
- **SettingsBus is the single-writer guard.** pywebview invokes bridge
  methods on worker threads and the sync daemon persists the offset
  cache from its own thread; every read-modify-write of `AppSettings`
  goes through `SettingsBus.mutate` (RLock held across mutation +
  save). `SettingsBus.mutate` (an `RLock` held across the mutation and the
JSON save) is the mechanism that keeps that contract intact under the
worker-thread bridge dispatch.
  serialisation.
- **The bridge validates everything.** Battle time through
  `normalize_battle_time`, locale/theme/size against allowlists,
  offsets strictly (reject — don't sanitize — live user input),
  order ids against the catalogue, sides via the `Side` enum,
  `open_external` allowlisted to `https://allbdb.com/`. JS input is
  untrusted by construction.
- **Activation timestamps come from Python.** `order_activate` derives
  `elapsed_ms` from the disciplined clock + cached boundaries
  server-side; a client-supplied time would let a wedged/stale JS
  clock corrupt the timeline.
- **Per-frame work lives in JS; per-event work in Python.**
  `resolve_orders` / `blocked_order_ids` run only on activation,
  removal, clear, move, undo/redo, or deck change, and the resolved
  millisecond windows are pushed once; the rAF loop classifies
  CASTING/ACTIVE/ENDED by plain comparison (`ordersModel.ts` mirrors
  `phase_at` — ENDED before CASTING, because the 2:00 cap can land
  mid-prepare).
- **New activations enqueue at the end of the side's queue.**
  `OrdersService.activate` stamps the activation at
  `max(now, side busy-until)`, not bare "now". Without this a fresh
  click at the current time sorts *before* an order the user had dragged
  into the future (`resolve_orders` orders by activation time), so the
  new order would *insert* ahead of the queued one instead of appending —
  the reported insert-instead-of-enqueue bug.
- **Timeline drags: drag-to-reorder with a true adjacent swap; JS mirrors
  Python.** The rewrite (iterated several times on user feedback)
  replaced an over-built full-cross / float-past-boundary / `icon_ms`-margin /
  drop-anchor / re-pack scheme AND a later centre-crossing-with-spill scheme
  that fired on a 1 px overlap and spilled the *top* order to the bottom when
  you dragged the *bottom* one up ("last swaps with first"). The user wants to
  drag an order **visibly on top of** another, swap only once it passes ~half
  of it, swapped orders to **stay in place** (a true exchange, not a drift),
  and adjacent-only reordering. The UI sends the *raw* (1 s-snapped) drag
  target to `OrdersService.move`, which decides authoritatively.
    1. **Valid anywhere `prep_start ≥ 0`.** The dragged order is placed at
       `anchor = clamp(raw, 0, BATTLE)` (NOT `BATTLE − ownLen`) — so it can
       sit near battle end with its effect running off the end, and that
       relaxed upper bound is what makes the bottom order reachable. Drawn
       last with a lift shadow; its label block stays on-screen even when the
       bar is a short sliver. No unclamped `yRaw` / clip path.
    2. **Two regimes — free drop vs reorder/true-swap.** `_layout_anchored`
       (Python) / `layoutAnchored` (TS): if the dragged order at `anchor`
       overlaps **nothing**, it is a **free drop** — it stays exactly there
       and nothing else moves. If it **overlaps**, the half-overlap
       leading-edge rule decides whether a swap is triggered. When no
       neighbour's centre is crossed (less than half), the dragged order
       **snaps back** — nothing moves at all. When at least one centre IS
       crossed, the dragged order and the crossed neighbours **rotate
       positions**: each takes the next one's original start, preserving
       every gap between unrelated orders. Only the swapped chain (the
       dragged order + crossed neighbours) moves; orders that did not cross
       stay exactly where they were. The new order comes from the
       half-overlap leading-edge rule (integer-exact doubled edges): the
       dragged order rises *above* a neighbour only once its **top** edge
       passes the neighbour's centre, and sinks *below* one only once its
       **bottom** edge passes it. So a drag covering < half a neighbour
       snaps back (the "less sensitive" fix); dragging the bottom order up
       past the middle swaps it with the **middle**, never the top; dragging
       to the very top/bottom reaches it regardless of bar lengths. One
       order per side (no overlaps). No `icon_ms`, no spill, no backward
       shove, no gap collapse.

  `resolve_orders` is **unchanged** — it still enforces one-order-per-side
  via busy-slot queueing, but `move` rewrites every same-side activation to
  the layout's non-overlapping, in-order starts (clearing stale
  `start_delayed`), so resolve never pushes them further. The keyboard ±1 s
  nudge is a `move` to `prep_start ± 1 s` (same rule). Undo restores by
  re-resolving the prior set. `Timeline.computeDragLayout` / `layoutAnchored`
  mirror the layout so the user sees the result **live while dragging**: the
  dragged bar **floats at the raw cursor on top of the order it is swapping
  with**, neighbours ease to their reordered slots (`applyDragOverride`
  carries a per-order move list); on release Python is authoritative and the
  dragged bar eases into its real slot.
- **No drag "shadow" flash on release.** `order_move`'s state push and the
  promise that clears the drag preview race: if the preview cleared first,
  the rAF loop drew one frame of (stale resolved + no override) — the
  order's ghost back at its origin. The `ordersState` push handler now
  points `stateRef` at the authoritative state **synchronously** (before
  React's async re-render), so the worst frame the loop can draw is (new
  state + preview≈new), which is visually correct; the preview is dropped
  on the move promise's `.finally`. Do NOT mutate `dragOverrideRef.current`
  inside the push handler (a `useEffect`) — the React-compiler
  `react-hooks/immutability` rule then forbids the legitimate ref writes in
  the pointer handlers.
- **Swaps and nudges animate; the dragged bar snaps.** `drawTimeline` eases
  each order's window toward its target per frame (module-level
  `animWindows`, exponential smoothing, τ≈70 ms), so a push or an arrow
  nudge slides instead of jumping. The order under the pointer is
  exempt (it must track the cursor 1:1). Stacking/sort use the *target*
  positions (stable through the slide) while bars draw at the eased
  positions with a matching pixel shift on the label block. Single canvas
  only — the module-level state assumes one timeline.
- **Exact 1 s placement is keyboard, not pixels — with a live readout.** A
  timeline drag is pixel-limited (≈1–2 s per CSS pixel depending on the
  window height, and integer `clientY` at 1080p / 100 % effectively snaps
  to ~2 s), so the orders window keeps a *selected* order (set on
  grab/click, cleared when the order leaves the set) and binds
  ArrowUp/ArrowDown to a ±1 s `order_move`. While an order is selected (and
  not dragging) the timeline draws a **ruler chip at its start time** in the
  side accent, so each nudge reads the new time just like a live drag does.
  The drag stays 1 s-snapped; the arrows guarantee every second is
  reachable on any monitor.
- **The timeline canvas is supersampled.** `drawTimeline` sizes the
  backing store at `max(devicePixelRatio, 2)×` CSS px so the 9–11 px
  labels (dense CJK order names especially) stay crisp at 1080p / 100 %
  (`devicePixelRatio == 1`), matching how they already render on a scaled
  2K display. Layout and hit-testing stay in CSS px (the canvas transform
  scales drawing to the backing store).
- **Undo/redo snapshots the activation set** (`OrdersService`
  `_undo_stack`/`_redo_stack`, capped at 200). Every mutating op
  (activate / remove / move / clear-all) checkpoints first; undo/redo
  need no confirm (they are their own inverse) while remove and
  clear-all keep their confirm modals. Ctrl+Z / Ctrl+Y / Ctrl+Shift+Z
  are bound in the orders window (skipped while typing in an input).
- **Modifier indicator cues are render-side.** 戦術加速の陣
  (`shortensPrep`) / 定めの時辰儀 (`shortensEnemyEffect`) show a small
  icon (TacticsIconM082/M121.png, bundled with the order icons) on the
  benefiting side's status card — same side for prep, opposite for
  enemy-effect — from the modifier's prep end until the next
  activation on that side consumes it (`modifierIndicators` in
  `OrdersWindow.tsx`, recomputed per 10 Hz tick from pushed state).
- **Palette sort order is fixed per window-open.** Recency
  (`prefs.recent`) updates on every activation but the visible sort
  uses a snapshot taken at mount — re-sorting the grid under the
  user's cursor mid-battle was an explicit non-goal.
- **Cancelling an active order always confirms first** (the clicked-at
  time is unrecoverable). The modal is HTML (`Modal.tsx`); the timer
  keeps ticking behind it (rAF never blocks).
- **Closing the orders window forgets the match** (activations are
  session state; decks/recents persist via settings).
- **The overlay shows timer text only** (no sync state — cross-platform
  timer-surface rule), stays a solid `--overlay-bg` box identical in
  both themes, `focus=False` so it never steals keyboard focus from
  the game, and `easy_drag` + double-click (reopen settings) +
  right-click (pin / change time / order tracker / exit) mirror the
  standard interactions. The growing minutes field (WAITING hours out →
  "421:44:12") scale-to-fits instead of truncating (the earlier overlay
  silently dropped the third minutes digit).
- **Push channel is fire-and-forget; bootstrap is the source of
  truth.** `WebUIApp.push` swallows evaluate_js failures (window
  mid-teardown); every window re-pulls full state via
  `get_bootstrap()` / `orders_bootstrap()` on load, so a missed push
  can never strand stale UI.
- **1 Hz OS-timezone watcher.** A daemon thread covers: IANA identifier
  change, DST offset flip under a live `ZoneInfo`, and the
  static-offset fallback drifting from the OS offset. Any change drops
  the boundary cache and re-pushes boundaries to **all** windows,
  including the overlay.
- **Sync loop contracts are verbatim** in `sync_service.py`: regional
  cold start + iburst caps, `MIN_CONSENSUS_SERVERS = 3` widening,
  steady-state Cloudflare narrowing, auto-pool `burst_size=5` with
  `skip_hosts=STEADY_STATE_SKIP_HOSTS` (NICT rate policy), 15/30/60 s
  steady-state sleep cadence, 30 s offset-cache persist throttle,
  provider_family pass-through.

## Build & packaging

- `ui/` → `npm run build` → emits to `src/allb_timer/webui/dist`
  (multi-page: setup/overlay/orders.html). `ui/public/fonts` +
  `ui/public/orders` are copies of the Python assets (font + 93 order
  icons) so the HTTP-served frontend is self-contained.
- `NanahoTimer.spec` bundles `webui/dist` plus hidden imports for
  `webview` / `clr_loader` / `pythonnet` / `bottle`
  (pyinstaller-hooks-contrib ≥ 2026.x provides the hooks).
- `scripts/build_windows_artifacts.ps1` builds the frontend before
  PyInstaller.
- Missing WebView2 runtime → `WebUIApp.run` catches the start failure
  and shows a MessageBox pointing at Microsoft's Evergreen installer.

### Toolchain notes

The frontend toolchain — **Vite 8** (Rolldown bundler + Oxc transformer;
no esbuild in the dependency tree), **React 19**, **TypeScript 5.9** —
imposes a few build-config requirements:

- **`build.rolldownOptions`** is the Vite 8 key in `ui/vite.config.ts`
  (the multi-page `input` map is the same shape Vite 6 called
  `build.rollupOptions`). Vite 8 reads the Rolldown-named option.
- **`import.meta.dirname`** is used in `vite.config.ts` (the config is
  ESM; `__dirname` is not defined there). It backs the `outDir` and
  all four HTML `input` entries.
- **`build.target: "chrome120"`** is set explicitly — the app only ever
  runs inside the evergreen WebView2 runtime, so a fixed modern target
  gives deterministic output instead of relying on browserslist defaults.
- `base: "./"` remains a hard invariant: the packaged EXE loads the bundle
  over `file://`, so emitted HTML must reference `./assets/...` relatively.
- **Lint/format:** `npm run lint` (ESLint 10 flat config in
  `ui/eslint.config.js` — typescript-eslint + react-hooks + react-refresh)
  and `npm run format` / `format:check` (Prettier, `.prettierrc.json`).
  The `eslint-plugin-react-hooks` v7 `recommended` preset's
  `react-hooks/refs` and `react-hooks/set-state-in-effect` rules are
  disabled in the flat config (documented inline) because they misfire on
  this codebase's intentional ref-forwarding / latest-ref / one-way-latch
  patterns; `rules-of-hooks` and `exhaustive-deps` stay on.

## Dev workflow

```powershell
# Terminal 1 — frontend HMR
cd ui; npm run dev
# Terminal 2 — app against the dev server
$env:PYTHONPATH = "src"; $env:NANAHO_UI_DEV = "1"; python -m allb_timer.gui
```
