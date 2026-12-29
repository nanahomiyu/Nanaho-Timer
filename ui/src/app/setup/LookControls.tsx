/**
 * Appearance of the floating timer: timer face, digit and background
 * colour, background opacity. Every value is resolved by the core
 * (`resolveLook`: unset = the built-in look, the outline below 45 %, the
 * WCAG contrast); this editor only picks and explains.
 */
import type { CSSProperties } from "react";
import { faceBox } from "@nanaho/shared/timer";
import {
  CONTRAST_LOW_X100,
  OUTLINE_BELOW_OPACITY_PCT,
  SURFACE_OVERLAY,
  TIMER_FONT_IDS,
  UNSET,
  WINDOWS_OVERLAY_LOOK,
  defaultLook,
  resolveLook,
  type StoredLook,
} from "../../lib/customization";
import type { Translate } from "../../lib/i18n";
import { canPopOut } from "../../lib/popOut";
import {
  faceName,
  digitPresets,
  groundPresets,
  hexToRgba,
  isDefaultLook,
  rgbaCss,
  rgbaHex,
  timerFamily,
} from "../../lib/look";
import {
  Choice,
  Radios,
  RangeField,
  Swatches,
  type Swatch,
} from "../../components/controls";
import type { Edit } from "./fields";

function pickKey(
  rgba: number,
  presets: readonly { key: string; rgba: number }[],
): string {
  if (rgba === UNSET) return "default";
  return presets.find((p) => p.rgba === rgba)?.key ?? "custom";
}

/** The words beside a row's name, in a room that fits each of `all` (what they
 * can become under one drag): a line more or less would move the slider away
 * from the finger. */
function RowWords(props: {
  text: string;
  all: readonly string[];
  low?: boolean;
  on?: boolean;
}) {
  return (
    <small
      className="row-words"
      data-low={props.low || undefined}
      data-on={props.on || undefined}
    >
      <span>{props.text}</span>
      {props.all
        .filter((other) => other !== props.text)
        .map((other) => (
          <span key={other} aria-hidden="true">
            {other}
          </span>
        ))}
    </small>
  );
}

