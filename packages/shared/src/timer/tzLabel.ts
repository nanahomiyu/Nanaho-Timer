/**
 * The setup screen's Current Timezone tile: the UTC offset, then the IANA
 * zone id. Locale-neutral on purpose (an id reads the same in every UI
 * locale and on every host); the desktop host gives the same
 * strings.
 */
export function formatTzLabel(
  offsetMinutes: number,
  zoneId: string | null | undefined,
): string {
  const sign = offsetMinutes >= 0 ? "+" : "-";
  const abs = Math.abs(offsetMinutes);
  const hh = String(Math.floor(abs / 60)).padStart(2, "0");
  const mm = String(abs % 60).padStart(2, "0");
  const offset = `UTC${sign}${hh}:${mm}`;
  return zoneId ? `${offset} · ${zoneId}` : offset;
}
