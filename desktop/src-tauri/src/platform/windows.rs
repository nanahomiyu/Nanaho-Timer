//! Windows: Win32 calls behind small checked wrappers.

use std::{
    env,
    ffi::c_void,
    mem::size_of,
    path::{Path, PathBuf},
    ptr,
    sync::{
        atomic::{AtomicBool, AtomicIsize, Ordering},
        Arc, Mutex, PoisonError,
    },
    thread,
};

use tauri::{AppHandle, Manager, WebviewWindow};
use webview2_com::{
    Microsoft::Web::WebView2::Win32::{
        COREWEBVIEW2_PROCESS_FAILED_KIND, COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED,
        COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_EXITED,
    },
    ProcessFailedEventHandler,
};
use windows_sys::{
    w,
    Win32::{
        Foundation::{HWND, LPARAM, LRESULT, POINT, RECT, WPARAM},
        Graphics::{
            Dwm::DwmSetWindowAttribute,
            Gdi::{
                CreateRectRgn, DeleteObject, EnumDisplayDevicesW, EnumDisplayMonitors,
                GetMonitorInfoW, SetWindowRgn, DISPLAY_DEVICEW, HDC, HMONITOR, MONITORINFO,
                MONITORINFOEXW,
            },
        },
        Media::{timeBeginPeriod, timeEndPeriod},
        System::{
            LibraryLoader::{GetProcAddress, LoadLibraryW},
            Registry::{RegGetValueW, HKEY_CURRENT_USER, RRF_RT_REG_DWORD},
        },
        UI::{
            Controls::{
                TaskDialogIndirect, TASKDIALOGCONFIG, TASKDIALOGCONFIG_0, TASKDIALOG_BUTTON,
                TDF_ALLOW_DIALOG_CANCELLATION, TDF_POSITION_RELATIVE_TO_WINDOW,
                TDF_SIZE_TO_CONTENT, TD_WARNING_ICON,
            },
            HiDpi::{
                GetDpiForMonitor, SetProcessDpiAwarenessContext,
                DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2, MDT_EFFECTIVE_DPI,
            },
            Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass, ShellExecuteW},
            WindowsAndMessaging::{
                AppendMenuW, CreatePopupMenu, CreateWindowExW, DestroyMenu, DestroyWindow,
                GetCursorPos, GetForegroundWindow, GetWindowLongPtrW, GetWindowRect, IsWindow,
                MessageBoxW, PostMessageW, SetForegroundWindow, SetWindowLongPtrW, SetWindowPos,
                ShowWindow, TrackPopupMenuEx, EDD_GET_DEVICE_INTERFACE_NAME, GWL_EXSTYLE,
                GWL_STYLE, HMENU, HWND_NOTOPMOST, HWND_TOPMOST, IDCANCEL, IDNO, IDYES,
                MB_ICONERROR, MB_ICONQUESTION, MB_OK, MB_SETFOREGROUND, MB_YESNOCANCEL, MF_CHECKED,
                MF_GRAYED, MF_POPUP, MF_SEPARATOR, MF_STRING, MINMAXINFO, MONITORINFOF_PRIMARY,
                PBT_APMRESUMEAUTOMATIC, PBT_APMRESUMESUSPEND, SIZE_MAXIMIZED, SIZE_MINIMIZED,
                SIZE_RESTORED, SWP_FRAMECHANGED, SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOOWNERZORDER,
                SWP_NOSIZE, SWP_NOZORDER, SW_HIDE, SW_SHOWNOACTIVATE, SW_SHOWNORMAL, TPM_LEFTALIGN,
                TPM_RETURNCMD, WA_INACTIVE, WM_ACTIVATE, WM_DISPLAYCHANGE, WM_DPICHANGED,
                WM_EXITSIZEMOVE, WM_GETMINMAXINFO, WM_NCACTIVATE, WM_NCCALCSIZE, WM_NCDESTROY,
                WM_NCPAINT, WM_NULL, WM_POWERBROADCAST, WM_SETTINGCHANGE, WM_SIZE, WM_TIMECHANGE,
                WM_WINDOWPOSCHANGED, WS_EX_APPWINDOW, WS_EX_LAYERED, WS_EX_NOACTIVATE,
                WS_EX_TOOLWINDOW, WS_EX_TRANSPARENT, WS_POPUP,
            },
        },
    },
};

use super::{focus_before, gives_back, NativeEvent, PageLoss, PriorFocus, Sink};
use crate::{
    dto::{ErrorCode, Role},
    menu::{Action, CloseTexts, Row},
    placement::{assign_keys, Backend, Monitor, Placed, Rect, Region},
    windows::{self, CloseAnswer},
    HostResult,
};

/// Before any window or toolkit is initialized.
pub fn preflight() -> HostResult<()> {
    // SAFETY: no pointers; it fails harmlessly when a manifest already set it.
    unsafe { SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2) };
    Ok(())
}

pub fn error_log() -> Option<PathBuf> {
    let home = env::var_os("USERPROFILE").map(PathBuf::from);
    Some(
        home.unwrap_or_else(env::temp_dir)
            .join("NanahoTimer-error.log"),
    )
}

/// The single-instance plugin's mutex does it here.
pub fn instance_lock() -> Option<PathBuf> {
    None
}