export function LookEditor(props: {
  look: StoredLook;
  t: Translate;
  /** The changed fields only, never the whole look: another one may have been
   * saved elsewhere meanwhile. `commit` false = live preview only (a drag or
   * the open colour picker), taken back with `undefined`. */
  onChange: (part: Edit<StoredLook>, commit: boolean) => void;
}) {
  const { look, t, onChange } = props;
  const resolved = resolveLook(look, SURFACE_OVERLAY);
  const digits = digitPresets();
  const grounds = groundPresets();
  const digitKey = pickKey(look.digit_rgba, digits);
  const groundKey = pickKey(look.ground_rgba, grounds);

  const digitSwatches: Swatch[] = [
    {
      key: "default",
      label: t("color_default"),
      css: null,
      defaultCss: rgbaCss(WINDOWS_OVERLAY_LOOK.digitRgba),
    },
    ...digits.map((d) => ({
      key: d.key,
      label: t(`color_${d.key}`),
      css: rgbaCss(d.rgba),
    })),
  ];
  const groundSwatches: Swatch[] = [
    {
      key: "default",
      label: t("color_default"),
      css: null,
      defaultCss: rgbaCss(WINDOWS_OVERLAY_LOOK.groundRgba),
    },
    ...grounds.map((g) => ({
      key: g.key,
      label: t(`color_${g.key}`),
      css: rgbaCss(g.rgba),
    })),
  ];

  const contrast = (resolved.contrastX100 / 100).toFixed(1);
  const low = resolved.contrastX100 < CONTRAST_LOW_X100;
  const contrastWords =
    t("contrast_value", contrast) + (low ? ` · ${t("contrast_low")}` : "");
  const contrastAtFull = `${contrastWords} · ${t("contrast_at_full")}`;
  const outlineOn = t("outline_on");
  const outlineHint = t("outline_hint", String(OUTLINE_BELOW_OPACITY_PCT));
  const opacityShown =
    look.opacity_pct === UNSET ? resolved.opacityPct : look.opacity_pct;

  return (
    <div className="look">
      <div>
        <div className="label-row">
          <span className="row-label">{t("font_label")}</span>
          <small>{t("font_note")}</small>
        </div>
        <Radios
          className="fonts"
          label={t("font_label")}
          value={resolved.font}
          values={TIMER_FONT_IDS}
          onChange={(font) => onChange({ font }, true)}
        >
          {TIMER_FONT_IDS.map((id) => {
            const ink = faceBox(id);
            return (
              <Choice key={id} value={id} className="fcard">
                <span
                  className="fsample"
                  data-font={id}
                  style={
                    {
                      fontFamily: timerFamily(id),
                      "--ink-t": ink.inkTop,
                      "--ink-b": ink.inkBottom,
                      "--ink-l": ink.inkLeft,
                      "--colon-dy": `${ink.colonDy.toFixed(4)}em`,
                    } as CSSProperties
                  }
                  aria-hidden="true"
                >
                  {/* starts with a 2: a seven-segment 1 leaves half its cell
                      empty on the left */}
                  23<span className="ts-c">:</span>45
                </span>
                <span className="fn">{faceName(id, t)}</span>
              </Choice>
            );
          })}
        </Radios>
      </div>

      <div>
        <div className="label-row">
          <span className="row-label">{t("digit_color")}</span>
          <RowWords
            text={resolved.opacityPct < 100 ? contrastAtFull : contrastWords}
            all={[contrastWords, contrastAtFull]}
            low={low}
          />
        </div>
        <Swatches
          label={t("digit_color")}
          swatches={digitSwatches}
          selected={digitKey}
          customLabel={t("color_custom")}
          customHex={digitKey === "custom" ? rgbaHex(look.digit_rgba) : null}
          currentHex={rgbaHex(
            look.digit_rgba === UNSET
              ? WINDOWS_OVERLAY_LOOK.digitRgba
              : look.digit_rgba,
          )}
          onPick={(key) =>
            onChange(
              {
                digit_rgba:
                  key === "default"
                    ? UNSET
                    : (digits.find((d) => d.key === key)?.rgba ?? UNSET),
              },
              true,
            )
          }
          onCustom={(hex, commit) =>
            onChange({ digit_rgba: hexToRgba(hex) }, commit)
          }
          onCustomCancel={() => onChange({ digit_rgba: undefined }, false)}
        />
      </div>

      <div>
        <div className="label-row">
          <span className="row-label">{t("ground_color")}</span>
        </div>
        <Swatches
          label={t("ground_color")}
          swatches={groundSwatches}
          selected={groundKey}
          customLabel={t("color_custom")}
          customHex={groundKey === "custom" ? rgbaHex(look.ground_rgba) : null}
          currentHex={rgbaHex(
            look.ground_rgba === UNSET
              ? WINDOWS_OVERLAY_LOOK.groundRgba
              : look.ground_rgba,
          )}
          onPick={(key) =>
            onChange(
              {
                ground_rgba:
                  key === "default"
                    ? UNSET
                    : (grounds.find((g) => g.key === key)?.rgba ?? UNSET),
              },
              true,
            )
          }
          onCustom={(hex, commit) =>
            onChange({ ground_rgba: hexToRgba(hex) }, commit)
          }
          onCustomCancel={() => onChange({ ground_rgba: undefined }, false)}
        />
      </div>

      <div>
        <div className="label-row">
          <span className="row-label">{t("alpha_label")}</span>
          <RowWords
            text={resolved.outline ? outlineOn : outlineHint}
            all={[outlineOn, outlineHint]}
            on={resolved.outline}
          />
        </div>
        <RangeField
          value={opacityShown}
          min={0}
          max={100}
          step={1}
          label={t("alpha_label")}
          format={(v) => `${v}%`}
          onDraft={(v) => onChange({ opacity_pct: v ?? undefined }, false)}
          onCommit={(v) =>
            onChange({ opacity_pct: v === 100 ? UNSET : v }, true)
          }
        />
        {/* Its line is kept while it is hidden: a sheet that grew under a
            drag would move the slider away from the pointer. */}
        {canPopOut() && (
          <p
            className="hint"
            style={{ visibility: opacityShown < 100 ? "visible" : "hidden" }}
          >
            {t("pop_out_solid_note")}
          </p>
        )}
      </div>

      <button
        type="button"
        className="reset-link"
        disabled={isDefaultLook(look)}
        onClick={() => onChange(defaultLook(), true)}
      >
        {t("look_reset")}
      </button>
    </div>
  );
}
