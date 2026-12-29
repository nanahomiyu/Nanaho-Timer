//! The commands the windows call: who may call each, and which port answers.
//! Tauri checks the capability files first; `caller` checks the label again,
//! and that the calling page is the window's current life.
//!
//! Every command runs off the main thread, where creating a WebView would
//! deadlock on Windows.

use std::{
    borrow::Cow,
    sync::{
        atomic::{AtomicU64, Ordering},
        Mutex, PoisonError,
    },
};

use serde_json::{Map, Value};
use tauri::{ipc::Invoke, AppHandle, Manager, Resource, Url, WebviewWindow};

use crate::{
    dto::*,
    migration::usable_order_ids,
    orders, schedule,
    settings::{self, Commit, Patch},
    sync_driver, windows, HostResult,
};

type Answer<T> = Result<T, CommandError>;
type Outcome<T> = Result<DomainResult<T>, CommandError>;

// ------------------------------------------------------------- the caller

/// The newest incarnation of each window.
struct Lives {
    newest: [AtomicU64; Role::ALL.len()],
    /// A life whose window is being built and does not carry it yet.
    unstamped: Mutex<[Option<u64>; Role::ALL.len()]>,
}

static LIVES: Lives = Lives::new();

impl Lives {
    const fn new() -> Self {
        Lives {
            newest: [const { AtomicU64::new(0) }; Role::ALL.len()],
            unstamped: Mutex::new([None; Role::ALL.len()]),
        }
    }

    fn newest(&self, role: Role) -> &AtomicU64 {
        &self.newest[role as usize]
    }

    /// Record a window's incarnation before it is built: from here on the
    /// window before it is stale.
    fn register(&self, role: Role, life: u64) {
        let mut unstamped = self
            .unstamped
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        self.newest(role).fetch_max(life, Ordering::AcqRel);
        unstamped[role as usize] = Some(life);
    }

    /// The incarnation a window carries. Its page can call before the builder
    /// has returned: that first call stamps it, or [`stamp_incarnation`]
    /// does, whichever comes first. Every older window has its own by then.
    fn held(
        &self,
        role: Role,
        read: impl Fn() -> Option<u64>,
        stamp: impl FnOnce(u64),
    ) -> Option<u64> {
        if let held @ Some(_) = read() {
            return held;
        }
        let mut unstamped = self
            .unstamped
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        // The other one may have been first.
        read().or_else(|| unstamped[role as usize].take().inspect(|life| stamp(*life)))
    }

    /// Admit only the current life once any life of `role` has been stamped.
    fn admit(&self, role: Role, held: Option<u64>) -> HostResult<()> {
        let current = self.newest(role).load(Ordering::Acquire);
        match held {
            Some(life) if life >= current => Ok(()),
            None if current == 0 => Ok(()),
            _ => Err(ErrorCode::StaleWindow),
        }
    }

    /// Before mutating window state on `window_ready`, the caller must hold
    /// the current creation-stamped incarnation.
    fn check_ready(&self, role: Role, held: Option<u64>) -> HostResult<()> {
        let current = self.newest(role).load(Ordering::Acquire);
        match held {
            Some(life) if current > 0 && life == current => Ok(()),
            _ => Err(ErrorCode::StaleWindow),
        }
    }

    /// Confirm `window_ready`'s incarnation matches the window's stamped life.
    fn enter(&self, role: Role, held: Option<u64>, life: u64) -> HostResult<()> {
        if held.is_some_and(|held| held != life) {
            return Err(ErrorCode::StaleWindow);
        }
        let before = self.newest(role).fetch_max(life, Ordering::AcqRel);
        if life < before {
            return Err(ErrorCode::StaleWindow);
        }
        Ok(())
    }
}

/// Make `life` the active incarnation of `role`, just before its window is
/// built.
pub fn expect_incarnation(role: Role, life: u64) {
    LIVES.register(role, life);
}

/// Stamp the expected life onto the newly built window, unless its page's
/// first call already did.
pub fn stamp_incarnation(window: &WebviewWindow, role: Role) {
    held_by(window, role);
}

