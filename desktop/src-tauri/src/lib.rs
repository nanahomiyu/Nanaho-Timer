//! Nanaho Timer's desktop host for Windows and Linux.
//!
//! Each module owns its state: `init` puts it into the app, the functions
//! beside it are the port other modules call, and `shutdown` ends it.

pub mod commands;
pub mod dto;
pub mod events;
pub mod menu;
pub mod migration;
pub mod orders;
pub mod placement;
pub mod platform;
pub mod probe;
pub mod schedule;
pub mod settings;
pub mod sync_driver;
pub mod time_source;
pub mod windows;
pub mod zone;

use std::{
    process::ExitCode,
    sync::atomic::{AtomicBool, Ordering},
};

use tauri::{AppHandle, Manager, RunEvent};

use dto::ErrorCode;
use settings::Settings;

/// What a port returns: a refusal or a host failure, by code.
pub type HostResult<T> = Result<T, ErrorCode>;

/// Set once, by whichever exit path comes first.
static STOPPED: AtomicBool = AtomicBool::new(false);

pub fn run() -> ExitCode {
    if let Err(error) = platform::preflight() {
        platform::report_fatal(&format!("preflight: {error}"));
        return ExitCode::FAILURE;
    }
    let app = tauri::Builder::default()
        // First, so a second launch ends before it touches anything. Its
        // arguments are untrusted and never read.
        .plugin(tauri_plugin_single_instance::init(|app, _args, _cwd| {
            if let Err(error) = windows::show_setup(app) {
                eprintln!("second launch: {error}");
            }
        }))
        .invoke_handler(commands::handler())
        .setup(|app| {
            // An error returned from here panics inside Tauri.
            match start(app.handle()) {
                Ok(()) => {}
                // Another copy runs. It could not be told, but nothing is wrong.
                Err(ErrorCode::Busy) => app.handle().exit(0),
                Err(error) => {
                    platform::report_fatal(&format!("startup: {error}"));
                    app.handle().exit(1);
                }
            }
            Ok(())
        })
        .build(context());
    let app = match app {
        Ok(app) => app,
        Err(error) => {
            platform::report_fatal(&format!("build: {error}"));
            return ExitCode::FAILURE;
        }
    };
    let code = app.run_return(|app, event| {
        windows::on_run_event(app, &event);
        if let RunEvent::Exit = event {
            shutdown(app);
        }
    });
    u8::try_from(code).map_or(ExitCode::FAILURE, ExitCode::from)
}

/// The embedded pages, config and capabilities. The macro may expand only once
/// per binary.
fn context() -> tauri::Context {
    tauri::generate_context!()
}

/// The instance lock comes before anything that reads the settings file or
/// syncs, then the settings (every later module reads them), windows last (a
/// page may call any port as soon as it loads).
fn start(app: &AppHandle) -> HostResult<()> {
    // A second launch normally ends before this; without a session bus on
    // Linux it does not, and two hosts must never write one settings file.
    platform::claim_instance()?;
    settings::init(app)?;
    let stored = settings::stored(app)?.offset_cache;
    let saver = app.clone();
    app.manage(sync_driver::CacheStore {
        stored,
        save: Box::new(move |cache| settings::save_offset_cache(&saver, *cache)),
    });
    zone::init(app)?;
    schedule::init(app)?;
    sync_driver::init(app)?;
    orders::init(app)?;
    menu::init(app)?;
    windows::init(app)?;
    let handle = app.clone();
    settings::on_change(app, move |before, after, snapshot| {
        let affected = Affected::between(before, after);
        if affected.sync {
            if let Err(error) = sync_driver::settings_changed(&handle, snapshot) {
                eprintln!("sync: settings update failed: {error}");
            }
        }
        if affected.schedule {
            if let Err(error) = schedule::changed(&handle) {
                eprintln!("schedule: update failed: {error}");
            }
        }
        if affected.look {
            windows::look_changed(&handle, snapshot);
        }
        if affected.placement {
            windows::placement_changed(&handle);
        }
    })?;
    windows::show_setup(app)
}

/// The modules that a change of the settings concerns.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Affected {
    /// The Sync Region or the calibration.
    pub sync: bool,
    pub schedule: bool,
    pub look: bool,
    /// The overlay's place or lock.
    pub placement: bool,
}

impl Affected {
    pub fn between(before: &Settings, after: &Settings) -> Self {
        Affected {
            sync: before.sync_region != after.sync_region
                || before.calibration_ms != after.calibration_ms,
            schedule: before.battle_time != after.battle_time,
            look: before.theme != after.theme
                || before.locale != after.locale
                || before.overlay_scale != after.overlay_scale
                || before.look.font != after.look.font,
            placement: before.placement != after.placement,
        }
    }
}

