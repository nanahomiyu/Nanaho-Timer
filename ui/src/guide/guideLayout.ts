/** Where her figure stands on a guide page (Guide.tsx, guide.css). Pure. */

/** Keep the same aspect ratio as the setup corner. */
export const GUIDE_FIGURE_AR = 143 / 380;
/** Match the setup screen's height cap in CSS pixels. */
const FIG_MAX_H = 378;
/** The page column beside her needs at least this much width, else she stands above the page. */
const SIDE_MIN_PAGE_W = 460;
const SIDE_GAP = 18;

export interface GuideLayout {
  /** Beside her: the page column (bubble, then the body) stands to her right.
   *  Else ("stack") only the bubble does, and the body follows below her feet. */
  side: boolean;
  /** Her full figure's box height (css px); width = height x GUIDE_FIGURE_AR. */
  figH: number;
}

/**
 * Where she stands for a window of w x h css px (pure). Her size follows the
 * setup screen's corner (setup.css "Nanaho's column": 40 % of the window
 * height up to 945 px, bounded by the width on narrow windows, at least 55 %
 * of a short landscape screen, at most 378 px), so she is the same height
 * in the guide as in the corner. Never cropped: the whole figure always fits
 * the window's height between the bars.
 */
export function guideLayout(w: number, h: number): GuideLayout {
  const phone = w < 600;
  let figH = 0.4 * Math.min(h, 945, (phone ? 2.2 : 1.4) * w);
  if (h <= 500 && w > h) figH = Math.max(figH, 0.55 * h);
  figH = Math.round(Math.max(0, Math.min(figH, FIG_MAX_H, h - 120)));
  const pad = w < 640 ? 16 : 24;
  const side =
    w - 2 * pad - figH * GUIDE_FIGURE_AR - SIDE_GAP >= SIDE_MIN_PAGE_W;
  return { side, figH };
}
