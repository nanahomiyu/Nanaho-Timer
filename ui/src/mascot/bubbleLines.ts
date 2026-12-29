/**
 * Balance the lines in the setup bubble, keeping Japanese and Chinese
 * phrases together. Explicit breaks make the layout independent of the
 * browser and let the longest line set the bubble width.
 */
import { useLayoutEffect, useState, type RefObject } from "react";
import { breakLines, fitting, units } from "@nanaho/shared/mascot";
import { guidePhrases } from "../lib/phrases";

/** `text` in lines (joined, they are `text` again) for the bubble's widest. */
function setLines(bubble: HTMLElement, text: string, lang: string): string[] {
  const probe = document.createElement("div");
  probe.setAttribute("aria-hidden", "true");
  probe.style.cssText = "position:absolute;visibility:hidden";
  bubble.append(probe);
  const widths = (texts: string[]) => {
    const all = texts.map((s) => {
      const line = document.createElement("span");
      line.className = "typed-ln";
      line.style.width = "max-content";
      line.textContent = s;
      return line;
    });
    probe.replaceChildren(...all);
    return all.map((line) => line.getBoundingClientRect().width);
  };
  const cs = getComputedStyle(bubble);
  bubble.style.width = "100vw"; // held by its max-width
  const max =
    bubble.getBoundingClientRect().width -
    (parseFloat(cs.paddingLeft) || 0) -
    (parseFloat(cs.paddingRight) || 0) -
    (parseFloat(cs.borderLeftWidth) || 0) -
    (parseFloat(cs.borderRightWidth) || 0);
  bubble.style.width = "";
  const whole = units(text, (s) => guidePhrases(s, lang));
  const list = fitting(whole, (u) => widths([u.trimEnd()])[0] <= max);
  const [apart, close, ...each] = widths([
    "n\u00a0n",
    "nn",
    ...list.map((u) => u.trimEnd()),
  ]);
  probe.remove();
  const lines = breakLines(
    list.map((u, i) => ({
      text: u,
      width: each[i],
      space: /\s$/.test(u) ? apart - close : 0,
    })),
    max,
  );
  // Each line takes the space after it: the typing counts it.
  let at = 0;
  return lines.map((line, i) => {
    const from = at;
    at =
      i + 1 < lines.length
        ? text.indexOf(lines[i + 1], at + line.length)
        : text.length;
    return text.slice(from, at);
  });
}

/** The bubble's lines, set before the paint and again for another width or face. */
export function useBubbleLines(
  bubble: RefObject<HTMLElement | null>,
  text: string | null,
  lang: string,
): readonly string[] {
  const [lines, set] = useState<readonly string[]>([]);
  useLayoutEffect(() => {
    if (text === null) return;
    const lay = () => {
      if (bubble.current) set(setLines(bubble.current, text, lang));
    };
    lay();
    const fonts = document.fonts as FontFaceSet | undefined;
    window.addEventListener("resize", lay);
    fonts?.addEventListener?.("loadingdone", lay);
    return () => {
      window.removeEventListener("resize", lay);
      fonts?.removeEventListener?.("loadingdone", lay);
    };
  }, [bubble, text, lang]);
  // Of the text before it, for the one render until the lines are set.
  return text !== null && lines.join("") === text ? lines : [text ?? ""];
}
