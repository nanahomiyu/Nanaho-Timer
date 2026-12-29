/**
 * Keep the HUD centred on a 1334 x 750 canvas across platforms
 * (`PracticeLayout` on Android and Apple). Only the court extends
 * to the edges. Use canvas units except for minimum sizes in px
 * (dp on Android, pt on Apple).
 */
export const LAYOUT_CANVAS = { w: 1334, h: 750 } as const;
/** The two legions, the same in every language: never translated, never cut. */
export const LEGION_NAMES = {
  left: "バシャンドレ",
  right: "クエレブレ",
} as const;
/** The smallest side of anything that takes a press, px. */
export const TOUCH = 48;

export interface Rect {
  x: number;
  y: number;
  w: number;
  h: number;
}

/** `left`, `right`, `top`: a cutout or a visible system bar. `bottom`: a
 * visible system bar only. `indicator`: a home indicator, which pictures may
 * lie beside or under, but nothing that takes a press. */
export interface LayoutInsets {
  left: number;
  right: number;
  top: number;
  bottom: number;
  indicator: number;
}

type CardSlot = 0 | 1 | 2 | 3 | 4;
export type LayoutPart =
  | "menu"
  | "home"
  | "nameLeft"
  | "nameRight"
  | "battleClock"
  | "scoreLeft"
  | "scoreRight"
  | "scoreBar"
  | `card${CardSlot}`
  | `badge${CardSlot}`
  | "ring"
  | "streak"
  | "emblem"
  | "auto"
  | "list"
  | "emote"
  | "pencil"
  | "bubble"
  | "chatStrip"
  | "chatText"
  | "timingBar"
  | "call"
  | "log"
  | "pill"
  | "subtitle"
  | "homeTouch";

export type LayoutText =
  | "menu"
  | "name"
  | "namePad"
  | "nameSquare"
  | "nameGap"
  | "pillTime"
  | "pillLevel"
  | "battleClock"
  | "score"
  | "auto"
  | "chat"
  | "ringCount"
  | "ringLabel"
  | "streak"
  | "timing";

export interface PracticeLayout {
  /** One canvas unit, px. */
  u: number;
  rects: Record<LayoutPart, Rect>;
  text: Record<LayoutText, number>;
  show: { ringLabel: boolean };
}

const SLOTS = [0, 1, 2, 3, 4] as const;
const centred = (cx: number, cy: number, w: number, h = w): Rect => ({
  x: cx - w / 2,
  y: cy - h / 2,
  w,
  h,
});

/** The scene on a `width` x `height` stage. `timer` is where the player's
 * timer rests: only the pill and the subtitle make room for it. */
