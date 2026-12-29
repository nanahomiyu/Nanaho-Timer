//! Hand-written C ABI of `nanaho_core` for the Apple apps (iOS 16 / macOS 13).
//!
//! Built as a static library into `NanahoCore.xcframework` together with
//! `include/nanaho_core.h` and its module map (module `NanahoCoreC`) by
//! `core/scripts/build_xcframework.sh`; `NanahoCore.swift` is the thin Swift
//! facade the app calls.
//!
//! `no_std`, like the Android JNI layer: UniFFI needs std, whose panic,
//! formatting and backtrace code made up most of the iOS executable growth.
//! The per-frame call [`nanaho_render_frame`] fills a caller-owned
//! [`NanahoFrame`] (readout bytes, phase, every offset readout) and allocates
//! nothing; strings cross as (pointer, length), never NUL-terminated.
//!
//! FFI safety: every pointer is null-checked, a buffer is written only up to
//! its stated capacity, and nothing here can panic (workspace lints). The panic
//! handler aborts and is unreachable by construction; no unwind can cross the
//! `extern "C"` boundary.

#![cfg_attr(not(any(test, feature = "host-test")), no_std)]

use nanaho_core as rules;

#[cfg(not(feature = "host-test"))]
mod custom;
/// The customisation exports, public in host-test builds only.
#[cfg(feature = "host-test")]
pub mod custom;
#[cfg(not(feature = "host-test"))]
mod handles;
/// The handle table itself, public in host-test builds only.
#[cfg(feature = "host-test")]
pub mod handles;
#[cfg(not(feature = "host-test"))]
mod practice;
/// The practice exports, public in host-test builds only.
#[cfg(feature = "host-test")]
pub mod practice;
#[cfg(feature = "host-test")]
pub mod sync;
#[cfg(not(feature = "host-test"))]
mod sync;

#[cfg(not(any(test, feature = "host-test")))]
extern "C" {
    fn abort() -> !;
}

#[cfg(not(any(test, feature = "host-test")))]
#[panic_handler]
fn on_panic(_: &core::panic::PanicInfo<'_>) -> ! {
    // SAFETY: libc abort takes no arguments and never returns.
    unsafe { abort() }
}

/// The precompiled libcore / compiler_builtins objects reference
/// `rust_eh_personality` even under `panic = "abort"`, and without std nothing
/// defines it: a link that loads every archive member (`-all_load`, `-ObjC`)
/// would fail. Nothing ever unwinds here, so it is never called.
#[cfg(not(any(test, feature = "host-test")))]
#[no_mangle]
pub extern "C" fn rust_eh_personality() {}

/// Size of [`NanahoFrame::text`] (`NANAHO_TEXT_CAPACITY`).
pub const TEXT_CAPACITY: usize = 24;

/// Mirrors `NanahoFrame` in `nanaho_core.h`.
#[repr(C)]
pub struct NanahoFrame {
    pub remaining_ms: i64,
    pub phase: u8,
    pub offset_count: u8,
    pub text_len: u8,
    pub offset_seconds: [u8; rules::FRAME_OFFSET_CAPACITY],
    pub text: [u8; TEXT_CAPACITY],
}

/// `len` items at `ptr`, or empty when `ptr` is null.
///
/// # Safety
/// A non-null `ptr` must point to `len` readable, initialised items that stay
/// valid for `'a`.
pub(crate) unsafe fn slice<'a, T>(ptr: *const T, len: usize) -> &'a [T] {
    if ptr.is_null() || len == 0 {
        return &[];
    }
    // SAFETY: caller contract above.
    unsafe { core::slice::from_raw_parts(ptr, len) }
}

/// `len` bytes at `ptr` as UTF-8 (`None` when not UTF-8).
///
/// # Safety
/// As [`slice`].
pub(crate) unsafe fn text<'a>(ptr: *const u8, len: usize) -> Option<&'a str> {
    // SAFETY: caller contract.
    core::str::from_utf8(unsafe { slice(ptr, len) }).ok()
}

