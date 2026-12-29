/**
 * Wide setup screen: from SIDE_MIN_PX the setup screen is
 * two columns, the controls on the left and a side column on the right whose
 * top holds the live preview, sticky (setup.css "Side column"). Below it the
 * preview stays in the display card and pins as a strip while edited
 * (PreviewStage).
 *
 * It is the one preview either way: SetupWindow renders it once, through a
 * portal into a host element, and `PreviewDock` moves that host between the
 * card, the side column and the active sheet. The demo battle and its cues
 * continue across breakpoint changes and editor visits.
 */
import {
  useEffect,
  useInsertionEffect,
  useLayoutEffect,
  useRef,
  useState,
  type RefObject,
} from "react";
import { topEdge } from "../../lib/topEdge";

/** Keep the side column breakpoint in sync with setup.css and the
 * mascot's presence query so the preview and figure fit together. */
export const SIDE_MIN_PX = 960;
export const SIDE_QUERY = `(min-width: ${SIDE_MIN_PX}px)`;

/** Past the returned preview's first frame in its slot. */
const HOLD_MS = 100;

/** Whether the side column is on (a media query: no per-frame resize work). */
export function useSideColumn(): boolean {
  const [on, setOn] = useState(
    () => typeof matchMedia === "function" && matchMedia(SIDE_QUERY).matches,
  );
  useEffect(() => {
    if (typeof matchMedia !== "function") return;
    const mq = matchMedia(SIDE_QUERY);
    const read = () => setOn(mq.matches);
    read();
    mq.addEventListener("change", read);
    return () => mq.removeEventListener("change", read);
  }, []);
  return on;
}

/** The scrolling element of the setup screen: its own scroller on the
 * desktop, the document in the browser app. */
function scroller(col: HTMLElement): HTMLElement {
  const sc = col.closest<HTMLElement>(".setup-scroll");
  return sc && sc.scrollHeight > sc.clientHeight
    ? sc
    : ((col.ownerDocument.scrollingElement as HTMLElement | null) ??
        col.ownerDocument.documentElement);
}

/**
 * Puts the preview's host into the side column (`side`) or the card's slot.
 * Rendered after both slots and before the portal, so the host is in place
 * before the preview's own layout effects measure it. A move takes the slot's
 * height out of (or back into) the display card; the first block of the
 * controls column still on screen keeps its place, so the scroll stays where
 * the reader was (WebKit has no scroll anchoring; where the engine anchors
 * on its own, the second reading already matches and nothing moves).
 */
export function PreviewDock(props: {
  host: HTMLElement;
  side: boolean;
  slot: RefObject<HTMLElement | null>;
  column: RefObject<HTMLElement | null>;
  sideSlot: RefObject<HTMLElement | null>;
  sheetSlot?: RefObject<HTMLElement | null> | null;
}) {
  const { host, side, slot, column, sideSlot, sheetSlot } = props;
  const sideRef = useRef(side);
  sideRef.current = side;
  // The room it takes in the column, read while rendering: the commit that
  // opens an editor already draws the preview at the editor's own size.
  const height = useRef(0);
  if (!sheetSlot) height.current = 0;
  else if (!height.current)
    height.current =
      host.firstElementChild?.getBoundingClientRect().height ?? 0;
  // Held before any layout effect can measure or focus (a column that is
  // short for one moment pulls a scroll near its end back), and until the
  // returned preview is laid out at its full size.
  const release = useRef(0);
  useInsertionEffect(() => {
    if (!sheetSlot) return;
    const from = host.parentElement;
    window.clearTimeout(release.current);
    from?.style.setProperty("--stage-space", `${height.current}px`);
    from?.setAttribute("data-hold", "");
    return () => {
      release.current = window.setTimeout(() => {
        from?.style.removeProperty("--stage-space");
        from?.removeAttribute("data-hold");
      }, HOLD_MS);
    };
  }, [host, sheetSlot]);
  // Borrow the same live timer for an editor.
  useLayoutEffect(() => {
    const sheet = sheetSlot?.current;
    const from = host.parentElement;
    if (!sheet || !from) return;
    // Both slots stay mounted. Only the breakpoint can change while the
    // sheet borrows the preview.
    const cardTarget = slot.current;
    const sideTarget = sideSlot.current;
    sheet.appendChild(host);
    return () => {
      const target = (sideRef.current ? sideTarget : cardTarget) ?? from;
      target.appendChild(host);
    };
  }, [host, sheetSlot, sideSlot, slot]);
  useLayoutEffect(() => {
    if (sheetSlot) return;
    const to = side ? sideSlot.current : slot.current;
    const col = column.current;
    if (!to || host.parentElement === to) return;
    if (!host.isConnected || !col) {
      to.appendChild(host);
      return;
    }
    const from = host.parentElement;
    const sc = scroller(col);
    const top =
      sc === col.closest(".setup-scroll")
        ? sc.getBoundingClientRect().top
        : topEdge();
    // The innermost block cut by the top edge, or the first one below it.
    let anchor: Element | null = null;
    for (let list = Array.from(col.children); ; ) {
      const el = list.find(
        (e) => e !== from && e.getBoundingClientRect().bottom > top,
      );
      if (!el) break;
      anchor = el;
      if (el.getBoundingClientRect().top >= top) break;
      list = Array.from(el.children);
    }
    const before = anchor?.getBoundingClientRect().top ?? 0;
    to.appendChild(host);
    if (!anchor) return;
    const at = anchor;
    const keep = () => {
      const moved = at.getBoundingClientRect().top - before;
      // Less is the engine's own scroll rounding.
      if (Math.abs(moved) >= 1) sc.scrollTop += moved;
    };
    keep();
    // The preview now measures itself for its new width and may grow or
    // shrink. An observer's first call comes after that and before the paint.
    if (typeof ResizeObserver !== "function") return;
    const settled = new ResizeObserver(() => {
      settled.disconnect();
      keep();
    });
    settled.observe(host);
    return () => settled.disconnect();
  }, [host, side, slot, column, sideSlot, sheetSlot]);
  return null;
}
