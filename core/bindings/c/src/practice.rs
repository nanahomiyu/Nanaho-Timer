//! C entry points for battle practice (docs/core-contracts.md section 14),
//! mirrored in `include/nanaho_core.h` and wrapped by `Practice.swift`.
//! Sessions are handles in the generation-checked table (kind 3, spec 10.10).
//! Records are the core's flat `int64_t` slot layouts, written into
//! caller-owned buffers whose capacity comes with the pointer: a null or short
//! buffer is refused before the session is touched, so a refused poll or tap
//! never advances the round. Nothing allocates.

use core::ffi::c_void;

use nanaho_core::practice as pr;

use crate::handles::{Held, Table};

static SESSIONS: Table<pr::PracticeSession, 3> = Table::new();

fn handle_out(h: u64) -> *mut c_void {
    usize::try_from(h).map_or(core::ptr::null_mut(), core::ptr::without_provenance_mut)
}

fn handle_in(p: *mut c_void) -> u64 {
    p.addr() as u64
}

fn session(p: *mut c_void) -> Option<Held<'static, pr::PracticeSession>> {
    SESSIONS.get(handle_in(p))
}

/// Whether `out` can take a `len`-element record.
fn fits<T>(out: *const T, capacity: usize, len: usize) -> bool {
    !out.is_null() && capacity >= len
}

/// Copies `values` to `out` (exactly `values.len()` elements); false when null.
///
/// # Safety
/// A non-null `out` must point to `values.len()` writable `T`.
unsafe fn write<T: Copy>(values: &[T], out: *mut T) -> bool {
    if out.is_null() {
        return false;
    }
    // SAFETY: caller contract; `values` is live and does not overlap `out`.
    unsafe { core::ptr::copy_nonoverlapping(values.as_ptr(), out, values.len()) };
    true
}

/// Layout constants (`CONSTANTS` order); returns the count, writing at most
/// `capacity`.
///
/// # Safety
/// A non-null `out` must point to `capacity` writable `int64_t`.
#[no_mangle]
pub unsafe extern "C" fn nanaho_practice_constants(out: *mut i64, capacity: usize) -> usize {
    let n = capacity.min(pr::CONSTANT_COUNT);
    if let Some(src) = pr::CONSTANTS.get(..n) {
        // SAFETY: caller contract; n <= capacity.
        unsafe { write(src, out) };
    }
    pr::CONSTANT_COUNT
}

/// A new round (config sanitized by the core); null when every slot is taken.
#[no_mangle]
pub extern "C" fn nanaho_practice_new(
    seed: u32,
    minutes: i64,
    cooldown: bool,
    start_cs: i64,
    end_cs: i64,
) -> *mut c_void {
    let config = pr::PracticeConfig::new(seed, minutes, cooldown, start_cs, end_cs);
    handle_out(SESSIONS.insert(pr::PracticeSession::new(config)))
}

/// Frees a round; any value is accepted (stale, repeated, foreign or null).
#[no_mangle]
pub extern "C" fn nanaho_practice_free(session_handle: *mut c_void) {
    SESSIONS.remove(handle_in(session_handle));
}

/// `poll(elapsed)` into `out` (`out_len` >= `NANAHO_PRACTICE_EVENT_LEN`); false
/// for a bad handle or a null / short `out` (the session is not advanced then).
///
/// # Safety
/// A non-null `out` must point to `out_len` writable `int64_t`.
#[no_mangle]
pub unsafe extern "C" fn nanaho_practice_poll(
    session_handle: *mut c_void,
    elapsed: i64,
    out: *mut i64,
    out_len: usize,
) -> bool {
    if !fits(out, out_len, pr::EVENT_LEN) {
        return false;
    }
    let Some(mut s) = session(session_handle) else {
        return false;
    };
    let ev = s.poll(elapsed).to_slots();
    // SAFETY: caller contract.
    unsafe { write(&ev, out) }
}

