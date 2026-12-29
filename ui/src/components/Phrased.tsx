/**
 * Text that breaks only between phrases in Japanese and Chinese
 * (lib/phrases.ts): the phrases with <wbr> between them, under
 * `word-break: keep-all` (.phr, styles). The guide also keeps hyphenated
 * English words together.
 */
import { Fragment, useMemo } from "react";
import { bound, GUIDE_UNIT, guidePhrases, phrases } from "../lib/phrases";

export function Phrased(props: {
  text: string;
  lang?: string | undefined;
  guide?: boolean;
}) {
  const { text, lang, guide } = props;
  const parts = useMemo(
    () => (guide ? guidePhrases : phrases)(text, lang),
    [text, lang, guide],
  );
  if (parts.length < 2) return <>{text}</>;
  return (
    <span className="phr" lang={lang}>
      {parts.map((p, i) => (
        <Fragment key={i}>
          {i > 0 && <wbr />}
          {guide && GUIDE_UNIT.test(p) ? (
            <span className="phr-unit">{p}</span>
          ) : (
            bound(p)
          )}
        </Fragment>
      ))}
    </span>
  );
}
