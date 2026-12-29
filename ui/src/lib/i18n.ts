/**
 * The app's translations over the shared catalogues, loaded per window.
 *
 * A window with text waits for English and its last known language before it
 * renders, but only so long: a slow language arrives later (`onCatalogue`)
 * and the window starts in English meanwhile. The floating timer draws digits only and loads nothing. Pages
 * without a window role load every language, so
 * `makeT` and `translate` answer at once.
 */
import {
  FALLBACK_LOCALE,
  SUPPORTED_LOCALES,
  createCatalogueStore,
  createTranslate,
  isLocale,
  loadCatalogue,
  type Locale,
  type Messages,
  type Translate,
} from "@nanaho/shared/i18n";

export {
  LOCALE_DISPLAY_NAMES,
  SUPPORTED_LOCALES,
  appName,
  formatMessage,
  normalizeLocale,
  type Locale,
  type Translate,
} from "@nanaho/shared/i18n";

const store = createCatalogueStore(loadCatalogue);

const role =
  typeof document === "undefined" ? undefined : document.body?.dataset.window;
const digitsOnly = role === "overlay";

/** The language a native host names in the address of Setup and the tracker. */
function addressLocale(): Locale | undefined {
  if (role !== "setup" && role !== "orders") return undefined;
  const asked = new URLSearchParams(window.location.search).get("locale");
  return isLocale(asked) ? asked : undefined;
}

/** The native apps name their language in the address, the browser app keeps
 * its settings. */
function lastLocale(): Locale {
  const asked = addressLocale();
  if (asked) return asked;
  try {
    const saved = JSON.parse(
      localStorage.getItem("nanaho.web.settings.v1") ?? "null",
    );
    if (isLocale(saved?.locale)) return saved.locale;
  } catch {
    // Blocked or damaged storage: start in English.
  }
  return FALLBACK_LOCALE;
}

/** A stalled download gives up here, so the page is never held for longer. */
const LOAD_TIMEOUT_MS = 5_000;
const failed = new Set<Locale>();
/** Timed out, but still downloading: `onCatalogue` reports them. */
const late = new Set<Locale>();
let shownLocale: Locale | undefined;

store.onLoaded((locale) => {
  late.delete(locale);
  failed.delete(locale);
});

/** The catalogues `locale` wants that are not loaded, failed or already late. */
function needed(locale: Locale): Locale[] {
  const list: Locale[] = [];
  for (const target of [FALLBACK_LOCALE, locale] as const) {
    if (
      !list.includes(target) &&
      !store.peek(target) &&
      !failed.has(target) &&
      !late.has(target)
    ) {
      list.push(target);
    }
  }
  return list;
}

/** Downloads one catalogue, tracking late arrival or failure on it alone. */
function loadOne(locale: Locale): Promise<void> {
  return store.load(locale).then(
    () => {
      late.delete(locale);
      failed.delete(locale);
    },
    () => {
      late.delete(locale);
      if (!store.peek(locale)) failed.add(locale);
    },
  );
}

/** Settles when every needed catalogue of `locale` is there, failed or timed
 * out, sharing one deadline across the locale and the English fallback. */
function requestLocale(locale: Locale): Promise<void> {
  const targets = needed(locale);
  if (!targets.length) return Promise.resolve();
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timeout = new Promise<void>((resolve) => {
    timer = setTimeout(() => {
      for (const target of targets) {
        if (!store.peek(target)) late.add(target);
      }
      resolve();
    }, LOAD_TIMEOUT_MS);
  });
  const settled = Promise.all(targets.map(loadOne)).then(() => {
    clearTimeout(timer);
  });
  return Promise.race([settled, timeout]);
}

// Formatting a single string or displaying only digits needs no catalogue preload.
if (!import.meta.env?.SITE && !digitsOnly) {
  const asked = addressLocale();
  if (asked) markLocale(asked);
  if (role) await requestLocale(lastLocale());
  else await Promise.all(SUPPORTED_LOCALES.map(store.preload));
}

/** Marks the page with the language it shows. An address that names one follows
 * a change, as a page reloaded after a crash starts from it again. */
export function markLocale(locale: Locale): void {
  document.documentElement.lang = locale;
  if (!addressLocale() || addressLocale() === locale) return;
  const url = new URL(window.location.href);
  url.searchParams.set("locale", locale);
  try {
    history.replaceState(history.state, "", url);
  } catch {
    // The engine refuses: only the first words after a crash are affected.
  }
}

/** The window's starting locale before the host bootstrap arrives. */
export function initialLocale(): Locale {
  return lastLocale();
}

/** Called when a catalogue arrives. Returns the unsubscribe. */
export const onCatalogue = (listener: () => void): (() => void) =>
  store.onLoaded(listener);

/** What `makeT(locale)` can draw now; it changes when one of its catalogues
 * arrives, and a translator made before that is out of date. */
export function catalogueState(locale: Locale): string {
  return `${!!store.peek(locale)} ${!!store.peek(FALLBACK_LOCALE)}`;
}

/** Tries a chosen language again that could not be loaded; `onCatalogue`
 * reports it. */
export function retryLocale(locale: Locale): void {
  if (store.peek(locale) || late.has(locale)) return;
  failed.delete(locale);
  void requestLocale(locale);
}

/** The catalogue of a locale, or what is on screen when it cannot load. */
function messages(locale: Locale): Messages | undefined {
  return (
    store.peek(locale) ??
    store.peek(shownLocale ?? store.current()?.locale ?? "en")
  );
}

export function translate(
  locale: Locale,
  key: string,
  ...args: (string | number)[]
): string {
  return createTranslate(messages(locale), store.peek("en"))(key, ...args);
}

/**
 * The translator of a locale. Called while rendering with a language that is
 * still downloading, it throws the download's promise: React keeps the
 * complete previous screen and renders again when the promise settles.
 */
export function makeT(locale: Locale): Translate {
  if (digitsOnly) return (key) => key;
  if (!store.peek(locale)) {
    // A late one is not waited for twice.
    if (!failed.has(locale) && !late.has(locale)) throw requestLocale(locale);
  } else {
    // Another language works: a failed one may try again next time.
    failed.clear();
    shownLocale = locale;
    if (store.peek(FALLBACK_LOCALE)) void store.select(locale);
  }
  return createTranslate(messages(locale), store.peek(FALLBACK_LOCALE));
}
