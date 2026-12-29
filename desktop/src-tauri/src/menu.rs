//! The overlay's native menu and the tray, from one localized action list.

use std::sync::Mutex;

use tauri::{
    image::Image,
    menu::{CheckMenuItem, IsMenuItem, Menu, MenuItem, PredefinedMenuItem, Submenu},
    tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent},
    AppHandle, Manager, WebviewWindow, Wry,
};

use crate::{dto::ErrorCode, platform, windows, HostResult};

include!(concat!(env!("OUT_DIR"), "/menu_texts.rs"));

/// The size slider's own stops (`ui/src/components/ScaleSlider.tsx`).
pub const SCALE_PRESETS: [u32; 8] = [50, 75, 100, 125, 150, 200, 250, 300];

const TRAY: &str = "main";

/// What a menu row does. The id is the whole message back from the toolkit.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Action {
    ShowSetup,
    TogglePin,
    ToggleLock,
    Size(u32),
    /// Any other size: Setup has the slider and the number field.
    CustomSize,
    OrderTracker,
    ResetPosition,
    StopOverlay,
    Quit,
}

impl Action {
    pub fn id(self) -> String {
        match self {
            Action::ShowSetup => "show-setup".into(),
            Action::TogglePin => "pin".into(),
            Action::ToggleLock => "lock".into(),
            Action::Size(percent) => format!("size-{percent}"),
            Action::CustomSize => "size-custom".into(),
            Action::OrderTracker => "order-tracker".into(),
            Action::ResetPosition => "reset-position".into(),
            Action::StopOverlay => "stop".into(),
            Action::Quit => "quit".into(),
        }
    }

    pub fn from_id(id: &str) -> Option<Action> {
        use Action::*;
        [
            ShowSetup,
            TogglePin,
            ToggleLock,
            CustomSize,
            OrderTracker,
            ResetPosition,
            StopOverlay,
            Quit,
        ]
        .into_iter()
        .chain(SCALE_PRESETS.map(Size))
        .find(|action| action.id() == id)
    }
}

/// Everything the rows show.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct MenuState {
    pub locale: String,
    pub overlay: bool,
    pub pinned: bool,
    pub locked: bool,
    pub lock_available: bool,
    pub place_available: bool,
    pub scale: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Row {
    Item {
        action: Action,
        text: String,
        enabled: bool,
    },
    Check {
        action: Action,
        text: String,
        enabled: bool,
        checked: bool,
    },
    Submenu {
        text: String,
        enabled: bool,
        rows: Vec<Row>,
    },
    Separator,
}

/// The rows of the overlay's right-click menu. The tray adds Quit, and keeps
/// the overlay's rows visible but disabled while there is no overlay.
pub fn rows(state: &MenuState, tray: bool) -> Vec<Row> {
    let text = |text: MenuText| menu_text(&state.locale, text).to_owned();
    let item = |action, label, enabled| Row::Item {
        action,
        text: text(label),
        enabled,
    };
    let check = |action, label, enabled, checked| Row::Check {
        action,
        text: text(label),
        enabled,
        checked,
    };
    let mut sizes: Vec<Row> = SCALE_PRESETS
        .iter()
        .map(|&percent| Row::Check {
            action: Action::Size(percent),
            text: format!("{percent} %"),
            enabled: true,
            checked: percent == state.scale,
        })
        .collect();
    let custom = !SCALE_PRESETS.contains(&state.scale);
    let label = text(MenuText::CustomSize);
    sizes.push(Row::Check {
        action: Action::CustomSize,
        text: match custom {
            true => format!("{label} ({} %)", state.scale),
            false => label,
        },
        enabled: true,
        checked: custom,
    });
    let on = state.overlay;
    let mut rows = vec![
        item(Action::ShowSetup, MenuText::ShowSetup, true),
        Row::Separator,
        check(
            Action::TogglePin,
            MenuText::Pinned,
            on && state.place_available,
            state.pinned && state.place_available,
        ),
        check(
            Action::ToggleLock,
            MenuText::LockPosition,
            on && state.lock_available,
            state.locked,
        ),
        Row::Submenu {
            text: text(MenuText::Size),
            enabled: true,
            rows: sizes,
        },
        item(
            Action::ResetPosition,
            MenuText::ResetPosition,
            on && state.place_available,
        ),
        Row::Separator,
        item(Action::OrderTracker, MenuText::OrderTracker, true),
        item(Action::StopOverlay, MenuText::StopOverlay, on),
    ];
    if tray {
        rows.push(Row::Separator);
        rows.push(item(Action::Quit, MenuText::Quit, true));
    }
    rows
}

