/**
 * Top-right header chrome: Nanaho's show / hide button (builds with her
 * assets only), the three-way theme switch (the page crossfades through a
 * View Transition) and the language picker (a menu under its button on a
 * window, a bottom sheet on a phone-width viewport; every language is shown
 * in its own name and its own face).
 */
import { useContext, useRef, useState, type CSSProperties } from "react";
import { flushSync } from "react-dom";
import * as Menu from "@radix-ui/react-dropdown-menu";
import { CheckMark } from "../../components/CheckMark";
import { Radio, Radios } from "../../components/controls";
import {
  PortalHost,
  escapeCloses,
  moveFocusFrom,
  returnFocus,
  usePhone,
  useSurface,
} from "../../components/layers";
import { Scrim } from "../../components/Scrim";
import { api, type ThemeKey } from "../../lib/bridge";
import {
  LOCALE_DISPLAY_NAMES,
  SUPPORTED_LOCALES,
  retryLocale,
  type Locale,
  type Translate,
} from "../../lib/i18n";
import { transitionTheme } from "../../lib/theme";
import appIcon from "../../assets/app-icon.webp";
import {
  IconChevron,
  IconGlobe,
  IconMonitor,
  IconMoon,
  IconSun,
} from "./icons";

const THEME_ORDER: readonly ThemeKey[] = ["system", "light", "dark"];
const THEME_ICON = { light: IconSun, system: IconMonitor, dark: IconMoon };

/**
 * System / Light / Dark as one three-way segmented switch (a cycling button
 * or a dropdown hides the options). Every option is in
 * view with its icon, its name as tooltip and accessible label, and the
 * slider under the choice. A radio group: one tab stop, arrow keys move and
 * pick. `labelled` adds the names beside the icons (the wizard's first page).
 */
export function ThemeSwitch(props: {
  theme: ThemeKey;
  t: Translate;
  labelled?: boolean;
}) {
  const { theme, t } = props;
  const index = Math.max(0, THEME_ORDER.indexOf(theme));
  return (
    <Radios
      className="seg theme-seg"
      style={{ "--n": THEME_ORDER.length } as CSSProperties}
      data-labelled={props.labelled || undefined}
      label={t("theme_tooltip")}
      value={theme}
      values={THEME_ORDER}
      onChange={(next) => {
        transitionTheme(next, () => api().then((b) => b.set_theme(next)));
      }}
    >
      <span
        className="seg-ind"
        aria-hidden="true"
        style={{ transform: `translateX(${index * 100}%)` }}
      />
      {THEME_ORDER.map((k) => {
        const Icon = THEME_ICON[k];
        return (
          <Radio
            key={k}
            value={k}
            aria-label={props.labelled ? undefined : t(`theme_${k}`)}
            title={t(`theme_${k}`)}
            data-k={k}
          >
            <Icon />
            {props.labelled && <span>{t(`theme_${k}`)}</span>}
          </Radio>
        );
      })}
    </Radios>
  );
}

/**
 * The header button reflects `mascot.shown` (on by default). When the
 * user hides her, MascotHost waits for the exit animation to finish
 * before releasing the stage.
 */
export function MascotButton(props: { shown: boolean; t: Translate }) {
  const { shown, t } = props;
  return (
    <button
      type="button"
      className="btn btn-icon mascot-btn"
      data-pointer-toggle=""
      aria-pressed={shown}
      aria-label={t("mascot_show_label")}
      title={t("mascot_show_label")}
      onClick={() => void api().then((b) => b.set_mascot({ shown: !shown }))}
    >
      <img src={appIcon} alt="" width={40} height={40} draggable={false} />
    </button>
  );
}

export function LanguageMenu(props: { locale: Locale; t: Translate }) {
  const { locale, t } = props;
  const [open, setOpen] = useState(false);
  const trigger = useRef<HTMLButtonElement>(null);
  /** A finger opens on the tap, not on the touch that may begin a scroll. */
  const mouse = useRef(false);
  const entered = useRef<EventTarget | null>(null);
  const phone = usePhone();
  const host = useContext(PortalHost);
  useSurface(open, phone);
  return (
    <div className="lang">
      <Menu.Root open={open} onOpenChange={setOpen}>
        <Menu.Trigger
          ref={trigger}
          className="btn lang-btn"
          aria-label={t("language_tooltip")}
          title={t("language_tooltip")}
          onPointerDown={(e) => {
            mouse.current = e.pointerType === "mouse";
            if (!mouse.current) e.preventDefault();
          }}
          onClick={() => {
            if (!mouse.current) setOpen(true);
            mouse.current = false;
          }}
        >
          <IconGlobe />
          <span className="lang-label" lang={locale}>
            {LOCALE_DISPLAY_NAMES[locale]}
          </span>
          <IconChevron className="chev-s" />
        </Menu.Trigger>
        {open && <Scrim phone={phone} onPress={() => setOpen(false)} />}
        <Menu.Portal container={host}>
          <Menu.Content
            className="pop pop-lang"
            data-mode={phone ? "sheet" : "anchored"}
            data-on={open || undefined}
            align="end"
            sideOffset={6}
            collisionPadding={8}
            loop
            // the scrim closes on the whole press
            onPointerDownOutside={(e) => e.preventDefault()}
            onEscapeKeyDown={(e) => {
              if (!escapeCloses(e)) e.preventDefault();
            }}
            onFocus={(e) => {
              // Opens on the current language, however it was opened.
              const menu = e.currentTarget;
              if (e.target !== menu || entered.current === menu) return;
              entered.current = menu;
              e.preventDefault(); // Radix would go on to the first item
              menu
                .querySelector<HTMLElement>('[aria-checked="true"]')
                ?.focus({ preventScroll: true });
            }}
            onKeyDown={(e) => {
              // A menu holds Tab by default: here it closes and moves on.
              if (e.key !== "Tab" || !trigger.current) return;
              e.preventDefault();
              flushSync(() => setOpen(false));
              moveFocusFrom(trigger.current, e.shiftKey);
            }}
            onCloseAutoFocus={(e) => {
              e.preventDefault();
              returnFocus(trigger.current, e.currentTarget);
            }}
          >
            {phone && (
              <div className="pop-title" aria-hidden="true">
                {t("language_menu_title")}
              </div>
            )}
            <Menu.RadioGroup
              className="lb"
              aria-label={t("language_menu_title")}
              value={locale}
              onValueChange={(next) => {
                const picked = SUPPORTED_LOCALES.find((loc) => loc === next);
                if (!picked) return;
                if (picked === locale) return retryLocale(picked);
                void api().then((b) => b.set_locale(picked));
              }}
            >
              {SUPPORTED_LOCALES.map((loc) => (
                <Menu.RadioItem
                  key={loc}
                  value={loc}
                  lang={loc}
                  className="opt"
                >
                  <span>{LOCALE_DISPLAY_NAMES[loc]}</span>
                  <Menu.ItemIndicator asChild>
                    <CheckMark />
                  </Menu.ItemIndicator>
                </Menu.RadioItem>
              ))}
            </Menu.RadioGroup>
          </Menu.Content>
        </Menu.Portal>
      </Menu.Root>
    </div>
  );
}
