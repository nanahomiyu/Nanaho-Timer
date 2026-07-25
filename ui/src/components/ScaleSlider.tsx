/**
 * Overlay-scale slider (50 % – 300 %). Preset stops get tick marks and a
 * gentle "magnetic" snap: dragging within SNAP_RANGE of a preset locks
 * onto it, but the pull is small enough that any in-between value stays
 * reachable. 100 % is the compact default scale.
 *
 * `onPreview` fires on every drag step (live overlay resize, no disk
 * write); `onCommit` fires once on release.
 */

import { useEffect, useRef, useState } from "react";

export const SCALE_MIN = 50;
export const SCALE_MAX = 300;
export const SCALE_PRESETS = [50, 75, 100, 125, 150, 200, 250, 300];
// Keep the magnetic pull gentle — ±2 % was reachable but ±6 % felt like
// the presets were grabbing the thumb. Exact values are always available
// through the editable % field.
const SNAP_RANGE = 2;

export function softSnap(value: number): number {
  for (const preset of SCALE_PRESETS) {
    if (Math.abs(value - preset) <= SNAP_RANGE) return preset;
  }
  return value;
}

export function ScaleSlider(props: {
  value: number;
  onPreview: (value: number) => void;
  onCommit: (value: number) => void;
  /** Localized accessible name for the slider + % field (falls back to a
   * neutral literal so existing call sites stay valid). */
  label?: string;
}) {
  const { value, onPreview, onCommit, label } = props;
  const [dragValue, setDragValue] = useState<number | null>(null);
  // Editing buffer for the manual % field — while non-null the user's
  // keystrokes win over pushed settings values.
  const [editText, setEditText] = useState<string | null>(null);
  const dragging = useRef(false);

  // While the user drags, the local value wins; once released, the
  // settings push becomes authoritative again.
  const shown = dragValue ?? value;

  useEffect(() => {
    if (!dragging.current) setDragValue(null);
  }, [value]);

  const commit = () => {
    dragging.current = false;
    if (dragValue !== null) onCommit(dragValue);
    setDragValue(null);
  };

  const commitText = () => {
    if (editText === null) return;
    const parsed = Number.parseInt(editText.trim(), 10);
    setEditText(null);
    if (!Number.isFinite(parsed)) return;
    const clamped = Math.min(Math.max(parsed, SCALE_MIN), SCALE_MAX);
    if (clamped !== value) onCommit(clamped);
  };

  return (
    <div className="scale-slider">
      <div className="scale-slider-head">
        <input
          className="scale-slider-value"
          inputMode="numeric"
          value={editText ?? String(shown)}
          aria-label={label ? `${label} %` : "scale percent"}
          onFocus={() => setEditText(String(shown))}
          onChange={(e) => {
            // Digits only, and clamp the upper bound as you type (typing
            // can only grow the number, so >max is final immediately;
            // <min may still be a prefix like "7" of "75" — that clamps
            // on commit instead).
            let digits = e.target.value.replace(/\D/g, "").slice(0, 3);
            if (digits && Number(digits) > SCALE_MAX)
              digits = String(SCALE_MAX);
            setEditText(digits);
          }}
          onBlur={commitText}
          onKeyDown={(e) => {
            if (e.key === "Enter") (e.target as HTMLInputElement).blur();
            if (e.key === "Escape") setEditText(null);
          }}
        />
        <span className="scale-slider-unit">%</span>
      </div>
      <input
        type="range"
        className="range"
        min={SCALE_MIN}
        max={SCALE_MAX}
        step={1}
        value={shown}
        aria-label={label ?? "scale"}
        onChange={(e) => {
          dragging.current = true;
          const snapped = softSnap(Number(e.target.value));
          setDragValue(snapped);
          onPreview(snapped);
        }}
        onPointerUp={commit}
        onKeyUp={commit}
        onBlur={commit}
      />
      <div className="scale-slider-ticks">
        {SCALE_PRESETS.map((p) => (
          <span
            key={p}
            className={p === 100 ? "tick tick-major" : "tick"}
            style={{
              left: `${((p - SCALE_MIN) / (SCALE_MAX - SCALE_MIN)) * 100}%`,
            }}
            data-label={
              p === 100 || p === SCALE_MIN || p === SCALE_MAX
                ? `${p}%`
                : undefined
            }
          />
        ))}
      </div>
    </div>
  );
}
