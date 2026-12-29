import type { Messages } from "./catalogue";
import type { Locale } from "./locale";

/** One lazy chunk per locale: a page downloads only the ones it selects. */
export async function loadCatalogue(locale: Locale): Promise<Messages> {
  switch (locale) {
    case "en":
      return (await import("../../locales/en.json")).default;
    case "zh-Hant":
      return (await import("../../locales/zh-Hant.json")).default;
    case "zh-Hans":
      return (await import("../../locales/zh-Hans.json")).default;
    case "ja":
      return (await import("../../locales/ja.json")).default;
  }
}
