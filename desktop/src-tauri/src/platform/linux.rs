//! Linux: GTK, layer-shell and X11. The decisions come first and need no
//! toolkit; `native` applies them.

use std::{
    collections::BTreeMap,
    ffi::{OsStr, OsString},
    io::{self, Read, Write},
    os::unix::{ffi::OsStrExt, net::UnixStream},
    path::{Path, PathBuf},
    time::Duration,
};

use crate::{
    dto::Role,
    placement::{Backend, Placed, Rect},
    platform::NativeEvent,
};

/// Wayland app_id, X11 WM_CLASS and the `.desktop` file's name: the desktop
/// matches them to show the app's icon and name.
pub const APP_ID: &str = "nanaho-timer";
pub const APP_NAME: &str = "Nanaho Timer";

/// `x11`, `layer-shell` or `wayland`, for a compositor judged wrongly.
pub const OVERRIDE_ENV: &str = "NANAHO_LINUX_OVERLAY";
pub const OVERRIDE_REDIRECT_ENV: &str = "NANAHO_X11_OVERRIDE_REDIRECT";
/// `always` keeps WebKit's GPU path. CPU painting avoids allocating a GL
/// context for each page just to draw the timer.
pub const ACCEL_ENV: &str = "NANAHO_WEBKIT_ACCEL";
pub const LAYER_SHELL_GLOBAL: &str = "zwlr_layer_shell_v1";

const LAYER_SHELL_DESKTOPS: &[&str] = &[
    "kde", "sway", "hyprland", "wlroots", "river", "labwc", "wayfire", "niri", "cosmic",
];
const NO_LAYER_SHELL_DESKTOPS: &[&str] = &["gnome", "pantheon"];

/// Read the session environment without changing process-wide settings.
pub type Env<'a> = &'a dyn Fn(&str) -> Option<String>;

fn value(env: Env, name: &str) -> Option<String> {
    env(name)
        .map(|v| v.trim().to_owned())
        .filter(|v| !v.is_empty())
}

fn on_desktop(env: Env, names: &[&str]) -> bool {
    let desktop = value(env, "XDG_CURRENT_DESKTOP").or_else(|| value(env, "XDG_SESSION_DESKTOP"));
    desktop.is_some_and(|desktop| {
        desktop
            .split(':')
            .any(|token| names.contains(&token.trim().to_lowercase().as_str()))
    })
}

fn is_wayland(env: Env) -> bool {
    value(env, "WAYLAND_DISPLAY").is_some()
        || value(env, "XDG_SESSION_TYPE").as_deref() == Some("wayland")
}

// ----------------------------------------------------------------- session

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Plan {
    pub backend: Backend,
    /// For `GDK_BACKEND`, which every window follows; `None` leaves GTK's own
    /// choice alone.
    pub gdk_backend: Option<&'static str>,
}

/// How this session shows the overlay. `available`: gtk-layer-shell can be
/// used. `advertised`: the compositor has the protocol, `None` if it could
/// not be asked, which falls back to the desktop's name.
pub fn plan_backend(env: Env, available: bool, advertised: Option<bool>) -> Plan {
    let plan = |backend, gdk_backend| Plan {
        backend,
        gdk_backend,
    };
    let wayland = is_wayland(env);
    let has_x = value(env, "DISPLAY").is_some();
    let layer_shell = available
        && advertised.unwrap_or_else(|| {
            on_desktop(env, LAYER_SHELL_DESKTOPS) && !on_desktop(env, NO_LAYER_SHELL_DESKTOPS)
        });

    // The user's own GDK_BACKEND counts as a choice too.
    let wanted = value(env, OVERRIDE_ENV).map(|v| v.to_lowercase());
    let gdk = value(env, "GDK_BACKEND")
        .and_then(|v| v.split(',').next().map(|v| v.trim().to_lowercase()));
    let wanted = wanted.or(match gdk.as_deref() {
        Some("x11") => Some("x11".into()),
        Some("wayland") if layer_shell => Some("layer-shell".into()),
        Some("wayland") => Some("wayland".into()),
        _ => None,
    });
    match wanted.as_deref() {
        Some("x11") if has_x => return plan(Backend::X11, wayland.then_some("x11")),
        Some("layer-shell") if wayland && available && advertised != Some(false) => {
            return plan(Backend::LayerShell, Some("wayland"));
        }
        Some("wayland") if wayland => return plan(Backend::Wayland, Some("wayland")),
        _ => {}
    }
    match (wayland, layer_shell, has_x) {
        (false, ..) => plan(Backend::X11, None),
        (true, true, _) => plan(Backend::LayerShell, Some("wayland")),
        // XWayland keeps the overlay above; a plain Wayland window cannot.
        (true, false, true) => plan(Backend::X11, Some("x11")),
        (true, false, false) => plan(Backend::Wayland, Some("wayland")),
    }
}

/// Report the active overlay backend on stdout, including any fallback.
pub fn backend_line(backend: Backend) -> String {
    format!("OVERLAY_BACKEND {}", backend.name())
}

/// KWin puts a focused fullscreen window above every keep-above one; only a
/// window it does not manage stays on top.
pub fn override_redirect(env: Env) -> bool {
    match value(env, OVERRIDE_REDIRECT_ENV).as_deref() {
        Some("0") => false,
        Some("1") => true,
        _ => on_desktop(env, &["kde"]),
    }
}

pub fn wayland_socket(env: Env) -> Option<PathBuf> {
    // An open connection handed to GTK: reading it would steal it.
    if value(env, "WAYLAND_SOCKET").is_some() {
        return None;
    }
    let display = value(env, "WAYLAND_DISPLAY").unwrap_or_else(|| "wayland-0".into());
    if Path::new(&display).is_absolute() {
        return Some(display.into());
    }
    let runtime = PathBuf::from(value(env, "XDG_RUNTIME_DIR")?);
    runtime.is_absolute().then(|| runtime.join(display))
}

/// Interface names the compositor offers: `get_registry` and `sync`, then
/// every `global` until the sync is done. Native byte order, as the wire has.
pub fn read_wayland_globals(stream: &mut (impl Read + Write)) -> io::Result<Vec<String>> {
    const DISPLAY: u32 = 1;
    const REGISTRY: u32 = 2;
    const SYNC: u32 = 3;
    /// A registry is a few kB; more is not one.
    const LIMIT: usize = 1 << 20;
    let bad = |what| io::Error::new(io::ErrorKind::InvalidData, what);
    let request: Vec<u8> = [DISPLAY, (12 << 16) | 1, REGISTRY, DISPLAY, 12 << 16, SYNC]
        .iter()
        .flat_map(|word: &u32| word.to_ne_bytes())
        .collect();
    stream.write_all(&request)?;

    let mut names = Vec::new();
    let mut buffer: Vec<u8> = Vec::new();
    let mut total = 0;
    let mut chunk = [0_u8; 4096];
    loop {
        let count = stream.read(&mut chunk)?;
        if count == 0 {
            return Err(io::ErrorKind::UnexpectedEof.into());
        }
        total += count;
        if total > LIMIT {
            return Err(bad("wayland registry too long"));
        }
        buffer.extend_from_slice(&chunk[..count]);
        let mut at = 0;
        while let (Some(object), Some(head)) = (word(&buffer, at), word(&buffer, at + 4)) {
            let (size, opcode) = ((head >> 16) as usize, head & 0xffff);
            if size < 8 || size % 4 != 0 {
                return Err(bad("wayland message size"));
            }
            let Some(body) = buffer.get(at + 8..at + size) else {
                break;
            };
            match (object, opcode) {
                // global(name, interface, version); the length counts a NUL.
                (REGISTRY, 0) => {
                    let length = word(body, 4).unwrap_or(0) as usize;
                    let text = length.checked_sub(1).and_then(|n| body.get(8..8 + n));
                    let text = text.ok_or_else(|| bad("wayland string"))?;
                    names.push(String::from_utf8_lossy(text).into_owned());
                }
                (SYNC, 0) => return Ok(names),
                (DISPLAY, 0) => return Err(bad("wayland protocol error")),
                _ => {}
            }
            at += size;
        }
        buffer.drain(..at);
    }
}

