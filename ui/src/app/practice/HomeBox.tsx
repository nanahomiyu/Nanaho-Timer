import {
  useLayoutEffect,
  useRef,
  useState,
  type CSSProperties,
  type MouseEvent,
} from "react";
import * as Dialog from "@radix-ui/react-dialog";
import { Phrased } from "../../components/Phrased";
import { escapeCloses } from "../../components/layers";
import type { Locale, Translate } from "../../lib/i18n";

/** Longer than the closing (play.css): the copy goes even if its
 * animation never ran. */
const GONE_MS = 400;

/**
 * HOME, Escape and Back open the exit dialog. The player's timer
 * lies above its darkened ground and under its answers, so it stays in the
 * scene instead of the top layer. The round stands still behind it.
 */
export function HomeBox({
  open,
  u,
  locale,
  t,
  onKeep,
  onReport,
  onQuit,
}: {
  open: boolean;
  /** One canvas unit, px. */
  u: number;
  locale: Locale;
  t: Translate;
  onKeep: () => void;
  onReport: () => void;
  onQuit: () => void;
}) {
  const layer = useRef<HTMLDivElement>(null);
  const left = useRef(false);
  /** The screen changes at once; a lifeless copy of the box folds up over it.
   * One way out: a second press in the same moment does nothing. */
  const leave = (go: () => void) => (e: MouseEvent) => {
    if (left.current) return;
    left.current = true;
    const host = e.currentTarget.closest(".practice");
    const copy = layer.current!.cloneNode(true) as HTMLElement;
    for (const el of [copy, ...copy.querySelectorAll<HTMLElement>("*")]) {
      el.removeAttribute("id");
      if (el.dataset.state) el.dataset.state = "closed";
    }
    copy.inert = true;
    copy.ariaHidden = "true";
    host?.append(copy);
    window.setTimeout(() => copy.remove(), GONE_MS);
    go();
  };
  return (
    <Dialog.Root
      open={open}
      onOpenChange={(next) => {
        if (!next) onKeep();
      }}
    >
      <Dialog.Overlay
        className="pr-home"
        ref={layer}
        inert={!open}
        style={{ "--u": u + "px" } as CSSProperties}
      >
        <Dialog.Content
          className="pr-home-box"
          // Only its own answers, Escape and Back close it. The timer beside
          // it can still be moved.
          onInteractOutside={(e) => e.preventDefault()}
          onEscapeKeyDown={(e) => {
            if (!escapeCloses(e)) e.preventDefault();
          }}
          // The round takes the keys back when the box starts to close.
          onCloseAutoFocus={(e) => e.preventDefault()}
        >
          <Dialog.Description>
            <Phrased text={t("practice_end_body")} lang={locale} />
          </Dialog.Description>
          <Dialog.Title asChild>
            <p>
              <Phrased text={t("practice_end_title")} lang={locale} />
            </p>
          </Dialog.Title>
          <Answers>
            <button type="button" className="pr-keep" onClick={onKeep}>
              {t("practice_end_keep")}
            </button>
            <button type="button" className="pr-end" onClick={leave(onReport)}>
              {t("practice_end_report")}
            </button>
          </Answers>
          <button type="button" className="pr-quit" onClick={leave(onQuit)}>
            {t("practice_end_quit")}
          </button>
        </Dialog.Content>
      </Dialog.Overlay>
    </Dialog.Root>
  );
}

/** Two equal buttons side by side, one above the other when the longer label
 * does not fit in half the box (large text). */
function Answers({ children }: { children: React.ReactNode }) {
  const row = useRef<HTMLDivElement>(null);
  const [stack, setStack] = useState(false);
  useLayoutEffect(() => {
    const el = row.current!;
    const box = el.parentElement!;
    const fit = () => {
      // Stacked, the row is as wide as the longer label's button. No paint
      // between the two looks.
      el.setAttribute("data-stack", "");
      const button = el.offsetWidth;
      el.removeAttribute("data-stack");
      const css = getComputedStyle(box);
      const room =
        box.clientWidth -
        parseFloat(css.paddingLeft) -
        parseFloat(css.paddingRight);
      const gap = parseFloat(getComputedStyle(el).columnGap);
      const wide = 2 * button + gap > room;
      el.toggleAttribute("data-stack", wide);
      setStack(wide);
    };
    fit();
    const ro = new ResizeObserver(fit);
    ro.observe(box);
    void document.fonts?.ready.then(fit);
    return () => ro.disconnect();
  }, []);
  return (
    <div ref={row} className="pr-answers" data-stack={stack || undefined}>
      {children}
    </div>
  );
}
