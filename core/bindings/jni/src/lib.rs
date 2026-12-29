//! Hand-written JNI binding of `nanaho_core` for the Android app.
//!
//! Exposes static native methods of the Kotlin `object`
//! `com.allbtimer.overlay.NanahoCore` (see `NanahoCore.kt`). No JNA, no
//! reflection, no `JNI_OnLoad`: the JVM resolves these by symbol name, R8 keeps
//! the native method names (`proguard-rules.pro`).
//!
//! FFI safety: every entry point takes primitives, UTF-8 text as a `byte[]`
//! (read with its `GetArrayLength` length, released on every path) or a
//! caller-owned array whose length is checked with `GetArrayLength` before any
//! region copy, so no Java exception is ever left pending by this layer.
//! Nothing here can panic (workspace lints), and the release profile aborts
//! rather than unwinds, so no unwind can cross the `extern "system"` boundary.
//!
//! `no_std`: linking std would add its panic formatting and backtrace
//! symbolizer (about 190 KB of `.text` per ABI) for code that can never run.
//! The panic handler below is unreachable by construction (no-panic lints) and
//! calls libc `abort` if that ever turns out wrong.
//!
//! Per frame: `renderFrame` copies the offsets in and the frame out with two
//! region copies into caller-owned arrays and returns `remaining_ms`; it
//! allocates nothing on either heap.

#![cfg_attr(not(test), no_std)]
#![allow(non_snake_case)]

use core::ffi::c_char;
use jni_sys::{jboolean, jbyteArray, jclass, jdouble, jint, jlong, jlongArray, jstring, JNIEnv};
use nanaho_core as rules;

mod custom;
#[path = "../../c/src/handles.rs"]
mod handles;
mod practice;
mod sync;

/// `ReleaseByteArrayElements` mode: free the buffer without copying back.
const JNI_ABORT: jint = 2;

#[cfg(not(test))]
#[link(name = "c")]
extern "C" {
    fn abort() -> !;
}

#[cfg(not(test))]
#[panic_handler]
fn on_panic(_: &core::panic::PanicInfo<'_>) -> ! {
    // SAFETY: libc abort takes no arguments and never returns.
    unsafe { abort() }
}

/// 32-bit ARM only: the precompiled libcore's EHABI unwind tables reference
/// `rust_eh_personality` even under `panic = "abort"`, and without std nothing
/// defines it, so the armeabi-v7a `.so` would fail to load (unresolved symbol).
/// Nothing ever unwinds here, so it is never called.
#[cfg(all(not(test), target_arch = "arm"))]
#[no_mangle]
pub extern "C" fn rust_eh_personality() {}

/// Layout of the `out` byte array filled by `renderFrame` (mirrored in
/// `NanahoCore.kt`).
const OUT_PHASE: usize = 0;
const OUT_OFFSET_COUNT: usize = OUT_PHASE + 1;
const OUT_OFFSETS: usize = 2;
const OUT_TEXT_LEN: usize = OUT_OFFSETS + rules::FRAME_OFFSET_CAPACITY;
const OUT_TEXT: usize = OUT_TEXT_LEN + 1;
const OUT_LEN: usize = OUT_TEXT + 24;

/// # Safety
/// `env` must be the valid JNIEnv of the calling thread (guaranteed by the JVM
/// for a native method call).
pub(crate) unsafe fn array_len(env: *mut JNIEnv, array: jni_sys::jarray) -> usize {
    if array.is_null() {
        return 0;
    }
    // SAFETY: valid env and non-null array reference from the JVM.
    let len = unsafe { ((**env).v1_1.GetArrayLength)(env, array) };
    usize::try_from(len).unwrap_or(0)
}

/// Canonical text into a new Java string (`hh:mm AM`, `MM:SS:CC`).
///
/// # Safety
/// `env` must be the valid JNIEnv of the calling thread.
unsafe fn new_ascii_string(env: *mut JNIEnv, text: &rules::TimerText) -> jstring {
    let mut buf = [0u8; 32];
    for (slot, byte) in buf.iter_mut().zip(text.as_bytes()) {
        *slot = *byte;
    }
    // buf is NUL-terminated (text is at most 24 bytes) and pure ASCII, which is
    // valid modified UTF-8. SAFETY: valid env; pointer to a live stack buffer.
    unsafe { ((**env).v1_1.NewStringUTF)(env, buf.as_ptr().cast::<c_char>()) }
}

