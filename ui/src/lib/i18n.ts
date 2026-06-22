/**
 * Frontend i18n runtime over the catalogues defined in `core/i18n.py`.
 * Python stays the source of truth; the JSON locales mirror the
 * catalogue exactly.
 *
 * The Python side uses %-style formatting (`%s`, `%d`, `%.1f`); this
 * mirrors just the subset the catalogue actually uses.
 */

import en from "../locales/en.json";
import zhHant from "../locales/zh-Hant.json";
import zhHans from "../locales/zh-Hans.json";
import ja from "../locales/ja.json";
import meta from "../locales/meta.json";

export type Locale = "en" | "zh-Hant" | "zh-Hans" | "ja";

const CATALOGUES: Record<Locale, Record<string, string>> = {
  en,
  "zh-Hant": zhHant,
  "zh-Hans": zhHans,
  ja,
};

export const SUPPORTED_LOCALES = meta.supportedLocales as Locale[];
export const LOCALE_DISPLAY_NAMES = meta.displayNames as Record<Locale, string>;
const APP_NAMES = meta.appNames as Record<Locale, string>;

export function normalizeLocale(raw: string): Locale {
  return (SUPPORTED_LOCALES as string[]).includes(raw) ? (raw as Locale) : "en";
}

/** Python `%`-style formatting for the patterns the catalogue uses. */
export function formatMessage(
  template: string,
  args: (string | number)[],
): string {
  let i = 0;
  return template.replace(/%(?:\.(\d+)f|[sd])/g, (match, precision) => {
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

export function translate(
  locale: Locale,
  key: string,
  ...args: (string | number)[]
): string {
  const value = CATALOGUES[locale]?.[key] ?? CATALOGUES.en[key] ?? key;
  return args.length ? formatMessage(value, args) : value;
}

export function appName(locale: Locale): string {
  return APP_NAMES[locale] ?? APP_NAMES.en;
}

export type Translate = (key: string, ...args: (string | number)[]) => string;

export function makeT(locale: Locale): Translate {
  return (key, ...args) => translate(locale, key, ...args);
}
