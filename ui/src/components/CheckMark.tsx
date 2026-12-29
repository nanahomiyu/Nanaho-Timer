/** A drawn check: the Latin UI face has no U+2713, and the character alone
 * would fetch a whole CJK fallback font. */
export function CheckMark({ label }: { label?: string }) {
  return (
    <svg
      className="check-mark"
      viewBox="0 0 12 12"
      width="1em"
      height="1em"
      fill="none"
      stroke="currentColor"
      strokeWidth="2"
      strokeLinecap="round"
      strokeLinejoin="round"
      {...(label
        ? { role: "img", "aria-label": label }
        : { "aria-hidden": true })}
    >
      <path d="M2 6.5 4.8 9.2 10 3.2" />
    </svg>
  );
}
