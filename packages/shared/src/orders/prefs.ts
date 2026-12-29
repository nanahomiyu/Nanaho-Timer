/** Deck, recents and layout: they outlive a match and the window. */
import { SIDES, type OrderPrefs } from "./types";

export const RECENT_LIMIT = 32;
/** The desktop host refuses a longer list, an id below 1 or one twice
 * (`usable_order_ids` in `desktop/src-tauri/src/migration.rs`). */
export const ORDER_IDS_MAX = 1024;

/** Any stored value as prefs: malformed entries drop, an unknown layout is
 * `tiles`, and the older `pinned` list becomes the deck. */
export function normalizePrefs(raw: unknown): OrderPrefs {
  const out: OrderPrefs = {
    layout: "tiles",
    us: { deck: [], recent: [] },
    enemy: { deck: [], recent: [] },
  };
  if (typeof raw !== "object" || raw === null) return out;
  const blob = raw as Record<string, unknown>;
  if (blob.layout === "list") out.layout = "list";
  for (const side of SIDES) {
    const sideBlob = blob[side];
    if (typeof sideBlob !== "object" || sideBlob === null) continue;
    const sb = sideBlob as Record<string, unknown>;
    out[side].deck = idList(Array.isArray(sb.deck) ? sb.deck : sb.pinned);
    out[side].recent = idList(sb.recent);
  }
  return out;
}

function idList(raw: unknown): number[] {
  if (!Array.isArray(raw)) return [];
  const out: number[] = [];
  for (const item of raw) {
    // Numbers and numeric strings only: null and booleans drop.
    let n = NaN;
    if (typeof item === "number") n = Math.trunc(item);
    else if (typeof item === "string" && item.trim() !== "")
      n = Math.trunc(Number(item));
    if (Number.isSafeInteger(n) && n > 0 && !out.includes(n)) out.push(n);
    if (out.length === ORDER_IDS_MAX) break;
  }
  return out;
}

export function copyPrefs(prefs: OrderPrefs): OrderPrefs {
  return {
    layout: prefs.layout,
    us: { deck: [...prefs.us.deck], recent: [...prefs.us.recent] },
    enemy: { deck: [...prefs.enemy.deck], recent: [...prefs.enemy.recent] },
  };
}

export function samePrefs(a: OrderPrefs, b: OrderPrefs): boolean {
  return JSON.stringify(copyPrefs(a)) === JSON.stringify(copyPrefs(b));
}

/** `remote` with the edits that led from `base` to `local` made on it. */
export function rebasePrefs(
  base: OrderPrefs,
  local: OrderPrefs,
  remote: OrderPrefs,
): OrderPrefs {
  const out = copyPrefs(remote);
  if (local.layout !== base.layout) out.layout = local.layout;
  for (const side of SIDES) {
    const was = base[side];
    const now = local[side];
    const deck = remote[side].deck.filter(
      (id) => now.deck.includes(id) || !was.deck.includes(id),
    );
    const added = now.deck.filter(
      (id) => !was.deck.includes(id) && !deck.includes(id),
    );
    out[side].deck = [...deck, ...added];
    const used = newlyUsed(was.recent, now.recent);
    const others = remote[side].recent.filter((id) => !used.includes(id));
    out[side].recent = [...used, ...others].slice(0, RECENT_LIMIT);
  }
  return out;
}

/** The ids put at the front of `was` to make `now`. */
function newlyUsed(was: number[], now: number[]): number[] {
  for (let k = 0; k < now.length; k++) {
    const used = now.slice(0, k);
    const rest = was.filter((id) => !used.includes(id));
    if (now.slice(k).every((id, i) => id === rest[i])) return used;
  }
  return now;
}