export function practiceLayout(
  width: number,
  height: number,
  insets: LayoutInsets,
  timer: Rect | null,
): PracticeLayout {
  const { left, right, top, bottom, indicator } = insets;
  // A cutout lives in the empty side margin. When it is wider the canvas
  // moves aside, and shrinks only when both sides together have no room.
  const u = Math.min(
    (width - left - right) / LAYOUT_CANVAS.w,
    height / LAYOUT_CANVAS.h,
  );
  const canvasW = LAYOUT_CANVAS.w * u;
  const L = Math.max(
    left,
    Math.min((width - canvasW) / 2, width - right - canvasW),
  );
  const R = L + canvasW;
  const T = top;
  const B = height - bottom;
  const mid = (L + R) / 2;

  // Top row.
  const topCy = T + Math.max(30 * u, 16);
  const plateH = Math.max(35 * u, 24);
  const plateY = topCy - plateH / 2;
  const barW = 640 * u;
  const barX = mid - barW / 2;
  const menuW = Math.max(80 * u, 44);
  const menu = { x: R - 10 * u - menuW, y: plateY, w: menuW, h: plateH };
  const home = { x: L + 10 * u, y: plateY, w: menuW, h: plateH };
  const nameX = Math.max(121 * u, 10 * u + menuW + 4);
  const nameW = Math.min(190 * u, barX - 8 * u - L - nameX);
  const namePad = Math.max(3, 10 * u);
  const nameSquare = Math.max(7, 13 * u);
  const nameGap = Math.max(3, 8 * u);
  const nameRoom = nameW - namePad - nameSquare - nameGap - Math.max(2, 4 * u);

  // The hand: the pitch keeps the discs apart, growing to the left.
  const d = Math.max(96 * u, TOUCH);
  const pitch = Math.max(119 * u, d + 3);
  const lift = Math.max(0, indicator + 2 - (140 * u - d / 2) - bottom);
  const handCy = B - 140 * u - lift;
  const s = d / 96;
  const cardX = (i: number) => R - 171 * u - (4 - i) * pitch;
  const cards = Object.fromEntries(
    SLOTS.flatMap((i) => [
      [`card${i}`, centred(cardX(i), handCy, d)],
      [`badge${i}`, centred(cardX(i) + 38 * s, handCy - 32 * s, 53 * s)],
    ]),
  ) as Record<`card${CardSlot}` | `badge${CardSlot}`, Rect>;
  const ringD = 92 * u;

  // Bottom row.
  const rowCy = B - 49 * u;
  const autoW = Math.max(80 * u, 40);
  const pencil = centred(R - 167.5 * u, rowCy, 25.5 * u);
  const stripX = L + 317 * u;
  const chatH = Math.max(18 * u, 12);
  const chatX = L + 343 * u;

  // The app's own parts: the fast/slow bar just above the hand, CALL above it.
  const hitH = Math.max(26 * u, 20);
  const hitW = Math.max(400 * u, 262);
  const timingBar = {
    x: mid - hitW / 2,
    y: handCy - 58.5 * s - Math.max(8 * u, 4) - hitH,
    w: hitW,
    h: hitH,
  };
  const callH = Math.max(142 * u, 80);
  const callCy = Math.min(T + 0.49 * (B - T), timingBar.y - 6 - callH / 2);
  const call = centred(mid, callCy, Math.max(225 * u, 146), callH);
  const logW = Math.min(300 * u, menu.x + menuW - (barX + barW) - 8 * u);
  const log = {
    x: menu.x + menuW - logW,
    y: plateY + plateH + 7,
    w: logW,
    h: Math.max(28 * u, 20),
  };

  // The pill stands 4 px under a timer that rests on its place, while it fits
  // above CALL.
  const pillH = Math.max(32 * u, 22);
  const pillW = Math.max(176 * u, 112);
  const hangs =
    timer !== null &&
    timer.x < mid + pillW / 2 &&
    timer.x + timer.w > mid - pillW / 2;
  const timerEnd = timer ? timer.y + timer.h : 0;
  let pillY = T + 86 * u;
  if (
    hangs &&
    timer.y < pillY + pillH &&
    timerEnd > pillY - 4 &&
    timerEnd + 4 + pillH <= call.y
  )
    pillY = timerEnd + 4;
  // The subtitle is centred in the gap above CALL, or under it when only
  // that one holds a line (27 px).
  const pillEnd = pillY + pillH;
  const from =
    hangs && timer.y < call.y ? Math.max(pillEnd, timerEnd) : pillEnd;
  const callEnd = call.y + call.h;
  const above = { y: from + 4, h: call.y - from - 8 };
  const below = { y: callEnd + 4, h: timingBar.y - callEnd - 8 };
  const slot = above.h >= 27 || above.h >= below.h ? above : below;
  const subW = Math.min(560 * u + 80, 2 * (log.x - 6 - mid));

  return {
    u,
    rects: {
      menu,
      home,
      nameLeft: { x: L + nameX, y: plateY, w: nameW, h: plateH },
      nameRight: { x: R - nameX - nameW, y: plateY, w: nameW, h: plateH },
      battleClock: centred(mid, T + 32.2 * u, 100 * u, 32 * u),
      scoreLeft: { x: barX, y: T + 23 * u, w: 200 * u, h: 25 * u },
      scoreRight: {
        x: barX + barW - 200 * u,
        y: T + 23 * u,
        w: 200 * u,
        h: 25 * u,
      },
      scoreBar: { x: barX, y: T + 56 * u, w: barW, h: 18 * u },
      ...cards,
      ring: centred(
        Math.min(R - 769 * u, cards.card0.x - 4 - ringD / 2),
        handCy,
        ringD,
      ),
      streak: centred(R - 47 * u, B - 146 * u - lift, 66 * u),
      emblem: centred(L + 55 * u, B - 148 * u - lift, 85 * u),
      auto: centred(
        L + 16 * u + autoW / 2,
        B - 48.5 * u,
        autoW,
        Math.max(35 * u, 18),
      ),
      list: centred(L + 170 * u, rowCy, 38 * u, 23 * u),
      emote: centred(L + 260.5 * u, rowCy, 29.3 * u),
      pencil,
      bubble: centred(R - 60 * u, rowCy, 35.7 * u, 27 * u),
      chatStrip: {
        x: stripX,
        y: B - 70 * u,
        w: R - 117 * u - stripX,
        h: 40 * u,
      },
      chatText: {
        x: chatX,
        y: B - 50.5 * u - chatH / 2,
        w: pencil.x - 12 * u - chatX,
        h: chatH,
      },
      timingBar,
      call,
      log,
      pill: { x: mid - pillW / 2, y: pillY, w: pillW, h: pillH },
      subtitle: {
        x: mid - subW / 2,
        y: slot.y,
        w: subW,
        h: Math.max(0, slot.h),
      },
      // HOME takes the whole corner.
      homeTouch: {
        x: L,
        y: T,
        w: Math.max(TOUCH, home.x + menuW - L),
        h: Math.max(TOUCH, topCy + plateH / 2 - T),
      },
    },
    text: {
      menu: Math.max(23.5 * u, 12),
      name: Math.min(Math.max(17 * u, 11), nameRoom / 6.1),
      namePad,
      nameSquare,
      nameGap,
      pillTime: Math.max(24 * u, 16),
      pillLevel: Math.max(16 * u, 11),
      battleClock: 31 * u,
      score: Math.max(23.5 * u, 12),
      auto: Math.max(23.5 * u, 11),
      chat: chatH,
      ringCount: 30 * u,
      ringLabel: Math.max(13 * u, 7),
      streak: Math.max(24 * u, 11),
      timing: Math.max(16 * u, 11),
    },
    // Under 48 px five Chinese letters would touch the arc.
    show: { ringLabel: ringD >= 48 },
  };
}
