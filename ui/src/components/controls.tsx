/**
 * Setup-screen controls. Motion is transform / opacity only and
 * runs for one interaction (90-340 ms), then everything is still:
 *
 *  - SwitchRow: the row is the switch; its knob rides a spring.
 *  - Radios / Segmented: one tab stop, the arrow keys move and pick across
 *    a wrapping group; Segmented slides one indicator under fixed labels.
 *  - Expand: the body opens and closes with one grid-rows height motion and
 *    a short fade; a closed body is `inert` (no focus, no screen reader) and
 *    hidden after the collapse.
 *  - RangeField: the value is local while dragging and committed once on
 *    release.
 *
 * Reduced motion turns all of these into short crossfades (global.css).
 */
import {
  useEffect,
  useId,
  useLayoutEffect,
  useRef,
  useState,
  type ComponentPropsWithoutRef,
  type CSSProperties,
  type ReactNode,
  type Ref,
} from "react";
import * as Collapsible from "@radix-ui/react-collapsible";
import * as RadioGroup from "@radix-ui/react-radio-group";
import * as RSwitch from "@radix-ui/react-switch";
import { CheckMark } from "./CheckMark";
import { useDraft } from "./layers";
import { usePresence } from "./presence";
import { useSliderDraft } from "./sliderDraft";
import { ValueSlider } from "./ValueSlider";

/** One setting that is on or off. The whole row is the switch: one press
 * area, one tab stop and one element to a screen reader. */
export function SwitchRow(props: {
  label: string;
  /** Text, or phrased text (Phrased) for Japanese / Chinese line breaks. */
  hint?: ReactNode;
  icon?: ReactNode;
  checked: boolean;
  disabled?: boolean | undefined;
  /** The section this switch shows or hides. */
  controls?: string | undefined;
  onChange: (next: boolean) => void;
  title?: string;
}) {
  const hint = useId();
  return (
    <RSwitch.Root
      className="row row-click"
      title={props.title}
      checked={props.checked}
      aria-label={props.label}
      aria-describedby={props.hint ? hint : undefined}
      aria-controls={props.controls}
      disabled={props.disabled ?? false}
      onCheckedChange={props.onChange}
    >
      {props.icon && (
        <span className="glyph" aria-hidden="true">
          {props.icon}
        </span>
      )}
      <span className="txt">
        <span className="row-label">{props.label}</span>
        {props.hint && (
          <span className="hint" id={hint}>
            {props.hint}
          </span>
        )}
      </span>
      <RSwitch.Thumb className="switch" />
    </RSwitch.Root>
  );
}

/** A button's two labels in one place, beside the button's own icon: the
 * button keeps the wider one's room and the shown one stands in its middle. */
export function SwapLabel(props: {
  second: boolean;
  children: [string, string];
}) {
  return (
    <span className="swap">
      {props.children.map((label, i) => {
        const on = (i === 1) === props.second;
        return (
          <span key={i} data-on={on} aria-hidden={!on}>
            {label}
          </span>
        );
      })}
    </span>
  );
}

/** A button's icon that turns once per action, always the whole turn: an
 * action that ends sooner does not snap it back. */
export function SpinIcon(props: { active: boolean; children: ReactNode }) {
  const [spin, setSpin] = useState(false);
  useEffect(() => {
    if (props.active) setSpin(true);
  }, [props.active]);
  return (
    <span
      className="spin"
      data-spin={spin}
      onAnimationEnd={() => setSpin(false)}
    >
      {props.children}
    </span>
  );
}

const RADIO_KEYS = [
  "ArrowUp",
  "ArrowDown",
  "ArrowLeft",
  "ArrowRight",
  "Home",
  "End",
];

/** A radio group over typed values (`Radio` items inside). `value` null, or
 * one that is not offered, leaves every radio unchecked. */
export function Radios<T extends string | number>({
  value,
  values,
  label,
  onChange,
  ...rest
}: {
  value: T | null;
  values: readonly T[];
  label: string;
  onChange: (value: T) => void;
} & Omit<
  ComponentPropsWithoutRef<typeof RadioGroup.Root>,
  "value" | "onChange" | "onValueChange"
> & { ref?: Ref<HTMLDivElement> }) {
  return (
    <RadioGroup.Root
      {...rest}
      aria-label={label}
      value={value === null ? null : String(value)}
      onValueChange={(id) => {
        const picked = values.find((v) => String(v) === id);
        if (picked !== undefined) onChange(picked);
      }}
      onKeyDown={(e) => {
        const radio = (e.target as Element).closest('[role="radio"]');
        if (!radio || !RADIO_KEYS.includes(e.key)) return;
        // These keys end here: window shortcuts (the order tracker's nudge)
        // never see them. Radix itself listens on the document.
        e.currentTarget.ownerDocument.addEventListener(
          "keydown",
          (native) => native.stopPropagation(),
          { once: true },
        );
        if (e.key !== "Home" && e.key !== "End") return;
        const radios = e.currentTarget.querySelectorAll<HTMLElement>(
          '[role="radio"]:not(:disabled)',
        );
        radios.item(e.key === "Home" ? 0 : radios.length - 1)?.click();
      }}
    />
  );
}