/// What the tray shows for `state`: in English when the desktop, which draws
/// it, cannot draw every text of it in the chosen language.
pub fn tray_state(state: &MenuState, draws: impl FnOnce(&str) -> bool) -> MenuState {
    fn read(rows: &[Row], all: &mut String) {
        for row in rows {
            match row {
                Row::Item { text, .. } | Row::Check { text, .. } => all.push_str(text),
                Row::Submenu { text, rows, .. } => {
                    all.push_str(text);
                    read(rows, all);
                }
                Row::Separator => {}
            }
        }
    }
    // One fixed state: the same question for a language every time.
    let sample = MenuState {
        locale: state.locale.clone(),
        ..MenuState::default()
    };
    let mut all = menu_text(&state.locale, MenuText::SetupTitle).to_owned();
    read(&rows(&sample, true), &mut all);
    let mut shown = state.clone();
    if !draws(&all) {
        shown.locale = "en".into();
    }
    shown
}

/// The question on closing Setup while something still runs.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct CloseTexts {
    pub question: &'static str,
    /// What each answer does, by the names of the buttons.
    pub detail: &'static str,
    /// The same for a system dialog that only offers Yes / No / Cancel.
    pub yes_no: &'static str,
    pub unsaved: &'static str,
    pub cancel: &'static str,
    pub keep: &'static str,
    pub quit: &'static str,
}

/// Localized copy for the close-with-live-surface prompt, generated from the
/// shared catalogues in `packages/shared/locales/*.json`.
pub fn close_texts(locale: &str) -> CloseTexts {
    CloseTexts {
        question: menu_text(locale, MenuText::CloseTitle),
        detail: menu_text(locale, MenuText::CloseDetail),
        yes_no: menu_text(locale, MenuText::CloseYesNo),
        unsaved: menu_text(locale, MenuText::CloseUnsaved),
        cancel: menu_text(locale, MenuText::CloseCancel),
        keep: menu_text(locale, MenuText::CloseKeep),
        quit: menu_text(locale, MenuText::Quit),
    }
}

/// The tray's last drawn state; `None` while there is no tray.
#[derive(Default)]
struct Tray(Mutex<Option<MenuState>>);

/// The tray is a convenience: without one the app runs the same, and Setup
/// keeps every control.
pub fn init(app: &AppHandle) -> HostResult<()> {
    app.manage(Tray::default());
    app.on_menu_event(|app, event| {
        if let Some(action) = Action::from_id(event.id().as_ref()) {
            windows::menu_action(app, action);
        }
    });
    if platform::tray_supported() {
        if let Err(error) = build_tray(app) {
            eprintln!("tray: {error}");
        }
    }
    Ok(())
}

fn build_tray(app: &AppHandle) -> tauri::Result<()> {
    let state = MenuState {
        locale: "en".into(),
        scale: 100,
        ..MenuState::default()
    };
    let icon: Image<'_> = match app.default_window_icon() {
        Some(icon) => icon.clone(),
        None => return Ok(()),
    };
    TrayIconBuilder::with_id(TRAY)
        .icon(icon)
        .tooltip(menu_text(&state.locale, MenuText::SetupTitle))
        .menu(&build(app, &rows(&state, true))?)
        .show_menu_on_left_click(false)
        .on_tray_icon_event(|tray, event| {
            // Linux trays send no clicks: the menu has Show Setup.
            if let TrayIconEvent::Click {
                button: MouseButton::Left,
                button_state: MouseButtonState::Up,
                ..
            } = event
            {
                windows::menu_action(tray.app_handle(), Action::ShowSetup);
            }
        })
        .build(app)?;
    if let Ok(mut drawn) = app.state::<Tray>().0.lock() {
        *drawn = Some(state);
    }
    Ok(())
}

/// Redraw the tray's menu if `state` differs from what it shows. `force`
/// after a click: the toolkit already flipped the check mark by itself.
pub fn refresh(app: &AppHandle, state: &MenuState, force: bool) {
    let Some(tray) = app.tray_by_id(TRAY) else {
        return;
    };
    let state = &tray_state(state, platform::system_draws);
    let shown = app.state::<Tray>();
    let current = shown.0.lock().is_ok_and(|s| s.as_ref() == Some(state));
    if current && !force {
        return;
    }
    let drawn = build(app, &rows(state, true)).and_then(|menu| {
        tray.set_menu(Some(menu))?;
        tray.set_tooltip(Some(menu_text(&state.locale, MenuText::SetupTitle)))
    });
    match drawn {
        Ok(()) => {
            if let Ok(mut shown) = shown.0.lock() {
                *shown = Some(state.clone());
            }
        }
        Err(error) => eprintln!("tray menu: {error}"),
    }
}

