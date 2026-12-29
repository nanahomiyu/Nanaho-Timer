//! Requests are serialized by window role. Each new window gets its own
//! incarnation number so late requests from a closed window can be rejected.
//!
//! One thread owns the [`Controller`] and makes every native call, so no
//! lock is held across one and no WebView is created on the main thread,
//! where that deadlocks on Windows. The main thread only posts to it, and
//! writes the overlay's moves straight into the shared [`Placer`]: at exit it
//! can store the last one without waiting for that thread.

use std::{
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::{self, Receiver, RecvTimeoutError, Sender, SyncSender},
        Arc, Mutex, MutexGuard, PoisonError,
    },
    thread,
    time::{Duration, Instant},
};

use tauri::{
    window::Color, AppHandle, LogicalSize, Manager, PhysicalPosition, RunEvent, Theme, WebviewUrl,
    WebviewWindow, WebviewWindowBuilder, WindowEvent,
};

use crate::{
    commands,
    dto::{
        ErrorCode, FitAck, LocaleTag, OverlayFit, OverlayFrame, OverlayRegion, OverlayState,
        PracticeRoundState, Role, SettingsSnapshot, ThemeKey, WindowReady,
    },
    events::{self, Push},
    menu::{self, menu_text, Action, MenuState, MenuText},
    orders,
    placement::{
        Backend, LegacyPosition as PlacementLegacy, Monitor, Placed, PlacementEdit,
        PlacementRecord, Placer, Rect, Region, Spot,
    },
    platform::{self, NativeEvent, PageLoss, PriorFocus},
    settings::{self, Commit, Patch},
    sync_driver, HostResult,
};

// ------------------------------------------------------------------ sizes

/// Logical px.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Size {
    pub w: f64,
    pub h: f64,
}

impl Size {
    pub const fn new(w: f64, h: f64) -> Self {
        Size { w, h }
    }

    fn min(self, other: Size) -> Size {
        Size::new(self.w.min(other.w), self.h.min(other.h))
    }
}

pub const SETUP_SIZE: Size = Size::new(700.0, 850.0);
pub const SETUP_MIN: Size = Size::new(660.0, 700.0);
/// Below this the setup screen scrolls.
pub const SETUP_COMPACT: Size = Size::new(600.0, 540.0);
pub const ORDERS_SIZE: Size = Size::new(1280.0, 800.0);
pub const ORDERS_MIN: Size = Size::new(1020.0, 640.0);
/// Battle Practice window size and minimum (matching MacPracticeWindow).
pub const PRACTICE_SIZE: Size = Size::new(1080.0, 680.0);
pub const PRACTICE_MIN: Size = Size::new(820.0, 440.0);
/// Room for title bars and panels, for the systems that report no work area.
const SCREEN_MARGIN: Size = Size::new(48.0, 120.0);
/// Before a window exists its frame is not known.
const DECORATION_GUESS: Size = Size::new(16.0, 40.0);

/// The monitor a window is on, in its own logical px.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Screen {
    pub area: Size,
    pub work: Size,
    pub work_x: f64,
    pub work_y: f64,
}

impl Default for Screen {
    fn default() -> Self {
        Screen {
            area: Size::new(1920.0, 1080.0),
            work: Size::new(1920.0, 1040.0),
            work_x: 0.0,
            work_y: 0.0,
        }
    }
}

impl Screen {
    fn of(monitor: &Monitor) -> Screen {
        let logical = |v: i32| f64::from(v) / monitor.scale;
        Screen {
            area: Size::new(logical(monitor.area.w), logical(monitor.area.h)),
            work: Size::new(logical(monitor.work.w), logical(monitor.work.h)),
            work_x: logical(monitor.work.x),
            work_y: logical(monitor.work.y),
        }
    }

    /// The largest content size that keeps the whole window reachable.
    fn room(&self, decoration: Size) -> Size {
        Size::new(
            (self.work.w - decoration.w)
                .min(self.area.w - SCREEN_MARGIN.w)
                .max(1.0),
            (self.work.h - decoration.h)
                .min(self.area.h - SCREEN_MARGIN.h)
                .max(1.0),
        )
    }

    /// Setup may use the margin up to its compact size, never leave the
    /// work area for it.
    fn setup_room(&self, decoration: Size) -> Size {
        let room = self.room(decoration);
        let hard = Size::new(self.work.w - decoration.w, self.work.h - decoration.h);
        let raise = |room: f64, compact: f64, hard: f64| match compact <= hard {
            true => room.max(compact),
            false => room,
        };
        Size::new(
            raise(room.w, SETUP_COMPACT.w, hard.w),
            raise(room.h, SETUP_COMPACT.h, hard.h),
        )
    }
}

/// First size and minimum of the setup window.
pub fn setup_size(screen: &Screen, decoration: Size) -> (Size, Size) {
    let size = SETUP_SIZE.min(screen.setup_room(decoration));
    (size, SETUP_MIN.min(size))
}

pub fn orders_size(screen: &Screen, decoration: Size) -> (Size, Size) {
    let size = ORDERS_SIZE.min(screen.room(decoration));
    (size, ORDERS_MIN.min(size))
}

pub fn practice_window_size(screen: &Screen, decoration: Size) -> (Size, Size) {
    let size = PRACTICE_SIZE.min(screen.room(decoration));
    (size, PRACTICE_MIN.min(size))
}

/// Wayland: only the compositor says where an app's window goes, and only
/// when it is shown. The app's own windows are plain ones there even when the
/// timer is a layer surface.
pub fn compositor_places(backend: Backend) -> bool {
    matches!(backend, Backend::LayerShell | Backend::Wayland)
}

/// A window as it stands: outer top left, inner size.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Frame {
    pub x: f64,
    pub y: f64,
    pub size: Size,
    pub decoration: Size,
    pub maximized: bool,
    pub fullscreen: bool,
    /// Physical px in one logical px, on the monitor it was on.
    pub scale: f64,
}

impl Default for Frame {
    fn default() -> Self {
        Frame {
            x: 0.0,
            y: 0.0,
            size: Size::default(),
            decoration: Size::default(),
            maximized: false,
            fullscreen: false,
            scale: 1.0,
        }
    }
}

impl Frame {
    /// The whole window in physical px of the desktop. Logical px of monitors
    /// with different scales overlap, so only these say which one it is on.
    fn outer(&self) -> Rect {
        let px = |v: f64| (v * self.scale).round() as i32;
        Rect::new(
            px(self.x),
            px(self.y),
            px(self.size.w + self.decoration.w),
            px(self.size.h + self.decoration.h),
        )
    }

    /// The monitor most of the window is on; `None` if it is on none.
    fn display<'a>(&self, displays: &'a [Monitor]) -> Option<&'a Monitor> {
        let outer = self.outer();
        displays
            .iter()
            .map(|display| (outer.overlap(&display.area), display))
            .filter(|(shared, _)| *shared > 0)
            .max_by_key(|(shared, _)| *shared)
            .map(|(_, display)| display)
    }
}

/// Where the tracker reopens: the top left in physical px, the logical
/// content size, and the clamped min-size for the destination monitor. `last`
/// is how it was closed, `normal` its last frame that was neither maximized
/// nor fullscreen. It returns to the monitor it was closed on, or to the
/// primary one when that is gone, and always fits the work area there.
///
/// The returned `min` is `ORDERS_MIN` clamped to the destination display's
/// logical work-area room. A monitor smaller than `ORDERS_MIN` (for example
/// 1920x1080 at 200% scale -> ~960x~520 logical) lowers the min so the window
/// builder's primary-monitor min never forces the restored tracker off-screen.
fn restore_place(
    default_size: Size,
    min_size: Size,
    last: &Frame,
    normal: Option<&Frame>,
    displays: &[Monitor],
) -> Option<(i32, i32, Size, Size)> {
    let home = last.display(displays);
    let display = home
        .or_else(|| displays.iter().find(|display| display.primary))
        .or_else(|| displays.first())?;
    let frame = normal.unwrap_or(last);
    let wanted = normal.map_or(default_size, |normal| normal.size);
    let room = Screen::of(display).room(frame.decoration);
    let min = min_size.min(room);
    let size = Size::new(wanted.w.clamp(min.w, room.w), wanted.h.clamp(min.h, room.h));
    let outer = |len: f64| (len * display.scale).round() as i32;
    let (w, h) = (
        outer(size.w + frame.decoration.w),
        outer(size.h + frame.decoration.h),
    );
    let at = frame.outer();
    // Maximized on another monitor than its normal frame, or never normal:
    // there is no place on this one to go back to.
    let kept = normal.is_some_and(|normal| home.is_none() || normal.display(displays) == home);
    let (x, y) = if kept {
        (at.x, at.y)
    } else {
        let work = display.work;
        (work.x + (work.w - w) / 2, work.y + (work.h - h) / 2)
    };
    let (x, y) = display.work.clamp(x, y, w, h);
    Some((x, y, size, min))
}

pub fn orders_place(
    last: &Frame,
    normal: Option<&Frame>,
    displays: &[Monitor],
) -> Option<(i32, i32, Size, Size)> {
    restore_place(ORDERS_SIZE, ORDERS_MIN, last, normal, displays)
}

pub fn practice_place(
    last: &Frame,
    normal: Option<&Frame>,
    displays: &[Monitor],
) -> Option<(i32, i32, Size, Size)> {
    restore_place(PRACTICE_SIZE, PRACTICE_MIN, last, normal, displays)
}

