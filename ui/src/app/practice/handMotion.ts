import { HAND_SIZE, ST } from "../../lib/practice/practiceCore";

/** The WASM state records are independent snapshots. Retain just the two
 * sides of the latest use, even if the previous draw was still in flight. */
export interface Hand {
  nextHand: Float64Array;
  motion?: {
    prevHand: Float64Array;
    tappedSlot: number;
    tapAtMs: number;
    execAtMs: number;
  };
}

export type HandPhase = "flash" | "fade" | "refill" | "settled";

/** Time the card effects from the press so they stay aligned after a late frame. */
const WASH_MS = 67;
const HALO_MS = 133;
const SWELL_MS = 167;
/** The others go dark, the used card goes and the new one starts to rise. */
export const EXEC_MS = 233;
const FADE_MS = 200;
/** The row closes this long after that. */
const CLOSE_MS = 300;
const SHIFT_MS = 500;
const RISE_MS = 1000;
/** 300 canvas units below its place, in slot pitches of 119. */
const RISE = 2.52;
/** The rest of the cooldown sweep is decoration: 30 Hz is plenty. */
const SWEEP_MS = 1000 / 30;

export function advanceHand(
  prevHand: Float64Array,
  nextHand: Float64Array,
  tappedSlot: number,
  tapAtMs: number,
): Hand {
  return {
    nextHand,
    motion: { prevHand, tappedSlot, tapAtMs, execAtMs: tapAtMs + EXEC_MS },
  };
}

/** Slots and their hit targets are always in the core's new order. Only
 * their artwork starts at the old position. */
export function cardMove(slot: number, tappedSlot: number) {
  if (slot === HAND_SIZE - 1) return "deal";
  return slot >= tappedSlot ? "shift" : undefined;
}

const unit = (v: number) => Math.max(0, Math.min(1, v));
const remaining = (u: number) => (1 - unit(u)) ** 2;

/** Sample the raw round clock directly. No integrated frame deltas, so a
 * late event or a skipped frame still lands at the same pose.
 * Distances are in slot pitches, measured from the final seated positions.
 * `still` (reduced motion, or a deal that already settled): the pressed card
 * only lights up, and the new hand is there at once when it goes. */
export function handFrame(hand: Hand, at: number, still: boolean) {
  const { motion, nextHand } = hand;
  const age = motion ? Math.max(0, at - motion.tapAtMs) : Infinity;
  const sinceExec = motion ? at - motion.execAtMs : Infinity;
  const unlock = nextHand[ST.unlock];
  const cooling = motion && sinceExec >= 0 && at < unlock;
  const phase: HandPhase =
    sinceExec < 0
      ? "flash"
      : still || sinceExec >= RISE_MS
        ? "settled"
        : sinceExec < FADE_MS
          ? "fade"
          : "refill";
  const active = phase !== "settled" || (unlock >= 0 && at < unlock);
  const moving = phase !== "settled";
  const used = phase === "flash" || phase === "fade";
  return {
    phase,
    // Light, ring and size reach their end and stay: the whole card fades.
    scale: used && !still ? 1 + 0.02 * unit(age / SWELL_MS) : 1,
    flash: used ? 0.8 * unit(age / WASH_MS) : 0,
    haloScale: used ? 0.5 + 0.73 * (1 - remaining(age / HALO_MS)) : 1,
    alpha: used ? 1 - unit(sinceExec / FADE_MS) : 0,
    shift: moving ? remaining((sinceExec - CLOSE_MS) / SHIFT_MS) : 0,
    rise: moving ? RISE * remaining(sinceExec / RISE_MS) : 0,
    openDegrees: cooling ? (360 * sinceExec) / (unlock - motion.execAtMs) : 360,
    active,
    /** Until the next draw: 0 = the next frame, while the refill is moving. */
    wait:
      active && sinceExec >= RISE_MS
        ? Math.max(1, Math.min(SWEEP_MS, unlock - at))
        : 0,
  };
}
