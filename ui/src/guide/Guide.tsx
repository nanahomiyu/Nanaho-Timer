/**
 * The guide: one page of a guided walk-through, presented by Nanaho. Shared
 * by the first-run setup wizard (app/wizard/) and the introduction to
 * battle practice (the `practice_intro_*` strings), so both read the
 * same way; the Android and Apple apps draw the same parts.
 *
 * Each step shows progress, Skip, an optional figure, the page title,
 * the guide's bubble and the page body, followed by Back and Next.
 * Focus the title on every step so screen readers announce it first.
 * A press anywhere reveals the rest of the text. The figure plays the
 * step's cue when enabled.
 *
 * Without her figure (a build without her assets, her figure hidden from the
 * header, a window too narrow, a manifest that failed) it is the same page
 * with the bubble alone: nothing else changes.
 *
 * Escape = Skip (`onClose` on a page without it), after an edit in progress
 * and a focused field took theirs.
 * `modal`: the guide is the one dialog of its window (the wizard, which
 * replaces the screen it guides). Without it the guide is content of the
 * dialog already around it (battle practice) and opens no second scope.
 */
import {
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  type ReactNode,
  type RefObject,
} from "react";
import * as Dialog from "@radix-ui/react-dialog";
import { Phrased } from "../components/Phrased";
import { PortalHost, escapeCloses, useSurface } from "../components/layers";
import { Typed } from "../components/Typed";
import { REVEAL_MS, revealCount, talkLength } from "../mascot/talk";
import { guideLayout, type GuideLayout } from "./guideLayout";
import "./guide.css";

export interface GuideAction {
  label: string;
  onClick: () => void;
  disabled?: boolean;
  icon?: ReactNode;
}

export interface GuideProps {
  /** Unique per guide instance (aria ids). */
  id: string;
  /** Page key: the title takes focus when it changes. */
  page: string;
  step: { index: number; count: number; label: string };
  title: string;
  /** The guide's words, in her bubble. */
  line: string;
  /** Her name above the words, only beside her figure. */
  speaker?: string;
  /** Her figure (GuideFigure), or null for the bubble alone. */
  figure?: ReactNode;
  /** False keeps the figure mounted but gives the page the bubble-alone
   * layout (her files failed, the window is too narrow, the overlay runs). */
  figureShown?: boolean;
  /** The line types out from `at` (performance.now(); -Infinity: shown whole); `onSkip` on a press while it types. Null: shown at once. */
  typed?: { at: number; onSkip: () => void } | null;
  /** The page's language: Japanese and Chinese lines break between phrases (Phrased). */
  lang?: string | undefined;
  back?: GuideAction | null;
  next: GuideAction;
  /** The page's main action, after Next (which then steps back to a
   * secondary button): the wizard's Start. */
  main?: GuideAction | null;
  skip?: GuideAction | null;
  /** Escape on a page without Skip. */
  onClose?: (() => void) | undefined;
  /** Its own dialog, see above. */
  modal?: boolean;
  /** Extra chrome in the top bar (e.g. the language picker). */
  chrome?: ReactNode;
  children?: ReactNode;
}

/** The guide's line typing out: only this re-renders while it types (a timer per character). */
function TypedLine(props: {
  text: string;
  at: number;
  lang?: string | undefined;
}) {
  const { text, at } = props;
  const len = talkLength(text);
  const [now, setNow] = useState(() => performance.now());
  const count = revealCount(Math.floor(now - at), len);
  useEffect(() => {
    if (count >= len) return;
    const id = window.setTimeout(() => setNow(performance.now()), REVEAL_MS);
    return () => window.clearTimeout(id);
  }, [count, len, now, at]);
  return <Typed text={text} count={count} lang={props.lang} />;
}

function windowLayout(): GuideLayout {
  if (typeof window === "undefined") return { side: true, figH: 340 };
  return guideLayout(window.innerWidth, window.innerHeight);
}

/** guideLayout for the live window; one passive resize listener while a guide is open. */
function useGuideLayout(): GuideLayout {
  const [layout, setLayout] = useState(windowLayout);
  useEffect(() => {
    const onResize = () =>
      setLayout((prev) => {
        const next = windowLayout();
        return next.side === prev.side && next.figH === prev.figH ? prev : next;
      });
    window.addEventListener("resize", onResize, { passive: true });
    return () => window.removeEventListener("resize", onResize);
  }, []);
  return layout;
}

/** Turned, or her place changed: the page is arranged anew. */
const arrangement = () =>
  `${window.innerWidth > window.innerHeight} ${windowLayout().side}`;

/** After a turn the control in use is in view (a list open from it closes),
 * without one the page's top with its title. */
function useKeptInView(gridRef: RefObject<HTMLElement | null>): void {
  useEffect(() => {
    let was = arrangement();
    let frame = 0;
    const onResize = () => {
      const now = arrangement();
      if (now === was) return;
      was = now;
      const grid = gridRef.current!;
      // Read before the list that has the focus closes.
      const used =
        grid.querySelector(
          '[aria-haspopup][aria-expanded="true"], [role="combobox"][aria-expanded="true"]',
        ) ??
        [...grid.querySelectorAll(":focus")].find(
          (el) => !el.matches(".guide-title"),
        );
      cancelAnimationFrame(frame);
      const show = (frames: number) => {
        frame = requestAnimationFrame(() => {
          if (!used?.isConnected) grid.scrollTop = 0;
          else used.scrollIntoView({ block: "center" });
          if (frames > 1) show(frames - 1);
        });
      };
      // Over the frames in which the preview takes its new size, and pins
      // itself above what was scrolled to.
      show(6);
    };
    window.addEventListener("resize", onResize, { passive: true });
    return () => {
      cancelAnimationFrame(frame);
      window.removeEventListener("resize", onResize);
    };
  }, [gridRef]);
}

