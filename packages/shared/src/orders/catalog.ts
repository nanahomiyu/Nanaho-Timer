/** The order catalogue (`assets/orders/orders.json`), parsed. */
import type { OrderDefDto } from "./types";

/** Strip the level suffix, including an optional trailing L ("…Lv.5L").
 * Keep the 通常: and 特殊: prefixes so those types stay distinct. */
const LEVEL_SUFFIX_RE = /Lv\.?\s*\d+L?/g;

export function effectTypeKey(effectJa: string): string {
  return effectJa.replace(LEVEL_SUFFIX_RE, "").trim();
}

/** Static definition of one order: the parsed `orders.json` row plus the
 * derived flags. */
export interface OrderDef {
  id: number;
  nameJa: string;
  icon: string;
  effectJa: string;
  prepareS: number;
  effectS: number;
  cost: number;
  rarity: string;
  category: string;
  categoryCode: string;
  shortensPrep: boolean;
  shortensEnemyEffect: boolean;
  endsAtTwoMin: boolean;
  effectType: string;
  isModifier: boolean;
  isPersistent: boolean;
  boostsAttrs: ReadonlySet<string>;
  conflictAttrs: ReadonlySet<string>;
}

function toInt(v: unknown): number {
  const n = typeof v === "number" ? v : typeof v === "string" ? Number(v) : NaN;
  return Number.isFinite(n) ? Math.trunc(n) : 0;
}

function toStr(v: unknown): string {
  return typeof v === "string" ? v : "";
}

/** A pre-restriction catalogue or malformed entry
 * degrades to the empty set (no conflict rule). */
function attrSet(raw: unknown): ReadonlySet<string> {
  if (!Array.isArray(raw)) return new Set();
  return new Set(
    raw.filter((x): x is string => typeof x === "string" && x !== ""),
  );
}

/** One catalogue row, or null without a usable id: one bad row must not
 * take down the tracker. */
export function parseOrderDef(data: Record<string, unknown>): OrderDef | null {
  const id = toInt(data.id);
  if (id <= 0) return null;
  const effectJa = toStr(data.effect_ja);
  const effectS = toInt(data.effect_s);
  const shortensPrep = data.shortens_prep === true;
  const shortensEnemyEffect = data.shortens_enemy_effect === true;
  const isModifier = shortensPrep || shortensEnemyEffect;
  return {
    id,
    nameJa: toStr(data.name_ja),
    icon: toStr(data.icon),
    effectJa,
    prepareS: toInt(data.prepare_s),
    effectS,
    cost: toInt(data.cost),
    rarity: toStr(data.rarity),
    category: toStr(data.category),
    categoryCode: toStr(data.category_code),
    shortensPrep,
    shortensEnemyEffect,
    endsAtTwoMin: data.ends_at_two_min === true,
    effectType: effectTypeKey(effectJa),
    isModifier,
    // 効果時間 == 0 non-modifier orders apply a permanent change at prep
    // end; modifiers also have 0 effect but retune the next order instead.
    isPersistent: effectS === 0 && !isModifier,
    boostsAttrs: attrSet(data.boosts_attrs),
    conflictAttrs: attrSet(data.conflict_attrs),
  };
}

/** Every order, newest order first. */
export function parseCatalog(raw: unknown): OrderDef[] {
  if (!Array.isArray(raw)) return [];
  const orders = raw
    .filter(
      (row): row is Record<string, unknown> =>
        typeof row === "object" && row !== null,
    )
    .map(parseOrderDef)
    .filter((o): o is OrderDef => o !== null);
  orders.sort((a, b) => b.id - a.id);
  return orders;
}

export function orderDefDto(o: OrderDef): OrderDefDto {
  return {
    id: o.id,
    nameJa: o.nameJa,
    icon: o.icon,
    effectJa: o.effectJa,
    prepareS: o.prepareS,
    effectS: o.effectS,
    cost: o.cost,
    rarity: o.rarity,
    category: o.category,
    categoryCode: o.categoryCode,
    isModifier: o.isModifier,
    isPersistent: o.isPersistent,
    endsAtTwoMin: o.endsAtTwoMin,
    effectType: o.effectType,
    shortensPrep: o.shortensPrep,
    shortensEnemyEffect: o.shortensEnemyEffect,
  };
}

export function indexById<T extends { id: number }>(
  catalog: readonly T[],
): Map<number, T> {
  return new Map(catalog.map((o) => [o.id, o]));
}
