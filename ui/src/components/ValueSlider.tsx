import type { CSSProperties } from "react";
import * as RSlider from "@radix-ui/react-slider";
import type { useSliderDraft } from "./sliderDraft";

/** A vertical swipe that starts on a slider still scrolls the page. */
const TOUCH: CSSProperties = { touchAction: "pan-y" };

/** The one slider of the app (global.css `.range`), driven by a
 * `useSliderDraft` gesture. `text` names the value with its unit. */
export function ValueSlider(props: {
  gesture: ReturnType<typeof useSliderDraft>;
  min: number;
  max: number;
  step: number;
  label: string;
  text: string;
  disabled?: boolean | undefined;
}) {
  return (
    <RSlider.Root
      {...props.gesture.root}
      className="range"
      style={TOUCH}
      // A press gives the value whose thumb would stand under it.
      thumbAlignment="edge"
      min={props.min}
      max={props.max}
      step={props.step}
      disabled={props.disabled ?? false}
    >
      <RSlider.Track className="range-track">
        <RSlider.Range className="range-fill" />
      </RSlider.Track>
      <RSlider.Thumb
        className="range-thumb"
        aria-label={props.label}
        aria-valuetext={props.text}
      />
    </RSlider.Root>
  );
}
