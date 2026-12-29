import { type CSSProperties, type ReactNode } from "react";
import {
  LEGION_NAMES,
  type LayoutPart,
  type PracticeLayout,
  type Rect,
} from "@nanaho/shared/practice";
import type { Translate } from "../../lib/i18n";
import { place } from "./stage";

const icons: [LayoutPart, string, string][] = [
  [
    "list",
    "1 3 28 18",
    "M1 3h28v14l-4 4H1zm4 4v1.6h2V7zm4 0v1.6h16V7zm-4 4v1.6h2V11zm4 0v1.6h16V11zm-4 4v1.6h2V15zm4 0v1.6h14V15z",
  ],
  [
    "emote",
    "1 1 22 22",
    "M1 12a11 11 0 1 0 22 0 11 11 0 1 0-22 0m6-3a2 2 0 1 0 4 0 2 2 0 1 0-4 0m6 0a2 2 0 1 0 4 0 2 2 0 1 0-4 0M5.6 14a6.7 6.7 0 0 0 12.8 0Z",
  ],
  [
    "pencil",
    "2 0 20.5 23",
    "m2 20 1.4-6.2L14 3.2l5 5L8.4 18.8zm13-18 1-1q1-1 2 0l3 3q1 1 0 2l-1 1zM7 21.6h14V23H7z",
  ],
  [
    "bubble",
    "1 1 26 22",
    "M3 1h22q2 0 2 2v14q0 2-2 2v4l-5-4H3q-2 0-2-2V3q0-2 2-2zm3 9a1.6 1.6 0 1 0 3.2 0 1.6 1.6 0 1 0-3.2 0m6.4 0a1.6 1.6 0 1 0 3.2 0 1.6 1.6 0 1 0-3.2 0m6.4 0a1.6 1.6 0 1 0 3.2 0 1.6 1.6 0 1 0-3.2 0",
  ],
];

/** The legion names, MENU, left button and bottom row are decorative.
 * Only the cards and HOME accept presses. */
export function Scenery({
  layout: { rects, text },
  t,
}: {
  layout: PracticeLayout;
  t: Translate;
}) {
  const name = (side: "left" | "right", part: LayoutPart) => (
    <div
      className="pr-plate pr-name"
      data-side={side}
      lang="ja"
      style={{
        ...place(rects[part]),
        fontSize: text.name,
        paddingLeft: text.namePad,
        gap: text.nameGap,
      }}
    >
      <svg viewBox="0 0 16 16" style={{ width: text.nameSquare }}>
        <path className="pr-name-back" d="M7 7h11v11H7z" />
        <path d="M1 5V1h4M11 1h4v4M15 11v4h-4M5 15H1v-4" />
        <path className="pr-name-front" d="M4.5 4.5h7v7h-7z" />
      </svg>
      {LEGION_NAMES[side]}
    </div>
  );
  return (
    <div aria-hidden="true">
      <div className="pr-strip" style={place(rects.chatStrip)} />
      <div className="pr-top-row">
        {name("left", "nameLeft")}
        {name("right", "nameRight")}
        <div
          className="pr-plate pr-menu"
          style={{ ...place(rects.menu), fontSize: text.menu }}
        >
          <span className="pr-caps">{t("practice_hud_menu")}</span>
        </div>
      </div>
      <div className="pr-emblem" style={place(rects.emblem)}>
        <svg viewBox="0 0 85 85">
          <path d="M12.4 12.4l3.2 3.2M72.6 12.4l-3.2 3.2M12.4 72.6l3.2-3.2M72.6 72.6l-3.2-3.2" />
        </svg>
        <svg viewBox="0 0 48 48">
          <path d="M24 3l6 12-6 15-6-15zM9 33l5-9-10-9 11 3 6 15zm30 0-5-9 10-9-11 3-6 15z" />
          <path d="M24 3v27M18 15l6-2 6 2M4 15l17 18M44 15 27 33M14 37l10 7 10-7" />
        </svg>
      </div>
      <div
        className="pr-plate pr-auto"
        style={{ ...place(rects.auto), fontSize: text.auto }}
      >
        <span className="pr-caps">AUTO</span>
      </div>
      {icons.map(([part, viewBox, d]) => (
        <svg
          key={part}
          className={`pr-icon pr-${part}`}
          viewBox={viewBox}
          preserveAspectRatio="none"
          style={place(rects[part])}
        >
          <path fillRule="evenodd" d={d} />
        </svg>
      ))}
    </div>
  );
}