fn held_by(window: &WebviewWindow, role: Role) -> Option<u64> {
    LIVES.held(
        role,
        || incarnation(window),
        |life| {
            window.resources_table().add(Incarnation(life));
        },
    )
}

/// A page's incarnation, kept with its own webview: a replaced window's late
/// call still carries the old one, whatever its label or payload says.
struct Incarnation(u64);

impl Resource for Incarnation {
    fn name(&self) -> Cow<'_, str> {
        "incarnation".into()
    }
}

fn incarnation(window: &WebviewWindow) -> Option<u64> {
    let table = window.resources_table();
    let held = table
        .names()
        .filter_map(|(id, _)| table.get::<Incarnation>(id).ok())
        .map(|held| held.0)
        .max();
    held
}

fn authorize(label: &str, command: &str, held: Option<u64>, lives: &Lives) -> HostResult<Role> {
    let role = Role::from_label(label)
        .filter(|role| role.may_call(command))
        .ok_or(ErrorCode::Forbidden)?;
    lives.admit(role, held)?;
    Ok(role)
}

fn caller(window: &WebviewWindow, command: &str) -> HostResult<Role> {
    let held = Role::from_label(window.label()).and_then(|role| held_by(window, role));
    let role = authorize(window.label(), command, held, &LIVES)?;
    // Closed since it sent this.
    if window.get_webview_window(window.label()).is_none() {
        return Err(ErrorCode::StaleWindow);
    }
    Ok(role)
}

/// The life of a caller that was admitted.
fn life(window: &WebviewWindow, role: Role) -> HostResult<u64> {
    held_by(window, role).ok_or(ErrorCode::StaleWindow)
}

fn enter(window: &WebviewWindow, role: Role, ready: WindowReady) -> HostResult<WindowReady> {
    let held = incarnation(window);
    LIVES.enter(role, held, ready.incarnation)?;
    if held.is_none() {
        window.resources_table().add(Incarnation(ready.incarnation));
    }
    Ok(ready)
}

// -------------------------------------------------------------- the inputs

/// Text a page may send in one field; the store checks what it means.
const TEXT_MAX: usize = 64;
/// Six are kept; a longer list is no edit this page makes.
const OFFSETS_MAX: usize = 64;
const FIELDS_MAX: usize = 128;

fn require(valid: bool, code: ErrorCode) -> HostResult<()> {
    valid.then_some(()).ok_or(code)
}

fn check_gesture(gesture: Option<&str>) -> HostResult<()> {
    require(
        gesture.is_none_or(|id| !id.is_empty() && id.len() <= TEXT_MAX),
        ErrorCode::InvalidValue,
    )
}

fn check_patch(patch: &Patch) -> HostResult<()> {
    use ErrorCode::{InvalidBattleTime, InvalidValue, OffsetInvalid};
    match patch {
        Patch::BattleTime(text) => require(text.len() <= TEXT_MAX, InvalidBattleTime),
        Patch::WizardSeen(text) => require(text.len() <= TEXT_MAX, InvalidValue),
        Patch::Offsets(list) => require(
            list.len() <= OFFSETS_MAX && list.iter().all(|ms| ms.is_finite()),
            OffsetInvalid,
        ),
        Patch::OverlayFps(v)
        | Patch::OffsetLayout(v)
        | Patch::OffsetTags(v)
        | Patch::OverlayScale(v)
        | Patch::Calibration(v) => require(v.is_finite(), InvalidValue),
        Patch::Appearance(look) => require(look.font.len() <= TEXT_MAX, InvalidValue),
        Patch::Rhythm(fields) => require(fields.len() <= FIELDS_MAX, InvalidValue),
        Patch::OrderPrefs(prefs) => check_prefs(prefs),
        Patch::Locale(_)
        | Patch::Theme(_)
        | Patch::SyncRegion(_)
        | Patch::AdvancedMode(_)
        | Patch::ShowMs(_)
        | Patch::Mascot(_)
        | Patch::MascotSeen(_) => Ok(()),
    }
}

