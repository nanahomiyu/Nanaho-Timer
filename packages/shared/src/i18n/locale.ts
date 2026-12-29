/** Supported locales, endonyms and product names (no catalogue). */
import meta from "../../locales/meta.json";

export type Locale = "en" | "zh-Hant" | "zh-Hans" | "ja";

/** The language every catalogue falls back to. */
export const FALLBACK_LOCALE: Locale = "en";

/** In the order the language picker shows them. */
export const SUPPORTED_LOCALES = meta.supportedLocales as Locale[];
export const LOCALE_DISPLAY_NAMES = meta.displayNames as Record<Locale, string>;
const APP_NAMES = meta.appNames as Record<Locale, string>;

export function isLocale(raw: unknown): raw is Locale {
  return (SUPPORTED_LOCALES as unknown[]).includes(raw);
}

export function normalizeLocale(raw: string): Locale {
  return isLocale(raw) ? raw : FALLBACK_LOCALE;
}

export function appName(locale: Locale): string {
  return APP_NAMES[locale] ?? APP_NAMES[FALLBACK_LOCALE];
}