/// Whether the app is ending: its pages are not told anything more.
fn stopping() -> bool {
    STOPPED.load(Ordering::Acquire)
}

/// End the surfaces, then the driver, then write what is pending.
fn shutdown(app: &AppHandle) {
    if STOPPED.swap(true, Ordering::AcqRel) {
        return;
    }
    windows::shutdown(app);
    sync_driver::shutdown(app);
    settings::shutdown(app);
}

#[cfg(test)]
mod tests {
    use std::{collections::BTreeSet, fs, path::PathBuf};

    use serde_json::Value;
    use tauri::ipc::Origin;

    use super::{commands, dto::*};

    fn manifest_dir() -> PathBuf {
        PathBuf::from(env!("CARGO_MANIFEST_DIR"))
    }

    fn all_commands() -> BTreeSet<&'static str> {
        Role::ALL
            .into_iter()
            .flat_map(|role| role.commands())
            .chain(COMMON_COMMANDS)
            .copied()
            .collect()
    }

    /// The access Tauri resolves from the capability and permission files.
    #[test]
    fn capabilities_allow_each_window_its_own_commands_only() {
        let mut context = super::context();
        let authority = context.runtime_authority_mut();
        let allowed = |command: &str, label: &str, origin: &Origin| {
            authority
                .resolve_access(command, label, label, origin)
                .is_some()
        };
        let remote = Origin::Remote {
            url: "https://allb.game-db.tw/".parse().expect("url"),
        };
        for command in all_commands() {
            for role in Role::ALL {
                assert_eq!(
                    allowed(command, role.label(), &Origin::Local),
                    role.may_call(command),
                    "{} {command}",
                    role.label()
                );
                assert!(!allowed(command, role.label(), &remote));
            }
            assert!(!allowed(command, "other", &Origin::Local));
        }
        for role in Role::ALL {
            for (command, expected) in [
                ("plugin:event|listen", true),
                ("plugin:event|unlisten", true),
                ("plugin:event|emit", false),
                ("plugin:event|emit_to", false),
                ("plugin:window|start_dragging", false),
                ("plugin:window|close", false),
                ("plugin:webview|create_webview_window", false),
            ] {
                assert_eq!(
                    allowed(command, role.label(), &Origin::Local),
                    expected,
                    "{} {command}",
                    role.label()
                );
            }
        }
    }

    #[test]
    fn every_command_has_a_handler() {
        let handled: BTreeSet<_> = commands::HANDLED.iter().copied().collect();
        assert_eq!(handled.len(), commands::HANDLED.len());
        assert_eq!(handled, all_commands());
    }

    #[test]
    fn config_keeps_the_page_local() {
        let config: Value = serde_json::from_str(include_str!("../tauri.conf.json")).expect("json");
        assert_eq!(config["identifier"], "com.nanahotimer.desktop");
        assert_eq!(config["app"]["windows"], serde_json::json!([]));
        assert_eq!(config["app"]["withGlobalTauri"], false);
        let csp = config["app"]["security"]["csp"].as_object().expect("csp");
        for (directive, sources) in csp {
            for source in sources.as_str().expect("string").split(' ') {
                let known = [
                    "'self'",
                    "'none'",
                    "data:",
                    "blob:",
                    "ipc:",
                    "http://ipc.localhost",
                ]
                .contains(&source)
                    || (directive == "script-src" && source == "'wasm-unsafe-eval'")
                    || (directive == "style-src" && source == "'unsafe-inline'");
                assert!(known, "{directive} {source}");
            }
        }
    }

    #[test]
    fn toolchain_matches_the_core() {
        let channel = |path: &str| {
            let text = fs::read_to_string(manifest_dir().join(path)).expect("toolchain file");
            text.lines()
                .find_map(|line| line.strip_prefix("channel = "))
                .expect("channel")
                .to_owned()
        };
        assert_eq!(
            channel("rust-toolchain.toml"),
            channel("../../core/rust-toolchain.toml")
        );
    }

    #[test]
    fn single_instance_is_the_first_plugin() {
        let source = include_str!("lib.rs");
        let plugin = source.find(".plugin(").expect("a plugin");
        assert!(source[plugin..].starts_with(".plugin(tauri_plugin_single_instance::init("));
    }

    #[test]
    fn the_instance_is_claimed_before_anything_starts() {
        let source = include_str!("lib.rs");
        let (_, body) = source.split_once("\nfn start(").expect("start");
        let (_, body) = body.split_once("{\n").expect("a body");
        let first = body
            .lines()
            .map(str::trim)
            .find(|line| !line.starts_with("//"));
        assert_eq!(first, Some("platform::claim_instance()?;"));
    }
}
