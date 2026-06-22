"""Legion Match (レギオンマッチ) order-tracker core model.

This is the pure, UI-free heart of the Windows order tracker. Everything
here is plain arithmetic over **battle-elapsed milliseconds** — 0 at the
moment the 15-minute battle starts, :data:`BATTLE_DURATION_MS` at the end.
The live timer surface already counts *remaining* ms; the tracker converts
once at the call site: ``elapsed = BATTLE_DURATION_MS - remaining_ms``.

Game rules (Assault Lily Last Bullet / ラスバレ Legion Match), confirmed
from the in-game skill text — see ``docs/order-tracker.md``:

* An order runs ``activation -> 準備時間 (casting) -> 効果時間 (active) -> end``.
* **Only one order can run per side at a time** — the prepare window and
  the effect window both occupy the side's single order slot. A click
  logged while the slot is busy is queued: its prepare starts the instant
  the previous order ends (``ResolvedOrder.start_delayed``).
* ``効果時間 == 0`` non-modifier orders apply their change instantly and
  permanently at the end of prepare. They have **no timed effect window**
  (``effect_end == prep_end``) — the timeline shows the prepare phase
  only, and the side's slot frees the moment the prepare completes. The
  ``is_persistent`` flag survives as an informational "permanent" badge.
* The 補助発動率▼ / 覚醒妨害 family (``ends_at_two_min``) force-ends the
  instant Legion Match remaining time drops below 2:00, regardless of any
  leftover 効果時間. This is the only clock-driven force-end in the game.
* 準備時間短縮 (``shortens_prep``) sets the **next same-side** order's
  prepare time to :data:`PREP_OVERRIDE_MS` (no-op if already shorter).
* 効果時間短縮 (``shortens_enemy_effect``) sets the effect time of the next
  enemy-side order **that has a timed effect window** (効果時間 > 0) to
  :data:`ENEMY_EFFECT_OVERRIDE_MS` (no-op if already shorter). A 0-effect
  enemy order (persistent / modifier) does NOT consume the override — it
  stays armed until an effect-duration order arrives.
* **Effect-type mutual exclusion is once per match per side**, NOT a
  time-windowed lock. The governing rule: **only one order of a given effect
  type may be used per match per side, regardless of level.** Once a side has
  used an order this match, every order of the same effect type is unusable
  for the rest of the match — even after the first order's 効果時間 has ended.
  Two orders A and B are mutually exclusive (:func:`orders_mutually_exclusive`)
  when ANY of:
    1. **Same effect type** — the level-stripped effect string
       (:meth:`OrderDef.effect_type`). This is the general rule across every
       category: two 補助スキル発動率増加, two 攻撃力増加, two 火属性効果減少
       (element shields), two ``[火水]`` brackets, … Different types stay
       independent (火属性効果増加 ≠ ``[火水]`` ≠ 火属性効果減少).
    2. **Same boosted-attribute set** (``boosts_attrs`` equal, non-empty) — the
       category-01 boost family, robust to the 増/増加 spelling split and the
       通常:/特殊: prefixes that rule 1 alone would leave distinct.
    3. **Shared restriction attribute** (``conflict_attrs`` overlap) from the
       「※既に他の<A>…使用不可」 note — only one 光-effect and one 闇-effect order
       per match (a 光・風 pair conflicts with a pure-光 order although their
       effect strings and boost sets differ).
    4. **A hardcoded** :data:`ONCE_PER_MATCH_EXCLUSIVE_GROUPS` **group** — today
       only 等価契約 (全属性) ⇄ 陰陽二律 ([光闇]).
  The ``[火水]`` / ``[火風]`` / 全属性 orders carry an empty ``conflict_attrs``
  (「…でも使用可能」), so rule 3 never makes them block a *single* — a ``[火水]``
  bracket coexists with a 火 single and a 水 single (different effect type,
  different boost set, neither restricts the other). The rule is per side —
  自軍 and 敵軍 are tracked independently.

:func:`blocked_order_ids` answers "what is unusable for this side right now"
under all four rules.

:func:`resolve_orders` is a pure function of the *set* of activations, so
removing an order (undo) is just re-resolving the smaller set — there is
no hidden mutable modifier state to unwind.
"""