pub fn show_fatal(message: &str, log: Option<&Path>) {
    let text = match log {
        Some(path) => format!("{message}\n\n{}", path.display()),
        None => message.to_owned(),
    };
    message_box(ptr::null_mut(), &text, "Nanaho Timer", MB_OK | MB_ICONERROR);
}

fn message_box(owner: HWND, text: &str, title: &str, style: u32) -> i32 {
    let (text, title) = (wide(text), wide(title));
    // SAFETY: both strings are NUL-terminated and outlive the call; the owner
    // is null or a window handle, which the system checks.
    unsafe { MessageBoxW(owner, text.as_ptr(), title.as_ptr(), style) }
}

/// UTF-16 with its terminator; a NUL inside would cut the text short.
fn wide(text: &str) -> Vec<u16> {
    text.encode_utf16()
        .filter(|unit| *unit != 0)
        .chain([0])
        .collect()
}

fn from_wide(text: &[u16]) -> String {
    let end = text.iter().position(|unit| *unit == 0);
    String::from_utf16_lossy(&text[..end.unwrap_or(text.len())])
}

fn handle(window: &WebviewWindow) -> HostResult<HWND> {
    window
        .hwnd()
        .map(|hwnd| hwnd.0.cast::<c_void>())
        .map_err(|_| ErrorCode::StaleWindow)
}

pub fn overlay_backend() -> Backend {
    Backend::Win32
}

pub fn lock_available() -> bool {
    true
}

pub fn region_available() -> bool {
    true
}

pub fn tray_supported() -> bool {
    true
}

pub fn system_prefers_dark() -> bool {
    let mut light: u32 = 1;
    let mut size = size_of::<u32>() as u32;
    // SAFETY: the out pointers are valid for the size passed, and the type
    // filter admits only a DWORD.
    let status = unsafe {
        RegGetValueW(
            HKEY_CURRENT_USER,
            w!("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"),
            w!("AppsUseLightTheme"),
            RRF_RT_REG_DWORD,
            ptr::null_mut(),
            (&raw mut light).cast(),
            &raw mut size,
        )
    };
    status == 0 && light == 0
}

/// The system finds a font for every language of the app.
pub fn system_draws(_text: &str) -> bool {
    true
}

const PAGE_SUBCLASS: usize = 0x4e41_4e42;

struct PageHook {
    app: AppHandle,
    window: WebviewWindow,
    role: Role,
    minimized: AtomicBool,
}

/// Tell `lost` when the process that draws the page, or the whole browser,
/// ends. The browser replaces its other helpers (GPU, network) by itself.
fn follow_page(window: &WebviewWindow, lost: impl Fn(PageLoss) + Send + 'static) {
    let followed = window.with_webview(move |webview| {
        let handler = ProcessFailedEventHandler::create(Box::new(move |_, args| {
            let Some(args) = args else { return Ok(()) };
            let mut kind = COREWEBVIEW2_PROCESS_FAILED_KIND::default();
            // SAFETY: a valid out pointer, on the UI thread.
            unsafe { args.ProcessFailedKind(&raw mut kind)? };
            match kind {
                COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_EXITED => lost(PageLoss::Page),
                COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED => lost(PageLoss::Browser),
                _ => {}
            }
            Ok(())
        }));
        let mut token = 0;
        // SAFETY: runs on the UI thread with a live WebView2 controller, which
        // keeps the handler until it closes.
        let added = unsafe {
            webview
                .controller()
                .CoreWebView2()
                .and_then(|page| page.add_ProcessFailed(&handler, &raw mut token))
        };
        if let Err(error) = added {
            eprintln!("webview: its end will not be noticed: {error}");
        }
    });
    if let Err(error) = followed {
        eprintln!("webview: {error}");
    }
}

/// Subclass Setup, Orders and Practice windows so minimize/restore updates
/// WebView2's `SetIsVisible` (pausing the 10 s clock watchdog cleanly and
/// hiding Practice on minimize) and Setup catches OS sleep-resume and
/// time-zone broadcasts immediately.
pub fn prepare_page(window: &WebviewWindow, role: Role, lost: impl Fn(PageLoss) + Send + 'static) {
    follow_page(window, lost);
    if !matches!(role, Role::Setup | Role::Orders | Role::Practice) {
        return;
    }
    let Ok(hwnd) = handle(window) else { return };
    let hwnd = hwnd as isize;
    let hook = Arc::new(PageHook {
        app: window.app_handle().clone(),
        window: window.clone(),
        role,
        minimized: AtomicBool::new(false),
    });
    let _ = window.run_on_main_thread(move || {
        let data = Box::into_raw(Box::new(hook));
        // SAFETY: runs on the window's own UI thread; freed below on failure,
        // else once by `page_proc` on WM_NCDESTROY.
        let ok = unsafe {
            SetWindowSubclass(hwnd as HWND, Some(page_proc), PAGE_SUBCLASS, data as usize) != 0
        };
        if !ok {
            // SAFETY: nothing else holds `data`.
            drop(unsafe { Box::from_raw(data) });
        }
    });
}