/// `tap(slot, elapsed)` into `out` (`out_len` >= `NANAHO_PRACTICE_EVENT_LEN`);
/// false for a bad handle or a null / short `out` (the tap is not applied then).
///
/// # Safety
/// A non-null `out` must point to `out_len` writable `int64_t`.
#[no_mangle]
pub unsafe extern "C" fn nanaho_practice_tap(
    session_handle: *mut c_void,
    slot: i64,
    elapsed: i64,
    out: *mut i64,
    out_len: usize,
) -> bool {
    if !fits(out, out_len, pr::EVENT_LEN) {
        return false;
    }
    let Some(mut s) = session(session_handle) else {
        return false;
    };
    let slot = usize::try_from(slot).unwrap_or(usize::MAX);
    let ev = s.tap(slot, elapsed).to_slots();
    // SAFETY: caller contract.
    unsafe { write(&ev, out) }
}

/// Session state into `out` (`out_len` >= `NANAHO_PRACTICE_STATE_LEN`).
///
/// # Safety
/// A non-null `out` must point to `out_len` writable `int64_t`.
#[no_mangle]
pub unsafe extern "C" fn nanaho_practice_state(
    session_handle: *mut c_void,
    out: *mut i64,
    out_len: usize,
) -> bool {
    if !fits(out, out_len, pr::STATE_LEN) {
        return false;
    }
    let Some(s) = session(session_handle) else {
        return false;
    };
    let st = s.state_slots();
    // SAFETY: caller contract.
    unsafe { write(&st, out) }
}

/// Report into `report` (`report_len` >= `NANAHO_PRACTICE_REPORT_LEN`) and the
/// histogram into `histogram` (`hist_len` >= `NANAHO_PRACTICE_HIST_LEN`); false
/// when either is null or short.
///
/// # Safety
/// Non-null pointers must point to that many writable elements.
#[no_mangle]
pub unsafe extern "C" fn nanaho_practice_report(
    session_handle: *mut c_void,
    report: *mut i64,
    report_len: usize,
    histogram: *mut i32,
    hist_len: usize,
) -> bool {
    if !fits(report, report_len, pr::REPORT_LEN) || !fits(histogram, hist_len, pr::HIST_LEN) {
        return false;
    }
    let Some(s) = session(session_handle) else {
        return false;
    };
    let slots = s.report().to_slots();
    let hist = s.totals().histogram.map(i32::from);
    drop(s);
    // SAFETY: caller contract.
    unsafe { write(&slots, report) && write(&hist, histogram) }
}

#[no_mangle]
pub extern "C" fn nanaho_practice_remaining_ms(r0: i64, elapsed: i64) -> i64 {
    pr::practice_remaining_ms(r0, elapsed)
}

#[no_mangle]
pub extern "C" fn nanaho_practice_battle_start_elapsed(r0: i64, elapsed: i64) -> i64 {
    pr::practice_battle_start_elapsed(r0, elapsed)
}

/// `[minutes, start_cs, end_cs, window_ms, centre_ms]` into `out` (`out_len` >=
/// `NANAHO_PRACTICE_SANITIZED_LEN`).
///
/// # Safety
/// A non-null `out` must point to `out_len` writable `int64_t`.
#[no_mangle]
pub unsafe extern "C" fn nanaho_practice_sanitize(
    minutes: i64,
    start_cs: i64,
    end_cs: i64,
    out: *mut i64,
    out_len: usize,
) -> bool {
    if !fits(out, out_len, pr::SANITIZED_LEN) {
        return false;
    }
    // SAFETY: caller contract.
    unsafe { write(&pr::sanitize_slots(minutes, start_cs, end_cs), out) }
}

/// Judged taps more than the histogram range off for `report` (`len` slots,
/// missing ones read 0; core `far_off_slots`).
///
/// # Safety
/// `report` must point to `len` readable `int64_t` (or be null).
#[no_mangle]
pub unsafe extern "C" fn nanaho_practice_far_off(report: *const i64, len: usize) -> i64 {
    let mut slots = [0i64; pr::REPORT_LEN];
    if !report.is_null() {
        let n = len.min(pr::REPORT_LEN);
        // SAFETY: caller contract; n <= len and <= the buffer.
        unsafe { core::ptr::copy_nonoverlapping(report, slots.as_mut_ptr(), n) };
    }
    pr::far_off_slots(&slots)
}

