//! Fallback for targets without a desktop backend. macOS uses its native app.

use std::path::{Path, PathBuf};

use tauri::{AppHandle, WebviewWindow};

use super::{PageLoss, PriorFocus, Sink};
use crate::{
    dto::{ErrorCode, Role},
    menu::{CloseTexts, Row},
    placement::{Backend, Monitor, Placed, Region},
    windows::CloseAnswer,
    HostResult,
};

/// Before any window or toolkit is initialized.
pub fn preflight() -> HostResult<()> {
    Ok(())
}

pub fn error_log() -> Option<PathBuf> {
    None
}

pub fn show_fatal(_message: &str, _log: Option<&Path>) {}

pub fn instance_lock() -> Option<PathBuf> {
    None
}

pub fn overlay_backend() -> Backend {
    Backend::Wayland
}

pub fn lock_available() -> bool {
    false
}

pub fn region_available() -> bool {
    false
}

pub fn tray_supported() -> bool {
    false
}

pub fn system_prefers_dark() -> bool {
    false
}

pub fn system_draws(_text: &str) -> bool {
    true
}

pub fn before_overlay(_app: &AppHandle) -> HostResult<()> {
    Ok(())
}

pub fn abandon_overlay(_app: &AppHandle) {}

pub fn attach_overlay(_window: &WebviewWindow, _sink: Sink) -> HostResult<()> {
    Ok(())
}

pub fn prepare_page(
    _window: &WebviewWindow,
    _role: Role,
    _lost: impl Fn(PageLoss) + Send + 'static,
) {
}

pub fn set_dark_frame(_window: &WebviewWindow, _dark: bool) {}

pub fn monitors(_app: &AppHandle) -> Vec<Monitor> {
    Vec::new()
}

pub fn place_overlay(_window: &WebviewWindow, _placed: &Placed) {}

pub fn hide_overlay(window: &WebviewWindow) {
    let _ = window.hide();
}

pub fn show_overlay(window: &WebviewWindow) -> HostResult<()> {
    window.show().map_err(|_| ErrorCode::WindowFailed)
}

/// Whether the platform raised it itself; if not, Tauri's own calls do.
pub fn raise_window(_window: &WebviewWindow) -> bool {
    false
}

/// Whether the platform opened its own menu; if not, Tauri's does.
pub fn open_menu(_app: &AppHandle, _window: &WebviewWindow, _rows: Vec<Row>) -> bool {
    false
}

pub fn prior_focus(_window: &WebviewWindow) -> Option<PriorFocus> {
    None
}

pub fn restore_focus(_window: &WebviewWindow, _prior: PriorFocus) {}

pub fn set_pinned(_window: &WebviewWindow, _pinned: bool) -> HostResult<()> {
    Err(ErrorCode::Unsupported)
}

pub fn set_passthrough(_window: &WebviewWindow, _locked: bool) -> HostResult<()> {
    Err(ErrorCode::Unsupported)
}

pub fn set_overlay_region(_window: &WebviewWindow, _region: Option<Region>) -> HostResult<()> {
    Ok(())
}

pub fn begin_drag(_window: &WebviewWindow) -> HostResult<()> {
    Err(ErrorCode::Unsupported)
}

pub fn ask_close(
    _app: &AppHandle,
    _window: Option<&WebviewWindow>,
    _title: &str,
    _texts: &CloseTexts,
    _unsaved: bool,
) -> CloseAnswer {
    CloseAnswer::Quit
}

pub fn open_external(url: &str) -> HostResult<()> {
    if super::is_web_url(url) {
        Err(ErrorCode::Unsupported)
    } else {
        Err(ErrorCode::InvalidUrl)
    }
}

pub struct FineTimer;

impl FineTimer {
    pub fn begin() -> Option<Self> {
        None
    }
}