unsafe extern "system" fn page_proc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    _id: usize,
    data: usize,
) -> LRESULT {
    let data = data as *mut Arc<PageHook>;
    if message == WM_NCDESTROY {
        // SAFETY: last message of this window; remove subclass before freeing.
        unsafe {
            RemoveWindowSubclass(hwnd, Some(page_proc), PAGE_SUBCLASS);
            drop(Box::from_raw(data));
            return DefSubclassProc(hwnd, message, wparam, lparam);
        }
    }
    // Clone the Arc before forwarding so a reentrant destroy cannot invalidate it.
    // SAFETY: `data` stays alive until WM_NCDESTROY.
    let hook = unsafe { Arc::clone(&*data) };
    // SAFETY: arguments forwarded unchanged.
    let result = unsafe { DefSubclassProc(hwnd, message, wparam, lparam) };
    match message {
        WM_POWERBROADCAST if hook.role == Role::Setup => {
            if wparam == PBT_APMRESUMEAUTOMATIC as usize || wparam == PBT_APMRESUMESUSPEND as usize
            {
                crate::sync_driver::wake(&hook.app);
            }
        }
        WM_TIMECHANGE if hook.role == Role::Setup => {
            let app = hook.app.clone();
            let _ = thread::Builder::new()
                .name("zone-refresh".into())
                .spawn(move || crate::zone::refresh(&app));
        }
        WM_SIZE
            if wparam == SIZE_MINIMIZED as usize
                || wparam == SIZE_RESTORED as usize
                || wparam == SIZE_MAXIMIZED as usize =>
        {
            let minimized = wparam == SIZE_MINIMIZED as usize;
            if hook.minimized.swap(minimized, Ordering::AcqRel) != minimized {
                let _ = hook.window.with_webview(move |webview| {
                    // SAFETY: runs on the UI thread with a live WebView2 controller.
                    let _ = unsafe { webview.controller().SetIsVisible(!minimized) };
                });
                if hook.role == Role::Setup {
                    let _ = crate::sync_driver::watch_status(&hook.app, !minimized);
                }
            }
        }
        _ => {}
    }
    result
}

/// A dark title bar. Builds without the attribute keep the system's.
pub fn set_dark_frame(window: &WebviewWindow, dark: bool) {
    const USE_IMMERSIVE_DARK_MODE: u32 = 20;
    /// The same attribute before Windows 10 20H1.
    const BEFORE_20H1: u32 = 19;
    let Ok(hwnd) = handle(window) else { return };
    let value = i32::from(dark);
    for attribute in [USE_IMMERSIVE_DARK_MODE, BEFORE_20H1] {
        // SAFETY: the value is a BOOL that outlives the call, with its size.
        let result = unsafe {
            DwmSetWindowAttribute(
                hwnd,
                attribute,
                (&raw const value).cast(),
                size_of::<i32>() as u32,
            )
        };
        if result >= 0 {
            return;
        }
    }
}

// ----------------------------------------------------------------- overlay

pub fn before_overlay(_app: &AppHandle) -> HostResult<()> {
    Ok(())
}

pub fn abandon_overlay(_app: &AppHandle) {}

const SUBCLASS: usize = 0x4e41_4e41;

pub fn attach_overlay(window: &WebviewWindow, sink: Sink) -> HostResult<()> {
    let hwnd = handle(window)? as isize;
    let (done, attached) = std::sync::mpsc::channel();
    window
        .run_on_main_thread(move || {
            let data = Box::into_raw(Box::new(sink));
            // SAFETY: this is the window's own thread, which subclassing
            // needs. The box is freed below on failure, else once by the
            // procedure at WM_NCDESTROY.
            let ok = unsafe {
                SetWindowSubclass(hwnd as HWND, Some(overlay_proc), SUBCLASS, data as usize) != 0
            };
            if !ok {
                // SAFETY: nothing else has the pointer.
                drop(unsafe { Box::from_raw(data) });
            } else {
                // Strip tao's caption/border styles immediately so SetWindowRgn
                // never exposes classic non-client chrome.
                let current_style = unsafe { GetWindowLongPtrW(hwnd as HWND, GWL_STYLE) } as u32;
                let plain = super::overlay_win32_style(current_style);
                if plain != current_style {
                    unsafe { SetWindowLongPtrW(hwnd as HWND, GWL_STYLE, plain as _) };
                }
            }
            let _ = done.send(ok);
        })
        .map_err(|_| ErrorCode::WindowFailed)?;
    match attached.recv() {
        Ok(true) => Ok(()),
        _ => Err(ErrorCode::WindowFailed),
    }
}

/// The window the overlay was last activated from, while it is active (0:
/// none, or one of another program, which the system does not name).
static ACTIVATED_FROM: AtomicIsize = AtomicIsize::new(0);