fn word(bytes: &[u8], at: usize) -> Option<u32> {
    let bytes = bytes.get(at..at + 4)?;
    Some(u32::from_ne_bytes(bytes.try_into().ok()?))
}

/// Over a short connection of our own, before GTK opens its display.
pub fn layer_shell_advertised(env: Env) -> Option<bool> {
    const LIMIT: Duration = Duration::from_secs(1);
    let mut stream = UnixStream::connect(wayland_socket(env)?).ok()?;
    stream.set_read_timeout(Some(LIMIT)).ok()?;
    stream.set_write_timeout(Some(LIMIT)).ok()?;
    let names = read_wayland_globals(&mut stream).ok()?;
    Some(names.iter().any(|name| name == LAYER_SHELL_GLOBAL))
}

/// From 0.9 on, gtk-layer-shell replaces symbols of libwayland-client and has
/// to be linked in front of it. An older one may be loaded while running.
pub fn late_load_works(major: u32, minor: u32) -> bool {
    (major, minor) < (0, 9)
}

// ------------------------------------------------------------- environment

fn accelerated(env: Env) -> bool {
    value(env, ACCEL_ENV).is_some_and(|v| v.eq_ignore_ascii_case("always"))
}

/// Set before WebKit loads, where the user has set nothing.
pub fn webkit_env(env: Env) -> Vec<(&'static str, &'static str)> {
    if accelerated(env) {
        return Vec::new();
    }
    [
        "WEBKIT_DISABLE_COMPOSITING_MODE",
        "WEBKIT_DISABLE_DMABUF_RENDERER",
    ]
    .into_iter()
    .filter(|name| env(name).is_none())
    .map(|name| (name, "1"))
    .collect()
}

/// WebKit settings that differ per window; everything else the pages never
/// use is off in all of them.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PageFeatures {
    /// Nanaho's live figure on the setup screen.
    pub webgl: bool,
    pub acceleration: bool,
}

pub fn page_features(role: Role, env: Env) -> PageFeatures {
    PageFeatures {
        webgl: role == Role::Setup,
        acceleration: accelerated(env),
    }
}

/// What this process sets for itself.
pub const MANAGED_ENV: [&str; 3] = [
    "GDK_BACKEND",
    "WEBKIT_DISABLE_COMPOSITING_MODE",
    "WEBKIT_DISABLE_DMABUF_RENDERER",
];

/// The environment for a program the app starts: the user's own values of
/// [`MANAGED_ENV`] and nothing that points into the AppImage, whose libraries
/// would break a browser.
pub fn child_env(
    env: impl IntoIterator<Item = (OsString, OsString)>,
    original: &[(&str, Option<OsString>)],
) -> BTreeMap<OsString, OsString> {
    let mut env: BTreeMap<OsString, OsString> = env.into_iter().collect();
    for (name, value) in original {
        match value {
            Some(value) => env.insert(OsString::from(name), value.clone()),
            None => env.remove(OsStr::new(name)),
        };
    }
    let appdir = env.remove(OsStr::new("APPDIR")).unwrap_or_default();
    for name in ["APPIMAGE", "ARGV0", "OWD"] {
        env.remove(OsStr::new(name));
    }
    if !Path::new(&appdir).is_absolute() || appdir.len() < 2 {
        return env;
    }
    let inside = |part: &[u8]| Path::new(OsStr::from_bytes(part)).starts_with(&appdir);
    env.retain(|_, value| {
        let bytes = value.as_bytes();
        if !bytes.split(|b| *b == b':').any(inside) {
            return true;
        }
        let kept: Vec<&[u8]> = bytes
            .split(|b| *b == b':')
            .filter(|part| !part.is_empty() && !inside(part))
            .collect();
        let kept = kept.join(&b':');
        *value = OsStr::from_bytes(&kept).to_owned();
        !kept.is_empty()
    });
    env
}

/// `$XDG_STATE_HOME/NanahoTimer`; a relative value is ignored, as the XDG
/// specification asks.
pub fn state_dir(env: Env) -> Option<PathBuf> {
    let state = value(env, "XDG_STATE_HOME")
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .or_else(|| Some(PathBuf::from(value(env, "HOME")?).join(".local/state")))?;
    Some(state.join("NanahoTimer"))
}

/// Whether the desktop can draw `text` where it does so itself, in the
/// system's fonts. `covers`: `None` if nobody could say, which counts as yes.
pub fn drawable(text: &str, covers: impl FnOnce(&str) -> Option<bool>) -> bool {
    text.is_ascii() || covers(text) != Some(false)
}

// -------------------------------------------------------------------- drag

/// What a pointer position during the drag is relative to.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Grab {
    /// X11's root window: real desktop coordinates.
    Desktop,
    /// The surface as it was at the press (Sway).
    Press,
    /// The surface as last committed (KWin). Adding to the requested place
    /// instead would count a move again while its frame is on the way, and
    /// fling the box into a corner.
    Surface,
}

/// Mutter restricts programmatic moves to the work area. On XWayland keep
/// the compositor's interactive drag so the transparent margin can cross it.
pub fn native_x11_drag(backend: Backend, env: Env) -> bool {
    backend == Backend::X11 && !is_wayland(env)
}

pub fn grab(backend: Backend, env: Env) -> Grab {
    match backend {
        Backend::LayerShell if on_desktop(env, &["sway"]) => Grab::Press,
        Backend::LayerShell => Grab::Surface,
        _ => Grab::Desktop,
    }
}

/// Where the pointer went down, and the box then.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Press {
    pub surface: (f64, f64),
    pub root: (f64, f64),
    pub place: (i32, i32),
}

impl Press {
    /// Match the page's four-pixel threshold in desktop coordinates.
    pub fn starts_x11_drag(self, root: (f64, f64)) -> bool {
        (root.0 - self.root.0).hypot(root.1 - self.root.1) >= 4.0
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum PointerDrag {
    Idle,
    Pressed(Press),
    Dragging(Press),
}

impl PointerDrag {
    /// A popup can take the grab and receive the release itself. Discard
    /// even a pending click, and end a started drag exactly once.
    pub fn release(&mut self) -> Option<NativeEvent> {
        let before = std::mem::replace(self, Self::Idle);
        matches!(before, Self::Dragging(_)).then_some(NativeEvent::DragEnded)
    }

    pub fn x11_motion(&mut self, root: (f64, f64), button1: bool) -> Option<NativeEvent> {
        if !button1 {
            return self.release();
        }
        if let Self::Pressed(press) = *self {
            if press.starts_x11_drag(root) {
                *self = Self::Dragging(press);
                return Some(NativeEvent::DragStarted);
            }
        }
        None
    }
}

/// The box's top left for a pointer at `surface` / `root`, before clamping.
pub fn dragged(
    grab: Grab,
    press: &Press,
    committed: (i32, i32),
    surface: (f64, f64),
    root: (f64, f64),
) -> (i32, i32) {
    let (from, to, base) = match grab {
        Grab::Desktop => (press.root, root, press.place),
        Grab::Press => (press.surface, surface, press.place),
        Grab::Surface => (press.surface, surface, committed),
    };
    let moved = |base: i32, from: f64, to: f64| (f64::from(base) + to - from).round() as i32;
    (moved(base.0, from.0, to.0), moved(base.1, from.1, to.1))
}

/// How a Linux overlay resize+position step is issued to GTK / GDK so size
/// and place commit together without an intermediate jump.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PlaceAction {
    /// Realized X11 window with position: one atomic `XMoveResizeWindow`.
    X11MoveResize,
    /// Realized X11 window while dragging: resize only without fighting the grab.
    X11ResizeOnly,
    /// Unrealized X11 window with position: set initial position before size.
    MoveBeforeResize,
    /// Layer-shell with position: set output and margins before size in the same GTK turn.
    LayerPlaceBeforeResize,
    /// Resize only (plain Wayland or dragging without moving).
    ResizeOnly,
}

/// Concrete ordered GTK / GDK operations for one Linux overlay placement.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PlaceStep {
    /// Update `gtk_layer_set_monitor` when the target output changed.
    SetLayerMonitor,
    /// Apply layer-shell top/left margins from the recorded coordinates.
    ApplyLayerMargins,
    /// Move an unrealized window before sizing it.
    MoveWindow(i32, i32),
    /// Set the GTK size request (`width`, `height`).
    SetSizeRequest(i32, i32),
    /// Single atomic `gdk::Window::move_resize` (`left`, `top`, `width`, `height`).
    MoveResizeSurface(i32, i32, i32, i32),
    /// Resize an already-realized surface without moving it.
    ResizeSurface(i32, i32),
    /// Resize the GTK window (`width`, `height`).
    ResizeWindow(i32, i32),
}

