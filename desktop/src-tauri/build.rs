//! Build context: product versions, the command contract, the native menu
//! texts and Tauri's own manifest step.

use std::{env, error::Error, fmt::Write as _, fs, path::Path};

use serde_json::Value;

type Result<T> = std::result::Result<T, Box<dyn Error>>;

/// Commands every window may call.
const COMMON_COMMANDS: &[&str] = &[
    "ping",
    "get_clock_utc_ms",
    "get_clock_sample",
    "get_clock_model",
    "get_bootstrap",
    "get_boundaries",
    "window_ready",
    "set_window_visible",
];
const SETUP_COMMANDS: &[&str] = &[
    "set_battle_time",
    "set_locale",
    "set_theme",
    "set_sync_region",
    "set_advanced_mode",
    "set_offsets",
    "set_overlay_fps",
    "set_show_ms",
    "set_offset_layout",
    "set_offset_tags",
    "set_mascot",
    "mascot_seen",
    "set_wizard_seen",
    "set_overlay_scale",
    "set_calibration",
    "set_appearance",
    "set_rhythm",
    "preview_settings",
    "clear_preview",
    "resync",
    "get_sync_status",
    "open_practice",
    "start_overlay",
    "stop_overlay",
    "open_order_tracker",
    "overlay_set_pinned",
    "overlay_set_locked",
    "overlay_reset_position",
    "exit_app",
];
const OVERLAY_COMMANDS: &[&str] = &[
    "fit_overlay",
    "set_overlay_region",
    "open_overlay_menu",
    "begin_overlay_drag",
    "overlay_released",
];
const ORDERS_COMMANDS: &[&str] = &[
    "orders_context",
    "order_stamp",
    "save_order_prefs",
    "keep_order_match",
    "open_external",
];
const PRACTICE_COMMANDS: &[&str] = &[
    "get_practice_records",
    "patch_practice_records",
    "set_rhythm",
    "set_calibration",
    "set_practice_round",
    "close_practice",
];

/// Native menu entry, its catalogue key, and the English used while the
/// catalogue has no such key.
const MENU_TEXTS: &[(&str, &str, &str)] = &[
    ("ShowSetup", "show_setup", "Show setup"),
    ("Pinned", "menu_pinned", "Pinned on top"),
    ("LockPosition", "position_lock_label", "Lock position"),
    ("Size", "timer_size", "Timer size"),
    ("CustomSize", "color_custom", "Custom"),
    ("OrderTracker", "menu_order_tracker", "Order Tracker"),
    ("ResetPosition", "position_reset", "Reset position"),
    ("StopOverlay", "stop_floating_timer", "Stop Floating Timer"),
    ("Quit", "menu_quit", "Quit"),
    ("SetupTitle", "window_title", "Nanaho Timer"),
    ("OrdersTitle", "order_tracker_title", "Order Tracker"),
    ("PracticeTitle", "practice_title", "Battle Practice"),
    ("CloseTitle", "close_prompt_title", "Keep Nanaho Timer running?"),
    (
        "CloseDetail",
        "close_prompt_body",
        "Keep running minimizes this window. Quit closes the floating timer, practice, and the Order Tracker.",
    ),
    (
        "CloseYesNo",
        "close_prompt_yes_no",
        "Yes minimizes this window. No closes the floating timer, practice, and the Order Tracker.",
    ),
    (
        "CloseUnsaved",
        "close_prompt_unsaved",
        "Your latest settings could not be saved and are lost if you quit.",
    ),
    ("CloseKeep", "close_prompt_keep", "Keep running"),
    ("CloseCancel", "close_prompt_cancel", "Cancel"),
];

const REPO: &str = "../..";
const PAGES: &[&str] = &["setup.html", "overlay.html", "orders.html", "practice.html"];

/// Answered in front of cairo, for WebKit (`platform/linux_paint.rs`): the
/// loader only finds them in the program if it says it has them.
const LINUX_EXPORTS: &[&str] = &[
    "cairo_image_surface_get_data",
    "cairo_surface_mark_dirty_rectangle",
];

fn main() -> Result<()> {
    if env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("linux") {
        for name in LINUX_EXPORTS {
            println!("cargo:rustc-link-arg-bins=-Wl,--export-dynamic-symbol={name}");
        }
    }
    let out = env::var("OUT_DIR")?;
    let out = Path::new(&out);
    check_versions()?;
    check_frontend()?;
    fs::write(out.join("command_contract.rs"), command_contract()?)?;
    fs::write(out.join("menu_texts.rs"), menu_texts()?)?;

    let mut commands: Vec<&'static str> = Vec::new();
    for group in [
        COMMON_COMMANDS,
        SETUP_COMMANDS,
        OVERLAY_COMMANDS,
        ORDERS_COMMANDS,
        PRACTICE_COMMANDS,
    ] {
        for &cmd in group {
            if !commands.contains(&cmd) {
                commands.push(cmd);
            }
        }
    }
    tauri_build::try_build(
        tauri_build::Attributes::new()
            // tauri-build keeps the slice for the length of the build script.
            .app_manifest(tauri_build::AppManifest::new().commands(commands.leak())),
    )?;
    Ok(())
}