from __future__ import annotations

import json
import re
from dataclasses import dataclass
from enum import Enum
from pathlib import Path

from allb_timer.core.simple_timer import BATTLE_DURATION_MS

# --- modifier / rule constants (cross-checked against in-game tooltips) ---
# 準備時間短縮Lv.3 -> "次に使うオーダーの準備時間を5秒に変更する"
PREP_OVERRIDE_MS = 5_000
# 効果時間短縮Lv.3 -> "敵が次に使うオーダーの効果時間を60秒に変更する"
ENEMY_EFFECT_OVERRIDE_MS = 60_000
# 覚醒妨害 family -> "残り時間が2分未満になると、その時点でこのオーダーは終了する"
TWO_MIN_REMAINING_MS = 120_000
TWO_MIN_ELAPSED_CUTOFF_MS = BATTLE_DURATION_MS - TWO_MIN_REMAINING_MS  # 780_000

# Hardcoded once-per-match exclusive groups, for pairs whose mutual exclusion
# is NOT derivable from ``boosts_attrs`` equality or ``conflict_attrs`` overlap
# (rules 1 & 2 in ``blocked_order_ids``). Sourced from in-game behaviour, not
# the scraped ※-note text. Today the only such pair is
# 等価契約 (3080, 全属性効果増加) ⇄ 陰陽二律 (3038, [光闇]属性効果増加): different
# boost sets, no shared restriction attribute, yet only one may be used per
# match per side.
ONCE_PER_MATCH_EXCLUSIVE_GROUPS: tuple[frozenset, ...] = (
    frozenset({3080, 3038}),
)

_ORDERS_JSON = Path(__file__).resolve().parent.parent / "assets" / "orders" / "orders.json"


class Side(str, Enum):
    """Which legion activated the order."""

    US = "us"
    ENEMY = "enemy"

    def opponent(self) -> "Side":
        return Side.ENEMY if self is Side.US else Side.US


class OrderPhase(str, Enum):
    CASTING = "casting"  # 準備中 — prepare time elapsing, effect not yet live
    ACTIVE = "active"    # 発動中 — effect currently applied
    ENDED = "ended"


# Strips the level suffix from an effect string so orders that differ only in
# level collapse to one "effect type" key: "攻撃力増加Lv.4" / "攻撃力増加Lv.3"
# -> "攻撃力増加". Also eats a stray trailing "L" seen in the scraped data
# ("[水風]属性効果増加Lv.5L"). The 通常:/特殊: prefix is deliberately kept so
# "通常ダメージ軽減" and "特殊ダメージ軽減" stay distinct types.
_LEVEL_SUFFIX_RE = re.compile(r"Lv\.?\s*\d+L?")


def effect_type_key(effect_ja: str) -> str:
    """Level-independent effect-type key for the once-per-match exclusion.

    Two orders with the same non-empty key deliver the same kind of effect
    (e.g. 補助スキル発動率増加, 攻撃力増加, 火属性効果減少) and so are mutually
    exclusive for a side regardless of level. See :func:`orders_mutually_exclusive`.
    """
    return _LEVEL_SUFFIX_RE.sub("", effect_ja).strip()


def _attr_set(raw: object) -> frozenset:
    """Defensively coerce a persisted attribute list into a frozenset.

    A pre-restriction catalogue (no ``boosts_attrs`` / ``conflict_attrs``
    keys) or a malformed entry degrades to the empty set — no conflict
    rule, same behaviour as before the feature existed.
    """
    if not isinstance(raw, (list, tuple, set, frozenset)):
        return frozenset()
    return frozenset(item for item in raw if isinstance(item, str) and item)