// ------------------------------------------------------------------ lives

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Phase {
    #[default]
    Absent,
    /// Built, its page not up yet.
    Creating(u64),
    Ready(u64),
    Closing(u64),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Begin {
    Create(u64),
    /// This life is up or coming up.
    Exists,
    /// The old window still holds the label; ask again once it is gone.
    Later,
}

/// Which life of each window there is. Pure state: a change here is always
/// made before the native call it stands for.
#[derive(Clone, Copy, Debug, Default)]
pub struct Registry {
    phases: [Phase; Role::ALL.len()],
    last: u64,
    stopped: bool,
}

impl Registry {
    pub fn phase(&self, role: Role) -> Phase {
        self.phases[role as usize]
    }

    /// The life that may still act; a closing one may not.
    pub fn life(&self, role: Role) -> Option<u64> {
        match self.phase(role) {
            Phase::Creating(life) | Phase::Ready(life) => Some(life),
            _ => None,
        }
    }

    pub fn begin(&mut self, role: Role) -> HostResult<Begin> {
        if self.stopped {
            return Err(ErrorCode::NotReady);
        }
        Ok(match self.phase(role) {
            Phase::Absent => {
                self.last += 1;
                self.phases[role as usize] = Phase::Creating(self.last);
                Begin::Create(self.last)
            }
            Phase::Creating(_) | Phase::Ready(_) => Begin::Exists,
            Phase::Closing(_) => Begin::Later,
        })
    }

    /// The page is up. A reload reports again and stays the same life.
    pub fn ready(&mut self, role: Role) -> HostResult<u64> {
        let life = self.life(role).ok_or(ErrorCode::StaleWindow)?;
        self.phases[role as usize] = Phase::Ready(life);
        Ok(life)
    }

    /// True if there was a window to close.
    pub fn close(&mut self, role: Role) -> bool {
        match self.life(role) {
            Some(life) => {
                self.phases[role as usize] = Phase::Closing(life);
                true
            }
            None => false,
        }
    }

    pub fn gone(&mut self, role: Role) -> Phase {
        std::mem::take(&mut self.phases[role as usize])
    }

    /// No window begins from here on.
    pub fn stop(&mut self) {
        self.stopped = true;
    }

    pub fn stopped(&self) -> bool {
        self.stopped
    }
}

// ------------------------------------------------------------- controller

/// The settings the windows themselves draw with.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Look {
    pub revision: u64,
    pub locale: LocaleTag,
    pub theme: ThemeKey,
    pub scale: u32,
    pub font: String,
}

impl Default for Look {
    fn default() -> Self {
        Look {
            revision: 0,
            locale: LocaleTag::En,
            theme: ThemeKey::System,
            scale: 100,
            font: "inter".into(),
        }
    }
}