unsafe extern "system" fn overlay_proc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    _id: usize,
    data: usize,
) -> LRESULT {
    let data = data as *mut Sink;
    if message == WM_NCDESTROY {
        // SAFETY: the last message of this window: no call uses `data` after
        // it, and the subclass is removed first.
        unsafe {
            RemoveWindowSubclass(hwnd, Some(overlay_proc), SUBCLASS);
            drop(Box::from_raw(data));
            return DefSubclassProc(hwnd, message, wparam, lparam);
        }
    }
    // Never paint classic non-client chrome or reserve non-client insets even
    // while SetWindowRgn is active.
    if message == WM_NCPAINT {
        return 0;
    }
    if message == WM_NCACTIVATE {
        return 1;
    }
    if message == WM_NCCALCSIZE && wparam != 0 {
        return 0;
    }
    // Tauri handles it first: a report reads the state after the message. The
    // clone survives a destroy inside the call.
    // SAFETY: `data` is the live box until WM_NCDESTROY.
    let sink = unsafe { (*data).clone() };
    // SAFETY: the arguments are passed on unchanged.
    let result = unsafe { DefSubclassProc(hwnd, message, wparam, lparam) };
    match message {
        WM_DISPLAYCHANGE | WM_SETTINGCHANGE | WM_DPICHANGED => sink(NativeEvent::Displays),
        WM_WINDOWPOSCHANGED => {
            let mut rect = RECT::default();
            // SAFETY: a valid out pointer; a dead window only fails.
            if unsafe { GetWindowRect(hwnd, &raw mut rect) } != 0 {
                sink(NativeEvent::Moved {
                    left: rect.left,
                    top: rect.top,
                });
            }
        }
        WM_EXITSIZEMOVE => sink(NativeEvent::DragEnded),
        WM_ACTIVATE => {
            // The low word says which way; `lparam` is the other window.
            let active = (wparam & 0xffff) as u32 != WA_INACTIVE;
            ACTIVATED_FROM.store(if active { lparam } else { 0 }, Ordering::Relaxed);
        }
        WM_GETMINMAXINFO => {
            // SAFETY: for this message `lparam` is null or the system's own
            // structure, writable until the procedure returns.
            if let Some(info) = unsafe { (lparam as *mut MINMAXINFO).as_mut() } {
                allow_any_size(info);
            }
        }
        _ => {}
    }
    result
}

/// tao builds the overlay with a caption style, and the system keeps such a
/// window at least about 136 x 39 px: more than a small timer needs.
fn allow_any_size(info: &mut MINMAXINFO) {
    info.ptMinTrackSize.x = 1;
    info.ptMinTrackSize.y = 1;
}

pub fn monitors(_app: &AppHandle) -> Vec<Monitor> {
    let mut found: Vec<HMONITOR> = Vec::new();
    // SAFETY: the callback gets the pointer to `found` back during this call
    // only.
    unsafe {
        EnumDisplayMonitors(
            ptr::null_mut(),
            ptr::null(),
            Some(collect),
            (&raw mut found) as LPARAM,
        );
    }
    let read: Vec<_> = found.into_iter().filter_map(read_monitor).collect();
    let names: Vec<_> = read
        .iter()
        .map(|(name, monitor)| (name.clone(), monitor.area))
        .collect();
    assign_keys(Backend::Win32, &names)
        .into_iter()
        .zip(read)
        .map(|(key, (_, monitor))| Monitor { key, ..monitor })
        .collect()
}

unsafe extern "system" fn collect(
    monitor: HMONITOR,
    _dc: HDC,
    _rect: *mut RECT,
    found: LPARAM,
) -> i32 {
    // SAFETY: `found` is the vector `monitors` passed for this enumeration.
    unsafe { (*(found as *mut Vec<HMONITOR>)).push(monitor) };
    1
}

fn read_monitor(monitor: HMONITOR) -> Option<(String, Monitor)> {
    let mut info = MONITORINFOEXW::default();
    info.monitorInfo.cbSize = size_of::<MONITORINFOEXW>() as u32;
    // SAFETY: cbSize says this is the EX structure.
    if unsafe { GetMonitorInfoW(monitor, (&raw mut info).cast::<MONITORINFO>()) } == 0 {
        return None;
    }
    let (mut dpi, mut dpi_y) = (96, 96);
    // SAFETY: valid out pointers; on failure they keep 100 %.
    unsafe { GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &raw mut dpi, &raw mut dpi_y) };
    let rect = |r: RECT| Rect::new(r.left, r.top, r.right - r.left, r.bottom - r.top);
    let name = device_path(&info.szDevice).unwrap_or_else(|| from_wide(&info.szDevice));
    Some((
        name,
        Monitor {
            key: String::new(),
            area: rect(info.monitorInfo.rcMonitor),
            work: rect(info.monitorInfo.rcWork),
            scale: f64::from(dpi) / 96.0,
            primary: info.monitorInfo.dwFlags & MONITORINFOF_PRIMARY != 0,
        },
    ))
}

/// The monitor's device interface path: the same for a display on the same
/// port next time, unlike `\\.\DISPLAY1`.
fn device_path(adapter: &[u16; 32]) -> Option<String> {
    let mut device = DISPLAY_DEVICEW {
        cb: size_of::<DISPLAY_DEVICEW>() as u32,
        ..Default::default()
    };
    // SAFETY: `adapter` is NUL-terminated by GetMonitorInfoW, and `cb` is set.
    let found = unsafe {
        EnumDisplayDevicesW(
            adapter.as_ptr(),
            0,
            &raw mut device,
            EDD_GET_DEVICE_INTERFACE_NAME,
        )
    };
    let path = from_wide(&device.DeviceID);
    (found != 0 && !path.is_empty()).then_some(path)
}

