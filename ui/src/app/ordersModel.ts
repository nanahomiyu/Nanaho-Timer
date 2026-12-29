/** The tracker window's model: the shared order rules, and its icon URLs. */

export * from "@nanaho/shared/orders";

export function iconUrl(icon: string): string {
  // Resolve against the BUILD base, not the page URL, so the icons load
  // regardless of how the hosting page URL is spelled. BASE_URL is "./"
  // here, keeping the packaged app's relative layout.
  return `${import.meta.env.BASE_URL}orders/${icon}`;
}
