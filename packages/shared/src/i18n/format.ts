/**
 * `%`-style formatting for the patterns the catalogues use (`%s`, `%d`,
 * `%.1f`, `%%`), the same subset the native apps format. No
 * catalogue is imported here, so a page can format one string on its own.
 */
export type MessageArg = string | number;

export function formatMessage(template: string, args: MessageArg[]): string {
  let i = 0;
  return template.replace(/%(?:\.(\d+)f|[sd%])/g, (match, precision) => {
    if (match === "%%") return "%";
    if (i >= args.length) return match;
    const arg = args[i++];
    if (precision !== undefined) {
      const num = typeof arg === "number" ? arg : Number(arg);
      return num.toFixed(Number(precision));
    }
    if (match === "%d") {
      const num = typeof arg === "number" ? arg : Number(arg);
      return String(Math.trunc(num));
    }
    return String(arg);
  });
}
