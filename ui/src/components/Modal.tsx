/**
 * A decision: an alert dialog that takes an answer from its own buttons.
 * A press outside never answers it, Escape cancels, the safe choice has the
 * focus first (`ModalCancel`, a child with `autoFocus`, else the first
 * button), and the focus returns to the control it was opened from,
 * or to the nearest one when the answer took that away.
 */
import {
  useRef,
  useState,
  type ComponentPropsWithRef,
  type ReactNode,
} from "react";
import * as AlertDialog from "@radix-ui/react-alert-dialog";
import {
  PortalHost,
  escapeCloses,
  focusOrigin,
  focusPlace,
  returnFocusTo,
  type FocusPlace,
  useSurface,
} from "./layers";

export function ModalTitle(
  props: ComponentPropsWithRef<typeof AlertDialog.Title>,
) {
  return <AlertDialog.Title {...props} />;
}
export function ModalDescription(
  props: ComponentPropsWithRef<typeof AlertDialog.Description>,
) {
  return <AlertDialog.Description {...props} />;
}
export function ModalCancel(
  props: ComponentPropsWithRef<typeof AlertDialog.Cancel>,
) {
  return <AlertDialog.Cancel {...props} />;
}
export function ModalAction(
  props: ComponentPropsWithRef<typeof AlertDialog.Action>,
) {
  return <AlertDialog.Action {...props} />;
}

export function Modal(props: {
  open: boolean;
  onClose: () => void;
  /** Where the focus goes on close when nothing had it at the opening (a
   * click in Safari focuses no button). */
  fallbackFocus?: (() => HTMLElement | null) | undefined;
  /** For a dialog without a `ModalTitle`. */
  label?: string | undefined;
  children: ReactNode;
}): ReactNode {
  const { open, onClose } = props;
  const [content, setContent] = useState<HTMLElement | null>(null);
  // Read while rendering the opening: a child's autoFocus moves the focus
  // before any effect runs.
  const origin = useRef<FocusPlace | null>(null);
  const wasOpen = useRef(false);
  if (open && !wasOpen.current) {
    const from = focusOrigin();
    origin.current = from && focusPlace(from);
  }
  wasOpen.current = open;
  useSurface(open);
  return (
    <AlertDialog.Root
      open={open}
      onOpenChange={(next) => {
        if (!next) onClose();
      }}
    >
      <AlertDialog.Portal container={document.body}>
        <AlertDialog.Overlay className="modal-backdrop">
          <AlertDialog.Content
            className="modal"
            ref={setContent}
            aria-label={props.label}
            onOpenAutoFocus={(e) => {
              const box = e.currentTarget as HTMLElement;
              queueMicrotask(() => {
                if (box.contains(document.activeElement)) return;
                box.querySelector("button")?.focus({ preventScroll: true });
              });
            }}
            onKeyDown={(e) => {
              // The Enter still held from the press that opened it is no answer.
              if (e.repeat && e.key === "Enter") e.preventDefault();
            }}
            onEscapeKeyDown={(e) => {
              if (!escapeCloses(e)) e.preventDefault();
            }}
            onCloseAutoFocus={(e) => {
              e.preventDefault();
              const to = props.fallbackFocus?.();
              const place = origin.current ?? (to && focusPlace(to));
              if (place) returnFocusTo(place, e.currentTarget);
            }}
          >
            <PortalHost value={content}>{props.children}</PortalHost>
          </AlertDialog.Content>
        </AlertDialog.Overlay>
      </AlertDialog.Portal>
    </AlertDialog.Root>
  );
}
