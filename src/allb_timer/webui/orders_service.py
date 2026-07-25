"""Order-tracker session state for the WebView2 UI.

Wraps the pure model in :mod:`allb_timer.core.orders` with the small
amount of mutable session state the live tracker surfaces: the
activation set, the monotonic ``seq`` counter, and the per-side
deck / recent preference lists.

Authority split with the frontend:

* **Python decides** activation times (from the disciplined clock's
  boundaries — never trusting a client-supplied elapsed time), resolves
  the timeline (``resolve_orders``), and computes the per-side blocked
  sets (once-per-match effect-type exclusion).
* **JS renders**: it receives resolved windows as static millisecond
  boundaries (``prepStartMs`` / ``prepEndMs`` / ``effectEndMs``) and
  classifies CASTING / ACTIVE / ENDED per animation frame with plain
  comparisons — zero Python work per tick.

State is recomputed and re-pushed only on user actions (activate,
remove, clear, deck edit), preserving the invariant that
``resolve_orders`` stays pure and undo needs no unwinding.
"""

from __future__ import annotations

import logging
import threading
from typing import Callable

from allb_timer.core.orders import (
    ActiveOrder,
    BATTLE_DURATION_MS,
    OrderDef,
    ResolvedOrder,
    Side,
    blocked_order_ids,
    catalog_by_id,
    load_catalog,
    resolve_orders,
)

# Bound on the undo/redo stacks — far beyond any real match's edit count.
_HISTORY_LIMIT = 200


def _layout_anchored(
    windows: list[tuple[int, int]], dragged_index: int, anchor: int
) -> list[int]:
    """Reorder a side's queue by dragging one order, with an adjacent swap.

    ``windows`` is the side's ``(start, length)`` pairs sorted by start;
    ``dragged_index`` is the order under the cursor; ``anchor`` is its drop
    start (clamped to ``[0, BATTLE]``). Returns the new start for every order,
    in the same order as ``windows``. One order per side is still enforced —
    the result never overlaps.

    Two regimes:

    * **Free drop** — the dragged order at ``anchor`` overlaps nothing: it
      stays **exactly** where released and every other order is left alone.
      This is how an order reaches arbitrary free time (e.g. near battle end
      with its effect running off the end, or a deliberate gap in the queue).
    * **Reorder (true swap)** — it overlaps a neighbour AND has crossed at
      least one neighbour's centre (half-overlap): the dragged order and the
      crossed neighbours **rotate positions** — each takes the next one's
      original start, preserving every gap between unrelated orders. Only the
      swapped chain moves; orders that did not cross stay exactly where they
      were. The new order comes from a **half-overlap leading-edge** rule: the
      dragged order moves *above* a neighbour only once its **top** edge rises
      past that neighbour's centre, and *below* a neighbour only once its
      **bottom** edge sinks past that neighbour's centre. Dragging the bottom
      order up past the middle swaps it with the **middle**, never the top;
      dragging to the very top / bottom reaches it regardless of the orders'
      lengths.
    * **Dock (magnetic snap)** — it overlaps a neighbour but crossed no
      centre: the dragged order docks **flush against** the most-overlapped
      neighbour on the side the ordering already dictates (still below an
      originally-above neighbour → starts at its end; still above an
      originally-below neighbour → ends at its start). Only the dragged order
      moves — a sub-half overlap docks instead of snapping back so a drop
      reads as an easy back-to-back placement rather than a rejection, with
      no need for pixel-precise aiming. If no overlapped neighbour admits a
      dock that stays inside ``[0, BATTLE]`` without touching a third order,
      the drag still snaps back (the result must never overlap and never
      shove bystanders).
    """
    starts = [w[0] for w in windows]
    lengths = [w[1] for w in windows]
    n = len(windows)
    len_x = lengths[dragged_index]
    out = list(starts)

    # Free drop: nothing overlaps the dragged order at `anchor` → it stays put.
    drag_end = anchor + len_x
    overlaps = any(
        i != dragged_index and starts[i] < drag_end and anchor < starts[i] + lengths[i]
        for i in range(n)
    )
    if not overlaps:
        out[dragged_index] = anchor
        return out

    # Reorder: rank the neighbours by the half-overlap leading-edge rule.
    # Doubled edges keep the centre compare integer-exact (no 1 ms flicker).
    orig = starts[dragged_index]
    top2 = 2 * anchor       # doubled top edge of the dragged order
    bottom2 = 2 * drag_end  # doubled bottom edge
    before: list[int] = []
    after: list[int] = []
    for i in range(n):
        if i == dragged_index:
            continue
        center2 = 2 * starts[i] + lengths[i]  # doubled centre of neighbour i
        if starts[i] < orig:
            # Originally above: stays above until the dragged top edge passes
            # its centre.
            (after if top2 < center2 else before).append(i)
        else:
            # Originally below: moves above the dragged order once the dragged
            # bottom edge passes its centre.
            (before if bottom2 > center2 else after).append(i)
    before.sort(key=lambda i: starts[i])
    after.sort(key=lambda i: starts[i])

    # Split into orders that actually changed relative position vs. the
    # dragged order (the "swapped chain") and those that stayed put. Only the
    # chain rotates; unrelated orders keep their original starts so gaps
    # between them are preserved.
    changed_before = [i for i in before if starts[i] >= orig]  # was below → now above
    changed_after = [i for i in after if starts[i] < orig]     # was above → now below

    if not changed_before and not changed_after:
        # Overlap but no neighbour crossed (less than half) → dock flush
        # against the most-overlapped neighbour on the side the ordering
        # already dictates. Only the dragged order moves; if no overlapped
        # neighbour admits an in-bounds, collision-free dock, snap back.
        overlapped = sorted(
            (
                i
                for i in range(n)
                if i != dragged_index
                and starts[i] < drag_end
                and anchor < starts[i] + lengths[i]
            ),
            key=lambda i: (
                -(
                    min(drag_end, starts[i] + lengths[i])
                    - max(anchor, starts[i])
                ),
                starts[i],
            ),
        )
        for i in overlapped:
            docked = (
                starts[i] + lengths[i] if starts[i] < orig else starts[i] - len_x
            )
            if docked < 0 or docked > BATTLE_DURATION_MS:
                continue
            docked_end = docked + len_x
            collides = any(
                j != dragged_index
                and starts[j] < docked_end
                and docked < starts[j] + lengths[j]
                for j in range(n)
            )
            if not collides:
                out[dragged_index] = docked
                return out
        return out

    # The chain is the dragged order + all crossed neighbours, ordered top to
    # bottom in the new layout. Their original starts, sorted ascending, are
    # reassigned by new-layout rank — a rotation that preserves the gap
    # structure within the chain and leaves unrelated orders untouched.
    chain = changed_before + [dragged_index] + changed_after
    chain_starts = sorted(starts[i] for i in chain)
    for i, s in zip(chain, chain_starts):
        out[i] = s
    return out