fn check_prefs(prefs: &OrderPrefs) -> HostResult<()> {
    let sane = |ids: &[i64]| usable_order_ids(ids.iter().copied()) == ids;
    require(
        [&prefs.us, &prefs.enemy]
            .into_iter()
            .all(|side| sane(&side.deck) && sane(&side.recent)),
        ErrorCode::InvalidValue,
    )
}

/// The one address the tracker opens: an order's wiki page,
/// `https://allbdb.com/order_<decimal id>/` (`id > 0`). Returned as parsed, so
/// what was checked is what the browser gets.
fn order_page(text: &str) -> HostResult<Url> {
    let refused = ErrorCode::InvalidUrl;
    // The parser drops tabs, newlines and outer spaces and reads `\` as `/`.
    if text.len() > 128 || !text.bytes().all(|b| b.is_ascii_graphic() && b != b'\\') {
        return Err(refused);
    }
    let url = Url::parse(text).map_err(|_| refused)?;
    let plain = url.scheme() == "https"
        && url.host_str() == Some("allbdb.com")
        && url.port().is_none()
        && url.username().is_empty()
        && url.password().is_none()
        && url.query().is_none()
        && url.fragment().is_none();
    require(plain && orders::order_id(url.as_str()).is_some(), refused)?;
    Ok(url)
}

// ------------------------------------------------------------ the commands

/// Defines each command (caller checked under its own name), the handler and
/// the list of handled names from one place.
macro_rules! commands {
    ($(
        fn $name:ident($app:ident, $window:ident @ $role:ident $(, $arg:ident: $type:ty)*) -> $result:ty $body:block
    )*) => {
        $(
            #[tauri::command(async)]
            fn $name($app: AppHandle, $window: WebviewWindow $(, $arg: $type)*) -> $result {
                let $role = caller(&$window, stringify!($name))?;
                $body
            }
        )*

        /// Every command the handler serves.
        pub const HANDLED: &[&str] = &[$(stringify!($name)),*];

        pub fn handler() -> impl Fn(Invoke) -> bool + Send + Sync + 'static {
            tauri::generate_handler![$($name),*]
        }
    };
}

fn ack(result: HostResult<()>) -> Outcome<Ack> {
    DomainResult::from_host(result.map(|()| Ack {}))
}

/// Commit one patch and answer with what was stored.
fn apply<T>(
    app: &AppHandle,
    patch: Patch,
    answer: impl FnOnce(SettingsSnapshot) -> T,
) -> Outcome<T> {
    DomainResult::from_host(
        check_patch(&patch)
            .and_then(|()| settings::apply(app, patch, Commit::Store))
            .map(answer),
    )
}

/// The same for a control with a live drag: `commit: false` only previews.
fn apply_gesture<T>(
    app: &AppHandle,
    patch: Patch,
    commit: Option<bool>,
    gesture: Option<String>,
    seq: Option<u64>,
    answer: impl FnOnce(SettingsSnapshot) -> T,
) -> Outcome<T> {
    let checked = check_gesture(gesture.as_deref()).and_then(|()| check_patch(&patch));
    let commit = if commit.unwrap_or(true) {
        Commit::Gesture { gesture, seq }
    } else {
        Commit::Preview { gesture, seq }
    };
    DomainResult::from_host(
        checked
            .and_then(|()| settings::apply(app, patch, commit))
            .map(answer),
    )
}

