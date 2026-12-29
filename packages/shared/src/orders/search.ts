/** Full-width and half-width forms and letter case compare equal. */
export function searchKey(text: string): string {
  return text.normalize("NFKC").toLowerCase().trim();
}

/** Whether a query matches an order's name or effect text. */
export function matchesOrder(
  order: { nameJa: string; effectJa: string },
  query: string,
): boolean {
  const needle = searchKey(query);
  return (
    !needle ||
    searchKey(order.nameJa).includes(needle) ||
    searchKey(order.effectJa).includes(needle)
  );
}