/// Runs `f` over the UTF-8 text in a Java `byte[]` (the Kotlin facade encodes
/// with `encodeToByteArray()`); `None` when the array is null, unreadable or
/// not UTF-8 (the grammar is ASCII-only, so that input is invalid). The length
/// comes from `GetArrayLength`, so nothing depends on a terminator.
///
/// # Safety
/// `env` must be the valid JNIEnv of the calling thread.
pub(crate) unsafe fn with_utf8<T>(
    env: *mut JNIEnv,
    bytes: jbyteArray,
    f: impl FnOnce(&str) -> T,
) -> Option<T> {
    if bytes.is_null() {
        return None;
    }
    // SAFETY: valid env, non-null array.
    let len = unsafe { array_len(env, bytes) };
    // SAFETY: valid env and non-null array reference.
    let elems = unsafe { ((**env).v1_1.GetByteArrayElements)(env, bytes, core::ptr::null_mut()) };
    if elems.is_null() {
        // OutOfMemoryError is pending; the caller returns its error value.
        return None;
    }
    // SAFETY: the JVM returned `len` readable elements, valid until the release.
    let slice = unsafe { core::slice::from_raw_parts(elems.cast::<u8>(), len) };
    let out = core::str::from_utf8(slice).ok().map(f);
    // SAFETY: releases exactly the buffer obtained above, on every path.
    unsafe { ((**env).v1_1.ReleaseByteArrayElements)(env, bytes, elems, JNI_ABORT) };
    out
}

fn packed(t: rules::BattleTime) -> jint {
    jint::from(t.hour)
        .saturating_mul(60)
        .saturating_add(jint::from(t.minute))
}

fn unpack(minutes_of_day: jint) -> Option<rules::BattleTime> {
    let h = u8::try_from(minutes_of_day.checked_div(60)?).ok()?;
    let m = u8::try_from(minutes_of_day.checked_rem(60)?).ok()?;
    (h < 24 && m < 60).then_some(rules::BattleTime { hour: h, minute: m })
}

/// `[PREP, BATTLE, OFFSET_LIMIT, MAX_OFFSETS, CAL_LIMIT, CAL_STEP,
/// FRAME_OFFSET_CAPACITY, OUT_LEN, ...FPS_PRESETS, FPS_DEFAULT]` into `out`; returns the
/// number written (or -1 when `out` is too short).
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_constants(
    env: *mut JNIEnv,
    _class: jclass,
    out: jlongArray,
) -> jint {
    let as_long = |v: usize| jlong::try_from(v).unwrap_or(0);
    let mut values = [0 as jlong; 9 + rules::OVERLAY_FPS_PRESETS.len()];
    let head = [
        rules::PREP_DURATION_MS,
        rules::BATTLE_DURATION_MS,
        rules::OFFSET_MS_LIMIT,
        as_long(rules::MAX_OFFSETS),
        rules::CALIBRATION_MS_LIMIT,
        rules::CALIBRATION_STEP_MS,
        as_long(rules::FRAME_OFFSET_CAPACITY),
        as_long(OUT_LEN),
    ];
    let tail = [rules::OVERLAY_FPS_DEFAULT];
    for (slot, v) in values.iter_mut().zip(
        head.iter()
            .chain(rules::OVERLAY_FPS_PRESETS.iter())
            .chain(tail.iter()),
    ) {
        *slot = *v;
    }
    // SAFETY: valid env.
    if unsafe { array_len(env, out) } < values.len() {
        return -1;
    }
    let n = jint::try_from(values.len()).unwrap_or(0);
    // SAFETY: length checked above; source is a live stack array.
    unsafe { ((**env).v1_1.SetLongArrayRegion)(env, out, 0, n, values.as_ptr()) };
    n
}

