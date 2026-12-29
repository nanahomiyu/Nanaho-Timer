/**
 * Draw the SVG glyph paths with currentColor. The Latin UI face has no
 * arrows, so using a text arrow would load a CJK face for a single glyph.
 */

/** The apps' icons: 24 px grid, round 2.2 px strokes unless solid. */
export const ICONS = {
  sun: {
    solid: false,
    body: '<circle cx="12" cy="12" r="4"/><path d="M12 2.5v2M12 19.5v2M4.6 4.6 6 6M18 18l1.4 1.4M2.5 12h2M19.5 12h2M4.6 19.4 6 18M18 6l1.4-1.4"/>',
  },
  moon: {
    solid: false,
    body: '<path d="M20 14.5A8 8 0 0 1 9.5 4a8 8 0 1 0 10.5 10.5Z"/>',
  },
  monitor: {
    solid: false,
    body: '<rect x="3" y="4.5" width="18" height="12" rx="2"/><path d="M9 20.5h6M12 16.5v4"/>',
  },
  globe: {
    solid: false,
    body: '<circle cx="12" cy="12" r="8.5"/><path d="M3.5 12h17M12 3.5c2.4 2.6 3.5 5.4 3.5 8.5s-1.1 5.9-3.5 8.5c-2.4-2.6-3.5-5.4-3.5-8.5s1.1-5.9 3.5-8.5Z"/>',
  },
  chevron: { solid: false, body: '<path d="m6 9 6 6 6-6"/>' },
  play: {
    solid: true,
    body: '<path d="M8 5.5v13a1 1 0 0 0 1.5.9l10.4-6.5a1 1 0 0 0 0-1.8L9.5 4.6A1 1 0 0 0 8 5.5Z"/>',
  },
  stop: {
    solid: true,
    body: '<rect x="6" y="6" width="12" height="12" rx="2.5"/>',
  },
  sync: {
    solid: false,
    body: '<path d="M20 11a8 8 0 0 0-14.3-4.6L4 8M4 13a8 8 0 0 0 14.3 4.6L20 16M4 4v4h4M20 20v-4h-4"/>',
  },
  list: {
    solid: false,
    body: '<path d="M9 6h11M9 12h11M9 18h11"/><circle cx="4.5" cy="6" r="1.2" fill="currentColor"/><circle cx="4.5" cy="12" r="1.2" fill="currentColor"/><circle cx="4.5" cy="18" r="1.2" fill="currentColor"/>',
  },
  reset: {
    solid: false,
    body: '<path d="M4 12a8 8 0 1 0 2.4-5.7L4 8.5M4 4v4.5h4.5"/>',
  },
  plus: { solid: false, body: '<path d="M12 5v14M5 12h14"/>' },
  close: { solid: false, body: '<path d="M6 6l12 12M18 6 6 18"/>' },
  bounce: {
    solid: false,
    body: '<circle cx="12" cy="7" r="3" fill="currentColor"/><path d="M4 20h16"/><path d="M12 12v4" stroke-dasharray="1.5 2.5"/>',
  },
  pulse: {
    solid: false,
    body: '<circle cx="5" cy="12" r="1.8" fill="currentColor"/><circle cx="12" cy="12" r="1.8" fill="currentColor"/><circle cx="19" cy="12" r="3.2"/>',
  },
  brackets: {
    solid: false,
    body: '<path d="M7 5H4v14h3M17 5h3v14h-3"/><path d="M10 12h4"/>',
  },
  highway: {
    solid: false,
    body: '<path d="M5 6v12"/><path d="M5 12h16" stroke-opacity="0.35"/><rect x="10" y="9.5" width="3" height="5" rx="1.5" fill="currentColor"/><rect x="17" y="9.5" width="3" height="5" rx="1.5" fill="currentColor"/>',
  },
  accent: {
    solid: false,
    body: '<path d="M7 6h4v10H7zM13 6h4v10h-4z" stroke-opacity="0.45"/><path d="M6 20h12"/>',
  },
  practice: {
    solid: false,
    body: '<circle cx="12" cy="12" r="8"/><circle cx="12" cy="12" r="3.5"/><path d="M12 2v4M12 18v4M2 12h4M18 12h4"/>',
  },
  arrowLeft: {
    solid: false,
    body: '<path d="M20 12H4M10.5 5.5 4 12l6.5 6.5"/>',
  },
  arrowRight: {
    solid: false,
    body: '<path d="M4 12h16M13.5 5.5 20 12l-6.5 6.5"/>',
  },
  enterKey: {
    solid: false,
    body: '<path d="M20 5v7a3 3 0 0 1-3 3H4M9 10l-5 5 5 5"/>',
  },
} as const satisfies Record<string, { solid: boolean; body: string }>;

