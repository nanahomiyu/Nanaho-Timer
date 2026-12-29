/**
 * A settings sheet: a modal dialog whose body alone scrolls, so Done and the
 * preview stay reachable even with every rhythm aid on. Done has the focus
 * first; leaving any way blurs the field being edited, so it commits.
 */
import {
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  type ReactNode,
} from "react";
import * as Dialog from "@radix-ui/react-dialog";
import {
  PortalHost,
  escapeCloses,
  returnFocus,
  useBackdropPress,
  useSurface,
} from "./layers";

type CloseWatcher = EventTarget & { destroy: () => void };

/** The phone's Back gesture closes the sheet, not the page (Chromium). */
function useBackGesture(onBack: () => void): void {
  const latest = useRef(onBack);
  latest.current = onBack;
  useEffect(() => {
    const { CloseWatcher } = window as {
      CloseWatcher?: new () => CloseWatcher;
    };
    if (!CloseWatcher) return;
    const watcher = new CloseWatcher();
    watcher.addEventListener("close", () => latest.current());
    return () => watcher.destroy();
  }, []);
}

export function Sheet(props: {
  title: string;
  done: string;
  trigger: HTMLButtonElement;
  onClose: () => void;
  preview?: ReactNode;
  children: ReactNode;
}) {
  const [content, setContent] = useState<HTMLElement | null>(null);
  const done = useRef<HTMLButtonElement>(null);
  const body = useRef<HTMLDivElement>(null);
  const dismiss = () => {
    // Offset and window fields commit on blur, before React removes them.
    done.current?.focus({ preventScroll: true });
    props.onClose();
  };
  const backdrop = useBackdropPress(dismiss);
  useSurface(true);
  useBackGesture(dismiss);
  // In place before the sheet's first paint (WebKit scrolls to a late focus).
  useLayoutEffect(() => done.current?.focus({ preventScroll: true }), []);
  return (
    <Dialog.Root open>
      {/* A given container mounts the sheet in this very commit: the preview
          moves into its slot before the first paint (previewDock.ts). */}
      <Dialog.Portal container={document.body}>
        <Dialog.Overlay className="setup-sheet" {...backdrop}>
          <Dialog.Content
            className="sheet-panel"
            ref={setContent}
            aria-describedby={undefined}
            onEscapeKeyDown={(e) => {
              e.preventDefault();
              if (escapeCloses(e)) dismiss();
            }}
            onKeyDown={(e) => {
              // From Done these would scroll the page behind (WebKit).
              const step =
                e.key === "PageDown" ? 1 : e.key === "PageUp" ? -1 : 0;
              const box = body.current;
              if (!step || !box || box.contains(e.target as Node)) return;
              e.preventDefault();
              box.scrollBy({ top: step * box.clientHeight * 0.9 });
            }}
            onInteractOutside={(e) => e.preventDefault()}
            onCloseAutoFocus={(e) => {
              e.preventDefault();
              returnFocus(props.trigger, e.currentTarget);
            }}
          >
            <PortalHost value={content}>
              <header className="sheet-head">
                <Dialog.Title className="card-title">
                  {props.title}
                </Dialog.Title>
                <button
                  className="btn sheet-done"
                  ref={done}
                  type="button"
                  onClick={dismiss}
                >
                  {props.done}
                </button>
              </header>
              {props.preview}
              <div className="sheet-body" ref={body}>
                {props.children}
              </div>
            </PortalHost>
          </Dialog.Content>
        </Dialog.Overlay>
      </Dialog.Portal>
    </Dialog.Root>
  );
}