/** Square sparks beside the seam: x from it and size in canvas units, y as a
 * share of the bar, opacity. */
const sparks = [
  [-10, 0.55, 4, 0.6],
  [-27, 0.45, 5, 0.5],
  [-48, 0.75, 3.5, 0.35],
  [-70, 0.2, 3, 0.25],
  [7, 0.25, 3, 0.8],
  [21, 0.5, 5, 0.6],
  [43, 0.72, 4, 0.5],
  [66, 0.22, 3.5, 0.35],
] as const;
const u = (n: number) => `calc(${n} * var(--u))`;

/** Both sides hang on the seam, so one transform moves the whole bar. */
export function ScoreBar({
  rect,
  share,
  lively,
  still,
}: {
  rect: Rect;
  /** Our part, 0 to 1. */
  share: number;
  /** Battle effects are on: the sparks are there. */
  lively: boolean;
  /** No call has counted yet: the bar only stands there. */
  still: boolean;
}) {
  return (
    <div
      className="pr-balance"
      aria-hidden="true"
      style={{ ...place(rect), "--share": share } as CSSProperties}
    >
      <div className="pr-tube">
        <span>
          <i />
          <i />
          {/* New with every change: the glow and the drift run once. */}
          <Seam key={share} still={still}>
            {lively &&
              sparks.map(([x, y, size, opacity]) => (
                <b
                  key={x}
                  data-side={x < 0 ? "left" : "right"}
                  style={{
                    left: u(x),
                    top: y * 100 + "%",
                    width: u(size),
                    height: u(size),
                    opacity,
                  }}
                />
              ))}
          </Seam>
        </span>
      </div>
      <span>
        <svg viewBox="0 0 20 16">
          <path d="M2 1.5h16L10 14Z" />
          <path d="M10 14v12" />
        </svg>
      </span>
    </div>
  );
}
const Seam = (props: { still: boolean; children: ReactNode }) => (
  <span className="pr-seam" data-still={props.still || undefined}>
    {props.children}
  </span>
);

/** Hits in a row: a ring of five segments, full after five, then over again. */
export function Streak({
  n,
  layout: { rects, text },
}: {
  n: number;
  layout: PracticeLayout;
}) {
  const lit = n === 0 ? 0 : ((n - 1) % 5) + 1;
  return (
    <div
      className="pr-streak"
      data-on={n > 0 || undefined}
      aria-hidden="true"
      style={{ ...place(rects.streak), fontSize: text.streak }}
    >
      <svg viewBox="0 0 48 48">
        <circle
          cx="24"
          cy="24"
          r="21.5"
          pathLength="100"
          strokeDasharray="16 4"
        />
        <circle
          cx="24"
          cy="24"
          r="21.5"
          pathLength="100"
          strokeDasharray={Array.from({ length: 5 }, (_, i) =>
            i < lit ? "16 4" : "0 20",
          ).join(" ")}
        />
      </svg>
      {n ? (
        <b>×{n}</b>
      ) : (
        <svg className="pr-swap" viewBox="0 0 32 32">
          <path d="M3 15a13 13 0 0 1 23-7l1 2m2 7A13 13 0 0 1 6 24l-1-2" />
          <path d="m21 9 6 1 1-6M4 28l1-6 6 1" />
        </svg>
      )}
    </div>
  );
}