export function Radio({
  value,
  ...rest
}: { value: string | number } & Omit<
  ComponentPropsWithoutRef<typeof RadioGroup.Item>,
  "value"
>) {
  return <RadioGroup.Item {...rest} value={String(value)} />;
}

/** A choice drawn as a tile, with a tick while it is the chosen one. */
export function Choice({
  className,
  children,
  ...rest
}: ComponentPropsWithoutRef<typeof Radio>) {
  return (
    <Radio {...rest} className={`choice press ${className}`}>
      {children}
      <RadioGroup.Indicator className="picked">
        <CheckMark />
      </RadioGroup.Indicator>
    </Radio>
  );
}

export interface SegOption<T> {
  value: T;
  label: string;
}

export function Segmented<T extends string | number>(props: {
  options: readonly SegOption<T>[];
  value: T;
  label: string;
  disabled?: boolean | undefined;
  onChange: (value: T) => void;
}) {
  const index = Math.max(
    0,
    props.options.findIndex((o) => o.value === props.value),
  );
  return (
    <Radios
      className="seg"
      label={props.label}
      value={props.value}
      values={props.options.map((o) => o.value)}
      disabled={props.disabled ?? false}
      style={{ "--n": props.options.length } as CSSProperties}
      onChange={props.onChange}
    >
      <span
        className="seg-ind"
        aria-hidden="true"
        style={{ transform: `translateX(${index * 100}%)` }}
      />
      {props.options.map((o) => (
        <Radio key={String(o.value)} value={o.value}>
          {o.label}
        </Radio>
      ))}
    </Radios>
  );
}

/** Expand transition length: `--t-expand` in tokens.css. */
const EXPAND_MS = 300;

/**
 * A body its switch opens (`Switch controls`). It stays mounted, so its
 * controls keep their local state, but is `inert` and `hidden` once
 * collapsed. `usePresence` flips the open state one style pass after the body
 * is shown, so the open animates too; once open and settled the body stops
 * clipping, so rings and shadows inside it show.
 */
export function Expand(props: {
  id?: string;
  open: boolean;
  children: ReactNode;
}) {
  const { ref, mounted, shown, settled } = usePresence<HTMLDivElement>(
    props.open,
    EXPAND_MS,
  );
  return (
    <Collapsible.Root
      open={props.open}
      className="disc"
      data-open={shown}
      data-settled={settled || undefined}
    >
      <Collapsible.Content forceMount asChild>
        <div
          ref={ref}
          {...(props.id === undefined ? {} : { id: props.id })}
          className="disc-body"
          hidden={!mounted}
          inert={!props.open}
        >
          <div>
            <div className="inner">{props.children}</div>
          </div>
        </div>
      </Collapsible.Content>
    </Collapsible.Root>
  );
}

/** A slider whose value is local while dragging and saved once on release
 * (sliderDraft.ts). `onDraft` follows every step, null once it is dropped. */
export function RangeField(props: {
  value: number;
  min: number;
  max: number;
  step: number;
  label: string;
  disabled?: boolean | undefined;
  onDraft?: ((value: number | null) => void) | undefined;
  onCommit: (value: number) => void;
  format?: (value: number) => string;
}) {
  const gesture = useSliderDraft({
    value: props.value,
    onDraft: props.onDraft,
    onCommit: (value) => props.onCommit(value),
  });
  const text = props.format?.(gesture.shown);
  return (
    <div className="range-row">
      <ValueSlider
        gesture={gesture}
        min={props.min}
        max={props.max}
        step={props.step}
        label={props.label}
        text={text ?? String(gesture.shown)}
        disabled={props.disabled}
      />
      {text !== undefined && <span className="range-val num">{text}</span>}
    </div>
  );
}

/** The tick's colour on `css` (#rrggbb or rgb()): the more readable one. */
function tickOn(css: string): string {
  const [r = 0, g = 0, b = 0] = css.startsWith("#")
    ? [1, 3, 5].map((i) => parseInt(css.slice(i, i + 2), 16))
    : (css.match(/[\d.]+/g) ?? []).map(Number);
  return 0.299 * r + 0.587 * g + 0.114 * b > 140 ? "#14203c" : "#ffffff";
}
const paint = (css: string) =>
  ({ "--c": css, "--tick": tickOn(css) }) as CSSProperties;

export interface Swatch {
  key: string;
  label: string;
  /** CSS colour, or null for the "default" (built-in) swatch. */
  css: string | null;
  /** Preview of the built-in colour drawn inside the default swatch. */
  defaultCss?: string;
}

/**
 * Colour swatches: default, presets, then a custom colour.
 *
 * The custom colour is a button beside the radios (the arrow keys never open
 * a system picker) that opens the native picker in its own click. The picker
 * reports steps through the native `input` event and the choice through
 * `change`; some engines send only the latter. Until the choice the colour
 * is a draft, kept here and in `picked`: a setting pushed meanwhile never
 * replaces it, and Escape, a cancelled picker or leaving puts the saved
 * colour back without a save.
 */
