import {
  useLayoutEffect,
  useRef,
  useState,
  type CSSProperties,
  type ReactNode,
} from "react";
import type { Translate } from "../../lib/i18n";
import { HAND_SIZE, practiceCore, ST } from "../../lib/practice/practiceCore";
import { imeKey } from "../../lib/shortcuts";
import { cardMove, handFrame, type Hand, type HandPhase } from "./handMotion";
import type { Config } from "./round";
import "./cards.css";

const elements = ["fire", "wind", "water"];
// Original compass, crystal and botanical marks. The small filled glyphs
// identify elements independently of the colour of the glass.
const sigils = [
  "M24 3 29 18 43 24 29 30 24 45 19 30 5 24 19 18Z M24 17 31 24 24 31 17 24Z",
  "M24 4 40 32 8 32Z M24 44 8 16 40 16Z",
  "M24 4 39 13 39 31 24 44 9 31 9 13Z M9 13 24 19 39 13 M24 19V44 M9 31 24 25 39 31",
  "M24 43V15 M24 28Q7 24 7 10Q22 11 24 28 M24 33Q41 29 41 15Q26 16 24 33 M20 10 24 5 28 10 24 15Z",
  "M27 5A19 19 0 1 0 43 30Q22 37 27 5Z M36 9 38 15 44 17 38 19 36 25 34 19 28 17 34 15Z",
  "M24 4Q4 24 24 44Q44 24 24 4Z M4 24Q24 4 44 24Q24 44 4 24Z M24 17 31 24 24 31 17 24Z",
  "M5 25Q14 13 23 23T43 20 M7 33Q16 21 25 31T41 29 M14 15A11 11 0 0 1 35 16 M24 3V7 M8 9 11 12 M40 9 37 12",
  "M24 5 42 24 24 43 6 24Z M24 13 35 24 24 35 13 24Z M6 24H42 M24 5V43",
];
const badges = [
  <path d="M13 1C15 7 21 9 20 15A8 8 0 0 1 4 15Q4 11 8 8Q8 12 11 13Q10 8 13 1Z" />,
  <path
    d="M2 8H13A3 3 0 1 0 10 5M2 12H18A3 3 0 1 1 15 15M3 17H10"
    fill="none"
    stroke="currentColor"
    strokeWidth="2.6"
    strokeLinecap="round"
  />,
  <path d="M12 1C15 7 20 10 20 15A8 8 0 0 1 4 15C4 10 9 6 12 1Z" />,
];

export function CardFace({
  kind,
  ring,
  children,
}: {
  kind: number;
  ring: boolean;
  children?: ReactNode;
}) {
  const element = practiceCore.cardElement(kind);
  return (
    <span
      aria-hidden="true"
      className="pr-gem"
      data-element={elements[element]}
      data-ring={ring || undefined}
    >
      <svg
        className="pr-sigil"
        viewBox="0 0 48 48"
        fill="none"
        stroke="currentColor"
        strokeWidth="2.3"
        strokeLinecap="round"
        strokeLinejoin="round"
      >
        <path d={sigils[kind % sigils.length]} />
      </svg>
      {ring && <span className="pr-ring" />}
      {children}
      <span className="pr-rim" />
      <span className="pr-badge">
        <svg viewBox="0 0 24 24" fill="currentColor">
          {badges[element]}
        </svg>
      </span>
    </span>
  );
}

/** The card's key, shown where there is a keyboard and a mouse. */
const Key = ({ slot }: { slot: number }) => (
  <kbd aria-hidden="true">{slot + 1}</kbd>
);

interface Props {
  config: Config;
  hand: Hand;
  reduced: boolean;
  resting: boolean;
  t: Translate;
  disabled: boolean;
  onCard: (slot: number, stamp: number) => void;
}

