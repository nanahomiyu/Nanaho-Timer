/**
 * The guide button combines Mannaz in pink and Tir in cyan on a 24 px
 * grid. Draw shared strokes last in white so both runes stay legible
 * in either theme.
 *
 * Each stroke has a glow, a body and a bright core. Below 24 px a
 * blurred glow would merge the layers, so use wider, crisp strokes.
 */
import { useId } from "react";
import { BIND_RUNE } from "@nanaho/shared/design";

const { order, paths, colours } = BIND_RUNE;

/** Stroke widths (user units) and glow, per size class. */
const NEON = { glow: 1.7, body: 1.0, core: 0.48, blur: 0.3 };
const ICON = { glow: 2.7, body: 1.75, core: 0.85, glowOpacity: 0.5 };

function Layer(props: {
  i: 0 | 1 | 2;
  width: number;
  filter?: string;
  opacity?: number;
}) {
  return (
    <g strokeWidth={props.width} filter={props.filter} opacity={props.opacity}>
      {order.map((k) => (
        <path key={k} stroke={colours[k][props.i]} d={paths[k]} />
      ))}
    </g>
  );
}

export function BindRune(props: { size: number; className?: string }) {
  const id = `rune-${useId().replace(/[^a-zA-Z0-9_-]/g, "")}`;
  const neon = props.size >= 24;
  return (
    <svg
      viewBox="0 0 24 24"
      width={props.size}
      height={props.size}
      fill="none"
      strokeLinecap="round"
      strokeLinejoin="round"
      aria-hidden="true"
      focusable="false"
      className={props.className ? `rune ${props.className}` : "rune"}
    >
      {neon ? (
        <>
          <defs>
            <filter id={id} x="-30%" y="-30%" width="160%" height="160%">
              <feGaussianBlur stdDeviation={NEON.blur} />
            </filter>
          </defs>
          <Layer i={0} width={NEON.glow} filter={`url(#${id})`} />
          <Layer i={1} width={NEON.body} />
          <Layer i={2} width={NEON.core} />
        </>
      ) : (
        <>
          <Layer i={0} width={ICON.glow} opacity={ICON.glowOpacity} />
          <Layer i={1} width={ICON.body} />
          <Layer i={2} width={ICON.core} />
        </>
      )}
    </svg>
  );
}