export type IconName = keyof typeof ICONS;

/** Compact icons use a 16 px grid and thin square strokes. */
export const SITE_ICONS = {
  pause: '<path d="M5.5 3.5v9M10.5 3.5v9"/>',
  play: '<path d="M5 3.3 12.4 8 5 12.7Z" stroke-linejoin="round"/>',
  sound:
    '<path d="M2.5 6h2.6L8.6 3v10L5.1 10H2.5Z"/><path d="M10.9 5.7c.7.6 1.1 1.4 1.1 2.3s-.4 1.7-1.1 2.3M12.7 3.9c1.2 1.1 1.9 2.5 1.9 4.1s-.7 3-1.9 4.1"/>',
  globe:
    '<circle cx="8" cy="8" r="6"/><path d="M2 8h12M8 2c1.7 1.6 2.6 3.7 2.6 6s-.9 4.4-2.6 6c-1.7-1.6-2.6-3.7-2.6-6S6.3 3.6 8 2Z"/>',
  sun: '<circle cx="8" cy="8" r="2.6"/><path d="M8 1.5v1.8M8 12.7v1.8M1.5 8h1.8M12.7 8h1.8M3.4 3.4l1.3 1.3M11.3 11.3l1.3 1.3M3.4 12.6l1.3-1.3M11.3 4.7l1.3-1.3"/>',
  moon: '<path d="M13.2 9.9A5.6 5.6 0 0 1 6.1 2.8a5.6 5.6 0 1 0 7.1 7.1Z" stroke-linejoin="round"/>',
  menu: '<path d="M2.5 4.5h11M2.5 8h11M2.5 11.5h11"/>',
  close: '<path d="m3.5 3.5 9 9M12.5 3.5l-9 9"/>',
  chevron: '<path d="m4 6 4 4 4-4"/>',
  arrow: '<path d="M2.5 8h10.5M9 4l4 4-4 4"/>',
  download: '<path d="M8 2.5v8M4.5 7 8 10.5 11.5 7M3 13.5h10"/>',
  external: '<path d="M6.5 3H3v10h10V9.5M9.5 3H13v3.5M13 3 7.5 8.5"/>',
  popout: '<path d="M7 3H2.5v10.5H13V9"/><path d="M9.5 2.5h4v4M13.5 2.5 8 8"/>',
  replay: '<path d="M3.2 8a4.8 4.8 0 1 0 1.4-3.4"/><path d="M3.5 2.2v3h3"/>',
  window: '<path d="M2 3.5h12v9H2ZM2 6.2h12"/>',
} as const satisfies Record<string, string>;

export type SiteIconName = keyof typeof SITE_ICONS;

/**
 * The Bind Rune (Mannaz and Tir bound into one), our own drawing on a 24 px
 * grid. `colours` are [glow, body, core] per stroke, drawn in `order`.
 */
export const BIND_RUNE = {
  order: ["pink", "cyan", "white"],
  paths: {
    pink: "M4 22.3V1.4l8.08 5.15M20.15 11.7V1.4L4 11.7",
    cyan: "M4 22.3l16.15-10.6",
    white: "M12.08 6.55l8.07 5.15v10.6",
  },
  colours: {
    pink: ["#b136b5", "#e04ce2", "#ff82ff"],
    cyan: ["#047cb9", "#01c6f1", "#00e6fc"],
    white: ["#6c65ab", "#deeefb", "#fdfffe"],
  },
} as const;