pub fn plan_place(backend: Backend, realized: bool, position: bool) -> PlaceAction {
    match (backend, realized, position) {
        (Backend::X11, true, true) => PlaceAction::X11MoveResize,
        (Backend::X11, true, false) => PlaceAction::X11ResizeOnly,
        (Backend::X11, false, true) => PlaceAction::MoveBeforeResize,
        (Backend::LayerShell, _, true) => PlaceAction::LayerPlaceBeforeResize,
        _ => PlaceAction::ResizeOnly,
    }
}

/// Exact ordered GTK / GDK steps executed by `place_overlay` for `placed`.
pub fn place_steps(
    backend: Backend,
    realized: bool,
    placed: &Placed,
    output_changed: bool,
) -> Vec<PlaceStep> {
    let mut steps = Vec::with_capacity(4);
    if backend == Backend::LayerShell && placed.position && output_changed {
        steps.push(PlaceStep::SetLayerMonitor);
    }
    match plan_place(backend, realized, placed.position) {
        PlaceAction::X11MoveResize => {
            steps.push(PlaceStep::SetSizeRequest(placed.width, placed.height));
            steps.push(PlaceStep::MoveResizeSurface(
                placed.left,
                placed.top,
                placed.width,
                placed.height,
            ));
        }
        PlaceAction::X11ResizeOnly => {
            steps.push(PlaceStep::SetSizeRequest(placed.width, placed.height));
            steps.push(PlaceStep::ResizeSurface(placed.width, placed.height));
        }
        PlaceAction::MoveBeforeResize => {
            steps.push(PlaceStep::MoveWindow(placed.left, placed.top));
            steps.push(PlaceStep::SetSizeRequest(placed.width, placed.height));
            steps.push(PlaceStep::ResizeWindow(placed.width, placed.height));
        }
        PlaceAction::LayerPlaceBeforeResize => {
            steps.push(PlaceStep::ApplyLayerMargins);
            steps.push(PlaceStep::SetSizeRequest(placed.width, placed.height));
            steps.push(PlaceStep::ResizeWindow(placed.width, placed.height));
        }
        PlaceAction::ResizeOnly => {
            steps.push(PlaceStep::SetSizeRequest(placed.width, placed.height));
            steps.push(PlaceStep::ResizeWindow(placed.width, placed.height));
        }
    }
    steps
}

/// Keep a dragged box on the monitor its top centre is nearest to.
pub fn keep_visible((left, top): (i32, i32), (w, h): (i32, i32), monitors: &[Rect]) -> (i32, i32) {
    let gap =
        |p: i32, start: i32, len: i32| i64::from((start - p).max(p - (start + len - 1)).max(0));
    let nearest = monitors.iter().min_by_key(|m| {
        let (dx, dy) = (gap(left + w / 2, m.x, m.w), gap(top, m.y, m.h));
        dx * dx + dy * dy
    });
    nearest.map_or((left, top), |m| m.clamp(left, top, w, h))
}

/// Clamp the timer, allowing the transparent part of the window beyond an
/// output edge (including negative layer-shell margins).
pub fn keep_visible_box(
    to: (i32, i32),
    win_size: (i32, i32),
    timer: Option<Rect>,
    monitors: &[Rect],
) -> (i32, i32) {
    match timer {
        Some(r) => {
            let clamped = keep_visible((to.0 + r.x, to.1 + r.y), (r.w, r.h), monitors);
            (clamped.0 - r.x, clamped.1 - r.y)
        }
        None => keep_visible(to, win_size, monitors),
    }
}

// ------------------------------------------------------------------ native

#[cfg(target_os = "linux")]
pub(super) mod native {
    use std::{
        cell::RefCell,
        collections::HashMap,
        env,
        ffi::{c_char, c_int, c_uint, c_void, CString},
        fs,
        process::{Command, Stdio},
        sync::{
            atomic::{AtomicU8, Ordering},
            mpsc, Mutex, OnceLock, PoisonError,
        },
        thread,
    };

    use gtk::{
        cairo,
        gdk::{self, prelude::*},
        gio, glib,
        glib::translate::ToGlibPtr,
        prelude::*,
    };
    use libloading::os::unix::Library;
    use tauri::{AppHandle, Manager, WebviewWindow};
    use webkit2gtk::{
        HardwareAccelerationPolicy, SettingsExt, WebProcessTerminationReason, WebViewExt,
    };

    use super::*;
    use crate::{
        dto::ErrorCode,
        menu::{CloseTexts, Row},
        placement::{assign_keys, Monitor, Placed, Region},
        platform::{is_web_url, linux_paint, PageLoss, PriorFocus, Sink},
        sync_driver,
        windows::{self, CloseAnswer},
        HostResult,
    };

    fn os_env(name: &str) -> Option<String> {
        env::var(name).ok()
    }

    /// The values [`MANAGED_ENV`] had at the start.
    static ORIGINAL: OnceLock<Vec<(&'static str, Option<OsString>)>> = OnceLock::new();
    /// Chosen before GTK starts; only layer-shell to Wayland may follow.
    static BACKEND: AtomicU8 = AtomicU8::new(0);

    fn set_backend(backend: Backend) {
        let code = match backend {
            Backend::LayerShell => 1,
            Backend::Wayland => 2,
            _ => 0,
        };
        BACKEND.store(code, Ordering::Release);
    }

    pub fn overlay_backend() -> Backend {
        match BACKEND.load(Ordering::Acquire) {
            1 => Backend::LayerShell,
            2 => Backend::Wayland,
            _ => Backend::X11,
        }
    }

    /// Before any window or toolkit is initialized, and before any thread.
    pub fn preflight() -> HostResult<()> {
        let original = MANAGED_ENV.map(|name| (name, env::var_os(name)));
        let _ = ORIGINAL.set(original.to_vec());
        if os_env("DISPLAY").is_none() && !is_wayland(&os_env) {
            eprintln!("no display: neither DISPLAY nor WAYLAND_DISPLAY is set");
            return Err(ErrorCode::WindowFailed);
        }
        let available = layer_shell().is_some();
        let advertised = (available && is_wayland(&os_env))
            .then(|| layer_shell_advertised(&os_env))
            .flatten();
        let plan = plan_backend(&os_env, available, advertised);
        set_backend(plan.backend);
        if let Some(gdk_backend) = plan.gdk_backend {
            env::set_var("GDK_BACKEND", gdk_backend);
        }
        for (name, value) in webkit_env(&os_env) {
            env::set_var(name, value);
        }
        glib::set_prgname(Some(APP_ID));
        glib::set_application_name(APP_NAME);
        if let Ok(class) = CString::new(APP_ID) {
            // SAFETY: GDK copies the string; allowed before gdk_init, which
            // would otherwise capitalize the program name.
            unsafe { gdk::ffi::gdk_set_program_class(class.as_ptr()) };
        }
        register_fonts();
        Ok(())
    }

    pub fn error_log() -> Option<PathBuf> {
        Some(state_dir(&os_env)?.join("error.log"))
    }

    pub fn instance_lock() -> Option<PathBuf> {
        Some(state_dir(&os_env)?.join("instance.lock"))
    }

    fn clean_command(program: &str) -> Command {
        let mut command = Command::new(program);
        let original = ORIGINAL.get().map_or(&[][..], Vec::as_slice);
        command
            .env_clear()
            .envs(child_env(env::vars_os(), original))
            .stdin(Stdio::null());
        command
    }

    /// GTK itself may be what failed, so another program shows it.
    pub fn show_fatal(message: &str, log: Option<&Path>) {
        let text = match log {
            Some(path) => format!("{message}\n\n{}", path.display()),
            None => message.to_owned(),
        };
        let attempts: [(&str, Vec<String>); 3] = [
            (
                "zenity",
                vec![
                    "--error".into(),
                    "--no-markup".into(),
                    format!("--title={APP_NAME}"),
                    format!("--text={text}"),
                ],
            ),
            (
                "kdialog",
                vec![
                    "--title".into(),
                    APP_NAME.into(),
                    "--error".into(),
                    text.clone(),
                ],
            ),
            (
                "xmessage",
                vec!["-center".into(), format!("{APP_NAME}\n\n{text}")],
            ),
        ];
        for (program, args) in attempts {
            if clean_command(program).args(args).status().is_ok() {
                return;
            }
        }
    }

    pub fn open_external(url: &str) -> HostResult<()> {
        if !is_web_url(url) {
            return Err(ErrorCode::InvalidUrl);
        }
        let mut child = clean_command("xdg-open")
            .arg(url)
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|error| {
                eprintln!("xdg-open: {error}");
                ErrorCode::Internal
            })?;
        // Reaped, or it stays a zombie for the session.
        thread::spawn(move || child.wait());
        Ok(())
    }