/// The per-frame call. Reads `offsetCount` offsets (capped at the array length
/// and `FRAME_OFFSET_CAPACITY`), writes the frame into `out` (layout above) and
/// returns `remaining_ms`; returns -1 and writes nothing when `out` is shorter
/// than `OUT_LEN`.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_renderFrame(
    env: *mut JNIEnv,
    _class: jclass,
    now_ms: jlong,
    battle_start_ms: jlong,
    show_centiseconds: jboolean,
    offsets: jlongArray,
    offset_count: jint,
    out: jbyteArray,
) -> jlong {
    // SAFETY: valid env for both length queries.
    if unsafe { array_len(env, out) } < OUT_LEN {
        return -1;
    }
    let wanted = usize::try_from(offset_count).unwrap_or(0);
    // SAFETY: valid env.
    let n = wanted
        .min(unsafe { array_len(env, offsets) })
        .min(rules::FRAME_OFFSET_CAPACITY);
    let mut offset_buf = [0 as jlong; rules::FRAME_OFFSET_CAPACITY];
    if n > 0 {
        // SAFETY: n <= array length and <= buffer length.
        unsafe {
            ((**env).v1_1.GetLongArrayRegion)(
                env,
                offsets,
                0,
                jint::try_from(n).unwrap_or(0),
                offset_buf.as_mut_ptr(),
            );
        }
    }
    let frame = rules::render_frame(
        now_ms,
        battle_start_ms,
        show_centiseconds,
        offset_buf.get(..n).unwrap_or(&[]),
    );
    let mut bytes = [0u8; OUT_LEN];
    let text = frame.text.as_bytes();
    for (at, v) in [
        (OUT_PHASE, frame.phase.code()),
        (OUT_OFFSET_COUNT, frame.offset_count),
    ] {
        if let Some(slot) = bytes.get_mut(at) {
            *slot = v;
        }
    }
    for (slot, v) in bytes.iter_mut().skip(OUT_OFFSETS).zip(frame.offset_seconds) {
        *slot = v;
    }
    if let Some(slot) = bytes.get_mut(OUT_TEXT_LEN) {
        *slot = u8::try_from(text.len()).unwrap_or(0);
    }
    for (slot, v) in bytes.iter_mut().skip(OUT_TEXT).zip(text) {
        *slot = *v;
    }
    let len = jint::try_from(OUT_LEN).unwrap_or(0);
    // SAFETY: out length checked above; bytes is a live stack array. u8 -> i8
    // reinterpretation is the JNI byte convention.
    unsafe { ((**env).v1_1.SetByteArrayRegion)(env, out, 0, len, bytes.as_ptr().cast()) };
    frame.remaining_ms
}

