/**
 * The app's one dropdown (frame rate, the order tracker's category filter).
 * Option ids keep their own type: Radix only sees a tagged, never empty
 * string, so "" and an all-items sentinel are ordinary ids.
 *
 * Keyboard: Enter / Space / Arrow keys open; arrows, Home / End and typing
 * move; Enter / Space pick, Escape closes, Tab closes and moves on. Key
 * events never reach window-level shortcuts (the order tracker's arrow-key
 * nudge).
 */
import { useContext, useRef, useState } from "react";
import { flushSync } from "react-dom";
import * as RSelect from "@radix-ui/react-select";
import {
  PortalHost,
  escapeCloses,
  moveFocusFrom,
  returnFocus,
  usePhone,
  useSurface,
} from "./layers";
import { CheckMark } from "./CheckMark";
import { Scrim } from "./Scrim";

export interface SelectOption<T> {
  value: T;
  label: string;
  /** Language of the label when it differs from the UI's (e.g. "ja" order categories). */
  lang?: string | undefined;
}

const idOf = (value: string | number) => `${typeof value}:${value}`;

export function Select<T extends string | number>(props: {
  value: T;
  options: readonly SelectOption<T>[];
  onChange: (value: T) => void;
  /** Accessible name (and the phone sheet's heading). */
  label: string;
  title?: string;
  className?: string;
  align?: "start" | "end";
  disabled?: boolean;
}) {
  const { value, options, onChange } = props;
  const [open, setOpen] = useState(false);
  const trigger = useRef<HTMLButtonElement>(null);
  const phone = usePhone();
  const host = useContext(PortalHost);
  const current = options.find((o) => o.value === value);
  useSurface(open, phone);
  return (
    <RSelect.Root
      open={open}
      onOpenChange={setOpen}
      value={idOf(value)}
      onValueChange={(id) => {
        const picked = options.find((o) => idOf(o.value) === id);
        if (picked && picked.value !== value) onChange(picked.value);
      }}
      {...(props.disabled === undefined ? {} : { disabled: props.disabled })}
    >
      <RSelect.Trigger
        ref={trigger}
        className={`sel${props.className ? ` ${props.className}` : ""}`}
        aria-haspopup="listbox"
        aria-label={props.label}
        title={props.title}
        onKeyDown={(e) => {
          if (["ArrowDown", "ArrowUp", "Enter", " "].includes(e.key))
            e.stopPropagation();
        }}
      >
        <span className="sel-v" lang={current?.lang}>
          {current?.label ?? ""}
        </span>
        <svg className="sel-chev" viewBox="0 0 24 24" aria-hidden="true">
          <path d="m6 9 6 6 6-6" />
        </svg>
      </RSelect.Trigger>
      {open && <Scrim phone={phone} onPress={() => setOpen(false)} />}
      <RSelect.Portal container={host}>
        <RSelect.Content
          className="pop"
          position="popper"
          data-mode={phone ? "sheet" : "anchored"}
          data-on={open || undefined}
          aria-label={props.label}
          align={props.align ?? "start"}
          sideOffset={6}
          collisionPadding={8}
          // the scrim closes on the whole press
          onPointerDownOutside={(e) => e.preventDefault()}
          onEscapeKeyDown={(e) => {
            if (!escapeCloses(e)) e.preventDefault();
          }}
          onCloseAutoFocus={(e) => {
            e.preventDefault();
            returnFocus(trigger.current, e.currentTarget);
          }}
          onKeyDown={(e) => {
            e.stopPropagation();
            if (e.key !== "Tab" || !trigger.current) return;
            e.preventDefault();
            flushSync(() => setOpen(false));
            moveFocusFrom(trigger.current, e.shiftKey);
          }}
        >
          {phone && (
            <div className="pop-title" aria-hidden="true">
              {props.label}
            </div>
          )}
          <RSelect.ScrollUpButton className="pop-more" data-up="">
            <More />
          </RSelect.ScrollUpButton>
          <RSelect.Viewport className="lb">
            {options.map((o) => (
              <RSelect.Item
                key={idOf(o.value)}
                value={idOf(o.value)}
                textValue={o.label}
                className="opt"
              >
                <RSelect.ItemText>
                  <span lang={o.lang}>{o.label}</span>
                </RSelect.ItemText>
                <RSelect.ItemIndicator asChild>
                  <CheckMark />
                </RSelect.ItemIndicator>
              </RSelect.Item>
            ))}
          </RSelect.Viewport>
          <RSelect.ScrollDownButton className="pop-more">
            <More />
          </RSelect.ScrollDownButton>
        </RSelect.Content>
      </RSelect.Portal>
    </RSelect.Root>
  );
}

function More() {
  return (
    <svg viewBox="0 0 24 24" aria-hidden="true">
      <path d="m6 9 6 6 6-6" />
    </svg>
  );
}
