/**
 * Action menus. One item model, three ways in: `ContextMenu` at a point the
 * caller already has (the order tracker's own long press), `ContextMenuArea`
 * around the thing a right click, a long press or Shift+F10 acts on, and
 * `ActionMenu` under a visible button.
 */
import {
  useRef,
  useState,
  type FocusEvent,
  type KeyboardEvent,
  type MouseEvent,
  type PointerEvent,
  type ReactElement,
  type ReactNode,
} from "react";
import * as Context from "@radix-ui/react-context-menu";
import * as Dropdown from "@radix-ui/react-dropdown-menu";
import {
  escapeCloses,
  focusOrigin,
  focusPlace,
  returnFocusTo,
  type FocusPlace,
  setMenuSource,
  useSurface,
} from "./layers";
import { CheckMark } from "./CheckMark";
import { Scrim } from "./Scrim";

export interface MenuItem {
  label: string;
  checked?: boolean;
  danger?: boolean;
  divider?: boolean;
  onSelect?: () => void;
}

/** The items, drawn by either primitive. */
function rows(
  M: typeof Dropdown | typeof Context,
  items: readonly MenuItem[],
): ReactNode {
  return items.map((item, i) => {
    if (item.divider) return <M.Separator key={i} className="ctx-line" />;
    const body = (
      <>
        {item.label}
        {item.checked && <CheckMark />}
      </>
    );
    const shared = {
      className: "ctx-item",
      "data-danger": item.danger || undefined,
      textValue: item.label,
      onSelect: () => item.onSelect?.(),
    };
    return item.checked === undefined ? (
      <M.Item key={i} {...shared}>
        {body}
      </M.Item>
    ) : (
      <M.CheckboxItem key={i} {...shared} checked={item.checked}>
        {body}
      </M.CheckboxItem>
    );
  });
}

/** What every action menu does with its focus: the first item has it at
 * once, however the menu was opened, and the source gets it back, or the
 * control nearest to it when the choice took that away. */
function useMenuFocus(source: () => HTMLElement | null) {
  const entered = useRef<EventTarget | null>(null);
  const place = useRef<FocusPlace | null>(null);
  return {
    onFocus(e: FocusEvent<HTMLElement>) {
      const menu = e.currentTarget;
      if (e.target !== menu || entered.current === menu) return;
      entered.current = menu;
      const from = source();
      place.current = from && focusPlace(from);
      if (from) setMenuSource(menu, from);
      menu
        .querySelector<HTMLElement>('[role^="menuitem"]:not([data-disabled])')
        ?.focus({ preventScroll: true });
    },
    onEscapeKeyDown(e: globalThis.KeyboardEvent) {
      if (!escapeCloses(e)) e.preventDefault();
    },
    onCloseAutoFocus(e: Event) {
      e.preventDefault();
      if (place.current) returnFocusTo(place.current, e.currentTarget);
    },
  };
}

const FOCUSABLE = "button, a[href], input, [tabindex]";

/** A menu at a point, open for as long as it is rendered. */
export function ContextMenu(props: {
  x: number;
  y: number;
  items: MenuItem[];
  /** Gets the focus back; default: the control under the point. */
  source?: HTMLElement | null | undefined;
  onClose: () => void;
}): ReactNode {
  const { x, y, onClose } = props;
  const [source] = useState(
    () =>
      props.source ??
      document.elementFromPoint?.(x, y)?.closest<HTMLElement>(FOCUSABLE) ??
      focusOrigin(),
  );
  const focus = useMenuFocus(() => source);
  useSurface(true);
  return (
    <Dropdown.Root
      open
      onOpenChange={(open) => {
        if (!open) onClose();
      }}
    >
      <Dropdown.Trigger asChild>
        <span
          className="ctx-anchor"
          aria-hidden="true"
          style={{ left: x, top: y }}
        />
      </Dropdown.Trigger>
      <Scrim phone={false} onPress={onClose} />
      <Dropdown.Portal container={document.body}>
        <Dropdown.Content
          className="ctx-menu"
          align="start"
          collisionPadding={4}
          loop
          onPointerDownOutside={(e) => e.preventDefault()}
          {...focus}
        >
          {rows(Dropdown, props.items)}
        </Dropdown.Content>
      </Dropdown.Portal>
    </Dropdown.Root>
  );
}

/** The menu key and Shift+F10 as a right click on `el`: a Mac sends none. */
// eslint-disable-next-line react-refresh/only-export-components
export function menuKey(e: KeyboardEvent, el: Element | null | undefined) {
  if (!el || !(e.key === "ContextMenu" || (e.key === "F10" && e.shiftKey)))
    return;
  e.preventDefault();
  const box = el.getBoundingClientRect();
  el.dispatchEvent(
    new window.MouseEvent("contextmenu", {
      bubbles: true,
      cancelable: true,
      clientX: box.left + box.width / 2,
      clientY: box.top + box.height / 2,
    }),
  );
}

/** Gives its one child a context menu: right click, a long press (dropped
 * as soon as the finger scrolls), the menu key and Shift+F10. */
export function ContextMenuArea(props: {
  items: readonly MenuItem[];
  children: ReactElement;
}) {
  const area = useRef<HTMLElement>(null);
  const [open, setOpen] = useState(false);
  const touch = useRef(false);
  const swallow = useRef(false);
  const focus = useMenuFocus(() => area.current);
  useSurface(open);
  return (
    <Context.Root
      open={open}
      onOpenChange={(next) => {
        setOpen(next);
        if (next) swallow.current = touch.current;
      }}
    >
      <Context.Trigger
        asChild
        ref={area}
        onPointerDown={(e: PointerEvent) => {
          touch.current = e.pointerType !== "mouse";
          swallow.current = false;
        }}
        onClickCapture={(e: MouseEvent) => {
          // the release of a long press is not a press on the child
          if (!swallow.current) return;
          swallow.current = false;
          e.preventDefault();
          e.stopPropagation();
        }}
        onKeyDown={(e: KeyboardEvent<HTMLElement>) => {
          touch.current = false;
          menuKey(e, e.currentTarget);
        }}
      >
        {props.children}
      </Context.Trigger>
      {open && <Scrim phone={false} onPress={() => setOpen(false)} />}
      <Context.Portal container={document.body}>
        <Context.Content
          className="ctx-menu"
          collisionPadding={4}
          loop
          onPointerDownOutside={(e) => e.preventDefault()}
          {...focus}
        >
          {rows(Context, props.items)}
        </Context.Content>
      </Context.Portal>
    </Context.Root>
  );
}

/** The same items under a visible button (its one child). */
export function ActionMenu(props: {
  items: readonly MenuItem[];
  align?: "start" | "end";
  children: ReactElement;
}) {
  const trigger = useRef<HTMLButtonElement>(null);
  const [open, setOpen] = useState(false);
  const focus = useMenuFocus(() => trigger.current);
  useSurface(open);
  return (
    <Dropdown.Root open={open} onOpenChange={setOpen}>
      <Dropdown.Trigger asChild ref={trigger}>
        {props.children}
      </Dropdown.Trigger>
      {open && <Scrim phone={false} onPress={() => setOpen(false)} />}
      <Dropdown.Portal container={document.body}>
        <Dropdown.Content
          className="ctx-menu"
          align={props.align ?? "start"}
          sideOffset={6}
          collisionPadding={8}
          loop
          onPointerDownOutside={(e) => e.preventDefault()}
          {...focus}
        >
          {rows(Dropdown, props.items)}
        </Dropdown.Content>
      </Dropdown.Portal>
    </Dropdown.Root>
  );
}