    /// The tray's library is loaded at first use, and its binding panics
    /// when there is none.
    pub fn tray_supported() -> bool {
        [
            "libayatana-appindicator3.so.1",
            "libappindicator3.so.1",
            "libayatana-appindicator3.so",
            "libappindicator3.so",
        ]
        .iter()
        // SAFETY: a GTK library whose constructors only register types.
        .any(|name| unsafe { libloading::Library::new(name) }.is_ok())
    }

    /// What WebKitGTK gives the pages as `prefers-color-scheme`.
    pub fn system_prefers_dark() -> bool {
        let read = || -> Option<u32> {
            let bus = gio::bus_get_sync(gio::BusType::Session, gio::Cancellable::NONE).ok()?;
            let arguments = ("org.freedesktop.appearance", "color-scheme").to_variant();
            let reply = bus
                .call_sync(
                    Some("org.freedesktop.portal.Desktop"),
                    "/org/freedesktop/portal/desktop",
                    "org.freedesktop.portal.Settings",
                    "ReadOne",
                    Some(&arguments),
                    None,
                    gio::DBusCallFlags::NONE,
                    300,
                    gio::Cancellable::NONE,
                )
                .ok()?;
            reply.try_child_value(0)?.as_variant()?.get::<u32>()
        };
        read().map_or_else(
            || os_env("GTK_THEME").is_some_and(|v| v.to_lowercase().ends_with(":dark")),
            |scheme| scheme == 1,
        )
    }

    // -- fontconfig

    /// The few fontconfig calls needed, by their C signatures.
    struct Fontconfig(Library);

    impl Fontconfig {
        fn open() -> Option<Self> {
            // SAFETY: fontconfig has no unsound constructors; GTK links it.
            unsafe { Library::new("libfontconfig.so.1") }
                .ok()
                .map(Fontconfig)
        }

        /// # Safety
        /// `T` must be the function's C type.
        unsafe fn get<T: Copy>(&self, name: &[u8]) -> Option<T> {
            // SAFETY: the caller's.
            unsafe { self.0.get::<T>(name) }.ok().map(|symbol| *symbol)
        }

        fn add_font(&self, file: &Path) -> Option<bool> {
            let file = CString::new(file.as_os_str().as_bytes()).ok()?;
            // SAFETY: signatures from fontconfig.h. A null config is the
            // current one, and the path is copied.
            unsafe {
                let add: unsafe extern "C" fn(*mut c_void, *const c_char) -> c_int =
                    self.get(b"FcConfigAppFontAddFile\0")?;
                Some(add(std::ptr::null_mut(), file.as_ptr()) != 0)
            }
        }

        /// Whether the installed fonts, without the app's own, have every
        /// character. Each on its own: a title bar falls back per character.
        fn covers(&self, text: &str) -> Option<bool> {
            type New = unsafe extern "C" fn() -> *mut c_void;
            type Free = unsafe extern "C" fn(*mut c_void);
            // SAFETY: signatures from fontconfig.h; every object made here is
            // freed once, after its last use, and FcFontSet starts with
            // `int nfont`.
            unsafe {
                let load: New = self.get(b"FcInitLoadConfigAndFonts\0")?;
                let unload: Free = self.get(b"FcConfigDestroy\0")?;
                let new_chars: New = self.get(b"FcCharSetCreate\0")?;
                let add_char: unsafe extern "C" fn(*mut c_void, u32) -> c_int =
                    self.get(b"FcCharSetAddChar\0")?;
                let free_chars: Free = self.get(b"FcCharSetDestroy\0")?;
                let new_pattern: New = self.get(b"FcPatternCreate\0")?;
                let add_chars: unsafe extern "C" fn(
                    *mut c_void,
                    *const c_char,
                    *const c_void,
                ) -> c_int = self.get(b"FcPatternAddCharSet\0")?;
                let free_pattern: Free = self.get(b"FcPatternDestroy\0")?;
                let new_objects: New = self.get(b"FcObjectSetCreate\0")?;
                let free_objects: Free = self.get(b"FcObjectSetDestroy\0")?;
                let list: unsafe extern "C" fn(
                    *mut c_void,
                    *mut c_void,
                    *mut c_void,
                ) -> *mut c_int = self.get(b"FcFontList\0")?;
                let free_list: Free = self.get(b"FcFontSetDestroy\0")?;

                let config = load();
                if config.is_null() {
                    return None;
                }
                let covered = text.chars().filter(|c| !c.is_ascii()).all(|c| {
                    let (chars, pattern, objects) = (new_chars(), new_pattern(), new_objects());
                    add_char(chars, c as u32);
                    add_chars(pattern, c"charset".as_ptr(), chars);
                    let fonts = list(config, pattern, objects);
                    let found = !fonts.is_null() && *fonts > 0;
                    if !fonts.is_null() {
                        free_list(fonts.cast());
                    }
                    free_objects(objects);
                    free_pattern(pattern);
                    free_chars(chars);
                    found
                });
                unload(config);
                Some(covered)
            }
        }
    }

    /// The app's own faces, for this process only, so GTK's menus and dialogs
    /// draw CJK on a system without such a font. TTF: Pango draws the pages'
    /// WOFF2 as boxes.
    fn register_fonts() {
        let beside = env::current_exe()
            .ok()
            .and_then(|exe| Some(exe.parent()?.join("../share/nanaho-timer/fonts")));
        #[cfg(debug_assertions)]
        let source = Some(Path::new(env!("CARGO_MANIFEST_DIR")).join("../../assets/fonts/ttf"));
        #[cfg(not(debug_assertions))]
        let source: Option<PathBuf> = None;
        for dir in beside.into_iter().chain(source) {
            let faces: Vec<PathBuf> = fs::read_dir(dir)
                .into_iter()
                .flatten()
                .filter_map(|entry| Some(entry.ok()?.path()))
                .filter(|path| {
                    let name = path.file_name().unwrap_or_default().to_string_lossy();
                    name.starts_with("NanahoUI-") && name.ends_with(".ttf")
                })
                .collect();
            if faces.is_empty() {
                continue;
            }
            if let Some(fontconfig) = Fontconfig::open() {
                for face in &faces {
                    fontconfig.add_font(face);
                }
            }
            return;
        }
    }

    /// Title bars come from the window manager and the tray's menu from the
    /// panel: without a font for the text they show boxes. Asked once per
    /// text: a font installed meanwhile counts from the next start.
    pub fn system_draws(text: &str) -> bool {
        static KNOWN: Mutex<Option<HashMap<String, Option<bool>>>> = Mutex::new(None);
        let covers = |text: &str| {
            let mut known = KNOWN.lock().unwrap_or_else(PoisonError::into_inner);
            *known
                .get_or_insert_default()
                .entry(text.to_owned())
                .or_insert_with(|| Fontconfig::open()?.covers(text))
        };
        drawable(text, covers)
    }

    // -- gtk-layer-shell

    const LAYER_TOP: c_int = 2;
    const LAYER_OVERLAY: c_int = 3;
    const EDGE_LEFT: c_int = 0;
    const EDGE_TOP: c_int = 2;
    const KEYBOARD_NONE: c_int = 0;

    type Win = *mut gtk::ffi::GtkWindow;

