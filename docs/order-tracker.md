# Legion Match Order Tracker (Windows)

An interactive, real-time tracker for **Legion Match (レギオンマッチ)** orders
in *Assault Lily Last Bullet* (アサルトリリィ Last Bullet / ラスバレ). It runs
alongside the floating timer and is bound to the same disciplined battle
clock. Windows-only feature (the mobile builds are unchanged).

Open it from the **Order Tracker** button on the setup screen, or the
**Order Tracker** item in the floating timer's right-click menu.

## What it does

* Two customisable order palettes — **自軍 (us)** and **敵軍 (enemy)** —
  listing the 93 *paid* Legion Match orders, each with a persistent
  **deck** (the user's preset hand, right-click to add/remove) pinned
  above the searchable full catalogue.
* Click an order when a side uses it → its icon dims ("used") and a bar
  appears on that side's timeline column. Click again to un-log it
  (guarded by a confirmation popup so a misclick can't drop it).
* Orders that are 使用不可 — a same-side order of the same **effect type**
  has already been used **this match** (any level) — are blacked out and
  unclickable for the rest of the match (the block is per-match, not just
  while the first order's effect is live).
* Two live **status cards** (one per side) always show the running
  order, its phase countdown, and the battle-clock moment it ends.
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
      positions and gaps** — only the dragged order and the crossed
      neighbours rotate. One order per side is still enforced (no overlaps).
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

## Game rules modelled (`core/orders.py`)

Confirmed from the in-game skill text (sources: allbdb.com, the たいやきー
wikiwiki). Everything is computed in **battle-elapsed milliseconds**
(0 = battle start, 900 000 = battle end); the live timer counts *remaining*
ms, so the call site converts once: `elapsed = 900_000 - remaining_ms`.

| Rule | Behaviour |
|------|-----------|
| Battle length | 15 min (`BATTLE_DURATION_MS = 900_000`), 3 min prep before. |
| Order lifecycle | `activation → 準備時間 (casting) → 効果時間 (active) → ended`. |
| **One order per side at a time** | The prepare *and* effect windows occupy the side's single order slot. A click logged while the slot is busy is queued: its prepare starts the instant the previous order ends (`ResolvedOrder.start_delayed`). |
| Instant / persistent orders | `効果時間 == 0` non-modifier orders (e.g. 熾烈攻勢の聖剣) apply a permanent-on-cast change *instantly* at prep end. The **order itself is over at that moment** — no timed effect window (`effect_end == prep_end`), the slot frees, and the timeline draws the prepare phase only with a fire marker. `is_persistent` survives as an informational "permanent" badge. |
| **2:00 rule** | Only the **補助発動率▼ / 覚醒妨害** family (`ends_at_two_min`, category `04`) self-ends the instant remaining time drops below 2:00 (`TWO_MIN_ELAPSED_CUTOFF_MS = 780_000`). NOT a global clear, NOT a usage cutoff. |
| **準備時間短縮** (`shortens_prep`, 戦術加速の陣) | Sets the **next same-side** order's prepare time to `PREP_OVERRIDE_MS = 5_000` (absolute override; no-op if already ≤ 5 s). One-shot. |
| **効果時間短縮** (`shortens_enemy_effect`, 定めの時辰儀) | Sets the effect time of the next enemy-side order **with a timed effect window** (効果時間 > 0) to `ENEMY_EFFECT_OVERRIDE_MS = 60_000` (no-op if already ≤ 60 s). A 0-effect enemy order (persistent/modifier) does **not** consume it — the override stays armed until an effect-duration order arrives. One-shot. |
| Modifiers (`is_modifier`) | The two short-cut orders above (`効果時間 == 0`) are one-shot triggers, not persistent buffs — they fire at prep end and retune the *next* order; the reduction shows as a badge on the target order. |
| Score-ratio end | The **属性効果▼** family ends on a points condition (your pts ≤ ½ enemy). Flagged (`ends_on_score`) for information only — a timer cannot observe score, so it is never auto-ended. |
| **Effect-type mutual exclusion — once per match per side** (`effect_type` / `boosts_attrs` / `conflict_attrs` / `ONCE_PER_MATCH_EXCLUSIVE_GROUPS`) | Governing rule: **only one order of a given effect type may be used per match per side, regardless of level.** Once a side has used an order this match, every order of the same effect type is 使用不可 for the rest of the match — the block does **not** lift when the first order's 効果時間 ends. Two orders are mutually exclusive (`orders_mutually_exclusive`) when ANY of: **(1) same `effect_type`** — the level-stripped `effect_ja` (`effect_type_key` drops `Lv.N`/`Lv.NL`) — the general rule across every category: two 補助スキル発動率増加, two 攻撃力増加, two 火属性効果減少 (element shields), two `[火水]` brackets, etc.; **(2) same boosted-attribute set** (`boosts_attrs` equal) — the cat-01 boost family, robust to the 増/増加 spelling split and the 通常:/特殊: prefixes; **(3) shared restriction attribute** (`conflict_attrs` overlap) — only one 光-effect and one 闇-effect order per match; **(4) a hardcoded group** (今 only 等価契約 全属性 ⇄ 陰陽二律 [光闇]). Different effect types stay independent: 火属性効果増加 ≠ `[火水]` ≠ 火属性効果減少 ≠ 火属性攻撃力増加. The `[火水]`/`[火風]`/全属性 orders have an empty `conflict_attrs` (「…でも使用可能」) and a distinct effect type, so a bracket never blocks a *single* of a shared attribute (a `[火水]` coexists with a 火 single and a 水 single); a 光・風 pair coexists with a 風 single. Per side — 自軍 and 敵軍 never block each other. `blocked_order_ids(resolved, side, now, catalog)` is the pure per-tick query (match-level, so `now` does not change the result); the palette blacks out and disables the unusable tiles. |
| Informational ※ notes | 刻戻りのクロノグラフ's 「同一及び同系統…再度使用不可」 and 革命の御旗's 「劣勢時のみ有効」 are kept in `note_ja` for display only — the tracker logs one activation per order per side, and 劣勢 (score state) is unobservable. |

`resolve_orders(active_orders, by_id)` is a **pure function of the set of
activations** (sorted by activation time), so undo (removing an order) is
just re-resolving the smaller set — there is no hidden modifier state.

## Data (`assets/orders/orders.json` + `order_<id>.jpg`)

Sourced from <https://allbdb.com/order-legion-match/>. The page lists
both paid (有償, `paid.png` badge) and free (no badge) versions of each
effect; the shipped catalogue keeps only the **93 paid** rows
(paid/free counterparts have different names but the same effect),
giving paid-only icons as required.

Each `orders.json` row:

| field | meaning |
|-------|---------|
| `id` | order id (also the icon filename + wiki URL stem). Higher = newer. |
| `name_ja` | Japanese name (orders are displayed in Japanese on every locale). |
| `icon` | `order_<id>.jpg` (120×120 or 312×312 paid art). |
| `effect_ja` | effect description, e.g. `[火水]属性効果増加Lv.5`. |
| `prepare_s` / `effect_s` / `total_s` | 準備 / 効果 / 所要 seconds. |
| `cost`, `rarity`, `category`, `category_code` | metadata. |
| `is_paid` | always true for the shipped catalogue. |
| `shortens_prep`, `shortens_enemy_effect`, `ends_at_two_min`, `ends_on_score` | derived rule flags. |
| `note_ja` | the ※ footnote lines from the order's レギオンマッチスキル text (newline-joined; empty for most orders). |
| `boosts_attrs` | which of 火/水/風/光/闇 the effect increases (category 01 only; 全属性 = all five). Two orders with the **same** non-empty set are mutually exclusive for the match. |
| `conflict_attrs` | attributes named in the order's 「既に他の…使用不可」 note. Two orders that **share** any of these are mutually exclusive for the match. |

The last three fields come from the **per-order detail pages**, not the
list page: the detail page at `allbdb.com/order_<id>/` contains the
レギオンマッチスキル block from which the rule fields are derived and
merged into `orders.json`.

## UI (WebView2 + React)

The order tracker UI is rendered by the WebView2 frontend
(`ui/src/app/OrdersWindow.tsx` + `ui/src/app/Timeline.tsx`), with
session state in `src/allb_timer/webui/orders_service.py`.

* `OrdersWindow.tsx` — the main tracker window. Header shows the live
  battle phase + remaining time; "Clear all" resets activations. Layout:
  palettes on the left, status cards + vertical timeline on the right.
  Undo/redo buttons + Ctrl+Z / Ctrl+Y / Ctrl+Shift+Z are bound (skipped
  while typing in an input). Every mutating op checkpoints the activation
  set (capped at 200).
* `_OrderPalette` (within `OrdersWindow.tsx`) — per-side picker: a
  **deck** section on top (the user's preset hand, in deck order, right-
  click any tile to add/remove) above the searchable / category-filterable
  full catalogue (sorted by recency, then newest). Deck + recency persist
  per side in `~/.nanaho_timer.json` under `order_tracker` (a `pinned`
  list from earlier versions migrates into `deck` on load).

  Tile states: **normal** (clickable), **active** ("used" — dimmed icon,
  accent border, click = cancel with confirm; an order stays "used" for
  the rest of the match once logged), and **blocked** (使用不可 under the
  once-per-match attribute-effect mutual-exclusion rule — greyscaled
  near-black icon, `state="disabled"` so clicks are inert, hover line
  prefixed with a localized ⛔ hint). Active styling wins over blocked.
* **Cancel confirmation** — clicking an *active* tile opens an HTML modal
  (`Modal.tsx`) before removing, so a stray click can't silently drop an
  order's activation time mid-battle. The rAF render loop keeps ticking
  behind the modal.
* Per-side live **status cards** always show the running order, its
  phase countdown, and the battle-clock moment it ends. While an order
  is still casting (and for the queued "Next" order) the card also pins
  the battle-clock **activation moment** (`order_activates_at`) - the
  fixed target players micro-adjust against. While casting it is
  **appended to the countdown line** (not a third line): the card is
  sized for name + two detail lines, and a third line grew the card row
  and pushed the timeline down whenever an order was casting. Detail
  lines are nowrap+ellipsis for the same reason. The reading is skipped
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
  until the order fires; slides below the name block when the prepare
  segment is short, and skipped when the 2:00 cap lands mid-prepare),
  an `ends at M:SS left` stamp at the bar end, the amber dashed 2:00
  cutoff, and a "now" line with a remaining-time chip sweeping down the
  ruler. Badges: `⚡`
  prep-reduced, `✂` effect-reduced, `✕2:00` two-minute-capped. The
  canvas backing store is **supersampled to ≥ 2× CSS px** so small/CJK
  labels stay crisp at 1080p / 100 %. Timeline bars are draggable
  (drag-to-reorder with a true adjacent swap); ±1 s keyboard nudge with
  a live ruler-chip readout. See
  [windows-webview-architecture.md](windows-webview-architecture.md)
  for the drag/swap invariants.

## i18n

All chrome strings (`order_*`, `menu_order_tracker`) are added to every
locale in `core/i18n.py` (en / zh-Hant / zh-Hans / ja). Order **names**
stay Japanese on every locale — they are proper nouns of a Japanese game.
This feature is Windows-only, so no Android/Apple mirroring applies.
