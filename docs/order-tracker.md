# Legion Match Order Tracker (desktop and macOS)

An interactive, real-time tracker for **Legion Match (レギオンマッチ)** orders
in *Assault Lily Last Bullet* (アサルトリリィ Last Bullet / ラスバレ). It runs
alongside the floating timer and is bound to the same disciplined battle
clock. Ships in the desktop app; the macOS app can host the same page in
a WKWebView window (see "macOS app" below). Android and iOS have none.

Open it from the **Order Tracker** button on the setup screen, or the
**Order Tracker** item in the floating timer's right-click menu.

**Single unified engine**: the desktop app and the macOS WKWebView embed run
the same TypeScript engine in `packages/shared/src/orders/`
(`@nanaho/shared/orders`) over `assets/orders/orders.json`, driven through
`OrdersController` (`ui/src/app/ordersController.ts`). On desktop, the Rust
host in `desktop/src-tauri/src/orders.rs` supplies narrow IPC payloads
(`orders_context` returning normalized `OrderPrefs`, and `order_stamp`
returning flat raw UTC and battle-boundary fields that `ui/src/desktop/tauriBridge.ts`
combines with `assets/orders/orders.json` and shapes into the renderer's
`MatchSchedule`), validates window incarnations and monotonic edit sequences,
accepts preference saves immediately into memory with coalesced background
disk flushes (`settings-order-flush` in `desktop/src-tauri/src/settings.rs`),
and restricts external order links to `https://allbdb.com/order_<id>/`.

A running match freezes at battle end (`00:00`) so the final timeline stays
inspectable; **New match** clears activations while keeping decks, recents,
and layout. Escape cancels an active drag or deselects a bar, a double-click
guard prevents duplicate logs, and `rebasePrefs` merges concurrent preference
edits.

**The running match outlives its window.** After every change the session writes
the match (its orders, both histories, its battle) as one versioned text
(`snapshot.ts`), and the host keeps the last one without reading it: the desktop host
and the Mac app
in memory while the app runs, the browser in the tab's `sessionStorage`. A
page that opens again, after a close, a reload or a crash, goes on with it as
if it had never left; **New match** and the end of its battle end it, and so
does quitting the app or closing the tab. A text that is damaged, of another
version, or names an unknown order is an empty match.
Where the browser refuses the text, the notice at the top edge says so, and the
page tries the latest one again when it is hidden or left, so that an older match
does not come back.
In the browser only a clock a server has confirmed ends a match
(`OrderStamp.synced`): a device clock put forward is wrong until the next round, after a
reload and in the open page alike. New match works without one.

**Waiting for the time.** While the clock is unconfirmed and reads outside the
match's battle, before or after it, the match waits (`OrderMatch.waiting`, set by
`observeMatch`): a click logs nothing, the header says `order_phase_syncing` with no
digits, the cards and the timeline stay at the last sure second (after a reload: the
last one the orders tell of), and the match never ends or gives way. The
page reads the clock again every second and goes on by itself once it is confirmed.
Only logging takes its time from the clock, so only logging is refused: undo, redo,
Clear all, un-logging and moving an order work on times inside the battle, and
New match, which asks first, stays the way on without a network. An unconfirmed clock
inside the battle logs as ever. Desktop and Mac stamps carry no `synced`, so their
matches never wait.

## What it does