/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_formatTimer(
    env: *mut JNIEnv,
    _class: jclass,
    remaining_ms: jlong,
    show_centiseconds: jboolean,
) -> jstring {
    let text = rules::format_timer(remaining_ms, show_centiseconds);
    // SAFETY: valid env.
    unsafe { new_ascii_string(env, &text) }
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_offsetSeconds(
    _env: *mut JNIEnv,
    _class: jclass,
    remaining_ms: jlong,
    offset_ms: jlong,
) -> jint {
    jint::from(rules::offset_seconds(remaining_ms, offset_ms))
}

/// Seconds field (0-59) of offset readout `offset_ms` at `now_ms` for the
/// battle at `battle_start_ms`: classify and offset in one primitive call (the
/// setup screen's live offset preview; no array, no string).
#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_frameOffsetSeconds(
    _env: *mut JNIEnv,
    _class: jclass,
    now_ms: jlong,
    battle_start_ms: jlong,
    offset_ms: jlong,
) -> jint {
    let remaining = rules::snapshot(battle_start_ms, now_ms).remaining_ms;
    jint::from(rules::offset_seconds(remaining, offset_ms))
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_chooseBattleStartMs(
    _env: *mut JNIEnv,
    _class: jclass,
    yesterday_ms: jlong,
    today_ms: jlong,
    tomorrow_ms: jlong,
    now_ms: jlong,
) -> jlong {
    rules::choose_battle_start_ms([yesterday_ms, today_ms, tomorrow_ms], now_ms)
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_scheduleNeedsRefresh(
    _env: *mut JNIEnv,
    _class: jclass,
    now_ms: jlong,
    computed_at_ms: jlong,
    battle_start_ms: jlong,
) -> jboolean {
    rules::schedule_needs_refresh(now_ms, computed_at_ms, battle_start_ms)
}

/// `hour * 60 + minute`, or -1 outside the grammar.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_parseBattleTimeUtf8(
    env: *mut JNIEnv,
    _class: jclass,
    text: jbyteArray,
) -> jint {
    // SAFETY: valid env.
    unsafe {
        with_utf8(env, text, |s| {
            rules::parse_battle_time(s).map(packed).unwrap_or(-1)
        })
    }
    .unwrap_or(-1)
}

/// Packed battle time, or -1 (hour) / -2 (minute) / -3 (meridiem) / -4 (bad
/// string).
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_composeBattleTimeUtf8(
    env: *mut JNIEnv,
    _class: jclass,
    hour_12: jbyteArray,
    minute: jbyteArray,
    meridiem: jbyteArray,
) -> jint {
    // SAFETY (all three): valid env.
    let result = unsafe {
        with_utf8(env, hour_12, |h| {
            with_utf8(env, minute, |m| {
                with_utf8(env, meridiem, |p| rules::compose_battle_time(h, m, p))
            })
        })
    };
    match result.flatten().flatten() {
        Some(Ok(t)) => packed(t),
        Some(Err(rules::BattleTimeError::Hour)) => -1,
        Some(Err(rules::BattleTimeError::Minute)) => -2,
        Some(Err(rules::BattleTimeError::Meridiem)) => -3,
        _ => -4,
    }
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_defaultBattleTime(
    _env: *mut JNIEnv,
    _class: jclass,
    local_hour: jint,
) -> jint {
    let hour = u8::try_from(local_hour.rem_euclid(24)).unwrap_or(0);
    packed(rules::default_battle_time(hour))
}

/// Canonical `hh:mm AM` text of a packed battle time (null when out of range).
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_battleTimeText(
    env: *mut JNIEnv,
    _class: jclass,
    minutes_of_day: jint,
) -> jstring {
    match unpack(minutes_of_day) {
        // SAFETY: valid env.
        Some(t) => unsafe { new_ascii_string(env, &t.to_text()) },
        None => core::ptr::null_mut(),
    }
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_sanitizeCalibrationMs(
    _env: *mut JNIEnv,
    _class: jclass,
    value: jdouble,
) -> jlong {
    rules::sanitize_calibration_ms(value)
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_sanitizeOverlayFps(
    _env: *mut JNIEnv,
    _class: jclass,
    value: jlong,
) -> jlong {
    rules::sanitize_overlay_fps(value)
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_offsetInRange(
    _env: *mut JNIEnv,
    _class: jclass,
    offset_ms: jlong,
) -> jboolean {
    rules::offset_in_range(offset_ms)
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_snapUtcMsToCentisecond(
    _env: *mut JNIEnv,
    _class: jclass,
    utc_ms: jlong,
) -> jlong {
    rules::snap_utc_ms_to_centisecond(utc_ms)
}

/// Display instant of a raw clock reading (`display_utc_ms`): floor to ms,
/// add the calibration lead, snap.
#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_displayUtcMs(
    _env: *mut JNIEnv,
    _class: jclass,
    utc_ns: jlong,
    lead_ms: jlong,
) -> jlong {
    rules::display_utc_ms(utc_ns, lead_ms)
}

/// Frame grid (section 9): writes `[frame_ms, render_ms, next_frame_ms,
/// wait_ns]` into `out` (length >= 4, checked); returns `render_ms`, or
/// `Long.MIN_VALUE` when `out` is too short (nothing written).
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_frameTick(
    env: *mut JNIEnv,
    _class: jclass,
    utc_ns: jlong,
    lead_ms: jlong,
    fps: jlong,
    out: jlongArray,
) -> jlong {
    // SAFETY: valid env.
    if unsafe { array_len(env, out) } < 4 {
        return jlong::MIN;
    }
    let t = rules::frame_tick(utc_ns, lead_ms, fps);
    let values: [jlong; 4] = [t.frame_ms, t.render_ms, t.next_frame_ms, t.wait_ns];
    // SAFETY: length checked above; source is a live stack array.
    unsafe { ((**env).v1_1.SetLongArrayRegion)(env, out, 0, 4, values.as_ptr()) };
    t.render_ms
}
