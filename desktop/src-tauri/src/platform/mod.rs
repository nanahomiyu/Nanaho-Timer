//! Each platform provides the same functions. Other targets use `stub`.

/// The Linux backend selection works on Unix without loading GTK.
#[cfg(unix)]
pub mod linux;
#[cfg(unix)]
pub mod linux_paint;
#[cfg(not(any(target_os = "windows", target_os = "linux")))]
mod stub;
#[cfg(target_os = "windows")]
mod windows;

#[cfg(target_os = "linux")]
use linux::native as imp;
#[cfg(not(any(target_os = "windows", target_os = "linux")))]
use stub as imp;
#[cfg(target_os = "windows")]
use windows as imp;

use std::{
    fs::{self, File, TryLockError},
    io::{self, Write},
    path::{Path, PathBuf},
    sync::{Arc, Mutex, PoisonError},
};

use crate::{dto::ErrorCode, HostResult};

pub use imp::{
    abandon_overlay, ask_close, attach_overlay, before_overlay, begin_drag, hide_overlay,
    lock_available, monitors, open_external, open_menu, overlay_backend, place_overlay, preflight,
    prepare_page, prior_focus, raise_window, region_available, restore_focus, set_dark_frame,
    set_overlay_region, set_passthrough, set_pinned, show_overlay, system_draws,
    system_prefers_dark, tray_supported,
};

/// Win32 window-style bits stripped from the overlay HWND so `SetWindowRgn`
/// never causes Windows to paint a classic non-client caption or border.
pub const WIN32_WS_POPUP: u32 = 0x8000_0000;
pub const WIN32_WS_CAPTION: u32 = 0x00C0_0000;
pub const WIN32_WS_BORDER: u32 = 0x0080_0000;
pub const WIN32_WS_DLGFRAME: u32 = 0x0040_0000;
pub const WIN32_WS_SYSMENU: u32 = 0x0008_0000;
pub const WIN32_WS_THICKFRAME: u32 = 0x0004_0000;
pub const WIN32_WS_MINIMIZEBOX: u32 = 0x0002_0000;
pub const WIN32_WS_MAXIMIZEBOX: u32 = 0x0001_0000;

/// Plain `WS_POPUP` with all non-client chrome bits removed, preserving
/// visibility and clipping flags.
pub fn overlay_win32_style(current: u32) -> u32 {
    const CHROME: u32 = WIN32_WS_CAPTION
        | WIN32_WS_BORDER
        | WIN32_WS_DLGFRAME
        | WIN32_WS_SYSMENU
        | WIN32_WS_THICKFRAME
        | WIN32_WS_MINIMIZEBOX
        | WIN32_WS_MAXIMIZEBOX;
    (current & !CHROME) | WIN32_WS_POPUP
}

/// The window that had the focus before the overlay or its menu took it, by its
/// native handle. Only Windows has one: elsewhere neither takes the focus.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PriorFocus(pub isize);

/// What had the focus before a press or the menu. A click on the overlay while another
/// window of this app has it makes the system activate the overlay at the
/// press, before the page asks for its menu: then it is the window the
/// overlay was activated `from` (0: none known). `menu`, the owner of the last
/// menu, stands for the overlay: a right click beside an open menu finds it.
#[cfg_attr(not(target_os = "windows"), allow(dead_code))]
fn focus_before(overlay: isize, menu: isize, foreground: isize, from: isize) -> Option<PriorFocus> {
    let ours = |window| window == overlay || window == menu;
    let prior = if ours(foreground) { from } else { foreground };
    (prior != 0 && !ours(prior)).then_some(PriorFocus(prior))
}

/// Whether the focus goes back: the overlay still has it (no other app or
/// window was chosen since) and the window before is still there.
#[cfg_attr(not(target_os = "windows"), allow(dead_code))]
fn gives_back(overlay: isize, foreground: isize, prior: PriorFocus, exists: bool) -> bool {
    foreground == overlay && prior.0 != overlay && exists
}

/// What ended under a page.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PageLoss {
    /// Only what draws the page: loading it again starts another.
    Page,
    /// The whole browser (WebView2): this window can load nothing any more.
    Browser,
}

/// What the overlay's native window reports, on the main thread.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NativeEvent {
    /// Monitors, work areas or scales changed.
    Displays,
    /// A native pointer gesture crossed the drag threshold.
    DragStarted,
    /// The window's top left, in the backend's coordinates.
    Moved { left: i32, top: i32 },
    /// The pointer let go of the window.
    DragEnded,
}

pub type Sink = Arc<dyn Fn(NativeEvent) + Send + Sync>;

/// Raises the system timer to 1 ms while an overlay is up, only when
/// `NANAHO_TIMER_1MS=1` asks for the comparison. Balanced: dropping ends it.
pub fn set_fine_timer(active: bool) {
    static HELD: Mutex<Option<imp::FineTimer>> = Mutex::new(None);
    let mut held = HELD.lock().unwrap_or_else(PoisonError::into_inner);
    if !active {
        *held = None;
    } else if held.is_none() && std::env::var_os("NANAHO_TIMER_1MS").is_some_and(|v| v == "1") {
        *held = imp::FineTimer::begin();
    }
}

/// Become this user's only writer. Held until the process ends.
pub fn claim_instance() -> HostResult<()> {
    static HELD: Mutex<Option<File>> = Mutex::new(None);
    let Some(path) = imp::instance_lock() else {
        return Ok(());
    };
    match try_claim(&path) {
        Ok(Some(file)) => {
            *HELD.lock().unwrap_or_else(PoisonError::into_inner) = Some(file);
            Ok(())
        }
        Ok(None) => Err(ErrorCode::Busy),
        // An unusable folder must not keep the timer from running.
        Err(error) => {
            eprintln!("instance lock: {error}");
            Ok(())
        }
    }
}

