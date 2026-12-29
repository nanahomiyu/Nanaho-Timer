/**
 * Overlay-scale slider (50 % – 300 %). Preset stops get tick marks and a
 * gentle "magnetic" snap: dragging within SNAP_RANGE of a preset locks
 * onto it, but the pull is small enough that any in-between value stays
 * reachable. The arrow keys and the % field never snap. 100 % is the compact
 * default scale.
 *
 * `onPreview` follows a drag (live overlay resize, no disk write);
 * `onCommit` fires once on release.
 */

import { useLayoutEffect, useRef, useState } from "react";
import { cancelDraft, useDraft } from "./layers";
import { imeKey } from "../lib/shortcuts";
import { digitsOf } from "../lib/timeEntry";
import { endPreview, useSliderDraft } from "./sliderDraft";
import { ValueSlider } from "./ValueSlider";

const SCALE_MIN = 50;
const SCALE_MAX = 300;
const SCALE_PRESETS = [50, 75, 100, 125, 150, 200, 250, 300];
// Keep the snap range narrow so a drag can reach intermediate values.
// The percentage field always accepts an exact value.
const SNAP_RANGE = 2;

/** Digits only, and clamp the upper bound as you type (typing can only grow
 * the number, so >max is final immediately; <min may still be a prefix like
 * "7" of "75" - that clamps on commit instead). */
function sizeDigits(text: string): string {
  const digits = digitsOf(text).slice(0, 3);
  return Number(digits) > SCALE_MAX ? String(SCALE_MAX) : digits;
}

function softSnap(value: number): number {
  for (const preset of SCALE_PRESETS) {
    if (Math.abs(value - preset) <= SNAP_RANGE) return preset;
  }
  return value;
}

export function ScaleSlider(props: {
  value: number;
  onPreview: (value: number) => void;
  /** `from`: the size before the edit. */
  onCommit: (value: number, from: number) => void;
  /** What the slider shows while the setting has not caught up, else null:
   * for a preview in this window, in the same frame. */
  onDraft?: (value: number | null) => void;
  /** Localized accessible name for the slider + % field (falls back to a
   * neutral literal so existing call sites stay valid). */
  label?: string;
}) {
  const { value, onPreview, onCommit, onDraft, label } = props;
  const gesture = useSliderDraft({
    value,
    snap: softSnap,
    onPreview,
    onEndPreview: (start) =>
      endPreview("overlay_scale", () => onPreview(start)),
    onCommit,
  });
  const { shown } = gesture;
  const draft = shown === value ? null : shown;
  useLayoutEffect(() => {
    if (draft === null || !onDraft) return;
    onDraft(draft);
    return () => onDraft(null);
  }, [draft, onDraft]);
  // While editing, keystrokes take precedence over pushed settings.
  // Keep the same text in a ref so blur sees an Escape in the same event.
  const [editText, setEditText] = useState<string | null>(null);
  const edit = useRef<string | null>(null);
  const field = useRef<HTMLInputElement>(null);
  const write = (text: string | null) => {
    edit.current = text;
    setEditText(text);
  };

  const commitText = () => {
    if (edit.current === null) return;
    const parsed = Number.parseInt(sizeDigits(edit.current), 10);
    write(null);
    if (!Number.isFinite(parsed)) return;
    const clamped = Math.min(Math.max(parsed, SCALE_MIN), SCALE_MAX);
    gesture.pick(clamped);
  };
  useDraft({
    owns: (target) => target === field.current,
    cancel: () => {
      const typed = edit.current !== null;
      write(null);
      return typed;
    },
  });

  return (
    <div className="scale-slider">
      <div className="scale-slider-head">
        {label && <span className="row-label">{label}</span>}
        <span className="scale-slider-spacer" />
        <input
          ref={field}
          className="scale-slider-value field"
          inputMode="numeric"
          value={editText ?? String(shown)}
          aria-label={label ? `${label} %` : "scale percent"}
          onChange={(e) => {
            // An IME's text stays as it wrote it until it ends.
            const text = e.target.value;
            write(
              (e.nativeEvent as InputEvent).isComposing
                ? text
                : sizeDigits(text),
            );
          }}
          onCompositionEnd={(e) => write(sizeDigits(e.currentTarget.value))}
          onBlur={commitText}
          onKeyDown={(e) => {
            if (e.defaultPrevented || imeKey(e.nativeEvent)) return;
            if (e.key === "Enter") e.currentTarget.blur();
            if (e.key === "Escape" && cancelDraft(e.currentTarget)) {
              e.preventDefault();
              e.currentTarget.blur();
            }
          }}
        />
        <span className="scale-slider-unit">%</span>
      </div>
      <ValueSlider
        gesture={gesture}
        min={SCALE_MIN}
        max={SCALE_MAX}
        step={1}
        label={label ?? "scale"}
        text={`${shown}%`}
      />
      <div className="scale-slider-ticks">
        {SCALE_PRESETS.map((p) => (
          // A named mark takes the press on its whole name; any other leaves
          // it to the slider above, whose rule is the same place.
          <span
            key={p}
            onClick={() => gesture.pick(p)}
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