impl From<&SettingsSnapshot> for Look {
    fn from(s: &SettingsSnapshot) -> Self {
        Look {
            revision: s.revision,
            locale: s.locale,
            theme: s.theme,
            scale: s.overlay_scale,
            font: s.appearance.overlay.font.clone(),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CloseAnswer {
    Cancel,
    KeepRunning,
    Quit,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Input {
    ShowSetup,
    OpenOrders,
    OpenPractice,
    ClosePractice,
    PracticeRound(bool),
    StartOverlay,
    StopOverlay,
    Ready(Role),
    /// The process that draws this life's page ended by itself.
    PageLost(Role, u64, PageLoss),
    Pin(bool),
    Lock(bool),
    ResetPosition,
    Fit(OverlayFit),
    SetRegion(Option<OverlayRegion>),
    BeginDrag,
    /// A press on the overlay that was no drag is over.
    Released,
    OpenMenu,
    Menu(Action),
    /// The overlay's menu is gone. Comes after the action chosen in it.
    MenuClosed,
    Look(Look),
    /// The settings store holds another place or lock than it did.
    Placement,
    /// The window's own close button, Alt+F4 or the window manager.
    CloseRequested(Role, u64),
    Destroyed(Role),
    Resized(Role, u64),
    SystemTheme,
    Displays,
    /// The overlay's place changed under a drag; the placer already has it.
    Moved,
    DragEnded,
    Answer(CloseAnswer),
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Reply {
    Done,
    Ready(WindowReady),
    Fitted(FitAck),
}

/// Everything the controller does to the system. Calls may take as long as
/// they need: nothing is locked meanwhile.
pub trait Native {
    fn now(&self) -> Duration;

    /// Build a window, hidden until [`Native::reveal`] where the system
    /// allows it. The error is what the system said.
    fn create(&self, role: Role, life: u64, look: &Look, size: (Size, Size)) -> Result<(), String>;
    /// First show. The overlay never takes the focus.
    fn reveal(&self, role: Role);
    /// Restore from minimized, show and focus; never changes maximized.
    fn raise(&self, role: Role);
    /// Focus `role` only if it is open and not minimized (return focus after
    /// closing a secondary window without unminimizing a minimized Setup).
    fn focus_if_visible(&self, role: Role);
    /// Tell the setup page, which is up, to bring the timer size into view.
    fn show_size(&self);
    fn minimize(&self, role: Role);
    fn maximize(&self, role: Role);
    fn reload(&self, role: Role);
    fn destroy(&self, role: Role) -> HostResult<()>;
    /// The chosen theme of a decorated window. On Linux every call, even with
    /// the theme it has, sends [`Input::SystemTheme`] for each window.
    fn set_theme(&self, role: Role, theme: ThemeKey);
    /// Ground, title bar and title of a decorated window.
    fn dress(&self, role: Role, look: &Look);
    fn frame(&self, role: Role) -> Option<Frame>;
    /// The monitor the window is on, or the primary one before it exists.
    fn screen(&self, role: Role) -> Screen;
    /// Lower (or raise) the window's minimum inner size in its own logical
    /// px. Called before [`Native::move_to`] when a secondary window reopens on
    /// a smaller monitor than the one the builder's min was set for.
    fn set_min_size(&self, role: Role, min: Size);
    /// Every monitor, in physical px of the desktop.
    fn displays(&self) -> Vec<Monitor>;
    /// Move and resize a window to a top left in physical px, which may be on
    /// another monitor.
    fn move_to(&self, role: Role, x: i32, y: i32, size: Size);

    /// How the overlay that exists (or will) is placed.
    fn backend(&self) -> Backend;
    fn lock_available(&self) -> bool;
    fn region_available(&self) -> bool {
        false
    }
    fn monitors(&self) -> Vec<Monitor>;
    fn place(&self, placed: &Placed);
    fn set_region(&self, _region: Option<Region>) -> HostResult<()> {
        Ok(())
    }
    fn publish_overlay_frame(&self, _frame: OverlayFrame) {}
    fn set_pinned(&self, pinned: bool) -> HostResult<()>;
    fn set_locked(&self, locked: bool) -> HostResult<()>;
    fn begin_drag(&self) -> HostResult<()>;
    /// Each call is answered by one [`Input::MenuClosed`], also when no menu
    /// could open.
    fn popup_menu(&self, state: &MenuState);
    /// What has the focus, or had it before a press gave it to the overlay.
    fn prior_focus(&self) -> Option<PriorFocus>;
    /// Give the focus the overlay took back to where it was, unless it has moved
    /// on since.
    fn restore_focus(&self, prior: PriorFocus);

    fn publish(&self, state: OverlayState);
    fn publish_practice_round(&self, _active: bool) {}
    /// Temporarily hide and park the floating overlay during a Practice round
    /// (`covered = true`), or restore it without stealing focus (`covered = false`).
    fn cover_overlay(&self, _covered: bool) {}
    fn refresh_menus(&self, state: &MenuState, force: bool);
    fn save(&self, edit: PlacementEdit) -> HostResult<()>;
    fn stored_placement(&self) -> Option<PlacementRecord>;
    fn set_scale(&self, percent: u32) -> HostResult<()>;
    /// Ask without waiting; the answer comes back as [`Input::Answer`].
    fn ask_close(&self, look: &Look);
    fn exit(&self);
    /// There is no window to say it in: report, with what the system said, and
    /// end the app. Returns only when the user has read it.
    fn fail(&self, message: &str, detail: Option<&str>);
    /// Notify the tracker service when the Orders window opens or closes.
    fn orders_opened(&self, _life: u64) {}
    fn orders_closed(&self, _life: u64) {}
}

/// A page that has not drawn by then is shown (or, for the overlay, given
/// up) instead of leaving nothing on screen.
pub const READY_LIMIT: Duration = Duration::from_secs(8);
/// A page lost again within this is not loaded a second time.
pub const LOSS_LIMIT: Duration = Duration::from_secs(60);
/// A window that did not go away is told once more.
pub const CLOSE_LIMIT: Duration = Duration::from_secs(5);
const FRAME_SETTLE: Duration = Duration::from_millis(300);

#[derive(Clone, Copy, Debug, Default)]
struct Timers {
    ready_by: [Option<Duration>; Role::ALL.len()],
    closed_by: [Option<Duration>; Role::ALL.len()],
    orders_frame: Option<Duration>,
    practice_frame: Option<Duration>,
}

pub struct Controller<N: Native> {
    native: N,
    registry: Registry,
    placer: Arc<Mutex<Placer>>,
    look: Look,
    /// Start again once the closing window is gone.
    again: [bool; Role::ALL.len()],
    timers: Timers,
    reloaded: [bool; Role::ALL.len()],
    /// When each window last lost its page.
    lost: [Option<Duration>; Role::ALL.len()],
    overlay: OverlayState,
    fitted: bool,
    practice_round: bool,
    overlay_covered: bool,
    /// The theme each window was last given.
    themed: [Option<ThemeKey>; Role::ALL.len()],
    /// The tracker's last frame, and its last normal one.
    orders_last: Option<Frame>,
    orders_normal: Option<Frame>,
    /// Practice's last frame, and its last normal one.
    practice_last: Option<Frame>,
    practice_normal: Option<Frame>,
    asking: bool,
    /// "Custom" was chosen before the setup page was up.
    size_asked: bool,
    /// What had the focus before the overlay's menu, until it has it back.
    prior: Option<PriorFocus>,
    /// Menus asked for that have not closed: a right click beside an open one
    /// asks for the next before the first is gone.
    menus: usize,
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

impl<N: Native> Controller<N> {
    pub fn new(native: N, placer: Arc<Mutex<Placer>>, look: Look) -> Self {
        let locked = lock(&placer).record().locked;
        let overlay = OverlayState {
            active: false,
            seq: 1,
            pinned: true,
            locked: locked && native.lock_available(),
            lock_available: native.lock_available(),
            place_available: native.backend().places(),
        };
        lock(&placer).set_look(look_key(&look));
        Controller {
            native,
            registry: Registry::default(),
            placer,
            look,
            again: [false; Role::ALL.len()],
            timers: Timers::default(),
            reloaded: [false; Role::ALL.len()],
            lost: [None; Role::ALL.len()],
            overlay,
            fitted: false,
            practice_round: false,
            overlay_covered: false,
            themed: [None; Role::ALL.len()],
            orders_last: None,
            orders_normal: None,
            practice_last: None,
            practice_normal: None,
            asking: false,
            size_asked: false,
            prior: None,
            menus: 0,
        }
    }

    pub fn native(&self) -> &N {
        &self.native
    }

    pub fn phase(&self, role: Role) -> Phase {
        self.registry.phase(role)
    }

    pub fn overlay(&self) -> OverlayState {
        self.overlay
    }

    pub fn menu_state(&self) -> MenuState {
        MenuState {
            locale: self.look.locale.as_str().into(),
            overlay: self.registry.life(Role::Overlay).is_some(),
            pinned: self.overlay.pinned,
            locked: self.overlay.locked,
            lock_available: self.overlay.lock_available,
            place_available: self.overlay.place_available,
            scale: self.look.scale,
        }
    }

    pub fn handle(&mut self, input: Input) -> HostResult<Reply> {
        let clicked = matches!(input, Input::Menu(_));
        let result = self.act(input);
        self.native.refresh_menus(&self.menu_state(), clicked);
        result
    }

    fn act(&mut self, input: Input) -> HostResult<Reply> {
        let done = |result: HostResult<()>| result.map(|()| Reply::Done);
        match input {
            Input::ShowSetup => done(self.open(Role::Setup)),
            Input::OpenOrders => done(self.open(Role::Orders)),
            Input::OpenPractice => done(self.open(Role::Practice)),
            Input::ClosePractice => done(self.close_practice()),
            Input::PracticeRound(active) => {
                if self.registry.life(Role::Practice).is_some() {
                    self.set_practice_round(active);
                }
                Ok(Reply::Done)
            }
            Input::StartOverlay => done(self.open(Role::Overlay)),
            Input::StopOverlay => done(self.stop_overlay()),
            Input::Ready(role) => self.ready(role).map(Reply::Ready),
            Input::PageLost(role, life, loss) => {
                if self.registry.life(role) == Some(life) {
                    self.page_lost(role, loss)?;
                }
                Ok(Reply::Done)
            }
            Input::Pin(pinned) => done(self.pin(pinned)),
            Input::Lock(locked) => done(self.set_lock(locked)),
            Input::ResetPosition => done(self.reset_position()),
            Input::Fit(fit) => self.fit(fit).map(Reply::Fitted),
            Input::SetRegion(region) => done(self.set_region(region)),
            Input::BeginDrag => done(self.begin_drag()),
            Input::Released => {
                self.release();
                Ok(Reply::Done)
            }
            Input::OpenMenu => {
                if self.registry.life(Role::Overlay).is_some() {
                    self.prior = self.native.prior_focus().or(self.prior);
                    self.menus += 1;
                    self.native.popup_menu(&self.menu_state());
                }
                Ok(Reply::Done)
            }
            Input::Menu(action) => {
                match action {
                    // The window it opens takes the focus.
                    Action::ShowSetup | Action::CustomSize | Action::OrderTracker => {
                        self.prior = None;
                    }
                    // First: when the overlay goes away with the focus, the
                    // system may give it to another window of this app.
                    _ => self.restore_focus(),
                }
                done(self.menu(action))
            }
            Input::MenuClosed => {
                self.menus = self.menus.saturating_sub(1);
                if self.menus == 0 {
                    self.restore_focus();
                }
                Ok(Reply::Done)
            }
            Input::Placement => done(self.adopt_placement()),
            Input::Look(look) => {
                self.set_look(look);
                Ok(Reply::Done)
            }
            Input::CloseRequested(role, life) => {
                if self.registry.life(role) == Some(life) {
                    self.close_requested(role)?;
                }
                Ok(Reply::Done)
            }
            Input::Destroyed(role) => done(self.destroyed(role)),
            Input::Resized(role, life) => {
                if self.registry.life(role) == Some(life) {
                    if role == Role::Orders {
                        self.timers.orders_frame = Some(self.native.now() + FRAME_SETTLE);
                    } else if role == Role::Practice {
                        self.timers.practice_frame = Some(self.native.now() + FRAME_SETTLE);
                    }
                }
                Ok(Reply::Done)
            }
            Input::SystemTheme => {
                if self.look.theme == ThemeKey::System {
                    self.dress();
                }
                Ok(Reply::Done)
            }
            Input::Displays => {
                self.read_monitors();
                if !self.place() {
                    // The same place, but the system may have moved the box
                    // off it while the displays changed.
                    let last = lock(&self.placer).applied_unless_held();
                    if let Some(last) = last.filter(|_| self.overlay.active) {
                        self.native.place(&last);
                    }
                }
                Ok(Reply::Done)
            }
            Input::Moved => Ok(Reply::Done),
            Input::DragEnded => {
                self.release();
                lock(&self.placer).end_drag();
                // A fit or a display change that waited for the pointer.
                self.place();
                done(self.save_edits())
            }
            Input::Answer(answer) => {
                self.asking = false;
                match answer {
                    CloseAnswer::Cancel => {}
                    // Never hidden: without a tray it would be out of reach.
                    CloseAnswer::KeepRunning => self.native.minimize(Role::Setup),
                    CloseAnswer::Quit => self.quit(),
                }
                Ok(Reply::Done)
            }
        }
    }

    // -- opening and closing

    fn open(&mut self, role: Role) -> HostResult<()> {
        match self.registry.begin(role)? {
            Begin::Create(life) => self.create(role, life),
            Begin::Exists => {
                if role != Role::Overlay {
                    self.native.raise(role);
                }
                Ok(())
            }
            Begin::Later => {
                self.again[role as usize] = true;
                Ok(())
            }
        }
    }

    fn create(&mut self, role: Role, life: u64) -> HostResult<()> {
        let i = role as usize;
        self.again[i] = false;
        self.reloaded[i] = false;
        self.timers.closed_by[i] = None;
        let screen = self.native.screen(role);
        let size = match role {
            Role::Setup => setup_size(&screen, DECORATION_GUESS),
            Role::Orders => orders_size(&screen, DECORATION_GUESS),
            Role::Practice => practice_window_size(&screen, DECORATION_GUESS),
            Role::Overlay => {
                self.fitted = false;
                lock(&self.placer).forget_window();
                let min = Size::new(OverlayFit::MIN.width, OverlayFit::MIN.height);
                (min, min)
            }
        };
        if let Err(error) = self.native.create(role, life, &self.look, size) {
            self.registry.gone(role);
            if role == Role::Overlay {
                self.publish(false);
            }
            if role == Role::Setup {
                self.fatal("the setup window could not be created", Some(&error));
            }
            return Err(ErrorCode::WindowFailed);
        }
        // The window is built with it.
        self.themed[i] = Some(self.look.theme);
        self.timers.ready_by[i] = Some(self.native.now() + READY_LIMIT);
        if role == Role::Overlay {
            // gtk-layer-shell may have refused this window.
            let backend = self.native.backend();
            lock(&self.placer).set_backend(backend);
            self.overlay.place_available = backend.places();
            self.overlay.lock_available = self.native.lock_available();
            self.overlay.locked = self.overlay.lock_available && lock(&self.placer).record().locked;
            self.read_monitors();
        }
        if role == Role::Orders {
            self.native.orders_opened(life);
            self.restore_orders();
        }
        if role == Role::Practice {
            self.restore_practice();
        }
        Ok(())
    }

    fn ready(&mut self, role: Role) -> HostResult<WindowReady> {
        let first = matches!(self.registry.phase(role), Phase::Creating(_));
        let incarnation = self.registry.ready(role)?;
        if first {
            if role == Role::Overlay {
                self.show_overlay();
            } else {
                self.timers.ready_by[role as usize] = None;
                self.dress_window(role);
                self.native.reveal(role);
            }
        } else {
            self.timers.ready_by[role as usize] = None;
            if role == Role::Overlay && self.overlay_covered {
                self.native.cover_overlay(true);
            }
        }
        self.show_size();
        Ok(WindowReady { role, incarnation })
    }

    /// Load it again, once: the window stays as it is, and everything the page
    /// shows is the host's. What cannot come back is closed instead of
    /// standing there with a time that is no longer true.
    fn page_lost(&mut self, role: Role, loss: PageLoss) -> HostResult<()> {
        let now = self.native.now();
        let last = self.lost[role as usize].replace(now);
        let again = last.is_some_and(|at| now.saturating_sub(at) < LOSS_LIMIT);
        if loss == PageLoss::Page && !again {
            if role == Role::Practice {
                self.set_practice_round(false);
            }
            if role == Role::Overlay {
                self.timers.ready_by[role as usize] = Some(now + READY_LIMIT);
            }
            self.native.reload(role);
            return Ok(());
        }
        if role == Role::Setup {
            self.fatal("the setup window stopped working", None);
            return Ok(());
        }
        // One browser draws every window.
        let stopped = match role == Role::Overlay || loss == PageLoss::Browser {
            true => self.stop_overlay(),
            false => Ok(()),
        };
        if role == Role::Orders {
            self.close_requested(role)?;
        } else if role == Role::Practice {
            self.close_practice()?;
        }
        stopped
    }

    /// The last message. Nothing may stand or start behind it: it waits for
    /// the user, and what is asked meanwhile is handled after it. Setup's own
    /// window stays, since the app would end with the last one.
    fn fatal(&mut self, message: &str, detail: Option<&str>) {
        self.registry.stop();
        for role in [Role::Overlay, Role::Orders, Role::Practice] {
            if let Err(error) = self.close_requested(role) {
                eprintln!("windows: {role:?} not closed: {error}");
            }
        }
        self.registry.close(Role::Setup);
        self.timers = Timers::default();
        self.native.fail(message, detail);
    }

    fn close(&mut self, role: Role) -> HostResult<()> {
        let i = role as usize;
        self.again[i] = false;
        let life = self.registry.life(role);
        if !self.registry.close(role) {
            return Ok(());
        }
        if role == Role::Orders {
            if let Some(life) = life {
                self.native.orders_closed(life);
            }
        }
        self.timers.ready_by[i] = None;
        self.timers.closed_by[i] = Some(self.native.now() + CLOSE_LIMIT);
        self.native.destroy(role)
    }

    fn close_requested(&mut self, role: Role) -> HostResult<()> {
        match role {
            Role::Overlay => self.stop_overlay(),
            Role::Orders => {
                self.note_orders_frame();
                self.close(role)
            }
            Role::Practice => self.close_practice(),
            Role::Setup if self.asking => Ok(()),
            Role::Setup if self.live() => {
                self.asking = true;
                self.native.ask_close(&self.look);
                Ok(())
            }
            Role::Setup => {
                self.quit();
                Ok(())
            }
        }
    }

    fn close_practice(&mut self) -> HostResult<()> {
        self.note_practice_frame();
        self.set_practice_round(false);
        let closed = self.close(Role::Practice);
        if !self.registry.stopped() {
            self.native.focus_if_visible(Role::Setup);
        }
        closed
    }

    fn set_practice_round(&mut self, active: bool) {
        if self.practice_round != active {
            self.practice_round = active;
            self.native.publish_practice_round(active);
            self.sync_overlay_cover();
        }
    }

    fn sync_overlay_cover(&mut self) {
        if self.registry.stopped() {
            self.overlay_covered = false;
            return;
        }
        let want = self.practice_round && self.overlay.active;
        if want == self.overlay_covered {
            return;
        }
        self.overlay_covered = want;
        if want {
            lock(&self.placer).end_drag();
            let _ = self.save_edits();
            self.native.cover_overlay(true);
        } else if self.overlay.active && self.registry.life(Role::Overlay).is_some() {
            let mut changed = false;
            if self.overlay.locked && self.native.set_locked(true).is_err() {
                self.overlay.locked = false;
                self.overlay.lock_available = false;
                changed = true;
            }
            if !self.overlay.pinned && self.native.set_pinned(false).is_err() {
                self.overlay.pinned = true;
                changed = true;
            }
            if changed {
                self.publish(self.overlay.active);
            }
            let last = lock(&self.placer).applied_unless_held();
            if let Some(last) = last {
                self.native.place(&last);
            }
            self.native.cover_overlay(false);
        }
    }

    /// Something the user would lose with the app.
    fn live(&self) -> bool {
        self.registry.life(Role::Practice).is_some()
            || self.registry.life(Role::Overlay).is_some()
            || self.registry.life(Role::Orders).is_some()
    }

    fn quit(&mut self) {
        self.registry.stop();
        self.native.exit();
    }

    fn destroyed(&mut self, role: Role) -> HostResult<()> {
        let i = role as usize;
        let phase = self.registry.gone(role);
        self.timers.ready_by[i] = None;
        self.timers.closed_by[i] = None;
        match role {
            Role::Overlay => {
                lock(&self.placer).finish();
                let _ = self.save_edits();
                self.fitted = false;
                self.overlay_covered = false;
                if phase != Phase::Absent {
                    self.publish(false);
                }
            }
            Role::Setup => {
                self.asking = false;
                // Nobody asked for this, and without Setup there is no way
                // back to a live overlay.
                if !matches!(phase, Phase::Closing(_)) && !self.registry.stopped() {
                    if self.live() {
                        return self.open(Role::Setup);
                    }
                    self.quit();
                }
            }
            Role::Orders => {
                if let Phase::Creating(life) | Phase::Ready(life) | Phase::Closing(life) = phase {
                    self.native.orders_closed(life);
                }
                self.timers.orders_frame = None;
            }
            Role::Practice => {
                self.set_practice_round(false);
                self.timers.practice_frame = None;
            }
        }
        if std::mem::take(&mut self.again[i]) {
            return self.open(role);
        }
        Ok(())
    }

    // -- the overlay

    fn stop_overlay(&mut self) -> HostResult<()> {
        lock(&self.placer).finish();
        let saved = self.save_edits();
        let was = self.overlay.active;
        self.overlay_covered = false;
        let closed = self.close(Role::Overlay);
        if was {
            self.publish(false);
        }
        closed.and(saved)
    }

    fn fit(&mut self, fit: OverlayFit) -> HostResult<FitAck> {
        if self.registry.life(Role::Overlay).is_none() {
            return Err(ErrorCode::StaleWindow);
        }
        let region_available = self.native.region_available();
        lock(&self.placer).set_fit(fit);
        self.fitted = true;
        if region_available {
            let _ = self.native.set_region(None);
        }
        self.place();
        self.show_overlay();
        let placed = lock(&self.placer)
            .applied_fit(region_available)
            .unwrap_or(FitAck {
                width: fit.width,
                height: fit.height,
                frame: None,
                region_available,
            });
        self.save_edits()?;
        Ok(placed)
    }

    fn set_region(&mut self, region: Option<OverlayRegion>) -> HostResult<()> {
        if self.registry.life(Role::Overlay).is_none() {
            return Err(ErrorCode::StaleWindow);
        }
        let computed = lock(&self.placer).set_region(region);
        if self.native.region_available() {
            if let Some(native_region) = computed {
                self.native.set_region(native_region)?;
            }
        }
        Ok(())
    }

    /// Up once the page has drawn and its box has its size, in either order.
    fn show_overlay(&mut self) {
        let ready = matches!(self.registry.phase(Role::Overlay), Phase::Ready(_));
        if self.overlay.active || !ready || !self.fitted {
            return;
        }
        self.timers.ready_by[Role::Overlay as usize] = None;
        // Before the first frame, so a locked overlay never takes a click.
        if self.overlay.locked && self.native.set_locked(true).is_err() {
            self.overlay.locked = false;
            self.overlay.lock_available = false;
        }
        if !self.overlay.pinned && self.native.set_pinned(false).is_err() {
            self.overlay.pinned = true;
        }
        // Moving the hidden window to a monitor of another scale made the
        // system resize it; a second placing there stays.
        let last = lock(&self.placer).applied_unless_held();
        if let Some(last) = last {
            self.native.place(&last);
        }
        if self.practice_round {
            self.overlay_covered = true;
            self.native.cover_overlay(true);
        } else {
            self.overlay_covered = false;
            self.native.reveal(Role::Overlay);
        }
        self.publish(true);
    }

    fn publish(&mut self, active: bool) {
        self.overlay.active = active;
        self.overlay.seq += 1;
        self.native.publish(self.overlay);
    }

    fn read_monitors(&mut self) {
        let monitors = self.native.monitors();
        lock(&self.placer).set_monitors(monitors);
    }

    /// True if the box was set.
    fn place(&mut self) -> bool {
        if !self.fitted || self.registry.life(Role::Overlay).is_none() {
            return false;
        }
        let (placed, frame) = {
            let mut placer = lock(&self.placer);
            let before = placer.applied_frame();
            let placed = placer.place();
            let after = placer.applied_frame();
            let frame = if placed.is_some() || after != before {
                after
            } else {
                None
            };
            (placed, frame)
        };
        if let Some(placed) = &placed {
            if self.native.region_available() {
                let _ = self.native.set_region(None);
            }
            self.native.place(placed);
        }
        if let Some(frame) = frame {
            self.native.publish_overlay_frame(frame);
        }
        placed.is_some()
    }

    fn pin(&mut self, pinned: bool) -> HostResult<()> {
        if self.overlay.pinned == pinned {
            return Ok(());
        }
        if self.registry.life(Role::Overlay).is_some() {
            self.native.set_pinned(pinned)?;
        }
        self.overlay.pinned = pinned;
        self.publish(self.overlay.active);
        Ok(())
    }

    fn set_lock(&mut self, locked: bool) -> HostResult<()> {
        if self.overlay.locked == locked {
            return Ok(());
        }
        if !self.overlay.lock_available {
            return Err(ErrorCode::Unsupported);
        }
        if self.registry.life(Role::Overlay).is_some() {
            self.native.set_locked(locked)?;
        }
        self.overlay.locked = locked;
        lock(&self.placer).set_locked(locked);
        self.publish(self.overlay.active);
        self.save_edits()
    }

    /// Bring the overlay to what the store holds. This thread makes every
    /// placement edit, so with its own stored first nothing of them is lost.
    fn adopt_placement(&mut self) -> HostResult<()> {
        let saved = self.save_edits();
        let Some(record) = self.native.stored_placement() else {
            return saved;
        };
        if record == *lock(&self.placer).record() {
            return saved;
        }
        let locked = record.locked && self.overlay.lock_available;
        lock(&self.placer).set_record(record);
        if locked != self.overlay.locked {
            if self.registry.life(Role::Overlay).is_some() {
                self.native.set_locked(locked)?;
            }
            self.overlay.locked = locked;
            self.publish(self.overlay.active);
        }
        self.place();
        // A place from an older version is converted by placing it.
        self.save_edits().and(saved)
    }

    fn reset_position(&mut self) -> HostResult<()> {
        if !lock(&self.placer).backend().places() {
            return Err(ErrorCode::Unsupported);
        }
        self.read_monitors();
        lock(&self.placer).reset();
        self.place();
        self.save_edits()
    }

    fn begin_drag(&mut self) -> HostResult<()> {
        if self.overlay.locked || !self.overlay.active {
            return Ok(());
        }
        lock(&self.placer).begin_drag();
        let started = self.native.begin_drag();
        if started.is_err() {
            lock(&self.placer).end_drag();
        }
        started
    }

    fn save_edits(&mut self) -> HostResult<()> {
        let edits = lock(&self.placer).take_edits();
        let mut result = Ok(());
        for edit in edits {
            // One that fails does not hold up the rest.
            result = self.native.save(edit).and(result);
        }
        result
    }

    /// The setup page's timer size, once there is a page to show it.
    fn show_size(&mut self) {
        if self.size_asked && matches!(self.registry.phase(Role::Setup), Phase::Ready(_)) {
            self.size_asked = false;
            self.native.show_size();
        }
    }

    /// The overlay keeps the focus after no press. While its menu is up the
    /// focus is the menu's, which gives it back itself.
    fn release(&mut self) {
        if self.prior.is_none() {
            self.prior = self.native.prior_focus();
            self.restore_focus();
        }
    }

    fn restore_focus(&mut self) {
        if let Some(prior) = self.prior.take() {
            self.native.restore_focus(prior);
        }
    }

    fn menu(&mut self, action: Action) -> HostResult<()> {
        match action {
            Action::ShowSetup => self.open(Role::Setup),
            Action::CustomSize => {
                self.open(Role::Setup)?;
                self.size_asked = true;
                self.show_size();
                Ok(())
            }
            Action::TogglePin => self.pin(!self.overlay.pinned),
            Action::ToggleLock => self.set_lock(!self.overlay.locked),
            Action::Size(percent) => self.native.set_scale(percent),
            Action::OrderTracker => self.open(Role::Orders),
            Action::ResetPosition => self.reset_position(),
            Action::StopOverlay => self.stop_overlay(),
            Action::Quit => {
                self.quit();
                Ok(())
            }
        }
    }

    // -- setup and the tracker

    fn set_look(&mut self, look: Look) {
        // The same change arrives once per window.
        if look.revision < self.look.revision || look == self.look {
            return;
        }
        let dress = look.theme != self.look.theme || look.locale != self.look.locale;
        self.look = look;
        lock(&self.placer).set_look(look_key(&self.look));
        if dress {
            self.dress();
        }
    }

    fn dress(&mut self) {
        for role in [Role::Setup, Role::Orders, Role::Practice] {
            if self.registry.life(role).is_some() {
                self.dress_window(role);
            }
        }
    }

    /// Sets the theme only when another was chosen: on Linux each set comes
    /// back as a theme change, which dresses the windows again.
    fn dress_window(&mut self, role: Role) {
        let theme = Some(self.look.theme);
        if std::mem::replace(&mut self.themed[role as usize], theme) != theme {
            self.native.set_theme(role, self.look.theme);
        }
        self.native.dress(role, &self.look);
    }

    /// The tracker opens where it was, on the monitor it was on: its normal
    /// bounds, then maximized.
    fn restore_orders(&mut self) {
        let Some(last) = self.orders_last else {
            return;
        };
        let displays = self.native.displays();
        if let Some((x, y, size, min)) = orders_place(&last, self.orders_normal.as_ref(), &displays)
        {
            // Lower the window-builder's primary-monitor min to the
            // destination display's clamped min BEFORE the resize/move, so
            // a smaller secondary monitor (for example 1920x1080 at 200%)
            // never forces the restored tracker off-screen.
            self.native.set_min_size(Role::Orders, min);
            self.native.move_to(Role::Orders, x, y, size);
        }
        if last.maximized {
            self.native.maximize(Role::Orders);
        }
    }

    fn note_orders_frame(&mut self) {
        self.timers.orders_frame = None;
        let Some(frame) = self.native.frame(Role::Orders) else {
            return;
        };
        self.orders_last = Some(frame);
        if !frame.maximized && !frame.fullscreen {
            self.orders_normal = Some(frame);
        }
    }

    /// Battle Practice opens where it was, on the monitor it was on, clamped
    /// to that display's work area.
    fn restore_practice(&mut self) {
        let Some(last) = self.practice_last else {
            return;
        };
        let displays = self.native.displays();
        if let Some((x, y, size, min)) =
            practice_place(&last, self.practice_normal.as_ref(), &displays)
        {
            self.native.set_min_size(Role::Practice, min);
            self.native.move_to(Role::Practice, x, y, size);
        }
        if last.maximized {
            self.native.maximize(Role::Practice);
        }
    }

    fn note_practice_frame(&mut self) {
        self.timers.practice_frame = None;
        let Some(frame) = self.native.frame(Role::Practice) else {
            return;
        };
        self.practice_last = Some(frame);
        if !frame.maximized && !frame.fullscreen {
            self.practice_normal = Some(frame);
        }
    }

    // -- time

    /// When [`Controller::tick`] has something to do.
    pub fn deadline(&self) -> Option<Duration> {
        self.timers
            .ready_by
            .into_iter()
            .chain(self.timers.closed_by)
            .chain([
                self.timers.orders_frame,
                self.timers.practice_frame,
                lock(&self.placer).due(),
            ])
            .flatten()
            .min()
    }

    pub fn tick(&mut self) {
        let now = self.native.now();
        lock(&self.placer).settle(now);
        let _ = self.save_edits();
        if self.timers.orders_frame.is_some_and(|at| at <= now) {
            self.note_orders_frame();
        }
        if self.timers.practice_frame.is_some_and(|at| at <= now) {
            self.note_practice_frame();
        }
        for role in Role::ALL {
            let i = role as usize;
            if self.timers.ready_by[i].is_some_and(|at| at <= now) {
                self.timers.ready_by[i] = None;
                self.not_ready(role);
            }
            if self.timers.closed_by[i].is_some_and(|at| at <= now) {
                self.timers.closed_by[i] = None;
                let _ = self.native.destroy(role);
            }
        }
        self.native.refresh_menus(&self.menu_state(), false);
    }

    /// The page did not come up in time.
    fn not_ready(&mut self, role: Role) {
        if role == Role::Overlay {
            let _ = self.close(role);
            self.publish(false);
            return;
        }
        self.dress_window(role);
        self.native.reveal(role);
        if !std::mem::replace(&mut self.reloaded[role as usize], true) {
            self.native.reload(role);
        }
    }
}

/// The same CSS box has another native size after either changes.
fn look_key(look: &Look) -> String {
    format!("{}@{}", look.font, look.scale)
}

// ------------------------------------------------------------------- port

struct Request {
    input: Input,
    reply: Option<SyncSender<HostResult<Reply>>>,
}

/// What the ports and the main thread reach without the controller.
struct Windows {
    requests: Sender<Request>,
    placer: Arc<Mutex<Placer>>,
    overlay: Arc<Mutex<OverlayState>>,
    overlay_covered: Arc<AtomicBool>,
    epoch: Instant,
    stopped: Arc<AtomicBool>,
    main: thread::ThreadId,
}

fn state(app: &AppHandle) -> HostResult<tauri::State<'_, Windows>> {
    app.try_state::<Windows>().ok_or(ErrorCode::NotReady)
}

fn post(app: &AppHandle, input: Input) {
    if let Ok(windows) = state(app) {
        // The controller is gone only at exit.
        let _ = windows.requests.send(Request { input, reply: None });
    }
}

/// Wait for the answer. On the main thread, which the controller itself may
/// be waiting for, only hand the request over.
fn call(app: &AppHandle, input: Input) -> HostResult<Reply> {
    let windows = state(app)?;
    if windows.stopped.load(Ordering::Acquire) {
        return Err(ErrorCode::NotReady);
    }
    let main = thread::current().id() == windows.main;
    let (reply, answer) = mpsc::sync_channel(1);
    windows
        .requests
        .send(Request {
            input,
            reply: (!main).then_some(reply),
        })
        .map_err(|_| ErrorCode::NotReady)?;
    if main {
        return Ok(Reply::Done);
    }
    answer.recv().map_err(|_| ErrorCode::NotReady)?
}

fn ask(app: &AppHandle, input: Input) -> HostResult<()> {
    call(app, input).map(drop)
}

pub fn init(app: &AppHandle) -> HostResult<()> {
    let look = settings::snapshot(app)
        .map(|s| Look::from(&s))
        .unwrap_or_default();
    let placer = Arc::new(Mutex::new(Placer::new(
        platform::overlay_backend(),
        stored_placement(app),
    )));
    let overlay = Arc::new(Mutex::new(OverlayState::default()));
    let overlay_covered = Arc::new(AtomicBool::new(false));
    let stopped = Arc::new(AtomicBool::new(false));
    let epoch = Instant::now();
    let (requests, inbox) = mpsc::channel();
    let native = Desktop {
        app: app.clone(),
        epoch,
        overlay: overlay.clone(),
        overlay_covered: overlay_covered.clone(),
    };
    let controller = Controller::new(native, placer.clone(), look);
    *lock(&overlay) = controller.overlay();
    app.manage(Windows {
        requests,
        placer,
        overlay,
        overlay_covered,
        epoch,
        stopped: stopped.clone(),
        main: thread::current().id(),
    });

    thread::Builder::new()
        .name("windows".into())
        .spawn(move || serve(controller, &inbox, &stopped))
        .map(drop)
        .map_err(|_| ErrorCode::Internal)
}

fn serve(mut controller: Controller<Desktop>, inbox: &Receiver<Request>, stopped: &AtomicBool) {
    loop {
        let wait = controller.deadline().map_or(Duration::MAX, |at| {
            at.saturating_sub(controller.native().now())
        });
        let request = match inbox.recv_timeout(wait) {
            Ok(request) => Some(request),
            Err(RecvTimeoutError::Timeout) => None,
            Err(RecvTimeoutError::Disconnected) => return,
        };
        // Exit has begun: the main loop no longer answers native calls.
        if stopped.load(Ordering::Acquire) {
            return;
        }
        let Some(Request { input, reply }) = request else {
            controller.tick();
            continue;
        };
        let what = format!("{input:?}");
        let result = controller.handle(input);
        match (reply, result) {
            (Some(reply), result) => drop(reply.send(result)),
            (None, Err(error)) => eprintln!("windows: {what}: {error}"),
            (None, Ok(_)) => {}
        }
        // Inputs may keep coming faster than a deadline waits.
        if controller
            .deadline()
            .is_some_and(|at| at <= controller.native().now())
        {
            controller.tick();
        }
    }
}

/// Flush the overlay's placement and stop taking requests. The main loop has
/// ended by now: the windows go with the process.
pub fn shutdown(app: &AppHandle) {
    let Ok(windows) = state(app) else { return };
    if windows.stopped.swap(true, Ordering::AcqRel) {
        return;
    }
    let edits = {
        let mut placer = lock(&windows.placer);
        placer.finish();
        placer.take_edits()
    };
    for edit in edits {
        if let Err(error) = save_placement(app, edit) {
            eprintln!("overlay position: {error}");
        }
    }
    platform::set_fine_timer(false);
}

/// Sees every event of the main loop first.
pub fn on_run_event(app: &AppHandle, event: &RunEvent) {
    // Tauri has freed the label by now, so the next life can be built.
    if let RunEvent::WindowEvent {
        label,
        event: WindowEvent::Destroyed,
        ..
    } = event
    {
        if let Some(role) = Role::from_label(label) {
            post(app, Input::Destroyed(role));
        }
    }
}

/// Create or raise the setup window. Also called for a second launch, which
/// can arrive while this one is still starting.
pub fn show_setup(app: &AppHandle) -> HostResult<()> {
    if state(app).is_err() {
        // Startup is about to show it anyway.
        return Ok(());
    }
    ask(app, Input::ShowSetup)
}

pub fn open_orders(app: &AppHandle) -> HostResult<()> {
    ask(app, Input::OpenOrders)
}

pub fn open_practice(app: &AppHandle) -> HostResult<()> {
    ask(app, Input::OpenPractice)
}

pub fn close_practice(app: &AppHandle) -> HostResult<()> {
    ask(app, Input::ClosePractice)
}

pub fn set_practice_round(app: &AppHandle, active: bool) -> HostResult<()> {
    ask(app, Input::PracticeRound(active))
}

/// The page has drawn: the window may be shown.
pub fn ready(app: &AppHandle, role: Role) -> HostResult<WindowReady> {
    match call(app, Input::Ready(role))? {
        Reply::Ready(ready) => Ok(ready),
        _ => Err(ErrorCode::Internal),
    }
}

/// The page's own visibility: the setup screen's 2 s status heartbeat runs
/// only while it is visible.
pub fn set_visible(app: &AppHandle, role: Role, visible: bool) -> HostResult<()> {
    state(app)?;
    if role == Role::Setup {
        let _ = sync_driver::watch_status(app, visible);
    }
    Ok(())
}

/// Forward a committed theme, locale, scale or font change from the settings
/// store to the window controller.
pub fn look_changed(app: &AppHandle, snapshot: &SettingsSnapshot) {
    post(app, Input::Look(Look::from(snapshot)));
}

/// The stored place or lock changed other than by the windows' own edit, or
/// may have.
pub fn placement_changed(app: &AppHandle) {
    post(app, Input::Placement);
}

pub fn start_overlay(app: &AppHandle) -> HostResult<()> {
    ask(app, Input::StartOverlay)
}

pub fn stop_overlay(app: &AppHandle) -> HostResult<()> {
    ask(app, Input::StopOverlay)
}

pub fn overlay_state(app: &AppHandle) -> HostResult<OverlayState> {
    Ok(*lock(&state(app)?.overlay))
}

pub fn overlay_covered(app: &AppHandle) -> HostResult<bool> {
    Ok(state(app)?.overlay_covered.load(Ordering::Acquire))
}

/// Topmost or not; never changes the lock.
pub fn set_pinned(app: &AppHandle, pinned: bool) -> HostResult<()> {
    ask(app, Input::Pin(pinned))
}

/// Locked: no drag, and clicks reach the game.
pub fn set_locked(app: &AppHandle, locked: bool) -> HostResult<()> {
    ask(app, Input::Lock(locked))
}

pub fn reset_position(app: &AppHandle) -> HostResult<()> {
    ask(app, Input::ResetPosition)
}

pub fn fit_overlay(app: &AppHandle, fit: OverlayFit) -> HostResult<FitAck> {
    match call(app, Input::Fit(fit))? {
        Reply::Fitted(ack) => Ok(ack),
        _ => Err(ErrorCode::Internal),
    }
}

pub fn set_overlay_region(app: &AppHandle, region: Option<OverlayRegion>) -> HostResult<()> {
    ask(app, Input::SetRegion(region))
}

pub fn begin_overlay_drag(app: &AppHandle) -> HostResult<()> {
    ask(app, Input::BeginDrag)
}

pub fn overlay_released(app: &AppHandle) -> HostResult<()> {
    ask(app, Input::Released)
}

pub fn open_overlay_menu(app: &AppHandle) -> HostResult<()> {
    ask(app, Input::OpenMenu)
}

/// A row of the overlay's menu or the tray was chosen.
pub fn menu_action(app: &AppHandle, action: Action) {
    post(app, Input::Menu(action));
}

pub fn placement_from_settings(stored: settings::Placement) -> PlacementRecord {
    let positions = stored
        .places
        .into_iter()
        .map(|(key, place)| {
            (
                key,
                Spot {
                    x: place.x,
                    y: place.y,
                    work_area: place.work_area.map(|[x, y, w, h]| {
                        Rect::new(
                            x.round() as i32,
                            y.round() as i32,
                            w.round() as i32,
                            h.round() as i32,
                        )
                    }),
                    scale: place.scale,
                },
            )
        })
        .collect();
    PlacementRecord {
        monitor: stored.monitor,
        positions,
        locked: stored.locked,
        legacy: stored.legacy.map(|l| PlacementLegacy {
            mode: l.mode,
            x: l.x,
            y: l.y,
        }),
    }
}

fn placement_edit_to_settings(edit: PlacementEdit) -> settings::PlacementEdit {
    match edit {
        PlacementEdit::Move { monitor, spot } => settings::PlacementEdit::Move {
            monitor,
            place: settings::Place {
                x: spot.x,
                y: spot.y,
                work_area: spot.work_area.map(|r| {
                    [
                        f64::from(r.x),
                        f64::from(r.y),
                        f64::from(r.w),
                        f64::from(r.h),
                    ]
                }),
                scale: spot.scale,
            },
        },
        PlacementEdit::Reset { monitor } => settings::PlacementEdit::Reset { monitor },
        PlacementEdit::Lock(locked) => settings::PlacementEdit::Lock(locked),
    }
}

fn stored_placement(app: &AppHandle) -> PlacementRecord {
    settings::stored(app)
        .map(|s| placement_from_settings(s.placement))
        .unwrap_or_default()
}

fn save_placement(app: &AppHandle, edit: PlacementEdit) -> HostResult<()> {
    settings::save_placement(app, placement_edit_to_settings(edit))
}

// ---------------------------------------------------------------- desktop

/// [`Native`] on Tauri.
struct Desktop {
    app: AppHandle,
    epoch: Instant,
    overlay: Arc<Mutex<OverlayState>>,
    overlay_covered: Arc<AtomicBool>,
}

/// The message that ends the app, with what the system said. `browser` is
/// whether there is one to draw the pages with: Windows may be without.
pub fn failure_text(message: &str, detail: Option<&str>, browser: bool) -> String {
    let mut text = message.to_owned();
    if let Some(detail) = detail {
        text += &format!(": {detail}");
    }
    if !browser {
        text += "\n\nMicrosoft Edge WebView2 Runtime is missing. Install it from \
                 https://developer.microsoft.com/microsoft-edge/webview2/";
    }
    text
}

/// The page colour before the page (`--bg` in `ui/src/styles/tokens.css`).
const GROUND_DARK: Color = Color(0x07, 0x0e, 0x22, 0xff);
const GROUND_LIGHT: Color = Color(0xed, 0xf4, 0xfe, 0xff);

fn is_dark(theme: ThemeKey) -> bool {
    match theme {
        ThemeKey::Dark => true,
        ThemeKey::Light => false,
        ThemeKey::System => platform::system_prefers_dark(),
    }
}

/// The page's address and the seed its first paint reads, so the page's first
/// frame has the native ground's colour. A page with words also learns its
/// language here, before the host answers it; the overlay draws digits only.
pub fn first_paint(role: Role, dark: bool, locale: LocaleTag) -> (String, String) {
    let theme = if dark { "dark" } else { "light" };
    let locale = match role {
        Role::Overlay => String::new(),
        Role::Setup | Role::Orders | Role::Practice => format!("&locale={}", locale.as_str()),
    };
    (
        format!("{}?theme={theme}{locale}", role.page()),
        format!("Object.defineProperty(window, \"__NANAHO_THEME__\", {{ value: \"{theme}\" }});"),
    )
}

/// The pages are the app's own; nothing else may load in their windows.
pub fn is_own_page(url: &tauri::Url) -> bool {
    match url.scheme() {
        "tauri" => url.host_str() == Some("localhost"),
        "http" | "https" => url.host_str() == Some("tauri.localhost") && url.port().is_none(),
        _ => false,
    }
}

/// What a window may navigate to: the app's own pages and, in Practice, the
/// page's own `blob:` addresses. WebKitGTK asks this for a `<a download>` click
/// too (the practice export). Only the app's own origin can make such an
/// address, and it names that origin, so nothing from outside passes.
pub fn may_navigate(role: Role, url: &tauri::Url) -> bool {
    if url.scheme() != "blob" {
        return is_own_page(url);
    }
    role == Role::Practice
        && url
            .path()
            .parse()
            .is_ok_and(|made_by| is_own_page(&made_by))
}

/// A system monitor in physical px of the desktop.
fn display(monitor: &tauri::Monitor) -> Monitor {
    let (at, size, work) = (monitor.position(), monitor.size(), monitor.work_area());
    let rect = |at: &PhysicalPosition<i32>, size: &tauri::PhysicalSize<u32>| {
        let len = |v: u32| i32::try_from(v).unwrap_or(i32::MAX);
        Rect::new(at.x, at.y, len(size.width), len(size.height))
    };
    Monitor {
        key: monitor.name().cloned().unwrap_or_default(),
        area: rect(at, size),
        work: rect(&work.position, &work.size),
        scale: monitor.scale_factor(),
        primary: false,
    }
}

impl Desktop {
    fn window(&self, role: Role) -> Option<WebviewWindow> {
        self.app.get_webview_window(role.label())
    }

    fn overlay_window(&self) -> HostResult<WebviewWindow> {
        self.window(Role::Overlay).ok_or(ErrorCode::StaleWindow)
    }

    fn title(&self, role: Role, look: &Look) -> String {
        let text = match role {
            Role::Orders => MenuText::OrdersTitle,
            Role::Practice => MenuText::PracticeTitle,
            _ => MenuText::SetupTitle,
        };
        let title = menu_text(look.locale.as_str(), text);
        match platform::system_draws(title) {
            true => title,
            false => menu_text("en", text),
        }
        .to_owned()
    }

    fn build(
        &self,
        role: Role,
        life: u64,
        look: &Look,
        (size, min): (Size, Size),
    ) -> tauri::Result<WebviewWindow> {
        let dark = is_dark(look.theme);
        let (page, seed) = first_paint(role, dark, look.locale);
        let builder =
            WebviewWindowBuilder::new(&self.app, role.label(), WebviewUrl::App(page.into()))
                .title(self.title(role, look))
                .inner_size(size.w, size.h)
                .on_navigation(move |url| may_navigate(role, url))
                .on_new_window(|_, _| tauri::webview::NewWindowResponse::Deny)
                .browser_accelerator_keys(false)
                .zoom_hotkeys_enabled(false)
                .disable_drag_drop_handler();
        // Every window needs the same arguments: they share one browser. The
        // first is wry's own default, which setting any argument replaces.
        #[cfg(target_os = "windows")]
        let builder = builder.additional_browser_args(
            "--disable-features=msWebOOUI,msPdfOOUI,msSmartScreenProtection \
             --autoplay-policy=no-user-gesture-required",
        );
        let builder = match role {
            Role::Overlay => overlay_options(builder),
            _ => builder
                .initialization_script(seed)
                .min_inner_size(min.w, min.h)
                .center()
                .theme(explicit_theme(look.theme))
                .background_color(if dark { GROUND_DARK } else { GROUND_LIGHT })
                // Mutter keeps a window that was mapped, withdrawn and mapped
                // again iconic, so on Linux it opens at once on the ground.
                .visible(cfg!(target_os = "linux")),
        };
        commands::expect_incarnation(role, life);
        let window = builder.build()?;
        commands::stamp_incarnation(&window, role);
        let app = self.app.clone();
        platform::prepare_page(&window, role, move |loss| {
            post(&app, Input::PageLost(role, life, loss));
        });
        let app = self.app.clone();
        window.on_window_event(move |event| match event {
            WindowEvent::CloseRequested { api, .. } => {
                api.prevent_close();
                post(&app, Input::CloseRequested(role, life));
            }
            WindowEvent::Resized(_) | WindowEvent::Moved(_)
                if matches!(role, Role::Orders | Role::Practice) =>
            {
                post(&app, Input::Resized(role, life));
            }
            WindowEvent::ThemeChanged(_) if role != Role::Overlay => {
                post(&app, Input::SystemTheme);
            }
            WindowEvent::ScaleFactorChanged { .. } if role == Role::Overlay => {
                post(&app, Input::Displays);
            }
            _ => {}
        });
        Ok(window)
    }
}

/// `focusable(false)` is what keeps the game focused: on Windows only it sets
/// `WS_EX_NOACTIVATE`. Always transparent, so an opacity edit never needs
/// another window.
fn overlay_options<'a>(
    builder: WebviewWindowBuilder<'a, tauri::Wry, AppHandle>,
) -> WebviewWindowBuilder<'a, tauri::Wry, AppHandle> {
    #[cfg(not(target_os = "macos"))]
    let builder = builder.transparent(true);
    builder
        .decorations(false)
        .always_on_top(true)
        .skip_taskbar(true)
        .focused(false)
        .focusable(false)
        .visible(false)
        .resizable(false)
        .shadow(false)
}

fn explicit_theme(theme: ThemeKey) -> Option<Theme> {
    match theme {
        ThemeKey::Dark => Some(Theme::Dark),
        ThemeKey::Light => Some(Theme::Light),
        ThemeKey::System => None,
    }
}

fn log<T>(what: &str, result: tauri::Result<T>) -> Option<T> {
    result
        .map_err(|error| eprintln!("windows: {what}: {error}"))
        .ok()
}

/// Stdout marker for a visible overlay.
const OVERLAY_STARTED: &str = "OVERLAY_STARTED";

/// Wait for visibility before emitting the marker. GTK queues the show
/// request and can return before the overlay appears.
fn report_overlay_shown(window: WebviewWindow) {
    const LOOK_EVERY: Duration = Duration::from_millis(10);
    const GIVE_UP: Duration = Duration::from_secs(5);
    if !sync_driver::qa_stdio_enabled() {
        return;
    }
    let _ = thread::Builder::new()
        .name("overlay-shown".into())
        .spawn(move || {
            let visible = || window.is_visible().map_err(drop);
            if wait_until_shown(visible, LOOK_EVERY, GIVE_UP) {
                sync_driver::emit_qa(OVERLAY_STARTED);
            }
        });
}

/// False if the window is gone or never shows.
fn wait_until_shown(
    visible: impl Fn() -> Result<bool, ()>,
    every: Duration,
    limit: Duration,
) -> bool {
    let start = Instant::now();
    loop {
        match visible() {
            Ok(true) => return true,
            Ok(false) if start.elapsed() < limit => thread::sleep(every),
            _ => return false,
        }
    }
}

impl Native for Desktop {
    fn now(&self) -> Duration {
        self.epoch.elapsed()
    }

    fn create(&self, role: Role, life: u64, look: &Look, size: (Size, Size)) -> Result<(), String> {
        let failed = |error: tauri::Error| {
            eprintln!("windows: {role:?} not created: {error}");
            error.to_string()
        };
        if role != Role::Overlay {
            self.build(role, life, look, size).map_err(failed)?;
            return Ok(());
        }
        platform::before_overlay(&self.app).map_err(|error| error.to_string())?;
        let built = self.build(role, life, look, size).map_err(failed);
        let window = match built {
            Ok(window) => window,
            Err(error) => {
                platform::abandon_overlay(&self.app);
                return Err(error);
            }
        };
        let app = self.app.clone();
        let attached =
            platform::attach_overlay(&window, Arc::new(move |event| native_event(&app, event)));
        if attached.is_err() {
            let _ = window.destroy();
        }
        attached.map_err(|error| error.to_string())
    }

    fn reveal(&self, role: Role) {
        let Some(window) = self.window(role) else {
            return;
        };
        if role == Role::Overlay {
            self.overlay_covered.store(false, Ordering::Release);
            if let Err(error) = platform::show_overlay(&window) {
                eprintln!("overlay: not shown: {error}");
            } else {
                report_overlay_shown(window);
            }
            return;
        }
        log("show", window.show());
        log("focus", window.set_focus());
        if role == Role::Setup {
            let _ = sync_driver::watch_status(&self.app, true);
        }
    }

    fn raise(&self, role: Role) {
        let Some(window) = self.window(role) else {
            return;
        };
        if compositor_places(platform::overlay_backend()) {
            // Such a window never hears that it is minimised, and has no way
            // to ask back. A window shown anew is never minimised.
            if !window.is_focused().unwrap_or(false) {
                log("hide", window.hide());
            }
        } else if platform::raise_window(&window) {
            if role == Role::Setup {
                let _ = sync_driver::watch_status(&self.app, true);
            }
            return;
        } else if window.is_minimized().unwrap_or(false) {
            log("unminimize", window.unminimize());
        }
        self.reveal(role);
    }

    fn focus_if_visible(&self, role: Role) {
        let Some(window) = self.window(role) else {
            return;
        };
        if window.is_visible().unwrap_or(false) && !window.is_minimized().unwrap_or(false) {
            log("focus", window.set_focus());
        }
    }

    fn minimize(&self, role: Role) {
        if let Some(window) = self.window(role) {
            log("minimize", window.minimize());
        }
        if role == Role::Setup {
            let _ = sync_driver::watch_status(&self.app, false);
        }
    }

    fn maximize(&self, role: Role) {
        if let Some(window) = self.window(role) {
            log("maximize", window.maximize());
        }
    }

    fn reload(&self, role: Role) {
        if let Some(window) = self.window(role) {
            log("reload", window.reload());
        }
    }

    fn destroy(&self, role: Role) -> HostResult<()> {
        if role == Role::Setup {
            let _ = sync_driver::watch_status(&self.app, false);
        }
        match self.window(role) {
            Some(window) => window.destroy().map_err(|_| ErrorCode::WindowFailed),
            None => Ok(()),
        }
    }

    fn set_theme(&self, role: Role, theme: ThemeKey) {
        if let Some(window) = self.window(role) {
            log("theme", window.set_theme(explicit_theme(theme)));
        }
    }

    fn dress(&self, role: Role, look: &Look) {
        let Some(window) = self.window(role) else {
            return;
        };
        let dark = is_dark(look.theme);
        log("title", window.set_title(&self.title(role, look)));
        let ground = if dark { GROUND_DARK } else { GROUND_LIGHT };
        log("ground", window.set_background_color(Some(ground)));
        platform::set_dark_frame(&window, dark);
    }

    fn frame(&self, role: Role) -> Option<Frame> {
        let window = self.window(role)?;
        // A minimized window reports a place off every monitor.
        if window.is_minimized().unwrap_or(false) {
            return None;
        }
        let scale = window.scale_factor().ok()?;
        let at = window.outer_position().ok()?.to_logical::<f64>(scale);
        let inner = window.inner_size().ok()?.to_logical::<f64>(scale);
        let outer = window.outer_size().ok()?.to_logical::<f64>(scale);
        Some(Frame {
            x: at.x,
            y: at.y,
            size: Size::new(inner.width, inner.height),
            decoration: Size::new(
                (outer.width - inner.width).max(0.0),
                (outer.height - inner.height).max(0.0),
            ),
            maximized: window.is_maximized().unwrap_or(false),
            fullscreen: window.is_fullscreen().unwrap_or(false),
            scale,
        })
    }

    fn screen(&self, role: Role) -> Screen {
        let monitor = self
            .window(role)
            .and_then(|window| window.current_monitor().ok().flatten())
            .or_else(|| self.app.primary_monitor().ok().flatten())
            .or_else(|| self.app.available_monitors().ok()?.into_iter().next());
        monitor.map_or_else(Screen::default, |monitor| Screen::of(&display(&monitor)))
    }

    fn set_min_size(&self, role: Role, min: Size) {
        if let Some(window) = self.window(role) {
            log(
                "min_size",
                window.set_min_size(Some(LogicalSize::new(min.w, min.h))),
            );
        }
    }

    fn displays(&self) -> Vec<Monitor> {
        let primary = self.app.primary_monitor().ok().flatten();
        let primary = primary.map(|monitor| *monitor.position());
        let monitors = self.app.available_monitors().unwrap_or_default();
        monitors
            .iter()
            .map(|monitor| Monitor {
                primary: Some(*monitor.position()) == primary,
                ..display(monitor)
            })
            .collect()
    }

    fn move_to(&self, role: Role, x: i32, y: i32, size: Size) {
        let Some(window) = self.window(role) else {
            return;
        };
        let at = PhysicalPosition::new(x, y);
        // There first, so the size is taken in that monitor's scale; then again,
        // since a change of scale may have moved the window.
        log("position", window.set_position(at));
        log("size", window.set_size(LogicalSize::new(size.w, size.h)));
        log("position", window.set_position(at));
    }

    fn backend(&self) -> Backend {
        platform::overlay_backend()
    }

    fn lock_available(&self) -> bool {
        platform::lock_available()
    }

    fn region_available(&self) -> bool {
        platform::region_available()
    }

    fn monitors(&self) -> Vec<Monitor> {
        platform::monitors(&self.app)
    }

    fn place(&self, placed: &Placed) {
        if let Ok(window) = self.overlay_window() {
            platform::place_overlay(&window, placed);
        }
    }

    fn set_region(&self, region: Option<Region>) -> HostResult<()> {
        platform::set_overlay_region(&self.overlay_window()?, region)
    }

    fn publish_overlay_frame(&self, frame: OverlayFrame) {
        if let Err(error) = events::push(&self.app, Push::OverlayFrameChanged(frame)) {
            eprintln!("overlay frame: {error}");
        }
    }

    fn set_pinned(&self, pinned: bool) -> HostResult<()> {
        platform::set_pinned(&self.overlay_window()?, pinned)
    }

    fn set_locked(&self, locked: bool) -> HostResult<()> {
        platform::set_passthrough(&self.overlay_window()?, locked)
    }

    fn begin_drag(&self) -> HostResult<()> {
        platform::begin_drag(&self.overlay_window()?)
    }

    fn prior_focus(&self) -> Option<PriorFocus> {
        platform::prior_focus(&self.overlay_window().ok()?)
    }

    fn popup_menu(&self, state: &MenuState) {
        let Ok(window) = self.overlay_window() else {
            return post(&self.app, Input::MenuClosed);
        };
        let (app, state) = (self.app.clone(), state.clone());
        // On Windows this returns only when the menu closes.
        let shown = thread::Builder::new()
            .name("overlay-menu".into())
            .spawn(move || {
                if !platform::open_menu(&app, &window, menu::rows(&state, false)) {
                    let _ = menu::popup(&app, &window, &menu::rows(&state, false));
                }
                // The chosen action is in the main loop's queue by now. Going
                // through it too puts this after that action.
                let done = app.clone();
                let _ = app.run_on_main_thread(move || post(&done, Input::MenuClosed));
            });
        if let Err(error) = shown {
            eprintln!("overlay menu: {error}");
            post(&self.app, Input::MenuClosed);
        }
    }

    fn restore_focus(&self, prior: PriorFocus) {
        if let Ok(window) = self.overlay_window() {
            platform::restore_focus(&window, prior);
        }
    }

    fn publish(&self, state: OverlayState) {
        *lock(&self.overlay) = state;
        if !state.active {
            self.overlay_covered.store(false, Ordering::Release);
        }
        platform::set_fine_timer(state.active);
        if let Err(error) = events::push(&self.app, Push::OverlayStateChanged(state)) {
            eprintln!("overlay state: {error}");
        }
    }

    fn publish_practice_round(&self, active: bool) {
        if let Err(error) = events::push(
            &self.app,
            Push::PracticeRoundChanged(PracticeRoundState { active }),
        ) {
            eprintln!("practice round: {error}");
        }
    }

    fn cover_overlay(&self, covered: bool) {
        self.overlay_covered.store(covered, Ordering::Release);
        if let Err(error) = events::push(
            &self.app,
            Push::OverlayCoveredChanged(crate::dto::OverlayCoveredState { covered }),
        ) {
            eprintln!("overlay cover: {error}");
        }
        if let Ok(window) = self.overlay_window() {
            if covered {
                platform::hide_overlay(&window);
            } else if let Err(error) = platform::show_overlay(&window) {
                eprintln!("show overlay: {error}");
            }
        }
    }

    fn show_size(&self) {
        if let Err(error) = events::push(&self.app, Push::TimerSizeAsked) {
            eprintln!("timer size: {error}");
        }
    }

    fn refresh_menus(&self, state: &MenuState, force: bool) {
        menu::refresh(&self.app, state, force);
    }

    fn save(&self, edit: PlacementEdit) -> HostResult<()> {
        save_placement(&self.app, edit)
    }

    fn stored_placement(&self) -> Option<PlacementRecord> {
        let stored = settings::stored(&self.app).ok()?;
        Some(placement_from_settings(stored.placement))
    }

    fn set_scale(&self, percent: u32) -> HostResult<()> {
        let patch = Patch::OverlayScale(f64::from(percent));
        settings::apply(&self.app, patch, Commit::Store).map(drop)
    }

    fn ask_close(&self, look: &Look) {
        let app = self.app.clone();
        let texts = menu::close_texts(look.locale.as_str());
        let unsaved = settings::persistence(&self.app).is_ok_and(|p| p.unsaved);
        let window = self.window(Role::Setup);
        let title = self.title(Role::Setup, look);
        let asked = thread::Builder::new()
            .name("close-question".into())
            .spawn(move || {
                let answer = platform::ask_close(&app, window.as_ref(), &title, &texts, unsaved);
                post(&app, Input::Answer(answer));
            });
        if asked.is_err() {
            post(&self.app, Input::Answer(CloseAnswer::Cancel));
        }
    }

    fn exit(&self) {
        self.app.exit(0);
    }

    fn fail(&self, message: &str, detail: Option<&str>) {
        let browser = tauri::webview_version().is_ok();
        platform::report_fatal(&failure_text(message, detail, browser));
        self.app.exit(1);
    }

    fn orders_opened(&self, life: u64) {
        let _ = orders::opened(&self.app, life);
    }

    fn orders_closed(&self, life: u64) {
        let _ = orders::closed(&self.app, life);
    }
}

/// From the platform, on the main thread.
fn native_event(app: &AppHandle, event: NativeEvent) {
    match event {
        NativeEvent::Displays => post(app, Input::Displays),
        NativeEvent::DragStarted => {
            if let Ok(windows) = state(app) {
                lock(&windows.placer).begin_drag();
            }
        }
        NativeEvent::Moved { left, top } => {
            let Ok(windows) = state(app) else { return };
            let now = windows.epoch.elapsed();
            let counts = lock(&windows.placer).moved(left, top, now);
            if counts {
                post(app, Input::Moved);
            }
        }
        NativeEvent::DragEnded => post(app, Input::DragEnded),
    }
}

#[cfg(test)]
mod qa_marker_tests {
    use std::cell::Cell;

    use super::*;

    #[test]
    fn the_overlay_has_started_once_it_is_visible() {
        let looks = Cell::new(0);
        let third = || {
            looks.set(looks.get() + 1);
            Ok(looks.get() == 3)
        };
        let (every, limit) = (Duration::ZERO, Duration::from_secs(5));
        assert!(wait_until_shown(third, every, limit));
        assert_eq!(looks.get(), 3);
        // Never shown, or closed meanwhile: no marker.
        assert!(!wait_until_shown(|| Ok(false), every, Duration::ZERO));
        assert!(!wait_until_shown(|| Err(()), every, limit));
        assert_eq!(OVERLAY_STARTED, "OVERLAY_STARTED");
    }
}

#[cfg(test)]
mod placement_bridge_tests {
    use super::*;

    #[test]
    fn placement_round_trips_between_settings_and_placer() {
        let mut stored = settings::Placement {
            monitor: Some("win32:display-1".to_owned()),
            locked: true,
            legacy: Some(settings::LegacyPosition {
                mode: "x11".to_owned(),
                x: 40,
                y: 20,
            }),
            ..settings::Placement::default()
        };
        let edit = PlacementEdit::Move {
            monitor: "win32:display-1".to_owned(),
            spot: Spot {
                x: 320.5,
                y: 12.0,
                work_area: Some(Rect::new(0, 0, 1920, 1040)),
                scale: Some(1.25),
            },
        };
        match placement_edit_to_settings(edit) {
            settings::PlacementEdit::Move { monitor, place } => {
                stored.places.insert(monitor, place);
            }
            other => panic!("unexpected edit: {other:?}"),
        }
        let record = placement_from_settings(stored);
        assert_eq!(record.monitor.as_deref(), Some("win32:display-1"));
        assert!(record.locked);
        assert_eq!(
            record.legacy,
            Some(PlacementLegacy {
                mode: "x11".to_owned(),
                x: 40,
                y: 20,
            })
        );
        let spot = record.positions.get("win32:display-1").expect("spot");
        assert_eq!(spot.x, 320.5);
        assert_eq!(spot.y, 12.0);
        assert_eq!(spot.work_area, Some(Rect::new(0, 0, 1920, 1040)));
        assert_eq!(spot.scale, Some(1.25));
    }
}