/// `None` if another holder has the lock, which the system drops with its
/// process.
pub fn try_claim(path: &Path) -> io::Result<Option<File>> {
    if let Some(dir) = path.parent() {
        fs::create_dir_all(dir)?;
    }
    let file = File::options()
        .create(true)
        .truncate(false)
        .write(true)
        .open(path)?;
    match file.try_lock() {
        Ok(()) => Ok(Some(file)),
        Err(TryLockError::WouldBlock) => Ok(None),
        Err(TryLockError::Error(error)) => Err(error),
    }
}

/// A failure that ends the app: to stderr, the error log and, where there is
/// one, a system dialog. The dialog does not depend on the log.
pub fn report_fatal(message: &str) {
    eprintln!("Nanaho Timer: {message}");
    let written = imp::error_log().and_then(|path| append(path, message));
    imp::show_fatal(message, written.as_deref());
}

fn append(path: PathBuf, message: &str) -> Option<PathBuf> {
    if let Some(dir) = path.parent() {
        fs::create_dir_all(dir).ok()?;
    }
    let mut file = fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(&path)
        .ok()?;
    writeln!(file, "{message}").ok()?;
    Some(path)
}

/// Only a plain web address reaches the system's opener.
fn is_web_url(url: &str) -> bool {
    url.starts_with("https://") && !url.contains(|c: char| c.is_control() || c.is_whitespace())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_log_is_appended_and_its_directory_made() {
        let dir = std::env::temp_dir().join(format!("nanaho-log-{}", std::process::id()));
        let path = dir.join("state/error.log");
        assert_eq!(append(path.clone(), "one"), Some(path.clone()));
        assert_eq!(append(path.clone(), "two"), Some(path.clone()));
        assert_eq!(fs::read_to_string(&path).expect("log"), "one\ntwo\n");
        // A file where a directory is needed: reported, not a panic.
        assert_eq!(append(path.join("x"), "three"), None);
        fs::remove_dir_all(dir).expect("cleanup");
    }

    #[test]
    fn focus_returns_only_from_the_overlay_to_a_live_window() {
        let (overlay, game, other) = (1, 2, 3);
        assert!(gives_back(overlay, overlay, PriorFocus(game), true));
        // The user switched to another app, or an action opened a window.
        assert!(!gives_back(overlay, other, PriorFocus(game), true));
        assert!(!gives_back(overlay, game, PriorFocus(game), true));
        // Nothing is in front for a moment.
        assert!(!gives_back(overlay, 0, PriorFocus(game), true));
        assert!(!gives_back(overlay, overlay, PriorFocus(game), false));
        assert!(!gives_back(overlay, overlay, PriorFocus(overlay), true));
    }

    #[test]
    fn the_menu_knows_the_window_the_press_took_the_focus_from() {
        let (overlay, setup, game, menu) = (1, 2, 3, 4);
        for from in [0, setup, overlay] {
            // Another program keeps the focus until the menu opens.
            assert_eq!(
                focus_before(overlay, menu, game, from),
                Some(PriorFocus(game))
            );
            assert_eq!(focus_before(overlay, menu, 0, from), None);
        }
        let prior = focus_before(overlay, menu, overlay, setup);
        assert_eq!(prior, Some(PriorFocus(setup)));
        assert!(gives_back(overlay, overlay, PriorFocus(setup), true));
        assert_eq!(focus_before(overlay, menu, overlay, 0), None);
        assert_eq!(focus_before(overlay, menu, overlay, overlay), None);
        // The menu before is still in front, or the press took the focus from
        // it: neither is a window to go back to.
        assert_eq!(focus_before(overlay, menu, menu, 0), None);
        assert_eq!(focus_before(overlay, menu, overlay, menu), None);
    }

    #[test]
    fn overlay_win32_style_strips_chrome_and_sets_popup() {
        const WS_VISIBLE: u32 = 0x1000_0000;
        const WS_CLIPSIBLINGS: u32 = 0x0400_0000;
        const WS_CLIPCHILDREN: u32 = 0x0200_0000;
        let tao_undecorated = WS_VISIBLE
            | WS_CLIPSIBLINGS
            | WS_CLIPCHILDREN
            | WIN32_WS_CAPTION
            | WIN32_WS_SYSMENU
            | WIN32_WS_THICKFRAME
            | WIN32_WS_MINIMIZEBOX
            | WIN32_WS_MAXIMIZEBOX;
        let plain = overlay_win32_style(tao_undecorated);
        assert_ne!(plain & WIN32_WS_POPUP, 0);
        assert_eq!(plain & WIN32_WS_CAPTION, 0);
        assert_eq!(plain & WIN32_WS_BORDER, 0);
        assert_eq!(plain & WIN32_WS_DLGFRAME, 0);
        assert_eq!(plain & WIN32_WS_SYSMENU, 0);
        assert_eq!(plain & WIN32_WS_THICKFRAME, 0);
        assert_eq!(plain & WIN32_WS_MINIMIZEBOX, 0);
        assert_eq!(plain & WIN32_WS_MAXIMIZEBOX, 0);
        assert_eq!(
            plain & (WS_VISIBLE | WS_CLIPSIBLINGS | WS_CLIPCHILDREN),
            WS_VISIBLE | WS_CLIPSIBLINGS | WS_CLIPCHILDREN
        );
    }

    #[test]
    fn only_web_addresses_are_opened() {
        assert!(is_web_url("https://allb.game-db.tw/order/1"));
        for url in [
            "http://a.example",
            "file:///etc/passwd",
            "https://a b",
            "https://a\n",
            "calc.exe",
        ] {
            assert!(!is_web_url(url), "{url}");
        }
    }
}