    /// gtk-layer-shell's C interface over GTK 0.19 pointers; its published
    /// Rust binding is for an older GTK crate.
    struct LayerShell {
        is_supported: unsafe extern "C" fn() -> c_int,
        init_for_window: unsafe extern "C" fn(Win),
        is_layer_window: unsafe extern "C" fn(Win) -> c_int,
        set_namespace: unsafe extern "C" fn(Win, *const c_char),
        set_layer: unsafe extern "C" fn(Win, c_int),
        set_monitor: unsafe extern "C" fn(Win, *mut gdk::ffi::GdkMonitor),
        set_anchor: unsafe extern "C" fn(Win, c_int, c_int),
        set_margin: unsafe extern "C" fn(Win, c_int, c_int),
        set_exclusive_zone: unsafe extern "C" fn(Win, c_int),
        set_keyboard_mode: unsafe extern "C" fn(Win, c_int),
        /// The functions live as long as it does.
        _library: Library,
    }

    impl LayerShell {
        fn from(library: Library) -> Option<(Self, (u32, u32))> {
            macro_rules! symbol {
                ($name:literal) => {
                    // SAFETY: the field's type is the signature in
                    // gtk-layer-shell.h.
                    *unsafe { library.get(concat!($name, "\0").as_bytes()) }.ok()?
                };
            }
            let major: unsafe extern "C" fn() -> c_uint = symbol!("gtk_layer_get_major_version");
            let minor: unsafe extern "C" fn() -> c_uint = symbol!("gtk_layer_get_minor_version");
            // SAFETY: both only return a constant.
            let version = unsafe { (major(), minor()) };
            let shell = LayerShell {
                is_supported: symbol!("gtk_layer_is_supported"),
                init_for_window: symbol!("gtk_layer_init_for_window"),
                is_layer_window: symbol!("gtk_layer_is_layer_window"),
                set_namespace: symbol!("gtk_layer_set_namespace"),
                set_layer: symbol!("gtk_layer_set_layer"),
                set_monitor: symbol!("gtk_layer_set_monitor"),
                set_anchor: symbol!("gtk_layer_set_anchor"),
                set_margin: symbol!("gtk_layer_set_margin"),
                set_exclusive_zone: symbol!("gtk_layer_set_exclusive_zone"),
                set_keyboard_mode: symbol!("gtk_layer_set_keyboard_mode"),
                _library: library,
            };
            Some((shell, version))
        }

        fn load() -> Option<Self> {
            // The AppImage links it in front of libwayland-client.
            if let Some((shell, _)) = Self::from(Library::this()) {
                return Some(shell);
            }
            // SAFETY: a GTK library whose constructors only register types.
            let library = unsafe { Library::new("libgtk-layer-shell.so.0") }.ok()?;
            let (shell, (major, minor)) = Self::from(library)?;
            if late_load_works(major, minor) {
                return Some(shell);
            }
            eprintln!("gtk-layer-shell {major}.{minor} is not linked in and cannot be used");
            None
        }

        /// The surface starts on the compositor's own choice of output.
        fn init(&self, window: &gtk::ApplicationWindow) -> bool {
            let win = pointer(window);
            // SAFETY: a live, unrealized GtkWindow on the GTK thread, checked
            // by the caller; the namespace is copied.
            unsafe {
                if (self.is_supported)() == 0 {
                    return false;
                }
                (self.init_for_window)(win);
                if (self.is_layer_window)(win) == 0 {
                    return false;
                }
                (self.set_namespace)(win, c"nanaho-timer".as_ptr());
                (self.set_layer)(win, LAYER_OVERLAY);
                (self.set_keyboard_mode)(win, KEYBOARD_NONE);
                // -1 ignores other surfaces' zones, so margins count from the
                // output's own corner. With 0 a compositor adds its panel's
                // height and pushes a box at the bottom off the screen.
                (self.set_exclusive_zone)(win, -1);
                (self.set_anchor)(win, EDGE_LEFT, 1);
                (self.set_anchor)(win, EDGE_TOP, 1);
            }
            true
        }

        fn set_place(&self, window: &gtk::ApplicationWindow, (left, top): (i32, i32)) {
            let win = pointer(window);
            // SAFETY: a live layer window on the GTK thread.
            unsafe {
                (self.set_margin)(win, EDGE_LEFT, left);
                (self.set_margin)(win, EDGE_TOP, top);
            }
        }
    }

    fn pointer(window: &gtk::ApplicationWindow) -> Win {
        window.upcast_ref::<gtk::Window>().to_glib_none().0
    }