commands! {
    // Every window.
    fn ping(_app, window @ _role) -> Answer<u32> {
        Ok(1)
    }
    fn get_clock_utc_ms(app, window @ _role) -> Answer<f64> {
        let clock = sync_driver::clock(&app)?;
        Ok(clock.raw_utc_ms + f64::from(clock.calibration_ms))
    }
    fn get_clock_sample(app, window @ _role) -> Answer<(f64, i32)> {
        let clock = sync_driver::clock(&app)?;
        Ok((clock.raw_utc_ms, clock.calibration_ms))
    }
    fn get_clock_model(app, window @ _role) -> Answer<ClockModelSnapshot> {
        Ok(sync_driver::clock(&app)?)
    }
    fn get_bootstrap(app, window @ _role) -> Answer<Bootstrap> {
        // The numbered parts are captured one after the other: a change in
        // between arrives as a push with a higher number.
        let overlay = windows::overlay_state(&app)?;
        let persistence = settings::persistence(&app)?;
        Ok(Bootstrap {
            settings: settings::snapshot(&app)?,
            sync: sync_driver::status(&app)?,
            boundaries: schedule::boundaries(&app)?,
            overlay_active: overlay.active,
            overlay_seq: overlay.seq,
            overlay_pinned: overlay.pinned,
            overlay_locked: overlay.locked,
            overlay_lock_available: overlay.lock_available,
            overlay_place_available: overlay.place_available,
            overlay_region_available: crate::platform::region_available(),
            overlay_covered: windows::overlay_covered(&app)?,
            settings_unsaved: persistence.unsaved,
            settings_persistence_revision: persistence.revision,
        })
    }
    fn get_boundaries(app, window @ _role) -> Answer<Boundaries> {
        Ok(schedule::boundaries(&app)?)
    }
    fn window_ready(app, window @ role) -> Answer<WindowReady> {
        LIVES.check_ready(role, incarnation(&window))?;
        if role == Role::Setup {
            settings::clear_previews(&app)?;
        }
        Ok(enter(&window, role, windows::ready(&app, role)?)?)
    }
    fn set_window_visible(app, window @ role, visible: bool) -> Outcome<Ack> {
        ack(windows::set_visible(&app, role, visible))
    }

    // Setup: settings.
    fn set_battle_time(app, window @ _role, v: String) -> Outcome<BattleTimeAck> {
        apply(&app, Patch::BattleTime(v), |s| BattleTimeAck { battle_time: s.battle_time })
    }
    fn set_locale(app, window @ _role, v: LocaleTag) -> Outcome<Ack> {
        apply(&app, Patch::Locale(v), |_| Ack {})
    }
    fn set_theme(app, window @ _role, v: ThemeKey) -> Outcome<Ack> {
        apply(&app, Patch::Theme(v), |_| Ack {})
    }
    fn set_sync_region(app, window @ _role, v: SyncRegion) -> Outcome<Ack> {
        apply(&app, Patch::SyncRegion(v), |_| Ack {})
    }
    fn set_advanced_mode(app, window @ _role, v: bool) -> Outcome<Ack> {
        apply(&app, Patch::AdvancedMode(v), |_| Ack {})
    }
    fn set_offsets(app, window @ _role, v: Vec<f64>) -> Outcome<Ack> {
        apply(&app, Patch::Offsets(v), |_| Ack {})
    }
    fn set_overlay_fps(app, window @ _role, v: f64) -> Outcome<OverlayFpsAck> {
        apply(&app, Patch::OverlayFps(v), |s| OverlayFpsAck { overlay_fps: s.overlay_fps })
    }
    fn set_show_ms(app, window @ _role, v: bool) -> Outcome<ShowMsAck> {
        apply(&app, Patch::ShowMs(v), |s| ShowMsAck { show_ms: s.show_ms })
    }
    fn set_offset_layout(app, window @ _role, v: f64) -> Outcome<Ack> {
        apply(&app, Patch::OffsetLayout(v), |_| Ack {})
    }
    fn set_offset_tags(app, window @ _role, v: f64) -> Outcome<Ack> {
        apply(&app, Patch::OffsetTags(v), |_| Ack {})
    }
    fn set_mascot(app, window @ _role, v: MascotPatch) -> Outcome<MascotAck> {
        apply(&app, Patch::Mascot(v), |s| MascotAck { mascot: s.mascot })
    }
    fn mascot_seen(app, window @ _role, topic: MascotTopic) -> Outcome<Ack> {
        apply(&app, Patch::MascotSeen(topic), |_| Ack {})
    }
    fn set_wizard_seen(app, window @ _role, version: String) -> Outcome<Ack> {
        apply(&app, Patch::WizardSeen(version), |_| Ack {})
    }
    fn set_overlay_scale(app, window @ _role, v: f64, commit: Option<bool>, gesture: Option<String>, seq: Option<u64>) -> Outcome<ScaleAck> {
        apply_gesture(&app, Patch::OverlayScale(v), commit, gesture, seq, |s| ScaleAck { scale: s.overlay_scale })
    }
    fn set_calibration(app, window @ _role, v: f64, commit: Option<bool>, gesture: Option<String>, seq: Option<u64>) -> Outcome<CalibrationAck> {
        apply_gesture(&app, Patch::Calibration(v), commit, gesture, seq, |s| CalibrationAck { calibration_ms: s.calibration_ms })
    }
    fn set_appearance(app, window @ _role, look: StoredLook, commit: Option<bool>, gesture: Option<String>, seq: Option<u64>) -> Outcome<LookAck> {
        apply_gesture(&app, Patch::Appearance(look), commit, gesture, seq, |s| LookAck { look: s.appearance.overlay })
    }
    fn set_rhythm(app, window @ _role, rhythm: Map<String, Value>, commit: Option<bool>, gesture: Option<String>, seq: Option<u64>) -> Outcome<RhythmAck> {
        apply_gesture(&app, Patch::Rhythm(rhythm), commit, gesture, seq, |s| RhythmAck { rhythm: s.rhythm })
    }
    fn preview_settings(app, window @ _role, preview: SettingsPreview) -> Outcome<Ack> {
        ack(check_gesture(Some(&preview.gesture)).and_then(|()| settings::preview(&app, preview)))
    }
    fn clear_preview(app, window @ _role, field: PreviewField) -> Outcome<Ack> {
        ack(settings::clear_preview(&app, field))
    }
    fn get_practice_records(app, window @ _role) -> Answer<PracticeRecords> {
        Ok(settings::practice_records(&app)?)
    }
    fn patch_practice_records(app, window @ _role, patch: PracticePatch, client_id: Option<String>, seq: Option<u64>) -> Outcome<PracticePatchAck> {
        DomainResult::from_host(settings::patch_practice_records(&app, patch, client_id, seq))
    }

    // Setup: clock and windows.
    fn resync(app, window @ _role) -> Outcome<ResyncAck> {
        DomainResult::from_host(sync_driver::request_resync(&app).map(|request_id| ResyncAck { request_id }))
    }
    fn get_sync_status(app, window @ _role) -> Answer<SyncStatus> {
        Ok(sync_driver::status(&app)?)
    }
    fn open_practice(app, window @ _role) -> Outcome<Ack> {
        ack(windows::open_practice(&app))
    }
    fn start_overlay(app, window @ _role) -> Outcome<Ack> {
        ack(windows::start_overlay(&app))
    }
    fn stop_overlay(app, window @ _role) -> Outcome<Ack> {
        ack(windows::stop_overlay(&app))
    }
    fn open_order_tracker(app, window @ _role) -> Outcome<Ack> {
        ack(windows::open_orders(&app))
    }
    fn overlay_set_pinned(app, window @ _role, v: bool) -> Outcome<Ack> {
        ack(windows::set_pinned(&app, v))
    }
    fn overlay_set_locked(app, window @ _role, v: bool) -> Outcome<Ack> {
        ack(windows::set_locked(&app, v))
    }
    fn overlay_reset_position(app, window @ _role) -> Outcome<Ack> {
        ack(windows::reset_position(&app))
    }
    fn exit_app(app, window @ _role) -> Outcome<Ack> {
        app.exit(0);
        ack(Ok(()))
    }

    // Overlay.
    fn fit_overlay(app, window @ _role, width: f64, height: f64) -> Outcome<FitAck> {
        DomainResult::from_host(
            OverlayFit::checked(width, height).and_then(|fit| windows::fit_overlay(&app, fit)),
        )
    }
    fn set_overlay_region(app, window @ _role, region: Option<OverlayRegion>) -> Outcome<Ack> {
        ack(region
            .map(|r| OverlayRegion::checked(r.x, r.y, r.width, r.height))
            .transpose()
            .and_then(|region| windows::set_overlay_region(&app, region)))
    }
    fn open_overlay_menu(app, window @ _role) -> Outcome<Ack> {
        ack(windows::open_overlay_menu(&app))
    }
    fn begin_overlay_drag(app, window @ _role) -> Outcome<Ack> {
        ack(windows::begin_overlay_drag(&app))
    }
    fn overlay_released(app, window @ _role) -> Outcome<Ack> {
        ack(windows::overlay_released(&app))
    }

    // Practice.
    fn set_practice_round(app, window @ _role, active: bool) -> Outcome<Ack> {
        ack(windows::set_practice_round(&app, active))
    }
    fn close_practice(app, window @ _role) -> Outcome<Ack> {
        ack(windows::close_practice(&app))
    }

    // Order tracker.
    fn orders_context(app, window @ role) -> Answer<OrdersContext> {
        Ok(orders::context(&app, life(&window, role)?)?)
    }
    fn order_stamp(app, window @ _role) -> Answer<OrderStamp> {
        Ok(orders::stamp(&app)?)
    }
    fn save_order_prefs(app, window @ role, prefs: OrderPrefsEdit) -> Outcome<Ack> {
        ack(check_prefs(&prefs.prefs)
            .and_then(|()| life(&window, role))
            .and_then(|life| orders::save_prefs(&app, life, prefs)))
    }
    fn keep_order_match(app, window @ role, text: Option<String>, seq: u64) -> Outcome<Ack> {
        ack(life(&window, role).and_then(|life| orders::keep_match(&app, life, seq, text)))
    }
    fn open_external(app, window @ _role, url: String) -> Outcome<Ack> {
        ack(order_page(&url).and_then(|url| orders::open_external(&app, url.as_str())))
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;
    use crate::migration::ORDER_IDS_MAX;

    #[test]
    fn only_an_order_page_opens() {
        for good in [
            "https://allbdb.com/order_3001/",
            "https://allbdb.com:443/order_7/",
        ] {
            let url = order_page(good).expect(good);
            assert!(orders::order_id(url.as_str()).is_some());
        }
        for bad in [
            "",
            "allbdb.com/order_3001/",
            "http://allbdb.com/order_3001/",
            "file:///order_3001/",
            "javascript:alert(1)//allbdb.com/order_3001/",
            "https://allbdb.com/",
            "https://allbdb.com/lily_62/",
            "https://allbdb.com/order_/",
            "https://allbdb.com/order_0/",
            "https://allbdb.com/order_01/",
            "https://allbdb.com/order_-1/",
            "https://allbdb.com/order_3001",
            "https://allbdb.com/order_3001a/",
            "https://allbdb.com/order_3001//",
            "https://allbdb.com/order_1234567890/",
            "https://allbdb.com/order_%33/",
            "https://allbdb.com/order_\u{0663}/",
            "https://allbdb.com/order_3001/../../x",
            "https://allbdb.com/order_3001/?next=https://evil.example",
            "https://allbdb.com/order_3001/#x",
            "https://allbdb.com:8443/order_3001/",
            "https://user@allbdb.com/order_3001/",
            "https://user:pw@allbdb.com/order_3001/",
            "https://allbdb.com@evil.example/order_3001/",
            "https://allbdb.com.evil.example/order_3001/",
            "https://www.allbdb.com/order_3001/",
            "https://evil.example/order_3001/",
            "https:\\\\allbdb.com\\order_3001\\",
            " https://allbdb.com/order_3001/",
            "https://allbdb.com/order_3001/\n",
            "https://allbdb.com/order_30\t01/",
            "https://allbdb.com/order_3001/ --flag",
        ] {
            assert_eq!(order_page(bad), Err(ErrorCode::InvalidUrl), "{bad:?}");
        }
    }

    #[test]
    fn a_window_may_call_its_own_commands_only() {
        let lives = Lives::new();
        for role in Role::ALL {
            for command in HANDLED {
                assert_eq!(
                    authorize(role.label(), command, None, &lives),
                    if role.may_call(command) {
                        Ok(role)
                    } else {
                        Err(ErrorCode::Forbidden)
                    },
                    "{} {command}",
                    role.label()
                );
            }
        }
        for (label, command) in [("menu", "ping"), ("", "ping"), ("setup", "shell")] {
            assert_eq!(
                authorize(label, command, None, &lives),
                Err(ErrorCode::Forbidden)
            );
        }
    }

    #[test]
    fn a_replaced_window_is_stale_for_every_command() {
        let lives = Lives::new();
        lives.register(Role::Overlay, 1);
        assert_eq!(
            authorize("overlay", "fit_overlay", Some(1), &lives),
            Ok(Role::Overlay)
        );
        assert_eq!(lives.check_ready(Role::Overlay, Some(1)), Ok(()));
        // An unstamped caller is rejected once a life is registered.
        assert_eq!(
            authorize("overlay", "get_bootstrap", None, &lives),
            Err(ErrorCode::StaleWindow)
        );
        assert_eq!(
            lives.check_ready(Role::Overlay, None),
            Err(ErrorCode::StaleWindow)
        );
        // The replacement is stamped at creation, before it reports ready.
        lives.register(Role::Overlay, 2);
        assert_eq!(
            authorize("overlay", "get_bootstrap", Some(2), &lives),
            Ok(Role::Overlay)
        );
        assert_eq!(
            lives.check_ready(Role::Overlay, Some(1)),
            Err(ErrorCode::StaleWindow)
        );
        assert_eq!(lives.check_ready(Role::Overlay, Some(2)), Ok(()));
        for command in HANDLED.iter().filter(|c| Role::Overlay.may_call(c)) {
            assert_eq!(
                authorize("overlay", command, Some(1), &lives),
                Err(ErrorCode::StaleWindow),
                "{command}"
            );
            assert!(authorize("overlay", command, Some(2), &lives).is_ok());
        }
        // Other windows have their own numbers.
        assert_eq!(authorize("setup", "ping", Some(1), &lives), Ok(Role::Setup));
    }

    /// The page of a reopened window may call before the builder returns.
    #[test]
    fn a_call_before_the_stamp_is_the_new_window() {
        use std::cell::Cell;

        let lives = Lives::new();
        let windows = [Cell::new(None), Cell::new(None)];
        let held = |window: &Cell<Option<u64>>| {
            lives.held(Role::Orders, || window.get(), |life| window.set(Some(life)))
        };
        lives.register(Role::Orders, 1);
        assert_eq!(held(&windows[0]), Some(1));
        lives.register(Role::Orders, 2);
        // The old page's late call does not take the new number.
        assert_eq!(held(&windows[0]), Some(1));
        assert_eq!(
            authorize("orders", "order_stamp", held(&windows[0]), &lives),
            Err(ErrorCode::StaleWindow)
        );
        let early = held(&windows[1]);
        assert_eq!(early, Some(2));
        assert_eq!(
            authorize("orders", "get_bootstrap", early, &lives),
            Ok(Role::Orders)
        );
        // The builder's own stamp afterwards changes nothing.
        assert_eq!(held(&windows[1]), Some(2));
        // A window nobody announced has no life to take.
        assert_eq!(held(&Cell::new(None)), None);
    }

    #[test]
    fn practice_patches_are_strictly_checked() {
        let mut r = vec![0i64; nanaho_core::practice::REPORT_LEN];
        r[0] = 5;
        let round = json!({
            "at": 1000,
            "min": 3,
            "fx": 2,
            "cd": true,
            "ws": 90,
            "we": 80,
            "cal": 0,
            "r": r,
        });
        assert!(settings::check_practice_patch(PracticePatch::Preferences {
            preferences: json!({"minutes": 5, "reduced": null})
                .as_object()
                .cloned()
                .expect("object"),
        })
        .is_ok());
        assert!(settings::check_practice_patch(PracticePatch::AppendRound {
            id: "r-1".to_owned(),
            round: round.clone(),
        })
        .is_ok());
        assert!(settings::check_practice_patch(PracticePatch::TimerSpot {
            spot: Some(json!({"x": 10, "y": 20, "w": 180})),
        })
        .is_ok());
        for bad in [
            PracticePatch::Preferences {
                preferences: json!({"evil": 1}).as_object().cloned().expect("object"),
            },
            PracticePatch::Preferences {
                preferences: json!({"minutes": 4}).as_object().cloned().expect("object"),
            },
            PracticePatch::AppendRound {
                id: String::new(),
                round: round.clone(),
            },
            PracticePatch::AppendRound {
                id: "r-2".to_owned(),
                round: json!({"at": 1}),
            },
            PracticePatch::TimerSpot {
                spot: Some(json!({"x": 1e9, "y": 0})),
            },
            PracticePatch::Import {
                preferences: None,
                history: None,
                timer_spot: None,
            },
        ] {
            assert_eq!(
                settings::check_practice_patch(bad),
                Err(ErrorCode::InvalidValue)
            );
        }
    }

    #[test]
    fn a_late_ready_cannot_take_over() {
        let lives = Lives::new();
        assert_eq!(lives.enter(Role::Setup, None, 3), Ok(()));
        assert_eq!(lives.enter(Role::Setup, Some(3), 3), Ok(()));
        // The old page asks again and is told the new window's number.
        assert_eq!(
            lives.enter(Role::Setup, Some(3), 4),
            Err(ErrorCode::StaleWindow)
        );
        assert_eq!(lives.admit(Role::Setup, Some(3)), Ok(()));
        // An older window's answer arrives last.
        assert_eq!(
            lives.enter(Role::Setup, None, 2),
            Err(ErrorCode::StaleWindow)
        );
        assert_eq!(lives.admit(Role::Setup, Some(3)), Ok(()));
    }

    #[test]
    fn stale_and_forbidden_callers_are_rejected_not_answered() {
        for code in [ErrorCode::StaleWindow, ErrorCode::Forbidden] {
            assert_eq!(ack(Err(code)), Err(CommandError { code }));
        }
    }

    #[test]
    fn oversized_and_unusable_inputs_are_refused() {
        use ErrorCode::{InvalidBattleTime, InvalidValue, OffsetInvalid};
        let long = "1".repeat(TEXT_MAX + 1);
        for (patch, code) in [
            (Patch::BattleTime(long.clone()), InvalidBattleTime),
            (Patch::WizardSeen(long.clone()), InvalidValue),
            (Patch::Offsets(vec![0.0; OFFSETS_MAX + 1]), OffsetInvalid),
            (Patch::Offsets(vec![f64::NAN]), OffsetInvalid),
            (Patch::OverlayScale(f64::INFINITY), InvalidValue),
            (Patch::Calibration(f64::NAN), InvalidValue),
            (
                Patch::Appearance(StoredLook {
                    font: long.clone(),
                    ..StoredLook::default()
                }),
                InvalidValue,
            ),
        ] {
            assert_eq!(check_patch(&patch), Err(code), "{patch:?}");
        }
        assert_eq!(check_patch(&Patch::Offsets(vec![-4000.0, 7000.0])), Ok(()));
        assert_eq!(check_patch(&Patch::BattleTime("08:00 PM".into())), Ok(()));

        assert_eq!(check_gesture(None), Ok(()));
        assert_eq!(check_gesture(Some("g-1")), Ok(()));
        assert_eq!(check_gesture(Some("")), Err(InvalidValue));
        assert_eq!(check_gesture(Some(&long)), Err(InvalidValue));

        let prefs = |deck: Vec<i64>| OrderPrefs {
            us: SidePrefs {
                deck,
                recent: vec![],
            },
            enemy: SidePrefs::default(),
            layout: OrderLayout::Tiles,
        };
        assert_eq!(check_prefs(&prefs(vec![3001])), Ok(()));
        assert_eq!(check_prefs(&prefs(vec![0])), Err(InvalidValue));
        assert_eq!(
            check_prefs(&prefs((1..=ORDER_IDS_MAX as i64 + 1).collect())),
            Err(InvalidValue)
        );
    }
}