* Two customisable order palettes — **自軍 (us)** and **敵軍 (enemy)** —
  listing the 94 *paid* Legion Match orders, each with a persistent
  **deck** (the user's preset hand, right-click to add/remove) pinned
  above the searchable full catalogue.
* Choose **Tiles** (default) or **List** in the header. Both decks and
  catalogues switch together. Tiles show the timings under the icon.
  List aligns them in columns, below the name when space is tight.
  The tracker remembers the choice on this device. Arrow keys switch
  views. Home selects Tiles and End selects List.
* A diamond and **Instant** in place of effect seconds mean the order
  fires when preparation finishes. For example, 熾烈攻勢の聖剣 applies
  a permanent change after 20 s of prep. 戦術加速の陣 fires after 5 s
  and modifies the next allied order once. Both free the slot on firing.
* Click an order when a side uses it → its icon dims ("used") and a bar
  appears on that side's timeline column. Click again to un-log it
  (guarded by a confirmation popup so a misclick can't drop it).
* Orders that are 使用不可 — a same-side order of the same **effect type**
  has already been used **this match** (any level) — are blacked out and
  unclickable for the rest of the match (the block is per-match, not just
  while the first order's effect is live).
* Two live **status cards** (one per side) show the running order,
  its phase countdown and its activation or end time.
* A **vertical, mirrored timeline** — 自軍 column left, 敵軍 column
  right, around a central remaining-time ruler. Time flows top (battle
  start) to bottom (battle end); a horizontal "now" line sweeps down
  across both columns past the amber 2:00 cutoff.
* **Queueing & editing** (WebView2 UI; see
  [windows-webview-architecture.md](windows-webview-architecture.md)):
  a newly clicked order **enqueues at the end** of its side's queue
  (one order per side at a time), never inserting ahead of an order
  already scheduled later. Drag a bar to reorder — the model is three
  simple regimes:
    - **Drop into empty space → it stays exactly where you release it**
      and nothing else moves. A bar is valid anywhere its prep-start is
      ≥ 0:00 — you can drop it near battle end with its effect running off
      the end (its label stays on-screen even if the bar is a short sliver).
    - **Drop on top of another → a true swap.** You drag a bar visibly
      **on top of** its neighbour; it swaps only once it covers about
      **half** of that neighbour. Swapped orders **exchange in place** (they
      don't drift down the timeline), it only swaps with the **adjacent**
      order you dragged past (dragging the bottom bar up swaps it with the
      middle, never the top), and dragging to the very top or bottom reaches
      it whatever the bar lengths are. **Unrelated orders keep their original
      positions and gaps** - only the dragged order and the crossed
      neighbours move: they swap places inside the span they already
      covered, keeping the gaps between them in their original order, so
      orders of different lengths never overlap each other or a bystander.
      One order per side is still enforced (no overlaps).
    - **Drop overlapping another by less than half → docks flush against
      it.** The dragged bar lands back-to-back with the overlapped bar on
      the side you approached from — overlap its head and you end exactly
      at its start; overlap its tail and you start exactly at its end. Only
      the dragged bar moves; if no in-bounds, collision-free flush spot
      exists it returns to its original slot.
    - You see the result **live while dragging**: the dragged bar floats at
      the cursor on top, the neighbour **slides** into its swapped slot, and
      on release the dragged bar eases into its final spot.

  Select a bar and press **↑ / ↓** to nudge it ±1 second — a ruler chip
  shows the target time as you nudge (the exact precision a pixel-limited
  drag can't hit on every monitor). While dragging or nudging, a second
  **outlined ruler chip** at the prep→effect boundary reads the order's
  **activation time** - the number the player is actually tuning; it
  stacks just below the start chip when the prepare segment is too short
  for both to sit on their own boundaries.

## Game rules modelled (`packages/shared/src/orders/resolve.ts`)

Confirmed from the in-game skill text (sources: allbdb.com, the たいやきー
wikiwiki). Everything is computed in **battle-elapsed milliseconds**
(0 = battle start, 900 000 = battle end); the live timer counts *remaining*
ms, so the call site converts once: `elapsed = 900_000 - remainingMs`.

| Rule | Behaviour |
|------|-----------|
| Battle length | 15 min (`BATTLE_DURATION_MS = 900_000`), 3 min prep before. |
| Order lifecycle | `activation → 準備時間 (casting) → 効果時間 (active) → ended`. |
| **One order per side at a time** | The prepare *and* effect windows occupy the side's single order slot. A click logged while the slot is busy is queued: its prepare starts the instant the previous order ends (`ResolvedOrder.startDelayed`). |
| Instant / persistent orders | `効果時間 == 0` non-modifier orders (e.g. 熾烈攻勢の聖剣) apply a permanent-on-cast change *instantly* at prep end. The **order itself is over at that moment** — no timed effect window (`effectEndMs == prepEndMs`), the slot frees, and the timeline draws the prepare phase only with a fire marker. `isPersistent` survives as an informational "permanent" badge. |
| **2:00 rule** | Only the **補助発動率▼ / 覚醒妨害** family (`endsAtTwoMin`, category `04`) self-ends the instant remaining time drops below 2:00 (`TWO_MIN_ELAPSED_CUTOFF_MS = 780_000`). NOT a global clear, NOT a usage cutoff. |
| **準備時間短縮** (`shortensPrep`, 戦術加速の陣) | Sets the **next same-side** order's prepare time to `PREP_OVERRIDE_MS = 5_000` (absolute override; no-op if already ≤ 5 s). One-shot. |
| **効果時間短縮** (`shortensEnemyEffect`, 定めの時辰儀) | Sets the effect time of the next enemy-side order **with a timed effect window** (効果時間 > 0) **cast after it fires** (its prep end; an enemy order whose prepare starts earlier keeps its effect) to `ENEMY_EFFECT_OVERRIDE_MS = 60_000` (no-op if already ≤ 60 s). A 0-effect enemy order (persistent/modifier) does **not** consume it — the override stays armed until an effect-duration order arrives. One-shot. |
| Modifiers (`isModifier`) | The two short-cut orders above (`効果時間 == 0`) are one-shot triggers, not persistent buffs — they fire at prep end and retune the *next* order; the reduction shows as a badge on the target order (`tookModifiers` records the consumed modifier `seq`s). |
| Score-ratio end | The **属性効果▼** family ends on a points condition (your pts ≤ ½ enemy). Flagged (`ends_on_score` in `orders.json`) for information only — a timer cannot observe score, so it is never auto-ended. |
| **Effect-type mutual exclusion — once per match per side** (`effectType` / `boosts_attrs` / `conflict_attrs` / `ONCE_PER_MATCH_EXCLUSIVE_GROUPS`) | Governing rule: **only one order of a given effect type may be used per match per side, regardless of level.** Once a side has used an order this match, every order of the same effect type is 使用不可 for the rest of the match — the block does **not** lift when the first order's 効果時間 ends. Two orders are mutually exclusive (`ordersMutuallyExclusive`) when ANY of: **(1) same `effectType`** — the level-stripped `effect_ja` (`effectTypeKey` in `catalog.ts` drops `Lv.N`/`Lv.NL`) — the general rule across every category: two 補助スキル発動率増加, two 攻撃力増加, two 火属性効果減少 (element shields), two `[火水]` brackets, etc.; **(2) same boosted-attribute set** (`boosts_attrs` equal) — the cat-01 boost family, robust to the 増/増加 spelling split and the 通常:/特殊: prefixes; **(3) shared restriction attribute** (`conflict_attrs` overlap) — only one 光-effect and one 闇-effect order per match; **(4) a hardcoded group** (今 only 等価契約 `3080` 全属性 ⇄ 陰陽二律 `3038` [光闇]). Different effect types stay independent: 火属性効果増加 ≠ `[火水]` ≠ 火属性効果減少 ≠ 火属性攻撃力増加. The `[火水]`/`[火風]`/全属性 orders have an empty `conflict_attrs` (「…でも使用可能」) and a distinct effect type, so a bracket never blocks a *single* of a shared attribute (a `[火水]` coexists with a 火 single and a 水 single); a 光・風 pair coexists with a 風 single. Per side — 自軍 and 敵軍 never block each other. `blockedOrderIds(resolved, side, catalog)` is the pure match-level query; the palette blacks out and disables the unusable tiles. |

`resolveOrders(activeOrders, byId)` is a **pure function of the set of
activations** (sorted by activation time, with `orderWindow` and `orderTiming`
computing per-order spans), so undo (removing an order) is just re-resolving
the smaller set — there is no hidden modifier state. `sideStatus` and
`modifierIndicators` in `packages/shared/src/orders/status.ts` derive the live
card state and modifier badges from the resolved list.

## Data (`assets/orders/orders.json` + `order_<id>.jpg`)

The catalogue holds the **94 paid** orders; a free order has the same effect under
another name. Attribution: `assets/orders/NOTICE.md`.

Each `orders.json` row:

| field | meaning |
|-------|---------|
| `id` | order id (also in the icon filename). Higher = newer. |
| `name_ja` | Japanese name (orders are displayed in Japanese on every locale). |
| `icon` | `order_<id>.jpg` (312×312). |
| `effect_ja` | effect description, e.g. `[火水]属性効果増加Lv.5`. |
| `prepare_s` / `effect_s` / `total_s` | 準備 / 効果 / 所要 seconds. |
| `cost`, `rarity`, `category`, `category_code` | metadata. |
| `is_paid` | always true for the shipped catalogue. |
| `shortens_prep`, `shortens_enemy_effect`, `ends_at_two_min`, `ends_on_score` | derived rule flags. |
| `boosts_attrs` | which of 火/水/風/光/闇 the effect increases (category 01 only; 全属性 = all five). Two orders with the **same** non-empty set are mutually exclusive for the match. |
| `conflict_attrs` | attributes named in the order's 「既に他の…使用不可」 note. Two orders that **share** any of these are mutually exclusive for the match. |

## macOS app

`OrdersTrackerController.swift` opens the tracker in a WKWebView window from
the setup screen's **Order Tracker** button when the app bundle carries an
`OrdersTracker/` resource folder holding the tracker page, `orders.json`
and the icons (a build from this source has none, so the button is
hidden). The page takes its clock (the app's `SharedRemoteClock`), its
battle boundaries (the app's `SessionTimeline`), locale and theme from the
app over one script message handler, is served from that folder by a
custom URL scheme handler with a non-persistent data store, and fetches
nothing. Layout, decks and recents persist in `UserDefaults` (`orders-prefs.v1`).
Closing the window releases the web view, so its WebKit processes exit.

## UI (Tauri desktop WebView + React)

The order tracker UI is rendered by the React frontend
(`ui/src/app/OrdersWindow.tsx` + `ui/src/app/Timeline.tsx`), driven by
`OrdersController` (`ui/src/app/ordersController.ts`) over
`@nanaho/shared/orders`, with desktop clock stamps and preference persistence
in `desktop/src-tauri/src/orders.rs`.

* The desktop window (Windows WebView2, Linux WebKitGTK) opens at
  `ORDERS_SIZE = 1280 x 800`, shrunk to fit a smaller primary screen with
  room for the title bar and panels (`orders_size` in the desktop window
  controller; KWin does not auto-maximise an oversized window and let it run
  under the panel), using a preferred minimum of `ORDERS_MIN = 1020 x 640`
  that is reduced to fit smaller available work areas, and preserves
  maximized state across reopen. Order names, effects and categories are
  Japanese on every locale and draw in the bundled Japanese UI face: every
  element showing them carries `lang="ja"`, which takes the `--font-ja`
  stack (Nanaho UI Latin + JP), and the timeline canvas draws its order
  labels in the same stack, so a Linux system with no CJK font renders them
  too.
* `OrdersWindow.tsx` — the main tracker window. Header shows the live
  battle phase + remaining time; "New match" / "Clear all" resets activations
  while keeping decks, recents, and layout. Layout: palettes on the left,
  status cards + vertical timeline on the right. Modals, category selects,
  and context menus use Radix UI primitives.
  Undo/redo (SVG icon pair, tooltips name the platform's keys) + Ctrl or
  Cmd + Z (undo) / Y or Shift+Z (redo) are bound (Cmd for macOS; skipped
  while typing in an input, while a menu or dialog is open or a bar is
  dragged, and for any chord with Alt, which Windows reports for AltGr; the
  ±1 s arrow nudge waits for an open menu or dialog the same way). Only the
  primary pointer's main button drags a timeline bar. Only match edits
  checkpoint the activation set (capped at 200). Styles live in `ui/src/styles/orders.css` (scoped
  `--tl-*` overrides, light / dark, a stacked layout below 960 px wide, a
  phone layout below 560 px, 44 px touch targets on coarse pointers).
* The header's `Segmented` radio group writes `order_tracker.layout`
  (`tiles` or `list`) through `OrdersController` (`save_order_prefs`). A
  missing or invalid value selects Tiles. This preference is independent of
  match history, filters and the per-side deck and recent lists.
* Each `Palette` in `OrdersWindow.tsx` shows the **deck** in deck order
  above the full catalogue (searchable, filterable by category, sorted by
  recency then newest). Right-click or hold an order for 480 ms with any
  primary pointer to edit the deck. The tap after a hold is ignored.
  Deck and recency persist
  per side under `order_tracker` in the desktop settings file
  (`~/.nanaho_timer.json` on Windows, `$XDG_CONFIG_HOME/NanahoTimer/settings.json`
  with `~/.config` fallback on Linux; a `pinned` list from earlier versions
  migrates into `deck` on load).

  Tile states (`data-state`): **normal** (clickable), **active** ("used" -
  side-tinted tile, check badge, one-shot ring on activation; click =
  cancel with confirm; an order stays "used" for the rest of the match
  once logged), and **blocked** (使用不可 under the once-per-match
  attribute-effect mutual-exclusion rule - greyscaled icon, lock badge,
  `aria-disabled` so clicks are inert, info line prefixed with a localized
  hint). Active styling wins over blocked. Each button's accessible
  description and the info line include preparation and effect timing
  and distinguish permanent changes from one-shot modifiers. The info
  line responds to hover, keyboard focus and touch. It has one owner per
  palette, over the deck and the catalogue (`useExplainedTile`): when the
  mouse leaves a tile, the one reached by keyboard is explained again, and
  when the focus leaves, the one the mouse still rests on. At rest it names
  the gestures (`order_info_idle`: hover /
  right-click, or `order_info_idle_touch`: tap / long-press on a coarse
  pointer). The category filter is the shared `Select` (bottom sheet on
  phones); its keys never reach the tracker's ↑ / ↓ / Esc handler.
* **Small clock** (stacked layouts, below 960 px): where the page
  scrolls the header away (a narrow browser window), a compact copy of
  the battle clock stands in a strip at the top while the header clock is
  out of view (`IntersectionObserver`, one fade per show / hide, written
  only while shown). The strip is opaque and takes the presses over it, so
  it never lies over what a tap would log. The desktop window's sticky
  header never leaves, so it never shows there; it is `display: none` in
  the wide layout. A notice at the top of the page (the browser's storage
  warning) owns the top edge (`ui/src/lib/topEdge.ts`, `--top-edge`): the page,
  this strip and the floating timer's default place begin under it.
* **Room for the floating timer** (browser): a timer nobody has moved stands
  right under the header, and the page leaves it a band there
  (`--timer-band`, set by the browser overlay), so that it covers
  neither the palettes' names nor their counts at any width and timer size.
  A timer the user moved before the visit gets none. During a visit the band
  only grows: dragging the timer away, stopping it or popping it out moves
  no tile; the next visit has no band. Until the user moves it the timer is no
  higher than the room under the header, drawn smaller when it has to be.
* **Cancel confirmation** — clicking an *active* tile opens an HTML modal
  (`Modal.tsx`) before removing, so a stray click can't silently drop an
  order's activation time mid-battle. The clock keeps ticking behind the
  modal. A question (Cancel order, Clear all, New match) goes by itself as soon
  as it no longer applies to the match (`questionApplies`), and the focus
  goes to the nearest control when the answer disables or removes the button
  it came from (`Modal.tsx`, every dialog).
* Per-side live **status cards** show the running order and its phase
  countdown. A card always has its three lines, empty ones at rest, each as
  high as its text size, so no order moves the timeline. Timed orders have an end stamp. Instant orders show their
  kind in that space. While an order is casting (and for the queued
  "Next" order) the card also pins
  the battle-clock **activation moment** (`order_activates_at`) - the
  fixed target players micro-adjust against. While casting it **leads the
  second line** (before the end time): the card is sized for name + two
  detail lines (a third line would push the timeline down whenever an
  order casts), and trailing the countdown it would be the part a
  half-width card ellipsises. Detail lines are nowrap+ellipsis; the
  "activates at" and "ends at" pieces of that second line wrap
  independently inside a one-line clipped box, so on a narrow card the end
  time drops out whole instead of being cut mid-number.
  A thin phase-progress bar under the card steps once per battle second
  (220 ms ease, so the compositor is idle between steps). The reading is skipped
  when the 2:00 cap lands mid-prepare (the order ends without firing).
  戦術加速の陣 / 定めの時辰儀 show TacticsIconM082/M121 indicator icons
  on the benefiting side's status card from prep end until the next
  order consumes the effect.
* `Timeline.tsx` — a `<canvas>` rendering the mirrored columns (自軍 left,
  敵軍 right) around a central remaining-time ruler; time flows top →
  bottom. Per order: prepare segment (muted) above effect segment (side
  accent), fire-marker diamond for instant/modifier orders, a bright
  outline around the currently running order, an accent-coloured
  `activates at M:SS left` stamp at the prep→effect boundary (drawn
  until the order fires; the third label row when the prepare
  segment is short, and skipped when the 2:00 cap lands mid-prepare),
  an `ends at M:SS left` stamp for timed effects, the amber dashed 2:00
  cutoff, and a "now" line with a remaining-time chip sweeping down the
  ruler (gridline labels under the chip are skipped); the elapsed part of
  each column sits under a veil, the canvas ground is transparent (the
  frame's theme colour shows through), prepare segments are hatched, and
  labels ellipsise inside their column. Below 520 px of canvas width the
  ruler, bars and icons shrink so phone labels keep room. Badges: `⚡`
  prep-reduced, `✂` effect-reduced, `✕2:00` two-minute-capped. The
  canvas backing store is **supersampled to ≥ 2× CSS px** so small/CJK
  labels stay crisp at 1080p / 100 %. Timeline bars are draggable
  (drag-to-reorder with a true adjacent swap, a dashed ghost at the
  original slot while dragging); ±1 s nudge of the selected order by
  keyboard (↑ / ↓, Esc deselects) or the side-anchored nudge pill that
  appears on selection (the touch path), with a live ruler-chip readout.
* **Where labels go without room** (`placeLabels`, `placeChips` in
  `packages/shared/src/orders/geometry.ts`, shared by draw and hit test).
  One rule: a label stands at its bar; a crowd pushes it along, down and
  back up from the bottom edge, never over another label or off the canvas;
  where that takes a block more than one neighbour's height (45 px) out of
  its bar's reach, it becomes **one line** (time and name) with a leader to
  its marker, and so does every block a leader would cross. The line's time
  is the activation in the side's colour until the order fires, then its end.
  More lines than the side has rows: a "+N" row stands for the ended orders
  first, then for the last ones. On the ruler the live clock is always whole
  and at the now line: the selected or dragged order's two chips make room
  for it, and the 2:00 chip (its dashed line stays) or a gridline label that
  would touch a chip is left out. A time is never cut by an ellipsis: where
  its words have no room it stands alone. The ±1 s buttons stand at the top
  of the column for an order selected late in the battle, as its label is at
  the bottom. A ±1 s nudge moves by exactly 1 s and keeps the part of a
  second the order was logged at (a drop snaps to whole seconds); against a
  neighbour less than 1 s away it docks.
* **Rendering is on demand** (lightweight rule). One loop on the core
  frame grid at 1 Hz (`startFrameLoop` + `frameTick`, re-aligned on clock
  re-anchors and visibility) writes the header clock into its text nodes,
  steps the status cards and requests one canvas draw. Otherwise the
  canvas is drawn once per change (state push, drag move, selection,
  resize, theme / locale, font or icon load); `drawTimeline` returns
  `true` while an easing or the 280 ms appear animation runs, and only
  then does a rAF chain continue. The palettes are memoised and re-render
  only on a state push. There is no idle loop. See
  [windows-webview-architecture.md](windows-webview-architecture.md)
  for the drag/swap invariants.

## i18n

All chrome strings (`order_*`, `menu_order_tracker`) live in the canonical
JSON catalogues under `packages/shared/locales/{en,zh-Hant,zh-Hans,ja}.json`.
Order **names** stay Japanese on every locale — they are proper nouns of a
Japanese game. The only native string is the Mac button / window title
`menu_order_tracker` (all four locales); no Android / iOS mirroring applies.