    fn layer_shell() -> Option<&'static LayerShell> {
        static SHELL: OnceLock<Option<LayerShell>> = OnceLock::new();
        SHELL.get_or_init(LayerShell::load).as_ref()
    }

    // -- the overlay's window

    /// Only the GTK thread touches it.
    struct Overlay {
        window: gtk::ApplicationWindow,
        sink: Option<Sink>,
        backend: Backend,
        unmanaged: bool,
        native_drag: bool,
        grab: Grab,
        pinned: bool,
        locked: bool,
        region: Option<Region>,
        size: (i32, i32),
        place: (i32, i32),
        committed: (i32, i32),
        output: Option<String>,
        pointer: PointerDrag,
        /// Button and time of the press, for the window manager's drag.
        press_event: (u32, u32),
        /// The last right press: the menu opens there, and no compositor lets
        /// a menu take the pointer without the press that asked for it.
        menu_press: Option<gdk::Event>,
    }

    thread_local! {
        static OVERLAY: RefCell<Option<Overlay>> = const { RefCell::new(None) };
        static HOOK: RefCell<Option<glib::SignalHandlerId>> = const { RefCell::new(None) };
    }

    /// `None` when there is no overlay. The closure must not emit GTK signals
    /// that come back here.
    fn with_overlay<T>(f: impl FnOnce(&mut Overlay) -> T) -> Option<T> {
        OVERLAY.with(|slot| slot.try_borrow_mut().ok()?.as_mut().map(f))
    }

    fn report(event: NativeEvent) {
        if let Some(sink) = with_overlay(|o| o.sink.clone()).flatten() {
            sink(event);
        }
    }

    fn on_main<T: Send + 'static>(
        app: &AppHandle,
        f: impl FnOnce() -> T + Send + 'static,
    ) -> HostResult<T> {
        let (done, result) = mpsc::channel();
        app.run_on_main_thread(move || {
            let _ = done.send(f());
        })
        .map_err(|_| ErrorCode::WindowFailed)?;
        result.recv().map_err(|_| ErrorCode::WindowFailed)
    }

    fn application() -> Option<gtk::Application> {
        gio::Application::default()?.downcast().ok()
    }

    /// A layer surface has to be made before the window is realized, and
    /// Tauri returns the window only after. So wait for GTK to announce it:
    /// windows are built one at a time, so the next one is the overlay.
    pub fn before_overlay(app: &AppHandle) -> HostResult<()> {
        let armed = on_main(app, || {
            let Some(application) = application() else {
                return false;
            };
            let id = application.connect_window_added(|_, window| {
                disarm();
                if let Ok(window) = window.clone().downcast::<gtk::ApplicationWindow>() {
                    adopt(window);
                }
            });
            HOOK.with(|hook| *hook.borrow_mut() = Some(id));
            true
        })?;
        armed.then_some(()).ok_or(ErrorCode::WindowFailed)
    }

    fn disarm() {
        let id = HOOK.with(|hook| hook.borrow_mut().take());
        if let (Some(application), Some(id)) = (application(), id) {
            application.disconnect(id);
        }
    }

    pub fn abandon_overlay(app: &AppHandle) {
        let _ = on_main(app, || {
            disarm();
            OVERLAY.with(|slot| slot.borrow_mut().take());
        });
    }

    fn adopt(window: gtk::ApplicationWindow) {
        let mut backend = overlay_backend();
        if backend == Backend::LayerShell {
            let made = !window.is_realized() && layer_shell().is_some_and(|s| s.init(&window));
            if !made {
                eprintln!("overlay: no layer surface; it is a plain window");
                backend = Backend::Wayland;
                set_backend(backend);
            }
        }
        // Only now is it final: a layer surface may have been refused.
        sync_driver::emit_qa(&backend_line(backend));
        window.set_skip_pager_hint(true);
        // Anchor existing pixels at top-centre during X11 move_resize until WebKit repaints.
        window.set_gravity(gdk::Gravity::North);
        let unmanaged = backend == Backend::X11 && override_redirect(&os_env);
        window.connect_realize(move |window| {
            if unmanaged {
                if let Some(surface) = window.window() {
                    surface.set_override_redirect(true);
                }
            }
            if let Some(clock) = window.frame_clock() {
                // Margins ride on the next frame.
                clock.connect_after_paint(|_| {
                    with_overlay(|o| o.committed = o.place);
                });
            }
        });
        window.connect_map_event(|window, _| {
            // The window manager may have placed it, and an unmanaged window
            // gets no first draw from anyone.
            let window = window.clone();
            glib::idle_add_local_once(move || {
                with_overlay(|o| {
                    if o.window == window {
                        o.apply_place();
                        o.apply_input_shape();
                        // An unmanaged window opens above all the others.
                        o.apply_pinned();
                    }
                });
                window.queue_draw();
            });
            glib::Propagation::Proceed
        });
        let native_drag = native_x11_drag(backend, &os_env);
        // Only a window-manager drag reports its place through ConfigureNotify.
        // With native drags xfwm4's initial centring on remap must not replace
        // the saved place before the map handler restores it after practice.
        if backend == Backend::X11 && !unmanaged && !native_drag {
            window.connect_configure_event(|window, _| {
                let (left, top) = window.position();
                with_overlay(|o| o.place = (left, top));
                report(NativeEvent::Moved { left, top });
                false
            });
        }
        window.connect_destroy(|window| {
            OVERLAY.with(|slot| {
                let mut slot = slot.borrow_mut();
                if slot.as_ref().is_some_and(|o| o.window == *window) {
                    *slot = None;
                }
            });
        });
        OVERLAY.with(|slot| {
            *slot.borrow_mut() = Some(Overlay {
                window,
                sink: None,
                backend,
                unmanaged,
                native_drag,
                grab: grab(backend, &os_env),
                pinned: true,
                locked: false,
                region: None,
                size: (1, 1),
                place: (0, 0),
                committed: (0, 0),
                output: None,
                pointer: PointerDrag::Idle,
                press_event: (1, 0),
                menu_press: None,
            });
        });
    }

    impl Overlay {
        fn apply_place(&self) {
            match self.backend {
                Backend::LayerShell => {
                    if let Some(shell) = layer_shell() {
                        shell.set_place(&self.window, self.place);
                    }
                }
                Backend::X11 if self.unmanaged => {
                    if let Some(surface) = self.window.window() {
                        surface.move_(self.place.0, self.place.1);
                    }
                }
                Backend::X11 => self.window.move_(self.place.0, self.place.1),
                _ => {}
            }
        }

        /// Combine lock click-through and the active timer input region.
        /// When locked, an empty region lets every click pass through (Tauri's
        /// own click-through keeps 1 px). When unlocked, `self.region` restricts
        /// pointer input to the real timer box inside the fixed window. GTK
        /// reapplies it whenever the window is realized.
        fn apply_input_shape(&self) {
            if self.locked {
                let empty = cairo::Region::create();
                self.window.input_shape_combine_region(Some(&empty));
            } else if let Some(r) = self.region {
                let rect = cairo::RectangleInt::new(r.x, r.y, r.w.max(1), r.h.max(1));
                let region = cairo::Region::create_rectangle(&rect);
                self.window.input_shape_combine_region(Some(&region));
            } else {
                self.window.input_shape_combine_region(None);
            }
        }

        fn apply_pinned(&self) {
            match self.backend {
                Backend::LayerShell => {
                    if let Some(shell) = layer_shell() {
                        let layer = if self.pinned {
                            LAYER_OVERLAY
                        } else {
                            LAYER_TOP
                        };
                        // SAFETY: a live layer window on the GTK thread.
                        unsafe { (shell.set_layer)(pointer(&self.window), layer) };
                    }
                }
                // Nobody stacks an unmanaged window but its owner.
                Backend::X11 if self.unmanaged => {
                    if let Some(surface) = self.window.window() {
                        if self.pinned {
                            surface.raise();
                        } else {
                            surface.lower();
                        }
                    }
                }
                _ => self.window.set_keep_above(self.pinned),
            }
        }

        fn bounds(&self) -> Vec<Rect> {
            let chosen = |m: &Monitor| {
                self.backend != Backend::LayerShell || self.output.as_ref() == Some(&m.key)
            };
            read_monitors()
                .into_iter()
                .filter(|(_, m)| chosen(m))
                .map(|(_, m)| m.work)
                .collect()
        }
    }

    pub fn attach_overlay(window: &WebviewWindow, sink: Sink) -> HostResult<()> {
        let page = window.clone();
        on_main(window.app_handle(), move || {
            let known = with_overlay(|o| {
                o.sink = Some(sink);
                o.window.clone()
            });
            let (Some(window), Ok(built)) = (known, page.gtk_window()) else {
                disarm();
                return Err(ErrorCode::WindowFailed);
            };
            if window != built {
                return Err(ErrorCode::WindowFailed);
            }
            let page = find_page(window.upcast_ref()).unwrap_or_else(|| window.clone().upcast());
            linux_paint::native::mend(&page);
            follow_pointer(&page);
            follow_displays();
            Ok(())
        })?
    }

    fn find_page(widget: &gtk::Widget) -> Option<gtk::Widget> {
        if widget.is::<webkit2gtk::WebView>() {
            return Some(widget.clone());
        }
        let container = widget.downcast_ref::<gtk::Container>()?;
        container.children().iter().find_map(find_page)
    }

    fn release_pointer(native_only: bool) {
        let ended = with_overlay(|o| {
            if native_only && !o.native_drag {
                return None;
            }
            o.pointer.release()
        });
        if let Some(Some(event)) = ended {
            report(event);
        }
    }

    /// On X11 GTK receives the entire grab even when WebKit never delivers
    /// the page's first pointer move (xfwm4). Own the left gesture here so
    /// even one motion before release moves the box. Wayland uses the page.
    fn follow_pointer(page: &gtk::Widget) {
        page.add_events(
            gdk::EventMask::BUTTON_PRESS_MASK
                | gdk::EventMask::BUTTON_RELEASE_MASK
                | gdk::EventMask::POINTER_MOTION_MASK,
        );
        page.connect_button_press_event(|_, event| {
            if event.button() == 1 {
                let native = with_overlay(|o| {
                    o.pointer = PointerDrag::Pressed(Press {
                        surface: event.position(),
                        root: event.root(),
                        place: o.place,
                    });
                    o.press_event = (event.button(), event.time());
                    o.native_drag
                });
                if native == Some(true) {
                    return glib::Propagation::Stop;
                }
            } else if event.button() == 3 {
                with_overlay(|o| o.menu_press = Some((**event).clone()));
            }
            glib::Propagation::Proceed
        });
        page.connect_motion_notify_event(|_, event| {
            let change = with_overlay(|o| {
                if !o.native_drag {
                    return None;
                }
                let held = !o.locked && event.state().contains(gdk::ModifierType::BUTTON1_MASK);
                o.pointer.x11_motion(event.root(), held)
            });
            if let Some(Some(event)) = change {
                report(event);
            }
            let moved = with_overlay(|o| {
                let PointerDrag::Dragging(press) = o.pointer else {
                    return None;
                };
                let to = dragged(o.grab, &press, o.committed, event.position(), event.root());
                let to = keep_visible_box(to, o.size, o.region.map(|r| r.timer), &o.bounds());
                if to == o.place {
                    return None;
                }
                o.place = to;
                o.apply_place();
                Some(to)
            });
            if let Some(Some((left, top))) = moved {
                report(NativeEvent::Moved { left, top });
            }
            glib::Propagation::Proceed
        });
        page.connect_button_release_event(|_, event| {
            if event.button() == 1 {
                release_pointer(false);
            }
            glib::Propagation::Proceed
        });
        page.connect_grab_broken_event(|_, event| {
            if !event.is_keyboard() {
                release_pointer(true);
            }
            glib::Propagation::Proceed
        });
    }

    pub fn begin_drag(window: &WebviewWindow) -> HostResult<()> {
        on_main(window.app_handle(), || {
            enum Drag {
                Ours,
                Managers(gtk::ApplicationWindow, Press, (u32, u32)),
                /// Let go before the page's request arrived.
                Over,
            }
            let drag = with_overlay(|o| match o.pointer {
                PointerDrag::Idle => Drag::Over,
                PointerDrag::Dragging(_) => Drag::Ours,
                PointerDrag::Pressed(press)
                    if o.backend == Backend::LayerShell || o.unmanaged || o.native_drag =>
                {
                    o.pointer = PointerDrag::Dragging(press);
                    Drag::Ours
                }
                PointerDrag::Pressed(press) => {
                    o.pointer = PointerDrag::Idle;
                    Drag::Managers(o.window.clone(), press, o.press_event)
                }
            });
            match drag {
                None => return Err(ErrorCode::StaleWindow),
                Some(Drag::Ours) => {}
                Some(Drag::Over) => report(NativeEvent::DragEnded),
                Some(Drag::Managers(window, press, (button, time))) => {
                    let (x, y) = press.root;
                    window.begin_move_drag(button as i32, x as i32, y as i32, time);
                    if overlay_backend() == Backend::X11 {
                        await_release(window);
                    }
                }
            }
            Ok(())
        })?
    }

    /// The window manager has the pointer now and does not say when it is
    /// let go; X11 can be asked.
    fn await_release(window: gtk::ApplicationWindow) {
        glib::timeout_add_local(Duration::from_millis(100), move || {
            let held = || {
                let pointer = window.display().default_seat()?.pointer()?;
                let (_, _, _, state) = window.window()?.device_position(&pointer);
                Some(state.contains(gdk::ModifierType::BUTTON1_MASK))
            };
            if held() == Some(true) {
                return glib::ControlFlow::Continue;
            }
            report(NativeEvent::DragEnded);
            glib::ControlFlow::Break
        });
    }

    /// Once for the process: the display outlives every overlay.
    fn follow_displays() {
        thread_local!(static FOLLOWED: std::cell::Cell<bool> = const { std::cell::Cell::new(false) });
        if FOLLOWED.with(|followed| followed.replace(true)) {
            return;
        }
        let Some(display) = gdk::Display::default() else {
            return;
        };
        let changed = || report(NativeEvent::Displays);
        fn follow(monitor: &gdk::Monitor) {
            let changed = |_: &gdk::Monitor| report(NativeEvent::Displays);
            monitor.connect_geometry_notify(changed);
            monitor.connect_workarea_notify(changed);
            monitor.connect_scale_factor_notify(changed);
        }
        for i in 0..display.n_monitors() {
            if let Some(monitor) = display.monitor(i) {
                follow(&monitor);
            }
        }
        display.connect_monitor_added(move |_, monitor| {
            follow(monitor);
            changed();
        });
        display.connect_monitor_removed(move |_, _| changed());
        let screen = display.default_screen();
        screen.connect_monitors_changed(move |_| changed());
        screen.connect_size_changed(move |_| changed());
    }

    /// Every monitor with GDK's own handle. Layer-shell margins count from
    /// the output's corner, everything else from the desktop's.
    fn read_monitors() -> Vec<(gdk::Monitor, Monitor)> {
        let Some(display) = gdk::Display::default() else {
            return Vec::new();
        };
        let backend = overlay_backend();
        let screen = display.default_screen();
        let monitors: Vec<gdk::Monitor> = (0..display.n_monitors())
            .filter_map(|i| display.monitor(i))
            .collect();
        let rect = |r: gdk::Rectangle| Rect::new(r.x(), r.y(), r.width(), r.height());
        let names: Vec<(String, Rect)> = monitors
            .iter()
            .enumerate()
            .map(|(i, monitor)| {
                let parts = [
                    monitor.manufacturer().map(String::from),
                    monitor.model().map(String::from),
                    connector(&screen, i as c_int),
                ];
                let mut parts: Vec<String> = parts.into_iter().flatten().collect();
                parts.dedup();
                (parts.join(" "), rect(monitor.geometry()))
            })
            .collect();
        assign_keys(backend, &names)
            .into_iter()
            .zip(monitors)
            .map(|(key, monitor)| {
                let area = rect(monitor.geometry());
                let work = match backend {
                    Backend::LayerShell => Rect::new(0, 0, area.w, area.h),
                    _ => rect(monitor.workarea()),
                };
                let known = Monitor {
                    key,
                    area,
                    work,
                    scale: f64::from(monitor.scale_factor()),
                    primary: monitor.is_primary(),
                };
                (monitor, known)
            })
            .collect()
    }

    /// `eDP-1`, `HDMI-A-1`. GDK 3 has it only in a deprecated call.
    fn connector(screen: &gdk::Screen, index: c_int) -> Option<String> {
        // SAFETY: a live screen; the returned string, or null, is ours.
        unsafe {
            let name = gdk::ffi::gdk_screen_get_monitor_plug_name(screen.to_glib_none().0, index);
            glib::translate::from_glib_full(name)
        }
    }

    pub fn monitors(app: &AppHandle) -> Vec<Monitor> {
        on_main(app, || {
            read_monitors().into_iter().map(|(_, m)| m).collect()
        })
        .unwrap_or_default()
    }

    pub fn place_overlay(window: &WebviewWindow, placed: &Placed) {
        let placed = placed.clone();
        let _ = on_main(window.app_handle(), move || {
            let backend = overlay_backend();
            let output = (backend == Backend::LayerShell && placed.position)
                .then(|| {
                    read_monitors()
                        .into_iter()
                        .find(|(_, m)| m.key == placed.monitor)
                })
                .flatten();
            // Record the new size and place before touching GTK so any
            // synchronous configure event reads the new coordinates.
            let Some((window, output_changed)) = with_overlay(|o| {
                o.size = (placed.width, placed.height);
                if placed.position {
                    o.place = (placed.left, placed.top);
                }
                let changed = output.is_some() && o.output.as_ref() != Some(&placed.monitor);
                (o.window.clone(), changed)
            }) else {
                return;
            };
            let surface = window.window();
            for step in place_steps(backend, surface.is_some(), &placed, output_changed) {
                match step {
                    PlaceStep::SetLayerMonitor => {
                        if let (Some((output, _)), Some(shell)) = (&output, layer_shell()) {
                            with_overlay(|o| {
                                // SAFETY: a live layer window and monitor on the GTK thread.
                                unsafe {
                                    (shell.set_monitor)(
                                        pointer(&o.window),
                                        output.to_glib_none().0,
                                    );
                                }
                                o.output = Some(placed.monitor.clone());
                            });
                        }
                    }
                    PlaceStep::ApplyLayerMargins => {
                        with_overlay(|o| o.apply_place());
                    }
                    PlaceStep::MoveWindow(left, top) => window.move_(left, top),
                    PlaceStep::SetSizeRequest(w, h) => window.set_size_request(w, h),
                    PlaceStep::MoveResizeSurface(left, top, w, h) => {
                        if let Some(surface) = &surface {
                            surface.move_resize(left, top, w, h);
                        }
                    }
                    PlaceStep::ResizeSurface(w, h) => {
                        if let Some(surface) = &surface {
                            surface.resize(w, h);
                        }
                    }
                    PlaceStep::ResizeWindow(w, h) => window.resize(w, h),
                }
            }
        });
    }

    pub fn lock_available() -> bool {
        true
    }

    pub fn region_available() -> bool {
        matches!(overlay_backend(), Backend::X11 | Backend::LayerShell)
    }

    /// Hide the overlay temporarily while a Battle Practice round draws its own timer.
    pub fn hide_overlay(window: &WebviewWindow) {
        let page = window.clone();
        let _ = on_main(window.app_handle(), move || {
            release_pointer(true);
            let _ = page.hide();
        });
    }

    /// The window was made to accept no focus.
    pub fn show_overlay(window: &WebviewWindow) -> HostResult<()> {
        window.show().map_err(|_| ErrorCode::WindowFailed)
    }

    /// A GTK menu grabs the input and gives it back by itself.
    pub fn prior_focus(_window: &WebviewWindow) -> Option<PriorFocus> {
        None
    }

    pub fn restore_focus(_window: &WebviewWindow, _prior: PriorFocus) {}

    extern "C" {
        /// In libgdk-3, which has no binding for it here.
        fn gdk_x11_get_server_time(window: *mut gdk::ffi::GdkWindow) -> u32;
    }

    /// Mutter leaves a minimised window where it is when the request to raise
    /// it has no time, and Tauri's has none. The server's clock is the one
    /// such a request is judged by. A Wayland window has no such request.
    pub fn raise_window(window: &WebviewWindow) -> bool {
        if overlay_backend() != Backend::X11 {
            return false;
        }
        let page = window.clone();
        on_main(window.app_handle(), move || {
            let Ok(window) = page.gtk_window() else {
                return false;
            };
            window.deiconify();
            window.show();
            let Some(surface) = window.window() else {
                return false;
            };
            // The clock is read from a property change of this window.
            surface.set_events(surface.events() | gdk::EventMask::PROPERTY_CHANGE_MASK);
            // SAFETY: a live, realized X11 window on the GTK thread, which
            // hears its own property changes.
            let now = unsafe { gdk_x11_get_server_time(surface.to_glib_none().0) };
            window.present_with_time(now);
            true
        })
        .unwrap_or(false)
    }

    thread_local! {
        static MENU: RefCell<Option<gtk::Menu>> = const { RefCell::new(None) };
    }

    /// The timer's menu, at the pointer. Tauri's own menu belongs to no
    /// window: on a layer surface it is then no popup at all, and the
    /// compositor puts it in the middle of the screen, under the timer.
    pub fn open_menu(app: &AppHandle, _window: &WebviewWindow, rows: Vec<Row>) -> bool {
        let host = app.clone();
        on_main(app, move || {
            let asked = with_overlay(|o| Some((o.window.clone(), o.menu_press.take()?)));
            let Some((window, press)) = asked.flatten() else {
                return false;
            };
            let (Some(surface), Some((x, y))) = (press.window(), press.coords()) else {
                return false;
            };
            let menu = gtk::Menu::new();
            fill_menu(&host, &menu, rows);
            menu.set_attach_widget(Some(&window));
            menu.show_all();
            menu.popup_at_rect(
                &surface,
                &gdk::Rectangle::new(x as i32, y as i32, 1, 1),
                gdk::Gravity::SouthEast,
                gdk::Gravity::NorthWest,
                Some(&press),
            );
            // Nothing else keeps it, and one closed earlier goes here.
            if let Some(before) = MENU.with(|slot| slot.borrow_mut().replace(menu)) {
                // SAFETY: its last use; no other reference is kept.
                unsafe { before.destroy() };
            }
            true
        })
        .unwrap_or(false)
    }

    fn fill_menu(app: &AppHandle, menu: &gtk::Menu, rows: Vec<Row>) {
        for row in rows {
            let item: gtk::MenuItem = match row {
                Row::Separator => gtk::SeparatorMenuItem::new().upcast(),
                Row::Submenu {
                    text,
                    enabled,
                    rows,
                } => {
                    let inner = gtk::Menu::new();
                    fill_menu(app, &inner, rows);
                    let item = gtk::MenuItem::with_label(&text);
                    item.set_sensitive(enabled);
                    item.set_submenu(Some(&inner));
                    item
                }
                Row::Item {
                    action,
                    text,
                    enabled,
                } => {
                    let item = gtk::MenuItem::with_label(&text);
                    item.set_sensitive(enabled);
                    let app = app.clone();
                    item.connect_activate(move |_| windows::menu_action(&app, action));
                    item
                }
                Row::Check {
                    action,
                    text,
                    enabled,
                    checked,
                } => {
                    let item = gtk::CheckMenuItem::with_label(&text);
                    item.set_sensitive(enabled);
                    // Before anyone listens: it counts as a choice.
                    item.set_active(checked);
                    let app = app.clone();
                    item.connect_activate(move |_| windows::menu_action(&app, action));
                    item.upcast()
                }
            };
            menu.append(&item);
        }
    }

    pub fn set_pinned(window: &WebviewWindow, pinned: bool) -> HostResult<()> {
        if overlay_backend() == Backend::Wayland {
            return Err(ErrorCode::Unsupported);
        }
        on_main(window.app_handle(), move || {
            with_overlay(|o| {
                o.pinned = pinned;
                o.apply_pinned();
            })
            .ok_or(ErrorCode::StaleWindow)
        })?
    }

    pub fn set_passthrough(window: &WebviewWindow, locked: bool) -> HostResult<()> {
        on_main(window.app_handle(), move || {
            with_overlay(|o| {
                o.locked = locked;
                o.apply_input_shape();
            })
            .ok_or(ErrorCode::StaleWindow)
        })?
    }

    pub fn set_overlay_region(window: &WebviewWindow, region: Option<Region>) -> HostResult<()> {
        if !region_available() {
            return Ok(());
        }
        on_main(window.app_handle(), move || {
            with_overlay(|o| {
                o.region = region;
                o.apply_input_shape();
            })
            .ok_or(ErrorCode::StaleWindow)
        })?
    }

    // -- every window

    /// The title bar follows GTK's own dark preference, which Tauri sets.
    pub fn set_dark_frame(_window: &WebviewWindow, _dark: bool) {}

    /// A lean page: local files only, no media capture, no page cache.
    /// `lost` hears when its web process ends by itself.
    pub fn prepare_page(
        window: &WebviewWindow,
        role: Role,
        lost: impl Fn(PageLoss) + Send + 'static,
    ) {
        let features = page_features(role, &os_env);
        let tuned = window.with_webview(move |page| {
            let page = page.inner();
            if let Some(settings) = WebViewExt::settings(&page) {
                settings.set_enable_webgl(features.webgl);
                settings.set_enable_webaudio(false);
                settings.set_enable_media_stream(false);
                settings.set_enable_mediasource(false);
                settings.set_enable_encrypted_media(false);
                settings.set_enable_page_cache(false);
                settings.set_hardware_acceleration_policy(if features.acceleration {
                    HardwareAccelerationPolicy::Always
                } else {
                    HardwareAccelerationPolicy::Never
                });
            }
            page.connect_web_process_terminated(move |_, reason| {
                if reason != WebProcessTerminationReason::TerminatedByApi {
                    lost(PageLoss::Page);
                }
            });
            // A page that outlives its window can keep a web process
            // alive until the app quits.
            if let Some(window) = page.toplevel() {
                window.connect_destroy(move |_| page.terminate_web_process());
            }
        });
        if let Err(error) = tuned {
            eprintln!("webkit settings: {error}");
        }
    }

    pub fn ask_close(
        app: &AppHandle,
        window: Option<&WebviewWindow>,
        title: &str,
        texts: &CloseTexts,
        unsaved: bool,
    ) -> CloseAnswer {
        let (answer, answered) = mpsc::channel();
        let (window, title, texts) = (window.cloned(), title.to_owned(), *texts);
        let asked = on_main(app, move || {
            let parent = window.and_then(|window| window.gtk_window().ok());
            let dialog = gtk::MessageDialog::new(
                parent.as_ref(),
                gtk::DialogFlags::DESTROY_WITH_PARENT,
                gtk::MessageType::Question,
                gtk::ButtonsType::None,
                texts.question,
            );
            dialog.set_title(&title);
            let detail = match unsaved {
                true => format!("{}\n\n{}", texts.detail, texts.unsaved),
                false => texts.detail.to_owned(),
            };
            dialog.set_secondary_text(Some(&detail));
            dialog.add_button(texts.quit, gtk::ResponseType::No);
            dialog.add_button(texts.cancel, gtk::ResponseType::Cancel);
            dialog.add_button(texts.keep, gtk::ResponseType::Yes);
            dialog.set_default_response(gtk::ResponseType::Yes);
            // Not `run`: its inner loop would hold up every other request.
            dialog.connect_response(move |dialog, response| {
                let _ = answer.send(match response {
                    gtk::ResponseType::Yes => CloseAnswer::KeepRunning,
                    gtk::ResponseType::No => CloseAnswer::Quit,
                    _ => CloseAnswer::Cancel,
                });
                dialog.close();
            });
            dialog.show_all();
            dialog.present();
        });
        match asked {
            Ok(()) => answered.recv().unwrap_or(CloseAnswer::Cancel),
            Err(_) => CloseAnswer::Cancel,
        }
    }

    pub struct FineTimer;

    impl FineTimer {
        /// Linux timers need no raising.
        pub fn begin() -> Option<Self> {
            None
        }
    }
}
