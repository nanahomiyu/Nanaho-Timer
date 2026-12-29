export const pad = (n: number) => String(n).padStart(2, "0");
export const signed = (n: number) => (n > 0 ? "+" : "") + n;
export const setWindow = (start: number, width: number) => ({
  window_start_cs: start,
  window_end_cs: (start - width / 10 + 100) % 100,
});
/** A line's advance in em, for fitting it to the screen: Han, kana and
 * full-width forms 1, anything else 0.62 (the widest bold Latin digits). */
export const ems = (text: string) =>
  [...text].reduce((n, c) => n + (/[⺀-鿿가-힯豈-￯]/.test(c) ? 1 : 0.62), 0);