/// Copies `bytes` into the caller's buffer; returns the length, or 0 when the
/// buffer is null or too small.
///
/// # Safety
/// A non-null `out` must point to `capacity` writable bytes.
pub(crate) unsafe fn write_bytes(bytes: &[u8], out: *mut u8, capacity: usize) -> usize {
    if out.is_null() || capacity < bytes.len() {
        return 0;
    }
    // SAFETY: capacity checked; the regions cannot overlap (ours is a local).
    unsafe { core::ptr::copy_nonoverlapping(bytes.as_ptr(), out, bytes.len()) };
    bytes.len()
}

fn packed(t: rules::BattleTime) -> i32 {
    i32::from(t.hour)
        .saturating_mul(60)
        .saturating_add(i32::from(t.minute))
}

/// The per-frame call (see the header).
///
/// # Safety
/// `offsets` must point to `offset_count` readable `i64` (or be null), `out`
/// to a writable `NanahoFrame` (or be null).
#[no_mangle]
pub unsafe extern "C" fn nanaho_render_frame(
    now_ms: i64,
    battle_start_ms: i64,
    show_centiseconds: bool,
    offsets: *const i64,
    offset_count: usize,
    out: *mut NanahoFrame,
) {
    if out.is_null() {
        return;
    }
    let count = offset_count.min(rules::FRAME_OFFSET_CAPACITY);
    // SAFETY: caller contract; at most `offset_count` items are read.
    let offsets = unsafe { slice(offsets, count) };
    let frame = rules::render_frame(now_ms, battle_start_ms, show_centiseconds, offsets);
    let bytes = frame.text.as_bytes();
    let mut text = [0u8; TEXT_CAPACITY];
    for (slot, b) in text.iter_mut().zip(bytes) {
        *slot = *b;
    }
    // SAFETY: `out` is non-null and writable (caller contract).
    unsafe {
        out.write(NanahoFrame {
            remaining_ms: frame.remaining_ms,
            phase: frame.phase.code(),
            offset_count: frame.offset_count,
            text_len: u8::try_from(bytes.len()).unwrap_or(0),
            offset_seconds: frame.offset_seconds,
            text,
        });
    }
}

/// # Safety
/// `out` must point to `capacity` writable `i64` (or be null).
#[no_mangle]
pub unsafe extern "C" fn nanaho_constants(out: *mut i64, capacity: usize) -> usize {
    let as_long = |v: usize| i64::try_from(v).unwrap_or(0);
    let head = [
        rules::PREP_DURATION_MS,
        rules::BATTLE_DURATION_MS,
        rules::OFFSET_MS_LIMIT,
        as_long(rules::MAX_OFFSETS),
        rules::CALIBRATION_MS_LIMIT,
        rules::CALIBRATION_STEP_MS,
        as_long(rules::FRAME_OFFSET_CAPACITY),
    ];
    let mut n = 0usize;
    let tail = [rules::OVERLAY_FPS_DEFAULT];
    for (i, v) in head
        .iter()
        .chain(rules::OVERLAY_FPS_PRESETS.iter())
        .chain(tail.iter())
        .enumerate()
    {
        if !out.is_null() && i < capacity {
            // SAFETY: i < capacity (caller contract on `out`).
            unsafe { out.add(i).write(*v) };
        }
        n = n.saturating_add(1);
    }
    n
}

#[no_mangle]
pub extern "C" fn nanaho_choose_battle_start_ms(
    yesterday_ms: i64,
    today_ms: i64,
    tomorrow_ms: i64,
    now_ms: i64,
) -> i64 {
    rules::choose_battle_start_ms([yesterday_ms, today_ms, tomorrow_ms], now_ms)
}

#[no_mangle]
pub extern "C" fn nanaho_schedule_needs_refresh(
    now_ms: i64,
    computed_at_ms: i64,
    battle_start_ms: i64,
) -> bool {
    rules::schedule_needs_refresh(now_ms, computed_at_ms, battle_start_ms)
}

/// # Safety
/// `text` must point to `len` readable bytes (or be null).
#[no_mangle]
pub unsafe extern "C" fn nanaho_parse_battle_time(text_ptr: *const u8, len: usize) -> i32 {
    // SAFETY: caller contract.
    match unsafe { text(text_ptr, len) } {
        Some(s) => rules::parse_battle_time(s).map_or(-1, packed),
        None => -1,
    }
}