@dataclass(frozen=True, slots=True)
class OrderDef:
    """Static definition of one Legion Match order (paid version)."""

    id: int
    name_ja: str
    icon: str
    effect_ja: str
    prepare_s: int
    effect_s: int
    total_s: int
    cost: int
    rarity: str
    category: str
    category_code: str
    shortens_prep: bool
    shortens_enemy_effect: bool
    ends_at_two_min: bool
    ends_on_score: bool
    # ※-footnote rule data (attribute boost / conflict metadata).
    # ``boosts_attrs``: which of 火水風光闇 this order's effect increases. Two
    #   orders with the SAME non-empty ``boosts_attrs`` are mutually exclusive
    #   for the match (rule 2 in ``orders_mutually_exclusive``).
    # ``conflict_attrs``: the attribute(s) this order's 使用不可 note names.
    #   Two orders sharing any ``conflict_attrs`` are mutually exclusive for
    #   the match (rule 3). ``note_ja``: raw ※ lines.
    note_ja: str = ""
    boosts_attrs: frozenset = frozenset()
    conflict_attrs: frozenset = frozenset()

    @property
    def prepare_ms(self) -> int:
        return self.prepare_s * 1000

    @property
    def effect_ms(self) -> int:
        return self.effect_s * 1000

    @property
    def effect_type(self) -> str:
        """Level-independent effect-type key (see :func:`effect_type_key`)."""
        return effect_type_key(self.effect_ja)

    @property
    def is_modifier(self) -> bool:
        """One-shot orders that retune the *next* order rather than the field."""
        return self.shortens_prep or self.shortens_enemy_effect

    @property
    def is_persistent(self) -> bool:
        """``効果時間 == 0`` non-modifier orders apply a permanent-on-cast change.

        The change is applied instantly at the end of prepare and lasts to
        battle end, but the *order itself* is over at that instant — it has
        no timed effect window and does not hold the side's order slot.

        Modifier orders (準備/効果時間短縮) also have ``効果時間 == 0`` but they
        do not leave a lasting field effect — they fire once at the end of
        their prepare and retune the next order, so they are NOT persistent.
        """
        return self.effect_s == 0 and not self.is_modifier

    @classmethod
    def from_dict(cls, data: dict) -> "OrderDef":
        return cls(
            id=int(data["id"]),
            name_ja=str(data["name_ja"]),
            icon=str(data["icon"]),
            effect_ja=str(data.get("effect_ja", "")),
            prepare_s=int(data.get("prepare_s", 0)),
            effect_s=int(data.get("effect_s", 0)),
            total_s=int(data.get("total_s", 0)),
            cost=int(data.get("cost", 0)),
            rarity=str(data.get("rarity", "")),
            category=str(data.get("category", "")),
            category_code=str(data.get("category_code", "")),
            shortens_prep=bool(data.get("shortens_prep", False)),
            shortens_enemy_effect=bool(data.get("shortens_enemy_effect", False)),
            ends_at_two_min=bool(data.get("ends_at_two_min", False)),
            ends_on_score=bool(data.get("ends_on_score", False)),
            note_ja=str(data.get("note_ja", "")),
            boosts_attrs=_attr_set(data.get("boosts_attrs")),
            conflict_attrs=_attr_set(data.get("conflict_attrs")),
        )


@dataclass(frozen=True, slots=True)
class ActiveOrder:
    """One activation the user has logged for a side, at a battle moment."""

    order_id: int
    side: Side
    activated_elapsed_ms: int
    seq: int  # monotonic insertion counter — stable tie-break for resolve