export function Swatches(props: {
  label: string;
  swatches: readonly Swatch[];
  selected: string;
  customLabel: string;
  customHex: string | null;
  /** The colour in use, `#rrggbb`: where the picker starts. */
  currentHex: string;
  onPick: (key: string) => void;
  /** `commit` is false while the system picker is still open (live
   * preview only) and true once a colour is chosen. */
  onCustom: (hex: string, commit: boolean) => void;
  /** The draft colour is gone: show the saved one. */
  onCustomCancel: () => void;
}) {
  const input = useRef<HTMLInputElement>(null);
  const group = useRef<HTMLDivElement>(null);
  const latest = useRef(props);
  latest.current = props;
  /** The colour being picked, readable in the event that set it. */
  const picked = useRef<string | null>(null);
  /** The saved colour under it (`currentHex` may follow the draft). */
  const saved = useRef(props.currentHex);
  if (picked.current === null) saved.current = props.currentHex;
  const [draft, setDraft] = useState<string | null>(null);
  const write = (hex: string | null) => {
    picked.current = hex;
    setDraft(hex);
  };
  const cancel = () => {
    if (picked.current === null) return false;
    write(null);
    const el = input.current;
    if (el) el.value = saved.current;
    latest.current.onCustomCancel();
    return true;
  };
  const cancelLatest = useRef(cancel);
  cancelLatest.current = cancel;
  useDraft({
    owns: (target) =>
      target === document.body ||
      (target instanceof Node && !!group.current?.contains(target)),
    cancel,
  });
  useLayoutEffect(() => {
    const el = input.current;
    if (!el) return;
    el.type = "color";
    const step = () => {
      // Escape in Chromium's picker is a step back to where it started, and
      // nothing after it: the saved colour is no draft.
      if (el.value === saved.current) return void cancelLatest.current();
      write(el.value);
      latest.current.onCustom(el.value, false);
    };
    const choose = () => {
      write(null);
      latest.current.onCustom(el.value, true);
    };
    const drop = () => void cancelLatest.current();
    el.addEventListener("input", step);
    el.addEventListener("change", choose);
    el.addEventListener("cancel", drop);
    return () => {
      el.removeEventListener("input", step);
      el.removeEventListener("change", choose);
      el.removeEventListener("cancel", drop);
      if (picked.current !== null) latest.current.onCustomCancel();
      picked.current = null;
      // A system picker can outlive focus. Release the colour control
      // itself before the sheet or guide step detaches its DOM.
      el.blur();
      el.type = "text";
    };
  }, []);
  // The picker starts from the colour in use; an open one keeps its own.
  useEffect(() => {
    if (picked.current === null && input.current)
      input.current.value = props.currentHex;
  }, [props.currentHex, draft]);

  const open = (button: HTMLElement) => {
    const el = input.current;
    if (!el) return;
    // WebKit leaves a clicked button unfocused: Escape must find the draft.
    button.focus({ preventScroll: true });
    if (picked.current === null) el.value = props.currentHex;
    try {
      el.showPicker();
    } catch {
      el.click();
    }
  };
  const customHex = draft ?? props.customHex;
  const selected = draft === null ? props.selected : "custom";
  return (
    <Radios
      ref={group}
      className="swatches"
      label={props.label}
      value={selected}
      values={props.swatches.map((s) => s.key)}
      onChange={(key) => {
        write(null);
        props.onPick(key);
      }}
    >
      {props.swatches.map((s) =>
        s.css === null ? (
          // The built-in colour: a labelled pill, so "default" reads as
          // a choice of its own, not as one more colour.
          <Radio
            key={s.key}
            value={s.key}
            className="swatch swatch-default press"
            style={paint(s.defaultCss ?? "#000000")}
          >
            <i aria-hidden="true" />
            {s.label}
            {/* always there: its room must not come and go with the choice */}
            <RadioGroup.Indicator forceMount>
              <CheckMark />
            </RadioGroup.Indicator>
          </Radio>
        ) : (
          <Radio
            key={s.key}
            value={s.key}
            className="swatch press"
            aria-label={s.label}
            title={s.label}
            style={paint(s.css)}
          >
            <RadioGroup.Indicator>
              <CheckMark />
            </RadioGroup.Indicator>
          </Radio>
        ),
      )}
      <span
        className="swatch swatch-custom"
        style={customHex ? paint(customHex) : undefined}
        data-set={customHex ? "" : undefined}
      >
        {selected === "custom" && <CheckMark />}
        <input
          ref={input}
          type="color"
          tabIndex={-1}
          aria-hidden="true"
          defaultValue={props.currentHex}
        />
        <button
          type="button"
          aria-label={props.customLabel}
          aria-pressed={selected === "custom"}
          title={props.customLabel}
          onClick={(e) => open(e.currentTarget)}
        />
      </span>
    </Radios>
  );
}