/// # Safety
/// Each pointer must point to its length in readable bytes (or be null).
#[no_mangle]
pub unsafe extern "C" fn nanaho_compose_battle_time(
    hour_12: *const u8,
    hour_len: usize,
    minute: *const u8,
    minute_len: usize,
    meridiem: *const u8,
    meridiem_len: usize,
) -> i32 {
    // SAFETY (all three): caller contract.
    let parts = unsafe {
        (
            text(hour_12, hour_len),
            text(minute, minute_len),
            text(meridiem, meridiem_len),
        )
    };
    let (Some(h), Some(m), Some(p)) = parts else {
        return -4;
    };
    match rules::compose_battle_time(h, m, p) {
        Ok(t) => packed(t),
        Err(rules::BattleTimeError::Hour) => -1,
        Err(rules::BattleTimeError::Minute) => -2,
        Err(_) => -3,
    }
}

#[no_mangle]
pub extern "C" fn nanaho_default_battle_time(local_hour: u8) -> i32 {
    packed(rules::default_battle_time(local_hour % 24))
}

/// # Safety
/// `out` must point to `capacity` writable bytes (or be null).
#[no_mangle]
pub unsafe extern "C" fn nanaho_battle_time_text(
    minutes_of_day: i32,
    out: *mut u8,
    capacity: usize,
) -> usize {
    let (Some(h), Some(m)) = (
        minutes_of_day.checked_div(60),
        minutes_of_day.checked_rem(60),
    ) else {
        return 0;
    };
    let (Ok(hour), Ok(minute)) = (u8::try_from(h), u8::try_from(m)) else {
        return 0;
    };
    if hour >= 24 || minute >= 60 {
        return 0;
    }
    let t = rules::BattleTime { hour, minute }.to_text();
    // SAFETY: caller contract.
    unsafe { write_bytes(t.as_bytes(), out, capacity) }
}

/// # Safety
/// `out` must point to `capacity` writable bytes (or be null).
#[no_mangle]
pub unsafe extern "C" fn nanaho_format_timer(
    remaining_ms: i64,
    show_centiseconds: bool,
    out: *mut u8,
    capacity: usize,
) -> usize {
    let t = rules::format_timer(remaining_ms, show_centiseconds);
    // SAFETY: caller contract.
    unsafe { write_bytes(t.as_bytes(), out, capacity) }
}

#[no_mangle]
pub extern "C" fn nanaho_offset_seconds(remaining_ms: i64, offset_ms: i64) -> u8 {
    rules::offset_seconds(remaining_ms, offset_ms)
}

#[no_mangle]
pub extern "C" fn nanaho_sanitize_calibration_ms(value: f64) -> i64 {
    rules::sanitize_calibration_ms(value)
}

#[no_mangle]
pub extern "C" fn nanaho_sanitize_overlay_fps(value: i64) -> i64 {
    rules::sanitize_overlay_fps(value)
}

#[no_mangle]
pub extern "C" fn nanaho_offset_in_range(offset_ms: i64) -> bool {
    rules::offset_in_range(offset_ms)
}

#[no_mangle]
pub extern "C" fn nanaho_snap_utc_ms_to_centisecond(utc_ms: i64) -> i64 {
    rules::snap_utc_ms_to_centisecond(utc_ms)
}

#[no_mangle]
pub extern "C" fn nanaho_display_utc_ms(utc_ns: i64, lead_ms: i64) -> i64 {
    rules::display_utc_ms(utc_ns, lead_ms)
}

/// One frame-grid scheduling decision (section 9), written into `*out`.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct NanahoFrameTick {
    pub frame_ms: i64,
    pub render_ms: i64,
    pub next_frame_ms: i64,
    pub wait_ns: i64,
}

/// # Safety
/// `out` must point to a writable `NanahoFrameTick` (or be null).
#[no_mangle]
pub unsafe extern "C" fn nanaho_frame_tick(
    utc_ns: i64,
    lead_ms: i64,
    fps: i64,
    out: *mut NanahoFrameTick,
) {
    if out.is_null() {
        return;
    }
    let t = rules::frame_tick(utc_ns, lead_ms, fps);
    // SAFETY: `out` is non-null and writable (caller contract).
    unsafe {
        out.write(NanahoFrameTick {
            frame_ms: t.frame_ms,
            render_ms: t.render_ms,
            next_frame_ms: t.next_frame_ms,
            wait_ns: t.wait_ns,
        });
    }
}