@dataclass(frozen=True, slots=True)
class ResolvedOrder:
    """An :class:`ActiveOrder` with its modifier-adjusted timeline windows."""

    active: ActiveOrder
    order: OrderDef
    prep_start_ms: int
    prep_end_ms: int
    effect_end_ms: int
    is_persistent: bool
    is_modifier: bool
    prep_reduced: bool
    effect_reduced: bool
    two_min_capped: bool
    # True when the side's slot was busy at click time and the start was
    # pushed back to the previous order's end (one-order-at-a-time rule).
    start_delayed: bool

    @property
    def side(self) -> Side:
        return self.active.side

    def phase_at(self, now_elapsed_ms: int) -> OrderPhase:
        # ``effect_end_ms`` is the order's true end in every case — including
        # the 2:00 cap landing *mid-prepare* (effect_end < prep_end), so the
        # ENDED check must run before the CASTING check.
        if now_elapsed_ms >= self.effect_end_ms:
            return OrderPhase.ENDED
        if now_elapsed_ms < self.prep_end_ms:
            return OrderPhase.CASTING
        return OrderPhase.ACTIVE

    def remaining_in_phase_ms(self, now_elapsed_ms: int) -> int:
        """Milliseconds until the current phase's next boundary (>= 0)."""
        phase = self.phase_at(now_elapsed_ms)
        if phase is OrderPhase.CASTING:
            return max(min(self.prep_end_ms, self.effect_end_ms) - now_elapsed_ms, 0)
        if phase is OrderPhase.ACTIVE:
            return max(self.effect_end_ms - now_elapsed_ms, 0)
        return 0

    def effect_remaining_ms(self, now_elapsed_ms: int) -> int:
        """Milliseconds until the effect (active window) ends (>= 0)."""
        return max(self.effect_end_ms - now_elapsed_ms, 0)

    def has_active_window(self) -> bool:
        """False when the order ends during prep (e.g. 2:00 cap mid-cast)."""
        return self.effect_end_ms > self.prep_end_ms


def load_catalog(path: Path | None = None) -> list[OrderDef]:
    """Load the bundled order catalogue, newest order first."""
    source = path or _ORDERS_JSON
    raw = json.loads(source.read_text(encoding="utf-8"))
    orders = [OrderDef.from_dict(item) for item in raw]
    orders.sort(key=lambda o: o.id, reverse=True)
    return orders


def catalog_by_id(catalog: list[OrderDef]) -> dict[int, OrderDef]:
    return {o.id: o for o in catalog}