/// Move and resize the overlay in one atomic `SetWindowPos` on its own UI
/// thread, so `WM_SIZE` and wry's WebView2 `SetBounds` run synchronously on
/// the owning thread with no cross-thread message race.
pub fn place_overlay(window: &WebviewWindow, placed: &Placed) {
    let Ok(hwnd) = handle(window) else { return };
    let hwnd = hwnd as isize;
    let (left, top, width, height, position) = (
        placed.left,
        placed.top,
        placed.width,
        placed.height,
        placed.position,
    );
    let (done, placed_rx) = std::sync::mpsc::channel();
    let posted = window.run_on_main_thread(move || {
        let keep = if position { 0 } else { SWP_NOMOVE };
        // SAFETY: runs on the HWND's own UI thread; the system checks the
        // handle, and no pointers are passed.
        let ok = unsafe {
            SetWindowPos(
                hwnd as HWND,
                ptr::null_mut(),
                left,
                top,
                width,
                height,
                SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_NOACTIVATE | keep,
            )
        };
        if ok == 0 {
            eprintln!("overlay: SetWindowPos failed");
        }
        let _ = done.send(());
    });
    if posted.is_ok() {
        let _ = placed_rx.recv();
    }
}

// The overlay's styles and its first show go straight to the system. tao ends
// every style change of a visible window with `ShowWindow(SW_SHOW)`, which
// activates it: the game would lose the focus. tao also writes its own copy of
// the styles, so nothing may change this window through Tauri after it is
// built (tao even believes it is still hidden).

/// `current` with what makes the window an overlay: never activated, in
/// neither the taskbar nor Alt+Tab. `locked` lets clicks through, which
/// reaches other processes only on a layered window. `WS_EX_TOPMOST` is not
/// here: the system keeps it, by `SetWindowPos` alone.
fn overlay_ex_style(current: u32, locked: bool) -> u32 {
    const THROUGH: u32 = WS_EX_TRANSPARENT | WS_EX_LAYERED;
    let style = (current | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW) & !(WS_EX_APPWINDOW | THROUGH);
    if locked {
        style | THROUGH
    } else {
        style
    }
}

fn is_locked(hwnd: HWND) -> bool {
    // SAFETY: no pointers; a dead window reads 0.
    let style = unsafe { GetWindowLongPtrW(hwnd, GWL_EXSTYLE) } as u32;
    style & WS_EX_TRANSPARENT != 0
}

fn style_overlay(hwnd: HWND, locked: bool) -> HostResult<()> {
    // SAFETY: no pointers; the system checks the handle.
    let current_style = unsafe { GetWindowLongPtrW(hwnd, GWL_STYLE) } as u32;
    let plain = super::overlay_win32_style(current_style);
    let current = unsafe { GetWindowLongPtrW(hwnd, GWL_EXSTYLE) } as u32;
    let style = overlay_ex_style(current, locked);
    // SAFETY: as above, and styles are no pointers. The SetWindowPos call
    // makes the system take the new styles up.
    let ok = unsafe {
        if plain != current_style {
            SetWindowLongPtrW(hwnd, GWL_STYLE, plain as _);
        }
        SetWindowLongPtrW(hwnd, GWL_EXSTYLE, style as _);
        SetWindowPos(
            hwnd,
            ptr::null_mut(),
            0,
            0,
            0,
            0,
            SWP_NOACTIVATE | SWP_NOZORDER | SWP_NOMOVE | SWP_NOSIZE | SWP_FRAMECHANGED,
        )
    };
    if ok != 0 && is_locked(hwnd) == locked {
        Ok(())
    } else {
        Err(ErrorCode::WindowFailed)
    }
}

/// Hide the overlay without touching tao styles and park its WebView2
/// rendering (used while a Battle Practice round draws its own timer).
pub fn hide_overlay(window: &WebviewWindow) {
    let Ok(hwnd) = handle(window) else { return };
    // SAFETY: no pointers; hides the HWND without changing extended styles.
    unsafe { ShowWindow(hwnd, SW_HIDE) };
    let _ = window.with_webview(|webview| {
        // SAFETY: runs on the UI thread with a live WebView2 controller.
        let _ = unsafe { webview.controller().SetIsVisible(false) };
    });
}

/// Show the overlay without taking the focus.
pub fn show_overlay(window: &WebviewWindow) -> HostResult<()> {
    let hwnd = handle(window)?;
    let _ = window.with_webview(|webview| {
        // SAFETY: runs on the UI thread with a live WebView2 controller.
        let _ = unsafe { webview.controller().SetIsVisible(true) };
    });
    let styled = style_overlay(hwnd, is_locked(hwnd));
    // SAFETY: no pointers. It returns whether the window was visible before.
    unsafe { ShowWindow(hwnd, SW_SHOWNOACTIVATE) };
    styled
}

pub fn set_pinned(window: &WebviewWindow, pinned: bool) -> HostResult<()> {
    let hwnd = handle(window)?;
    let after = if pinned { HWND_TOPMOST } else { HWND_NOTOPMOST };
    // SAFETY: `after` is one of the system's own markers, and no pointers are
    // passed.
    let ok = unsafe {
        SetWindowPos(
            hwnd,
            after,
            0,
            0,
            0,
            0,
            SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_NOMOVE | SWP_NOSIZE,
        )
    };
    if ok != 0 {
        Ok(())
    } else {
        Err(ErrorCode::WindowFailed)
    }
}

pub fn set_passthrough(window: &WebviewWindow, locked: bool) -> HostResult<()> {
    style_overlay(handle(window)?, locked)
}