/// Recommendations for `report` (`len` slots, missing ones read 0) into `out`
/// (`out_len` >= `NANAHO_PRACTICE_RECO_CAPACITY` = 4 x (code, a, b), zero
/// padded); returns the count, -1 when `out` is null or short.
///
/// # Safety
/// `report` must point to `len` readable `int64_t` (or be null with `len` 0);
/// a non-null `out` to `out_len` writable `int64_t`.
#[no_mangle]
pub unsafe extern "C" fn nanaho_practice_recommend(
    report: *const i64,
    len: usize,
    calibration_ms: i64,
    highway_on: bool,
    highway_approach_ms: i64,
    distraction: i32,
    out: *mut i64,
    out_len: usize,
) -> i32 {
    if !fits(out, out_len, pr::MAX_RECOMMENDATIONS * pr::RECO_LEN) {
        return -1;
    }
    let mut slots = [0i64; pr::REPORT_LEN];
    if !report.is_null() {
        let n = len.min(pr::REPORT_LEN);
        // SAFETY: caller contract; n <= len and <= the buffer.
        unsafe { core::ptr::copy_nonoverlapping(report, slots.as_mut_ptr(), n) };
    }
    let input = pr::RecommendInput {
        calibration_ms,
        highway_on,
        highway_approach_ms,
        distraction: pr::sanitize_distraction(i64::from(distraction)),
    };
    let mut recs = [0i64; pr::MAX_RECOMMENDATIONS * pr::RECO_LEN];
    let n = pr::recommend_slots(&slots, &input, &mut recs);
    // SAFETY: caller contract.
    unsafe { write(&recs, out) };
    i32::try_from(n).unwrap_or(-1)
}

#[no_mangle]
pub extern "C" fn nanaho_practice_card_element(kind: i32) -> i32 {
    u8::try_from(kind).map_or(pr::ELEMENT_NONE, pr::card_element)
}

#[no_mangle]
pub extern "C" fn nanaho_practice_card_has_effect(kind: i32) -> bool {
    u8::try_from(kind).is_ok_and(pr::card_has_effect)
}

/// Events (`NanahoDistractionEvent`) the plan of a `session_ms` round at `level`
/// needs; 0 for an empty plan (level off, or a duration outside the 15-minute bound).
#[no_mangle]
pub extern "C" fn nanaho_distraction_capacity(level: i32, session_ms: i64) -> usize {
    pr::distraction_capacity(level, session_ms)
}

/// Writes the plan into `out` (`capacity` events) and returns the count; -1
/// when `out` is null or `capacity` is below `nanaho_distraction_capacity`. An
/// empty plan returns 0 without touching `out` (null allowed).
///
/// # Safety
/// A non-null `out` must point to `capacity` writable `NanahoDistractionEvent`,
/// the first `nanaho_distraction_capacity` of them initialised (zeroed is fine).
#[no_mangle]
pub unsafe extern "C" fn nanaho_distraction_plan(
    seed: u32,
    level: i32,
    session_ms: i64,
    out: *mut pr::DistractionEvent,
    capacity: usize,
) -> i64 {
    let need = pr::distraction_capacity(level, session_ms);
    if need == 0 {
        return 0;
    }
    if out.is_null() || capacity < need {
        return -1;
    }
    // Only the part the plan needs is ever borrowed.
    // SAFETY: caller contract: `need` (<= `capacity`) initialised, aligned events.
    let buf = unsafe { core::slice::from_raw_parts_mut(out, need) };
    pr::distraction_plan(seed, level, session_ms, buf)
        .map_or(-1, |n| i64::try_from(n).unwrap_or(-1))
}