def resolve_orders(
    active_orders: list[ActiveOrder],
    by_id: dict[int, OrderDef],
) -> list[ResolvedOrder]:
    """Resolve every activation into modifier-adjusted timeline windows.

    Pure function of ``active_orders``: activations are processed in
    activation-time order (``activated_elapsed_ms``, then ``seq``) so the
    one-shot 準備時間短縮 / 効果時間短縮 modifiers apply to whichever order
    comes next on the relevant side. Result order mirrors the input order.

    Per-side mutual exclusion: only one order can run per side at a time,
    counting both prepare and effect windows. An activation logged while
    the side's slot is busy starts the instant the previous order ends
    (``start_delayed=True``). Because this is recomputed from the full set
    every call, undo (removing an order) automatically un-delays whatever
    was queued behind it.
    """

    ordered = sorted(active_orders, key=lambda a: (a.activated_elapsed_ms, a.seq))
    pending_prep: dict[Side, bool] = {Side.US: False, Side.ENEMY: False}
    pending_effect: dict[Side, bool] = {Side.US: False, Side.ENEMY: False}
    busy_until: dict[Side, int] = {Side.US: 0, Side.ENEMY: 0}
    resolved_by_seq: dict[int, ResolvedOrder] = {}

    for a in ordered:
        order = by_id.get(a.order_id)
        if order is None:
            # Unknown id (e.g. a catalogue change dropped an order that an
            # older session still references). Skip rather than KeyError —
            # resolve runs on the render tick, where an exception would
            # silently stop the loop.
            continue
        eff_prep = order.prepare_ms
        eff_effect = order.effect_ms
        prep_reduced = False
        effect_reduced = False

        # Consume a pending prepare-time override aimed at this side.
        if pending_prep[a.side]:
            pending_prep[a.side] = False
            if eff_prep > PREP_OVERRIDE_MS:
                eff_prep = PREP_OVERRIDE_MS
                prep_reduced = True

        # Consume a pending enemy-effect override aimed at this side.
        # 効果時間短縮 only acts on orders that HAVE a timed effect window —
        # a 効果時間 == 0 order (persistent or modifier) passes through
        # without consuming it, and the override stays armed for the next
        # order with an effect duration (in-game behaviour).
        if pending_effect[a.side] and order.effect_ms > 0:
            pending_effect[a.side] = False
            if eff_effect > ENEMY_EFFECT_OVERRIDE_MS:
                eff_effect = ENEMY_EFFECT_OVERRIDE_MS
                effect_reduced = True

        # One order per side at a time: a click while the slot is busy
        # queues the order to start the instant the previous one ends.
        requested_start = a.activated_elapsed_ms
        prep_start = min(max(requested_start, busy_until[a.side]), BATTLE_DURATION_MS)
        start_delayed = prep_start > requested_start

        prep_end = min(prep_start + eff_prep, BATTLE_DURATION_MS)
        if order.is_modifier or order.is_persistent:
            # Fires/applies instantly at prep end — no timed field window.
            # (Persistent orders leave a permanent change behind, but the
            # *order* is over: the slot frees and nothing keeps counting.)
            effect_end = prep_end
        else:
            effect_end = min(prep_end + eff_effect, BATTLE_DURATION_MS)

        two_min_capped = False
        if order.ends_at_two_min and effect_end > TWO_MIN_ELAPSED_CUTOFF_MS:
            # The whole order self-ends at the cutoff — even mid-prepare,
            # in which case effect_end lands below prep_end and
            # ``phase_at`` / the UI treat the cutoff as the true end.
            # Activated past the cutoff entirely → ends at activation.
            effect_end = max(TWO_MIN_ELAPSED_CUTOFF_MS, prep_start)
            two_min_capped = True

        # ``effect_end`` is the order's true end in every branch above, so
        # it is exactly when the side's slot frees again.
        busy_until[a.side] = max(busy_until[a.side], effect_end)

        resolved_by_seq[a.seq] = ResolvedOrder(
            active=a,
            order=order,
            prep_start_ms=prep_start,
            prep_end_ms=prep_end,
            effect_end_ms=effect_end,
            is_persistent=order.is_persistent,
            is_modifier=order.is_modifier,
            prep_reduced=prep_reduced,
            effect_reduced=effect_reduced,
            two_min_capped=two_min_capped,
            start_delayed=start_delayed,
        )

        # Arm this order's one-shot modifier for the *next* activation.
        if order.shortens_prep:
            pending_prep[a.side] = True
        if order.shortens_enemy_effect:
            pending_effect[a.side.opponent()] = True

    # Preserve the caller's original ordering in the returned list, skipping
    # any activation whose order id was not found in ``by_id``.
    return [resolved_by_seq[a.seq] for a in active_orders if a.seq in resolved_by_seq]


def side_status(
    resolved: list[ResolvedOrder],
    side: Side,
    now_elapsed_ms: int,
) -> tuple[ResolvedOrder | None, ResolvedOrder | None]:
    """Return ``(current, upcoming)`` for one side at a battle moment.

    ``current`` is the order whose life window ``[prep_start, effect_end)``
    contains *now* (at most one exists — :func:`resolve_orders` enforces
    per-side mutual exclusion). ``upcoming`` is the next order whose start
    is still in the future (a queued or pre-logged activation).
    """
    current: ResolvedOrder | None = None
    upcoming: ResolvedOrder | None = None
    for r in sorted(resolved, key=lambda r: (r.prep_start_ms, r.active.seq)):
        if r.side is not side:
            continue
        if r.prep_start_ms <= now_elapsed_ms < r.effect_end_ms:
            current = r
        elif r.prep_start_ms > now_elapsed_ms and upcoming is None:
            upcoming = r
    return current, upcoming