/// Restrict the overlay HWND (and its child WebView2 window) to `region` in
/// physical px relative to the HWND's top-left, or pass `None` to remove any
/// clip region so the full window is active. Points outside the region pass
/// clicks straight through to the game window underneath.
pub fn set_overlay_region(window: &WebviewWindow, region: Option<Region>) -> HostResult<()> {
    let hwnd = handle(window)? as isize;
    let (done, applied) = std::sync::mpsc::channel();
    window
        .run_on_main_thread(move || {
            let result = match region {
                Some(r) => {
                    // SAFETY: runs on the HWND's own UI thread.
                    let hrgn = unsafe { CreateRectRgn(r.x, r.y, r.x + r.w, r.y + r.h) };
                    if hrgn.is_null() {
                        Err(ErrorCode::WindowFailed)
                    } else {
                        // SAFETY: on non-zero return Windows owns `hrgn` (do NOT delete).
                        // bRedraw = 0 avoids synchronous non-client repaint flashes.
                        let ok = unsafe { SetWindowRgn(hwnd as HWND, hrgn, 0) };
                        if ok == 0 {
                            // SAFETY: SetWindowRgn failed so we still own `hrgn`.
                            unsafe { DeleteObject(hrgn) };
                            Err(ErrorCode::WindowFailed)
                        } else {
                            Ok(())
                        }
                    }
                }
                None => {
                    // SAFETY: null HRGN restores the full window rectangle.
                    let ok = unsafe { SetWindowRgn(hwnd as HWND, ptr::null_mut(), 0) };
                    if ok != 0 {
                        Ok(())
                    } else {
                        Err(ErrorCode::WindowFailed)
                    }
                }
            };
            let _ = done.send(result);
        })
        .map_err(|_| ErrorCode::WindowFailed)?;
    applied.recv().unwrap_or(Err(ErrorCode::WindowFailed))
}

/// What is in front, or was before a press on the overlay.
pub fn prior_focus(window: &WebviewWindow) -> Option<PriorFocus> {
    let overlay = handle(window).ok()?;
    // SAFETY: no arguments; null when nothing is in front.
    let prior = unsafe { GetForegroundWindow() };
    let from = ACTIVATED_FROM.load(Ordering::Relaxed);
    // The owner of a menu that closed is gone, but may still be named here.
    // SAFETY: the system checks the handle.
    let from = match unsafe { IsWindow(from as HWND) } {
        0 => 0,
        _ => from,
    };
    let menu = MENU_OWNER.load(Ordering::Relaxed);
    focus_before(overlay as isize, menu, prior as isize, from)
}

/// Whether the platform raised it itself; if not, Tauri's own calls do.
pub fn raise_window(_window: &WebviewWindow) -> bool {
    false
}

/// The window the last menu belonged to.
static MENU_OWNER: AtomicIsize = AtomicIsize::new(0);

/// The overlay's menu, where the click was. Returns when it closes, so never
/// call it on a thread anything waits for. The menu and its owner live on the
/// calling thread: the main thread shares its input queue with WebView2's
/// process, through the pages' windows, and a menu there may never hear of the
/// mouse.
pub fn open_menu(app: &AppHandle, window: &WebviewWindow, rows: Vec<Row>) -> bool {
    static ONE: Mutex<()> = Mutex::new(());
    let mut at = POINT::default();
    // SAFETY: a valid out pointer; on failure the menu opens at the corner.
    unsafe { GetCursorPos(&raw mut at) };
    // A right click beside an open menu waits here until that one has closed.
    let _one = ONE.lock().unwrap_or_else(PoisonError::into_inner);
    let Ok(overlay) = handle(window) else {
        return true;
    };
    let mut actions = Vec::new();
    // SAFETY: the menu and its owner are made, used and destroyed on this
    // thread, and the system checks every handle.
    let chosen = unsafe {
        let menu = fill_menu(&rows, &mut actions);
        // Never shown. On the click's monitor, whose scale the menu takes.
        let hidden = CreateWindowExW(
            WS_EX_TOOLWINDOW,
            w!("STATIC"),
            ptr::null(),
            WS_POPUP,
            at.x,
            at.y,
            0,
            0,
            ptr::null_mut(),
            ptr::null_mut(),
            ptr::null_mut(),
            ptr::null(),
        );
        MENU_OWNER.store(hidden as isize, Ordering::Relaxed);
        let mut chosen = 0;
        // Without the foreground a click elsewhere would not close it.
        if SetForegroundWindow(hidden) != 0 {
            let how = TPM_LEFTALIGN | TPM_RETURNCMD;
            chosen = TrackPopupMenuEx(menu, how, at.x, at.y, hidden, ptr::null());
            PostMessageW(hidden, WM_NULL, 0, 0);
            // The overlay outlives the owner: it holds the foreground until
            // the controller gives it back or shows the window chosen.
            if GetForegroundWindow() == hidden {
                SetForegroundWindow(overlay);
            }
        } else {
            eprintln!("overlay menu: the system keeps another window in front");
        }
        DestroyWindow(hidden);
        DestroyMenu(menu);
        chosen
    };
    // 0: closed without a choice.
    let chosen = usize::try_from(chosen).ok().and_then(|n| n.checked_sub(1));
    if let Some(action) = chosen.and_then(|n| actions.get(n)) {
        windows::menu_action(app, *action);
    }
    true
}

