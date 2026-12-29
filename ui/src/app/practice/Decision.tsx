import { useId, useLayoutEffect, useRef, type ReactNode } from "react";
import { imeKey } from "../../lib/shortcuts";

export function Decision({
  title,
  cancel,
  label,
  children,
}: {
  title: string;
  cancel: () => void;
  label: string;
  children: ReactNode;
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  const fromPanel = useRef(false);
  // Native ::backdrop clicks are retargeted to the dialog itself, just
  // like a click on the padding inside the decision card.
  const outside = (e: React.MouseEvent<HTMLDialogElement>) => {
    if (e.currentTarget !== e.target) return false;
    const { left, right, top, bottom } =
      e.currentTarget.getBoundingClientRect();
    return (
      e.clientX < left ||
      e.clientX >= right ||
      e.clientY < top ||
      e.clientY >= bottom
    );
  };
  const id = useId();
  useLayoutEffect(() => {
    const sheet = dialog.current!;
    sheet.showModal();
    sheet.querySelector<HTMLButtonElement>("[data-cancel]")?.focus();
    return () => sheet.close();
  }, []);
  return (
    <dialog
      className="pr-decision"
      ref={dialog}
      aria-labelledby={id}
      onPointerDown={(e) => {
        fromPanel.current = !outside(e);
      }}
      onClick={(e) => {
        if (!fromPanel.current && outside(e)) cancel();
        fromPanel.current = false;
      }}
      // Escape cancels on keydown, so it never spends one of Chromium's
      // cancelable close requests (see Practice.tsx).
      onKeyDown={(e) => {
        if (e.key !== "Escape" || imeKey(e)) return;
        e.preventDefault();
        e.stopPropagation();
        if (!e.repeat) cancel();
      }}
      onCancel={(e) => {
        e.preventDefault();
        e.stopPropagation();
        cancel();
      }}
    >
      <h2 id={id}>{title}</h2>
      {children}
      <button className="btn" data-cancel onClick={cancel}>
        {label}
      </button>
    </dialog>
  );
}