export function Cards({
  config,
  hand,
  reduced,
  resting,
  t,
  disabled,
  onCard,
}: Props) {
  const row = useRef<HTMLDivElement>(null);
  const { nextHand: state, motion } = hand;
  const [phase, setPhase] = useState<HandPhase>("settled");
  const settled = useRef<Hand | null>(null);

  // Only the phase boundaries change the DOM. Sample one clock for all five
  // faces and their gauges, without polling the session or ticking Play.
  useLayoutEffect(() => {
    if (!hand.motion) return;
    const node = row.current!;
    const { style } = node;
    // Turning motion back on must never replay a deal that already settled.
    const still = reduced || settled.current === hand;
    let last: HandPhase | undefined;
    const loop = config.clock.loop(() => {
      const frame = handFrame(hand, config.clock.now(), still);
      const changed = last !== frame.phase;
      if (changed) {
        last = frame.phase;
        if (last === "settled") settled.current = hand;
        setPhase(last);
      }
      if (changed || frame.phase === "flash" || frame.phase === "fade") {
        style.setProperty("--swell", String(frame.scale));
        style.setProperty("--flash", String(frame.flash));
        style.setProperty("--halo-scale", String(frame.haloScale));
        style.setProperty("--fade", String(frame.alpha));
      }
      if (changed || frame.phase !== "settled") {
        style.setProperty("--shift", String(frame.shift));
        style.setProperty("--rise", String(frame.rise));
      }
      if (changed || resting) {
        node.toggleAttribute(
          "data-cooling",
          resting && frame.openDegrees < 360,
        );
        style.setProperty("--open", frame.openDegrees + "deg");
      }
      return frame.active ? frame.wait : null;
    });
    loop.wake();
    return loop.stop;
  }, [hand, config.clock, reduced, resting]);

  return (
    <div
      ref={row}
      role="group"
      aria-label={t("practice_cards_a11y")}
      className="pr-hand"
      data-phase={phase}
      data-resting={resting || undefined}
      onContextMenu={(e) => e.preventDefault()}
    >
      {Array.from({ length: HAND_SIZE }, (_, slot) => {
        const kind = state[ST.hand + slot];
        const ring = !!state[ST.rings + slot];
        const element = t(
          "practice_element_" + elements[practiceCore.cardElement(kind)],
        );
        let label = t("practice_card_a11y", slot + 1, HAND_SIZE, element);
        if (ring) label = t("practice_card_ringed", label);
        if (resting) label = t("practice_card_resting", label);
        const movement =
          motion && phase !== "settled"
            ? cardMove(slot, motion.tappedSlot)
            : undefined;
        const oldSlot = movement === "shift" ? slot + 1 : slot;
        // The key number belongs to the place: a card takes its new one when
        // the others go dark, and the used card's goes at that moment.
        const seat = phase === "flash" ? oldSlot : slot;
        const glow =
          motion && phase === "flash" && movement !== "deal"
            ? !!motion.prevHand[ST.rings + oldSlot]
            : ring;
        return (
          <button
            key={slot}
            type="button"
            className="pr-slot"
            style={{ "--i": slot } as CSSProperties}
            aria-label={label}
            aria-keyshortcuts={String(slot + 1)}
            aria-disabled={disabled || resting}
            onPointerDown={(e) => {
              if (e.button === 0) onCard(slot, e.nativeEvent.timeStamp);
            }}
            onKeyDown={(e) => {
              if (
                imeKey(e.nativeEvent) ||
                e.altKey ||
                e.ctrlKey ||
                e.metaKey ||
                !["Enter", " "].includes(e.key)
              )
                return;
              e.preventDefault();
              if (!e.repeat) onCard(slot, e.nativeEvent.timeStamp);
            }}
            onClick={(e) => {
              if (e.detail === 0) onCard(slot, e.nativeEvent.timeStamp);
            }}
          >
            <span className="pr-dealt" data-move={movement}>
              <CardFace kind={kind} ring={glow}>
                {resting && <span className="pr-shadow" />}
              </CardFace>
              <Key slot={seat} />
            </span>
            {motion?.tappedSlot === slot &&
              (phase === "flash" || phase === "fade") && (
                <span className="pr-depart">
                  <CardFace
                    kind={motion.prevHand[ST.hand + slot]}
                    ring={!!motion.prevHand[ST.rings + slot]}
                  >
                    <span className="pr-flash" />
                  </CardFace>
                  {!reduced && <span className="pr-halo" />}
                  {phase === "flash" && <Key slot={slot} />}
                </span>
              )}
          </button>
        );
      })}
    </div>
  );
}