/// A menu of `rows`; an item's id is its action's place in `actions`, from 1.
unsafe fn fill_menu(rows: &[Row], actions: &mut Vec<Action>) -> HMENU {
    let grayed = |enabled: bool| if enabled { 0 } else { MF_GRAYED };
    // SAFETY: the texts are NUL-terminated and copied by the call, and a menu
    // owns the submenus put into it.
    unsafe {
        let menu = CreatePopupMenu();
        for row in rows {
            let (flags, id, text) = match row {
                Row::Separator => (MF_SEPARATOR, 0, ""),
                Row::Submenu {
                    text,
                    enabled,
                    rows,
                } => {
                    let inner = fill_menu(rows, actions);
                    (MF_POPUP | grayed(*enabled), inner as usize, text.as_str())
                }
                Row::Item {
                    action,
                    text,
                    enabled,
                } => {
                    actions.push(*action);
                    (MF_STRING | grayed(*enabled), actions.len(), text.as_str())
                }
                Row::Check {
                    action,
                    text,
                    enabled,
                    checked,
                } => {
                    actions.push(*action);
                    let mark = if *checked { MF_CHECKED } else { 0 };
                    (
                        MF_STRING | mark | grayed(*enabled),
                        actions.len(),
                        text.as_str(),
                    )
                }
            };
            AppendMenuW(menu, flags, id, wide(text).as_ptr());
        }
        menu
    }
}

/// Give the focus back after a press or the menu. An app switch or a window the menu
/// opened has taken the foreground from the overlay, and keeps it.
pub fn restore_focus(window: &WebviewWindow, prior: PriorFocus) {
    let Ok(overlay) = handle(window) else { return };
    let target = prior.0 as HWND;
    // SAFETY: no pointers are followed, and the system checks the handles. It
    // may refuse the change, which leaves the focus where it is.
    unsafe {
        let exists = IsWindow(target) != 0;
        if gives_back(
            overlay as isize,
            GetForegroundWindow() as isize,
            prior,
            exists,
        ) {
            SetForegroundWindow(target);
        }
    }
}

/// The system's own move loop, which ends in WM_EXITSIZEMOVE.
pub fn begin_drag(window: &WebviewWindow) -> HostResult<()> {
    window.start_dragging().map_err(|_| ErrorCode::WindowFailed)
}

// ------------------------------------------------------------------ system

pub fn ask_close(
    _app: &AppHandle,
    window: Option<&WebviewWindow>,
    title: &str,
    texts: &CloseTexts,
    unsaved: bool,
) -> CloseAnswer {
    let owner = window
        .and_then(|window| handle(window).ok())
        .unwrap_or(ptr::null_mut());
    let pressed = task_dialog(owner, title, texts, unsaved).unwrap_or_else(|| {
        // Its buttons are in the system's language, so the text explains Yes
        // and No instead.
        let text = with_unsaved(
            &format!("{}\n\n{}", texts.question, texts.yes_no),
            texts,
            unsaved,
        );
        let style = MB_YESNOCANCEL | MB_ICONQUESTION | MB_SETFOREGROUND;
        message_box(owner, &text, title, style)
    });
    close_answer(pressed)
}

/// Escape and the dialog's own close button come as IDCANCEL.
fn close_answer(pressed: i32) -> CloseAnswer {
    match pressed {
        IDYES => CloseAnswer::KeepRunning,
        IDNO => CloseAnswer::Quit,
        _ => CloseAnswer::Cancel,
    }
}

fn with_unsaved(text: &str, texts: &CloseTexts, unsaved: bool) -> String {
    if unsaved {
        format!("{text}\n\n{}", texts.unsaved)
    } else {
        text.to_owned()
    }
}