def _normalize_prefs(prefs: dict | None) -> dict:
    """Coerce a persisted prefs blob into the in-memory shape.

    Shape: ``{"us": {"deck": [int], "recent": [int]}, "enemy": {...}}``.
    A pre-deck blob that only has the ``pinned`` list migrates it
    into ``deck`` (pins were the deck's ancestor). Any malformed entry is
    dropped so a hand-edited settings file cannot crash the window.
    """
    out = {
        Side.US.value: {"deck": [], "recent": []},
        Side.ENEMY.value: {"deck": [], "recent": []},
    }
    if not isinstance(prefs, dict):
        return out
    for side in (Side.US.value, Side.ENEMY.value):
        side_blob = prefs.get(side)
        if not isinstance(side_blob, dict):
            continue
        for field, legacy in (("deck", "pinned"), ("recent", None)):
            raw = side_blob.get(field)
            if not isinstance(raw, list) and legacy is not None:
                raw = side_blob.get(legacy)
            if not isinstance(raw, list):
                continue
            cleaned: list[int] = []
            for item in raw:
                try:
                    value = int(item)
                except (TypeError, ValueError, OverflowError):
                    continue
                if value not in cleaned:
                    cleaned.append(value)
            out[side][field] = cleaned
    return out


def _prefs_to_dict(prefs: dict) -> dict:
    return {
        side: {"deck": list(prefs[side]["deck"]), "recent": list(prefs[side]["recent"])}
        for side in (Side.US.value, Side.ENEMY.value)
    }


def _order_payload(o: OrderDef) -> dict[str, object]:
    return {
        "id": o.id,
        "nameJa": o.name_ja,
        "icon": o.icon,
        "effectJa": o.effect_ja,
        "prepareS": o.prepare_s,
        "effectS": o.effect_s,
        "cost": o.cost,
        "rarity": o.rarity,
        "category": o.category,
        "categoryCode": o.category_code,
        "isModifier": o.is_modifier,
        "isPersistent": o.is_persistent,
        "endsAtTwoMin": o.ends_at_two_min,
        "effectType": o.effect_type,
        # Which one-shot modifier this order is (for the status-card
        # indicator icons): 準備時間短縮 boosts the next same-side order,
        # 効果時間短縮 nerfs the next enemy-side order.
        "shortensPrep": o.shortens_prep,
        "shortensEnemyEffect": o.shortens_enemy_effect,
    }


