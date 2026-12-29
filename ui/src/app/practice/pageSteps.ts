/** The browser's history under practice's pages. The page on the screen is the
 * truth and the history follows it. The desktop window has no Back of its own
 * and passes none. */
export interface PageSteps {
  /** The pages of the step the browser is at, the lowest first; none while
   * practice is not on it yet. */
  pages(): string[];
  /** These pages are open now, the last one on the screen. */
  show(pages: string[]): void;
  /** Ask `fn` whenever the person goes to another step, with its page (null =
   * out of practice). False: practice stays where it is, and so does the
   * browser. */
  guard(fn: (page: string | null) => boolean): () => void;
}
