/**
 * Her line as it types out (revealCut): the whole text is laid out from
 * the first frame, the part not yet shown kept invisible, so the bubble never
 * grows and no word jumps to the next line as it appears. Screen readers get
 * the whole line once (a visually hidden copy); the typing copy is hidden from
 * them. Japanese and Chinese break between phrases, as Phrased does; a bubble
 * that sets its own lines (mascot/bubbleLines.ts) passes them.
 */
import { Fragment, useMemo, type ReactNode } from "react";
import { revealCut } from "@nanaho/shared/mascot";
import { bound, GUIDE_UNIT, guidePhrases } from "../lib/phrases";

export function Typed(props: {
  text: string;
  count: number;
  lines?: readonly string[];
  lang?: string | undefined;
}) {
  const { text, count, lang, lines } = props;
  const parts = useMemo(
    () => lines ?? guidePhrases(text, lang),
    [text, lang, lines],
  );
  const cut = revealCut(text, count);
  const out: ReactNode[] = [];
  let at = 0;
  parts.forEach((part, i) => {
    // A guide unit stays intact even when the reveal cuts through it.
    const unit = !lines && parts.length > 1 && GUIDE_UNIT.test(part);
    const p = parts.length > 1 && !unit ? bound(part) : part;
    const shown = Math.max(0, Math.min(p.length, cut - at));
    at += p.length;
    const content = (
      <>
        {p.slice(0, shown)}
        {shown < p.length && (
          <span className="typed-rest">{p.slice(shown)}</span>
        )}
      </>
    );
    out.push(
      lines ? (
        <span key={i} className="typed-ln">
          {content}
        </span>
      ) : (
        <Fragment key={i}>
          {i > 0 && <wbr />}
          {unit ? <span className="phr-unit">{content}</span> : content}
        </Fragment>
      ),
    );
  });
  return (
    <>
      <span className="typed-sr">{text}</span>
      <span
        aria-hidden="true"
        className={!lines && parts.length > 1 ? "phr" : undefined}
        lang={lines || parts.length > 1 ? lang : undefined}
      >
        {out}
      </span>
    </>
  );
}