def orders_mutually_exclusive(a: OrderDef, b: OrderDef) -> bool:
    """True when ``a`` and ``b`` cannot both be used by one side in a match.

    The governing rule: **only one order of a given effect type may be used per
    match per side, regardless of level.** Two distinct orders are mutually
    exclusive when ANY of:

    1. **Same effect type** (:meth:`OrderDef.effect_type`, the level-stripped
       effect string) — the general rule covering every category: two
       補助スキル発動率増加, two 攻撃力増加, two 火属性効果減少 (element shields),
       two ``[火水]`` brackets, etc. Different types stay independent
       (火属性効果増加 ≠ ``[火水]``属性効果増加 ≠ 火属性効果減少).
    2. **Same boosted-attribute set** (``boosts_attrs`` equal, non-empty) — the
       category-01 attribute-boost family, robust to the 増/増加 spelling split
       in the source data (水属性効果増Lv.5 and 水属性効果増加Lv.3 are the same
       water boost) and to the 通常:/特殊: prefixes, which rule 1 alone would
       leave as distinct strings.
    3. **Shared restriction attribute** (``conflict_attrs`` overlap) — from the
       「※既に他の<A>…使用不可」 note: the 光・X pairs all name 光 and the 闇・X
       pairs all name 闇, so only one 光-effect and one 闇-effect order per match
       (a 光・風 pair and a pure-光 order conflict though their boost sets and
       effect strings differ).
    4. **Same** :data:`ONCE_PER_MATCH_EXCLUSIVE_GROUPS` **group** — for pairs the
       data can't express, today only 等価契約 (全属性) ⇄ 陰陽二律 ([光闇]).

    An order is never mutually exclusive with itself.
    """
    if a.id == b.id:
        return False
    a_type = a.effect_type
    if a_type and a_type == b.effect_type:
        return True
    if a.boosts_attrs and a.boosts_attrs == b.boosts_attrs:
        return True
    if a.conflict_attrs & b.conflict_attrs:
        return True
    return any(
        a.id in group and b.id in group
        for group in ONCE_PER_MATCH_EXCLUSIVE_GROUPS
    )


def blocked_order_ids(
    resolved: list[ResolvedOrder],
    side: Side,
    now_elapsed_ms: int,
    catalog: list[OrderDef],
) -> frozenset:
    """Order ids unusable for ``side`` because of a once-per-match exclusion.

    Attribute-effect exclusivity is **per match per side, not time-windowed**:
    the moment a side uses an order, every order mutually exclusive with it
    (see :func:`orders_mutually_exclusive`) stays blocked for the rest of the
    match — the block does NOT lift when the first order's 効果時間 ends. The
    set of "used" orders is every same-side activation in ``resolved``,
    regardless of phase, so ``now_elapsed_ms`` does not affect the result
    (kept in the signature for API symmetry with the other query helpers and
    because callers pass the tick's elapsed time uniformly).

    The rule is per side: an enemy order never blocks ours. Pure function —
    recompute per tick, nothing to unwind on undo (removing the activation
    drops it from ``resolved`` and unblocks its exclusion partners). A used
    order is not in its own blocked set; callers render the *active*/used
    state first regardless, so this only styles inactive tiles.
    """
    del now_elapsed_ms  # exclusivity is match-level, not time-windowed
    used = [r.order for r in resolved if r.side is side]
    if not used:
        return frozenset()
    return frozenset(
        o.id
        for o in catalog
        if any(orders_mutually_exclusive(o, u) for u in used)
    )


def format_seconds_clock(ms: int) -> str:
    """Format a non-negative millisecond duration as ``M:SS``."""
    total_seconds = max(ms, 0) // 1000
    minutes, seconds = divmod(total_seconds, 60)
    return f"{minutes}:{seconds:02d}"