fn read_json(path: &str) -> Result<Value> {
    println!("cargo:rerun-if-changed={path}");
    let text = fs::read_to_string(path).map_err(|e| format!("{path}: {e}"))?;
    Ok(serde_json::from_str(&text).map_err(|e| format!("{path}: {e}"))?)
}

/// One product version: this crate, the Tauri config and the root package.
fn check_versions() -> Result<()> {
    let crate_version = env::var("CARGO_PKG_VERSION")?;
    for path in ["tauri.conf.json".to_owned(), format!("{REPO}/package.json")] {
        let json = read_json(&path)?;
        let version = json.get("version").and_then(Value::as_str);
        if version != Some(crate_version.as_str()) {
            return Err(
                format!("{path} has version {version:?}, Cargo.toml {crate_version}").into(),
            );
        }
    }
    Ok(())
}

/// A packaged build embeds all four pages, so they must exist by then. A
/// development or lint build only needs the directory to be there.
fn check_frontend() -> Result<()> {
    let dist = format!("{REPO}/ui/dist/desktop");
    if tauri_build::is_dev() {
        fs::create_dir_all(&dist)?;
        return Ok(());
    }
    for page in PAGES {
        let path = format!("{dist}/{page}");
        println!("cargo:rerun-if-changed={path}");
        if !Path::new(&path).is_file() {
            return Err(format!("{path} is missing: build the desktop frontend first").into());
        }
    }
    Ok(())
}

fn command_contract() -> Result<String> {
    let mut code = String::new();
    for (name, doc, commands) in [
        ("COMMON_COMMANDS", "Every window.", COMMON_COMMANDS),
        ("SETUP_COMMANDS", "The setup window only.", SETUP_COMMANDS),
        ("OVERLAY_COMMANDS", "The overlay only.", OVERLAY_COMMANDS),
        (
            "ORDERS_COMMANDS",
            "The order tracker only.",
            ORDERS_COMMANDS,
        ),
        (
            "PRACTICE_COMMANDS",
            "Battle Practice only.",
            PRACTICE_COMMANDS,
        ),
    ] {
        writeln!(
            code,
            "/// {doc}\npub const {name}: &[&str] = &{commands:?};"
        )?;
    }
    Ok(code)
}

/// The native menus' texts, from the shared catalogues.
fn menu_texts() -> Result<String> {
    let locales = format!("{REPO}/packages/shared/locales");
    let meta = read_json(&format!("{locales}/meta.json"))?;
    let tags: Vec<&str> = meta
        .get("supportedLocales")
        .and_then(Value::as_array)
        .ok_or("meta.json has no supportedLocales")?
        .iter()
        .filter_map(Value::as_str)
        .collect();
    let english = read_json(&format!("{locales}/en.json"))?;
    let text = |catalogue: &Value, key: &str| -> Option<String> {
        catalogue
            .get(key)
            .and_then(Value::as_str)
            .map(str::to_owned)
    };

    let mut code = String::from(
        "/// A text the native menus, tray and title bars draw.\n\
         #[derive(Clone, Copy, Debug, PartialEq, Eq)]\npub enum MenuText {\n",
    );
    for (variant, key, _) in MENU_TEXTS {
        writeln!(code, "    /// `{key}`\n    {variant},")?;
    }
    code.push_str("}\n\nimpl MenuText {\n    pub const ALL: &'static [MenuText] = &[");
    for (variant, ..) in MENU_TEXTS {
        write!(code, "MenuText::{variant}, ")?;
    }
    code.push_str("];\n}\n\n/// The text in `locale`; an unknown locale reads English.\n");
    code.push_str("pub fn menu_text(locale: &str, text: MenuText) -> &'static str {\n    match (locale, text) {\n");
    for tag in tags.iter().filter(|tag| **tag != "en") {
        let catalogue = read_json(&format!("{locales}/{tag}.json"))?;
        for (variant, key, _) in MENU_TEXTS {
            if let Some(value) = text(&catalogue, key) {
                writeln!(code, "        ({tag:?}, MenuText::{variant}) => {value:?},")?;
            }
        }
    }
    let mut missing = Vec::new();
    for (variant, key, fallback) in MENU_TEXTS {
        let value = text(&english, key).unwrap_or_else(|| {
            missing.push(*key);
            (*fallback).to_owned()
        });
        writeln!(code, "        (_, MenuText::{variant}) => {value:?},")?;
    }
    code.push_str("    }\n}\n\n");
    writeln!(
        code,
        "/// Keys the catalogue does not have yet (drawn in English).\n\
         pub const MENU_TEXTS_MISSING: &[&str] = &{missing:?};"
    )?;
    Ok(code)
}