export function Guide(props: GuideProps) {
  const { id, step, figure, skip } = props;
  const titleRef = useRef<HTMLHeadingElement>(null);
  const gridRef = useRef<HTMLDivElement>(null);
  const layout = useGuideLayout();
  useKeptInView(gridRef);

  // A new page: back to its top (the whole page scrolls in .guide-grid, her
  // figure with it, so her bubble never leaves her), its title read first.
  useLayoutEffect(() => {
    const grid = gridRef.current!;
    grid.scrollTop = 0;
    titleRef.current?.focus({ preventScroll: true });
  }, [props.page]);

  const modal = props.modal === true;
  const escape = (e: KeyboardEvent) => {
    if (e.defaultPrevented) return;
    const closes = escapeCloses(e, true);
    // A composing key stays the IME's; every other Escape ends here.
    if (closes || modal) e.preventDefault();
    if (!closes) return;
    if (!skip) props.onClose?.();
    else if (!skip.disabled) skip.onClick();
  };
  const escapeRef = useRef(escape);
  escapeRef.current = escape;
  useEffect(() => {
    if (modal) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") escapeRef.current(e);
    };
    document.addEventListener("keydown", onKey);
    return () => document.removeEventListener("keydown", onKey);
  }, [modal]);
  useSurface(modal);
  const [content, setContent] = useState<HTMLElement | null>(null);

  const hasFigure = !!figure && props.figureShown !== false;
  const lang = props.lang;
  const typed = props.typed;
  const typedRef = useRef(typed);
  useEffect(() => {
    typedRef.current = typed;
  });
  const root = {
    // A press anywhere shows the rest of her line (not consumed).
    onPointerDownCapture: () => {
      const ty = typedRef.current;
      if (ty && performance.now() - ty.at < talkLength(props.line) * REVEAL_MS)
        ty.onSkip();
    },
    className: "guide",
    "aria-labelledby": `${id}-title`,
    "aria-describedby": `${id}-line`,
    "data-figure": hasFigure || undefined,
    "data-layout": hasFigure ? (layout.side ? "side" : "stack") : undefined,
    style: { ["--fig-h" as string]: `${layout.figH}px` },
  };
  const { main } = props;
  const page = (
    <>
      <header className="guide-top">
        <div className="guide-dial">
          <span>{step.label}</span>
          <span className="guide-dots" aria-hidden="true">
            {Array.from({ length: step.count }, (_, i) => (
              <i
                key={i}
                data-on={i === step.index || undefined}
                data-done={i < step.index || undefined}
              />
            ))}
          </span>
        </div>
        <div className="guide-chrome">
          {props.chrome}
          {skip && (
            <button
              type="button"
              className="btn guide-skip"
              disabled={skip.disabled}
              onClick={skip.onClick}
            >
              {skip.label}
            </button>
          )}
        </div>
      </header>

      <div className="guide-grid" ref={gridRef}>
        <div className="guide-page">
          {/* keyed by page: each page's parts rise in once; her figure stays */}
          <h2
            key={`t-${props.page}`}
            id={`${id}-title`}
            ref={titleRef}
            tabIndex={-1}
            className="guide-title"
          >
            <Phrased guide text={props.title} lang={lang} />
          </h2>
          <div key={`s-${props.page}`} className="guide-say">
            <div className="guide-bubble">
              {hasFigure && props.speaker && (
                <div className="guide-bubble-head">
                  <span className="guide-speaker">{props.speaker}</span>
                </div>
              )}
              <p id={`${id}-line`} className="guide-line">
                {typed ? (
                  <TypedLine text={props.line} at={typed.at} lang={lang} />
                ) : (
                  <Phrased guide text={props.line} lang={lang} />
                )}
              </p>
            </div>
          </div>
          {props.children && (
            <div key={`b-${props.page}`} className="guide-body">
              {props.children}
            </div>
          )}
          {/* Last in the DOM (one tab stop after the page), placed by the grid. */}
          {figure && (
            <div className="guide-figure" hidden={!hasFigure}>
              {figure}
            </div>
          )}
        </div>
      </div>

      <footer className="guide-nav" data-main={main ? "" : undefined}>
        {props.back ? (
          <button
            type="button"
            className="btn btn-secondary guide-back"
            disabled={props.back.disabled}
            onClick={props.back.onClick}
          >
            {props.back.label}
          </button>
        ) : (
          <span />
        )}
        <button
          type="button"
          className={`btn ${main ? "btn-secondary" : "btn-primary"} guide-next`}
          disabled={props.next.disabled}
          onClick={props.next.onClick}
        >
          {props.next.label}
        </button>
        {main && (
          <button
            type="button"
            className="btn btn-primary guide-main"
            disabled={main.disabled}
            onClick={main.onClick}
          >
            {main.icon}
            {main.label}
          </button>
        )}
      </footer>
    </>
  );
  if (!modal)
    return (
      <div {...root} role="group">
        {page}
      </div>
    );
  // In place, not in a portal: the wizard's controls keep the setup screen's
  // own styles. It covers the window, so there is no outside to press.
  return (
    <Dialog.Root open>
      <Dialog.Content
        {...root}
        ref={setContent}
        onEscapeKeyDown={escape}
        onInteractOutside={(e) => e.preventDefault()}
        onCloseAutoFocus={(e) => e.preventDefault()}
      >
        <PortalHost value={content}>{page}</PortalHost>
      </Dialog.Content>
    </Dialog.Root>
  );
}
