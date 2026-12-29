/**
 * The catalogues a page has loaded and the one it shows. A language change
 * keeps the complete previous translation on screen until the new one (and
 * the English fallback) is in memory. Of several quick changes only the last
 * request is shown, whatever order the downloads finish in.
 */
import { formatMessage, type MessageArg } from "./format";
import { FALLBACK_LOCALE, type Locale } from "./locale";

export type Messages = Readonly<Record<string, string>>;
export type Translate = (key: string, ...args: MessageArg[]) => string;

export interface Translation {
  readonly locale: Locale;
  readonly t: Translate;
}

export interface CatalogueStore {
  /** The translation on screen, or null before the first one is complete. */
  current(): Translation | null;
  /** A loaded catalogue, or undefined. Never starts a download. */
  peek(locale: Locale): Messages | undefined;
  /** Loads one catalogue without waiting on English or showing it. */
  load(locale: Locale): Promise<void>;
  /** Loads the locale and English without showing either. */
  preload(locale: Locale): Promise<void>;
  /**
   * Loads the locale, then shows it. False when a newer request won or the
   * download failed; the previous translation stays in both cases, and a
   * failed locale can be requested again.
   */
  select(locale: Locale): Promise<boolean>;
  /** Called after every change of `current()`. Returns the unsubscribe. */
  subscribe(listener: () => void): () => void;
  /**
   * Called when a catalogue finishes downloading, whether or not it is shown:
   * a page that gave up waiting for a language can draw it now. Returns the
   * unsubscribe.
   */
  onLoaded(listener: (locale: Locale) => void): () => void;
}

export function createTranslate(
  messages: Messages | undefined,
  fallback: Messages | undefined,
): Translate {
  return (key, ...args) => {
    const value = messages?.[key] ?? fallback?.[key] ?? key;
    return args.length ? formatMessage(value, args) : value;
  };
}

export function createCatalogueStore(
  load: (locale: Locale) => Promise<Messages>,
): CatalogueStore {
  const loaded = new Map<Locale, Messages>();
  const pending = new Map<Locale, Promise<void>>();
  const listeners = new Set<() => void>();
  const arrivals = new Set<(locale: Locale) => void>();
  let shown: Translation | null = null;
  let revision = 0;

  function fetchOne(locale: Locale): Promise<void> {
    if (loaded.has(locale)) return Promise.resolve();
    const running = pending.get(locale);
    if (running) return running;
    const request = load(locale)
      .then((messages) => {
        loaded.set(locale, messages);
        for (const listener of [...arrivals]) listener(locale);
      })
      .finally(() => pending.delete(locale));
    pending.set(locale, request);
    return request;
  }

  async function preload(locale: Locale): Promise<void> {
    await Promise.all([fetchOne(FALLBACK_LOCALE), fetchOne(locale)]);
  }

  return {
    current: () => shown,
    peek: (locale) => loaded.get(locale),
    load: fetchOne,
    preload,
    async select(locale) {
      const mine = ++revision;
      try {
        await preload(locale);
      } catch {
        return false;
      }
      if (mine !== revision) return false;
      if (shown?.locale !== locale) {
        const t = createTranslate(
          loaded.get(locale),
          loaded.get(FALLBACK_LOCALE),
        );
        shown = { locale, t };
        for (const listener of [...listeners]) listener();
      }
      return true;
    },
    subscribe(listener) {
      listeners.add(listener);
      return () => void listeners.delete(listener);
    },
    onLoaded(listener) {
      arrivals.add(listener);
      return () => void arrivals.delete(listener);
    },
  };
}