/// Open the overlay's menu at the pointer, where the platform does not.
pub fn popup(app: &AppHandle, window: &WebviewWindow, rows: &[Row]) -> HostResult<()> {
    build(app, rows)
        .and_then(|menu| window.popup_menu(&menu))
        .map_err(|error| {
            eprintln!("overlay menu: {error}");
            ErrorCode::WindowFailed
        })
}

fn build(app: &AppHandle, rows: &[Row]) -> tauri::Result<Menu<Wry>> {
    let items = items(app, rows)?;
    let items: Vec<&dyn IsMenuItem<Wry>> = items.iter().map(AsRef::as_ref).collect();
    Menu::with_items(app, &items)
}

fn items(app: &AppHandle, rows: &[Row]) -> tauri::Result<Vec<Box<dyn IsMenuItem<Wry>>>> {
    const NO_KEY: Option<&str> = None;
    rows.iter()
        .map(|row| -> tauri::Result<Box<dyn IsMenuItem<Wry>>> {
            Ok(match row {
                Row::Item {
                    action,
                    text,
                    enabled,
                } => Box::new(MenuItem::with_id(app, action.id(), text, *enabled, NO_KEY)?),
                Row::Check {
                    action,
                    text,
                    enabled,
                    checked,
                } => Box::new(CheckMenuItem::with_id(
                    app,
                    action.id(),
                    text,
                    *enabled,
                    *checked,
                    NO_KEY,
                )?),
                Row::Submenu {
                    text,
                    enabled,
                    rows,
                } => {
                    let inner = items(app, rows)?;
                    let inner: Vec<&dyn IsMenuItem<Wry>> =
                        inner.iter().map(AsRef::as_ref).collect();
                    Box::new(Submenu::with_items(app, text, *enabled, &inner)?)
                }
                Row::Separator => Box::new(PredefinedMenuItem::separator(app)?),
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn texts_come_from_the_catalogues() {
        assert!(
            MENU_TEXTS_MISSING.is_empty(),
            "missing menu catalogue keys: {MENU_TEXTS_MISSING:?}"
        );
        assert_eq!(menu_text("en", MenuText::OrderTracker), "Order Tracker");
        assert_eq!(menu_text("en", MenuText::ShowSetup), "Show setup");
        assert_eq!(menu_text("zh-Hant", MenuText::ShowSetup), "顯示設定視窗");
        assert_eq!(menu_text("zh-Hans", MenuText::ShowSetup), "显示设置窗口");
        assert_eq!(menu_text("ja", MenuText::ShowSetup), "設定画面を表示");
        assert_eq!(menu_text("en", MenuText::Quit), "Quit");
        assert_eq!(menu_text("zh-Hant", MenuText::Quit), "結束");
        assert_eq!(menu_text("zh-Hans", MenuText::Quit), "退出");
        assert_eq!(menu_text("ja", MenuText::Quit), "終了");
        assert_eq!(menu_text("zh-Hant", MenuText::SetupTitle), "七保計時器");
        assert_eq!(menu_text("zh-Hans", MenuText::SetupTitle), "七保计时器");
        assert_eq!(menu_text("ja", MenuText::SetupTitle), "七保タイマー");
        for locale in ["en", "zh-Hant", "zh-Hans", "ja", "xx"] {
            for text in MenuText::ALL {
                assert!(!menu_text(locale, *text).is_empty());
            }
        }
        assert_eq!(
            menu_text("xx", MenuText::Pinned),
            menu_text("en", MenuText::Pinned)
        );
    }

    #[test]
    fn a_tray_the_desktop_cannot_draw_is_english() {
        for locale in ["zh-Hant", "zh-Hans", "ja"] {
            let state = MenuState {
                locale: locale.into(),
                overlay: true,
                locked: true,
                scale: 137,
                ..MenuState::default()
            };
            assert_eq!(tray_state(&state, |_| true), state);
            let english = MenuState {
                locale: "en".into(),
                ..state.clone()
            };
            assert_eq!(tray_state(&state, |_| false), english);
            // Every word counts: the tooltip, a row, one in the submenu, Quit.
            for text in [
                MenuText::SetupTitle,
                MenuText::LockPosition,
                MenuText::CustomSize,
                MenuText::Quit,
            ] {
                let word = menu_text(locale, text);
                assert_eq!(tray_state(&state, |all| !all.contains(word)), english);
            }
        }
    }

    #[test]
    fn an_id_names_one_action() {
        for action in [Action::ShowSetup, Action::Size(300), Action::CustomSize] {
            assert_eq!(Action::from_id(&action.id()), Some(action));
        }
        assert_eq!(Action::from_id("size-137"), None);
        assert_eq!(Action::from_id(""), None);
    }
}