/// The dialog's buttons, in the app's language.
fn close_buttons(texts: &CloseTexts) -> [(i32, &'static str); 3] {
    [
        (IDYES, texts.keep),
        (IDNO, texts.quit),
        (IDCANCEL, texts.cancel),
    ]
}

// commctrl.h packs both to 1 byte. A layout that differs from the system's
// would hand it wild pointers.
#[cfg(target_pointer_width = "64")]
const _: () = {
    assert!(size_of::<TASKDIALOG_BUTTON>() == 12);
    assert!(size_of::<TASKDIALOGCONFIG>() == 160);
};

type TaskDialog = unsafe extern "system" fn(
    *const TASKDIALOGCONFIG,
    *mut i32,
    *mut i32,
    *mut windows_sys::core::BOOL,
) -> windows_sys::core::HRESULT;

// Checked against the declared function; never called, so never imported.
const _: TaskDialog = TaskDialogIndirect;

/// `None` when the process has only the old common controls, which lack it.
/// Looked up at run time: importing it would keep the app from starting there.
fn task_dialog_entry() -> Option<TaskDialog> {
    // SAFETY: NUL-terminated names. The library is a system one the process
    // already holds, and is never freed, so the pointer stays valid; its type
    // is checked above.
    unsafe {
        let library = LoadLibraryW(w!("comctl32.dll"));
        if library.is_null() {
            return None;
        }
        let entry = GetProcAddress(library, c"TaskDialogIndirect".as_ptr().cast())?;
        Some(std::mem::transmute::<
            unsafe extern "system" fn() -> isize,
            TaskDialog,
        >(entry))
    }
}

/// The pressed button's id, or `None` if the dialog could not be shown.
fn task_dialog(owner: HWND, title: &str, texts: &CloseTexts, unsaved: bool) -> Option<i32> {
    let show = task_dialog_entry()?;
    let labels = close_buttons(texts).map(|(id, label)| (id, wide(label)));
    let buttons = labels.each_ref().map(|(id, label)| TASKDIALOG_BUTTON {
        nButtonID: *id,
        pszButtonText: label.as_ptr(),
    });
    let title = wide(title);
    let question = wide(texts.question);
    let detail = wide(&with_unsaved(texts.detail, texts, unsaved));
    let mut flags = TDF_ALLOW_DIALOG_CANCELLATION | TDF_SIZE_TO_CONTENT;
    if !owner.is_null() {
        flags |= TDF_POSITION_RELATIVE_TO_WINDOW;
    }
    let config = TASKDIALOGCONFIG {
        cbSize: size_of::<TASKDIALOGCONFIG>() as u32,
        hwndParent: owner,
        dwFlags: flags,
        pszWindowTitle: title.as_ptr(),
        Anonymous1: TASKDIALOGCONFIG_0 {
            pszMainIcon: if unsaved {
                TD_WARNING_ICON
            } else {
                ptr::null()
            },
        },
        pszMainInstruction: question.as_ptr(),
        pszContent: detail.as_ptr(),
        cButtons: buttons.len() as u32,
        pButtons: buttons.as_ptr(),
        nDefaultButton: IDYES,
        ..Default::default()
    };
    let mut pressed = 0;
    // SAFETY: cbSize is the structure's size, every string is NUL-terminated,
    // and strings, buttons and `pressed` outlive this modal call. The other
    // two results may be null.
    let result = unsafe {
        show(
            &raw const config,
            &raw mut pressed,
            ptr::null_mut(),
            ptr::null_mut(),
        )
    };
    (result >= 0).then_some(pressed)
}

pub fn open_external(url: &str) -> HostResult<()> {
    if !super::is_web_url(url) {
        return Err(ErrorCode::InvalidUrl);
    }
    let url = wide(url);
    // SAFETY: NUL-terminated strings that outlive the call; the rest is null.
    let result = unsafe {
        ShellExecuteW(
            ptr::null_mut(),
            w!("open"),
            url.as_ptr(),
            ptr::null(),
            ptr::null(),
            SW_SHOWNORMAL,
        )
    };
    // Documented as: a value above 32 is success.
    if result as isize > 32 {
        Ok(())
    } else {
        Err(ErrorCode::Internal)
    }
}

pub struct FineTimer;

impl FineTimer {
    pub fn begin() -> Option<Self> {
        // SAFETY: no pointers. Zero is TIMERR_NOERROR; only then is there a
        // period to end.
        (unsafe { timeBeginPeriod(1) } == 0).then_some(FineTimer)
    }
}

impl Drop for FineTimer {
    fn drop(&mut self) {
        // SAFETY: pairs with the successful call in `begin`.
        unsafe { timeEndPeriod(1) };
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use windows_sys::Win32::UI::WindowsAndMessaging::WS_EX_TOPMOST;

    #[test]
    fn the_overlay_style_keeps_the_focus_away() {
        // As tao builds the window: topmost, with a taskbar button.
        let built = WS_EX_TOPMOST | WS_EX_APPWINDOW | WS_EX_NOACTIVATE;
        let open = overlay_ex_style(built, false);
        assert_eq!(open, WS_EX_TOPMOST | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW);
        let locked = overlay_ex_style(open, true);
        assert_eq!(locked, open | WS_EX_TRANSPARENT | WS_EX_LAYERED);
        assert_eq!(overlay_ex_style(locked, false), open);
        // Unpinned stays unpinned.
        assert_eq!(overlay_ex_style(0, true) & WS_EX_TOPMOST, 0);
    }

    #[test]
    fn a_small_overlay_is_not_held_at_the_systems_minimum() {
        let mut info = MINMAXINFO::default();
        (info.ptMinTrackSize.x, info.ptMinTrackSize.y) = (136, 39);
        (info.ptMaxTrackSize.x, info.ptMaxTrackSize.y) = (3860, 2180);
        allow_any_size(&mut info);
        assert_eq!((info.ptMinTrackSize.x, info.ptMinTrackSize.y), (1, 1));
        assert_eq!((info.ptMaxTrackSize.x, info.ptMaxTrackSize.y), (3860, 2180));
    }

    #[test]
    fn the_close_buttons_speak_the_apps_language() {
        for locale in ["en", "zh-Hant", "zh-Hans", "ja"] {
            let texts = crate::menu::close_texts(locale);
            let answers = close_buttons(&texts).map(|(id, label)| (close_answer(id), label));
            assert_eq!(
                answers,
                [
                    (CloseAnswer::KeepRunning, texts.keep),
                    (CloseAnswer::Quit, texts.quit),
                    (CloseAnswer::Cancel, texts.cancel),
                ]
            );
        }
        assert_eq!(close_answer(0), CloseAnswer::Cancel);
    }
}
