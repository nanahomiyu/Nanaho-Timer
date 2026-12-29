/** The setup screen's icons, drawn from the shared glyph paths. */
import { ICONS, type IconName } from "@nanaho/shared/design";

type IconProps = { className?: string | undefined };

function icon(name: IconName) {
  const { solid, body } = ICONS[name];
  const paint = solid
    ? { fill: "currentColor" }
    : {
        fill: "none",
        stroke: "currentColor",
        strokeWidth: 2.2,
        strokeLinecap: "round" as const,
        strokeLinejoin: "round" as const,
      };
  return function Icon(p: IconProps) {
    return (
      <svg
        viewBox="0 0 24 24"
        {...paint}
        aria-hidden
        className={p.className}
        dangerouslySetInnerHTML={{ __html: body }}
      />
    );
  };
}

export const IconSun = icon("sun");
export const IconMoon = icon("moon");
export const IconMonitor = icon("monitor");
export const IconGlobe = icon("globe");
export const IconChevron = icon("chevron");
export const IconPlay = icon("play");
export const IconStop = icon("stop");
export const IconSync = icon("sync");
export const IconList = icon("list");
export const IconReset = icon("reset");
export const IconPlus = icon("plus");
export const IconClose = icon("close");
/* rhythm aid glyphs */
export const IconBounce = icon("bounce");
export const IconPulse = icon("pulse");
export const IconBrackets = icon("brackets");
export const IconHighway = icon("highway");
export const IconAccent = icon("accent");
export const IconPractice = icon("practice");