def _resolved_payload(r: ResolvedOrder) -> dict[str, object]:
    return {
        "orderId": r.order.id,
        "side": r.side.value,
        "seq": r.active.seq,
        "activatedElapsedMs": r.active.activated_elapsed_ms,
        "prepStartMs": r.prep_start_ms,
        "prepEndMs": r.prep_end_ms,
        "effectEndMs": r.effect_end_ms,
        "isPersistent": r.is_persistent,
        "isModifier": r.is_modifier,
        "prepReduced": r.prep_reduced,
        "effectReduced": r.effect_reduced,
        "twoMinCapped": r.two_min_capped,
        "startDelayed": r.start_delayed,
    }


class OrdersService:
    """Session state + pure-model glue for the order tracker window."""

    def __init__(
        self,
        *,
        initial_prefs: dict | None,
        on_prefs_changed: Callable[[dict], None],
    ) -> None:
        self.catalog = load_catalog()
        self.by_id = catalog_by_id(self.catalog)
        self._prefs = _normalize_prefs(initial_prefs)
        self._on_prefs_changed = on_prefs_changed
        self._active: dict[tuple[Side, int], ActiveOrder] = {}
        self._seq = 0
        # Undo/redo over the activation set. Snapshots are cheap (the
        # set is tiny) and ``resolve_orders`` is a pure function of it,
        # so restoring a snapshot restores the whole timeline exactly.
        self._undo_stack: list[tuple[dict[tuple[Side, int], ActiveOrder], int]] = []
        self._redo_stack: list[tuple[dict[tuple[Side, int], ActiveOrder], int]] = []
        # pywebview dispatches bridge calls on worker threads (threaded
        # HTTP adapter), so every read/mutation of the session state
        # goes through this lock.
        self._lock = threading.RLock()

    # -- catalogue -------------------------------------------------------
    def catalog_payload(self) -> list[dict[str, object]]:
        return [_order_payload(o) for o in self.catalog]

    # -- prefs -----------------------------------------------------------
    def prefs_payload(self) -> dict:
        with self._lock:
            return _prefs_to_dict(self._prefs)

    def set_deck(self, side: Side, order_id: int, add: bool) -> None:
        if order_id not in self.by_id:
            return
        with self._lock:
            deck = self._prefs[side.value]["deck"]
            if add and order_id not in deck:
                deck.append(order_id)
            elif not add and order_id in deck:
                deck.remove(order_id)
        self._persist_prefs()

    def _mark_recent(self, side: Side, order_id: int) -> None:
        with self._lock:
            recent = self._prefs[side.value]["recent"]
            if order_id in recent:
                recent.remove(order_id)
            recent.insert(0, order_id)
            del recent[32:]  # keep the recency list bounded
        self._persist_prefs()

    def _persist_prefs(self) -> None:
        try:
            self._on_prefs_changed(_prefs_to_dict(self._prefs))
        except Exception:
            logging.exception("order-tracker prefs persist failed")

    # -- activations -----------------------------------------------------
    def _resolved(self) -> list[ResolvedOrder]:
        return resolve_orders(list(self._active.values()), self.by_id)

    def _checkpoint(self) -> None:
        """Push the current activation set onto the undo stack (call
        under ``self._lock``, before a mutation that succeeded)."""
        self._undo_stack.append((dict(self._active), self._seq))
        del self._undo_stack[:-_HISTORY_LIMIT]
        self._redo_stack.clear()

    def activate(self, side: Side, order_id: int, elapsed_ms: int) -> bool:
        """Log an activation at ``elapsed_ms`` (clock-derived, never client).

        A new order always **enqueues at the end** of its side's queue: its
        start is stamped at ``max(elapsed_ms, side busy-until)`` so it lands
        after every order already queued (or dragged) ahead of it, instead
        of inserting at "now" in front of a later-scheduled order. (Without
        this, a "now" click could sort *before* an order the user had
        dragged into the future, because ``resolve_orders`` orders by
        activation time — the reported insert-instead-of-enqueue bug.)

        Returns False when the order is unknown, already active for the
        side, or blocked by the once-per-match exclusion rule (defence in
        depth — the UI disables blocked tiles).
        """
        key = (side, order_id)
        with self._lock:
            if order_id not in self.by_id or key in self._active:
                return False
            resolved = self._resolved()
            blocked = blocked_order_ids(resolved, side, elapsed_ms, self.catalog)
            if order_id in blocked:
                return False
            side_busy_until = max(
                (r.effect_end_ms for r in resolved if r.side is side),
                default=0,
            )
            enqueue_ms = min(
                max(int(elapsed_ms), side_busy_until), BATTLE_DURATION_MS,
            )
            self._checkpoint()
            self._active[key] = ActiveOrder(
                order_id=order_id,
                side=side,
                activated_elapsed_ms=enqueue_ms,
                seq=self._seq,
            )
            self._seq += 1
        self._mark_recent(side, order_id)
        return True

    def remove(self, side: Side, order_id: int) -> bool:
        """Un-log an activation. The UI confirms before calling this —
        the clicked-at time is unrecoverable (cancel-confirm invariant);
        undo can now bring it back, but only until the history rolls."""
        with self._lock:
            if (side, order_id) not in self._active:
                return False
            self._checkpoint()
            del self._active[(side, order_id)]
            return True

    def move(self, side: Side, order_id: int, new_elapsed_ms: int) -> bool:
        """Re-time an activation (timeline drag), snapped to 1 s.

        ``new_elapsed_ms`` is the drop target (prep-start clamped only to
        ``[0, BATTLE]`` — an order is valid anywhere its prep-start ≥ 0). A
        drop into free space leaves the dragged order exactly where released
        and moves nothing else; a drop that overlaps a neighbour is a reorder
        that swaps adjacent orders in place (half-overlap leading-edge rule) —
        see :func:`_layout_anchored`. One order per side is still enforced (no
        overlaps).

        All same-side activations are rewritten to the resolved layout's
        starts (so a previously queued ``start_delayed`` order keeps its real
        position). ``resolve_orders`` re-derives modifier / exclusion / cap
        rules from the set; since the new starts are non-overlapping and in
        order, its busy-slot rule does not push them further.
        """
        key = (side, order_id)
        with self._lock:
            if key not in self._active:
                return False
            same_side = sorted(
                (r for r in self._resolved() if r.side is side),
                key=lambda r: (r.prep_start_ms, r.active.seq),
            )
            index = next(
                (i for i, r in enumerate(same_side) if r.active.order_id == order_id), None,
            )
            if index is None:
                return False
            windows = [
                (r.prep_start_ms, r.effect_end_ms - r.prep_start_ms) for r in same_side
            ]
            raw = round(int(new_elapsed_ms) / 1000) * 1000
            anchor = min(max(raw, 0), BATTLE_DURATION_MS)
            new_starts = _layout_anchored(windows, index, anchor)
            if all(
                r.active.activated_elapsed_ms == s
                for r, s in zip(same_side, new_starts)
            ):
                return False
            self._checkpoint()
            for r, s in zip(same_side, new_starts):
                self._active[(side, r.active.order_id)] = ActiveOrder(
                    order_id=r.active.order_id,
                    side=side,
                    activated_elapsed_ms=s,
                    seq=r.active.seq,
                )
            return True

    def clear_all(self) -> None:
        with self._lock:
            if not self._active:
                return
            self._checkpoint()
            self._active.clear()

    def undo(self) -> bool:
        with self._lock:
            if not self._undo_stack:
                return False
            self._redo_stack.append((dict(self._active), self._seq))
            self._active, self._seq = self._undo_stack.pop()
            return True

    def redo(self) -> bool:
        with self._lock:
            if not self._redo_stack:
                return False
            self._undo_stack.append((dict(self._active), self._seq))
            self._active, self._seq = self._redo_stack.pop()
            return True

    def reset(self) -> None:
        """Window closed — activations are session state, not persisted.

        Closing the tracker forgets the match; decks/recents survive
        via prefs. History dies with the session it describes.
        """
        with self._lock:
            self._active.clear()
            self._seq = 0
            self._undo_stack.clear()
            self._redo_stack.clear()

    # -- state push ------------------------------------------------------
    def state_payload(self, now_elapsed_ms: int) -> dict[str, object]:
        with self._lock:
            resolved = self._resolved()
            return {
                "resolved": [_resolved_payload(r) for r in resolved],
                "active": [[s.value, oid] for (s, oid) in self._active],
                "blocked": {
                    side.value: sorted(blocked_order_ids(resolved, side, now_elapsed_ms, self.catalog))
                    for side in (Side.US, Side.ENEMY)
                },
                "prefs": _prefs_to_dict(self._prefs),
                "canUndo": bool(self._undo_stack),
                "canRedo": bool(self._redo_stack),
            }
