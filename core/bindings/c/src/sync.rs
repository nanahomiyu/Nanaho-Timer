//! Time sync (spec `docs/core-contracts.md` section 10) over the C ABI: the
//! sans-IO engine, the sample-by-sample `RoundClock` (vector replay), the NTP
//! codec and the pool tables. Swift side: `NanahoCore.swift` (facade) and
//! `SyncDriver.swift` (the I/O half).
//!
//! Engines and round clocks live in the generation-checked tables of
//! [`crate::handles`]: the `NanahoSyncEngine *` / `NanahoRoundClock *` a Swift
//! object holds is an opaque handle value, never dereferenced, so a null,
//! forged, foreign, stale or double-freed handle is refused without reading
//! memory, concurrent calls on one object are serialised by its busy bit, and
//! a free waits for a call in progress.
//!
//! Nothing here allocates per packet or per frame: results go into
//! caller-owned `repr(C)` structs, replies are read in place, and the render
//! path calls the pure [`nanaho_clock_utc_ns`] on a copied model.

use core::ffi::c_void;
use nanaho_core::sync::{self as sy, Action, Family, Parsed};

use crate::handles::{Held, Table};
use crate::{slice, text, write_bytes};

/// Mirrors `NanahoClockModel` (core `ClockModel`).
#[repr(C)]
#[derive(Clone, Copy)]
pub struct NanahoClockModel {
    pub utc_ref: i64,
    pub mono_ref: i64,
    pub drift_ppm: f64,
    pub slew_start: i64,
    pub slew_end: i64,
    pub slew_total: i64,
}

/// Mirrors `NanahoSyncStatus` (core `Status`).
#[repr(C)]
#[derive(Clone, Copy)]
pub struct NanahoSyncStatus {
    pub state: u8,
    pub uncertainty_ms: f64,
    pub network_bound_ms: f64,
    pub drift_bound_ms: f64,
    pub drift_ppm: f64,
    pub age_ms: f64,
    pub last_offset_ms: f64,
}

/// Mirrors `NanahoSyncReport` (core `RoundReport`).
#[repr(C)]
pub struct NanahoSyncReport {
    pub kind: u8,
    pub family: u8,
    pub accepted: u8,
    pub samples: u8,
    pub persist: bool,
    pub kept_mask: u32,
    pub ended: i64,
    pub status: NanahoSyncStatus,
}

/// Mirrors `NanahoSyncAction` (core `Action`).
#[repr(C)]
pub struct NanahoSyncAction {
    /// 0 send, 1 round done, 2 wait.
    pub kind: u8,
    pub host: u8,
    pub token: u32,
    pub timeout_ms: u32,
    pub until: i64,
}

/// Mirrors `NanahoWarmCache` (core `WarmCache`).
#[repr(C)]
pub struct NanahoWarmCache {
    pub offset_ms: f64,
    pub uncertainty_ms: f64,
    pub drift_ppm: f64,
    pub saved_wall_ms: i64,
}

/// Mirrors `NanahoNtpReply` (core `Parsed`).
#[repr(C)]
pub struct NanahoNtpReply {
    /// 0 ok, 1 Kiss-o'-Death, 2 rejected.
    pub kind: u8,
    pub reject: u8,
    pub stratum: u8,
    pub leap: u8,
    pub kod_code: u32,
    pub kod_backoff_s: i64,
    pub t2_ns: i64,
    pub t3_ns: i64,
}

static ENGINES: Table<sy::SyncEngine, 1> = Table::new();
static ROUNDS: Table<sy::RoundClock, 2> = Table::new();

/// The handle value a C caller holds (an opaque pointer that is never
/// dereferenced) and back.
fn handle_out(h: u64) -> *mut c_void {
    usize::try_from(h).map_or(core::ptr::null_mut(), core::ptr::without_provenance_mut)
}

fn handle_in(p: *mut c_void) -> u64 {
    p.addr() as u64
}

/// Writes `value` through `out` when it is non-null.
///
/// # Safety
/// A non-null `out` must point to a writable `T`.
unsafe fn put<T>(out: *mut T, value: T) -> bool {
    if out.is_null() {
        return false;
    }
    // SAFETY: caller contract.
    unsafe { out.write(value) };
    true
}

fn family(code: i32) -> Family {
    Family::from_code(u8::try_from(code).unwrap_or(0))
}

fn forced(code: i32) -> Option<Family> {
    (code >= 0).then(|| family(code))
}

fn status_c(s: &sy::Status) -> NanahoSyncStatus {
    NanahoSyncStatus {
        state: s.state as u8,
        uncertainty_ms: s.uncertainty_ms,
        network_bound_ms: s.network_bound_ms,
        drift_bound_ms: s.drift_bound_ms,
        drift_ppm: s.drift_ppm,
        age_ms: s.age_ms,
        last_offset_ms: s.last_offset_ms,
    }
}

fn model_c(m: &sy::ClockModel) -> NanahoClockModel {
    NanahoClockModel {
        utc_ref: m.utc_ref,
        mono_ref: m.mono_ref,
        drift_ppm: m.drift_ppm,
        slew_start: m.slew_start,
        slew_end: m.slew_end,
        slew_total: m.slew_total,
    }
}

/// # Safety
/// A non-null `cache` must point to a readable `NanahoWarmCache`.
unsafe fn warm(cache: *const NanahoWarmCache) -> Option<sy::WarmCache> {
    if cache.is_null() {
        return None;
    }
    // SAFETY: caller contract.
    let c = unsafe { &*cache };
    Some(sy::WarmCache {
        offset_ms: c.offset_ms,
        uncertainty_ms: c.uncertainty_ms,
        drift_ppm: c.drift_ppm,
        saved_wall_ms: c.saved_wall_ms,
    })
}

/// Stable names: kind 0 host, 1 family, 2 round kind, 3 state, 4 reject
/// reason. Empty for an unknown code.
fn name(kind: u8, c: u8) -> &'static str {
    match kind {
        0 => sy::host_name(c),
        1 => sy::pools::FAMILIES
            .get(usize::from(c))
            .map_or("", |f| f.name()),
        2 => match c {
            0 => sy::RoundKind::Cold.name(),
            1 => sy::RoundKind::Widen.name(),
            2 => sy::RoundKind::Steady.name(),
            3 => sy::RoundKind::SteadyWide.name(),
            4 => sy::RoundKind::Retry.name(),
            5 => sy::RoundKind::Manual.name(),
            _ => "",
        },
        3 => match c {
            0 => sy::State::Unsynced.name(),
            1 => sy::State::Holdover.name(),
            2 => sy::State::Green.name(),
            3 => sy::State::Yellow.name(),
            4 => sy::State::Red.name(),
            _ => "",
        },
        4 => match c {
            1 => sy::Reject::Short.name(),
            2 => sy::Reject::Origin.name(),
            3 => sy::Reject::Mode.name(),
            4 => sy::Reject::Version.name(),
            5 => sy::Reject::Kod.name(),
            6 => sy::Reject::Unsynchronized.name(),
            7 => sy::Reject::Stratum.name(),
            8 => sy::Reject::ZeroTimestamp.name(),
            9 => sy::Reject::Order.name(),
            _ => "",
        },
        _ => "",
    }
}

// ---------------------------------------------------------------- tables

/// ASCII name (see [`name`]) into `out`; returns its length, 0 for an unknown
/// code or a buffer that is too small (32 bytes suffice).
///
/// # Safety
/// A non-null `out` must point to `capacity` writable bytes.
#[no_mangle]
pub unsafe extern "C" fn nanaho_sync_name(
    kind: u8,
    code: u8,
    out: *mut u8,
    capacity: usize,
) -> usize {
    // SAFETY: caller contract.
    unsafe { write_bytes(name(kind, code).as_bytes(), out, capacity) }
}

#[no_mangle]
pub extern "C" fn nanaho_sync_host_count() -> u8 {
    u8::try_from(sy::HOST_COUNT).unwrap_or(0)
}

/// Cold-start family code of an IANA zone; `auto` (0) for unreadable text.
///
/// # Safety
/// As `nanaho_parse_battle_time`.
#[no_mangle]
pub unsafe extern "C" fn nanaho_select_pool_by_tz(tz: *const u8, len: usize) -> u8 {
    // SAFETY: caller contract.
    unsafe { text(tz, len) }.map_or(0, |s| sy::select_pool_by_tz(s) as u8)
}

/// Family code a Sync Region value forces, or -1 (`detect`, unknown).
///
/// # Safety
/// As `nanaho_parse_battle_time`.
#[no_mangle]
pub unsafe extern "C" fn nanaho_forced_family(region: *const u8, len: usize) -> i32 {
    // SAFETY: caller contract.
    unsafe { text(region, len) }
        .and_then(sy::forced_family)
        .map_or(-1, |f| i32::from(f as u8))
}

/// `size_of` of each sync struct, in header order (ClockModel, SyncStatus,
/// SyncReport, SyncAction, WarmCache, NtpReply), into `out`; returns the
/// count (6), writing at most `capacity`. A mismatch with Swift `MemoryLayout`
/// indicates that the C header and Rust structs disagree on size.
///
/// # Safety
/// A non-null `out` must point to `capacity` writable `size_t`.
#[no_mangle]
pub unsafe extern "C" fn nanaho_sync_struct_sizes(out: *mut usize, capacity: usize) -> usize {
    use core::mem::size_of;
    let sizes = [
        size_of::<NanahoClockModel>(),
        size_of::<NanahoSyncStatus>(),
        size_of::<NanahoSyncReport>(),
        size_of::<NanahoSyncAction>(),
        size_of::<NanahoWarmCache>(),
        size_of::<NanahoNtpReply>(),
    ];
    if !out.is_null() {
        for (i, v) in sizes.iter().take(capacity).enumerate() {
            // SAFETY: i < capacity, caller contract.
            unsafe { out.add(i).write(*v) };
        }
    }
    sizes.len()
}

// ---------------------------------------------------------------- codec

/// The 48-byte request for `t1_wall_ns` into `out`; returns 48, or 0 when
/// `capacity` is too small.
///
/// # Safety
/// A non-null `out` must point to `capacity` writable bytes.
#[no_mangle]
pub unsafe extern "C" fn nanaho_sync_request_packet(
    t1_wall_ns: i64,
    out: *mut u8,
    capacity: usize,
) -> usize {
    // SAFETY: caller contract.
    unsafe { write_bytes(&sy::request_packet(t1_wall_ns), out, capacity) }
}

/// NTP timestamp of `utc_ns` into `out`; returns 8, or 0 when too small.
///
/// # Safety
/// A non-null `out` must point to `capacity` writable bytes.
#[no_mangle]
pub unsafe extern "C" fn nanaho_sync_encode_timestamp(
    utc_ns: i64,
    out: *mut u8,
    capacity: usize,
) -> usize {
    // SAFETY: caller contract.
    unsafe { write_bytes(&sy::encode_timestamp(utc_ns), out, capacity) }
}

/// Validates `len` bytes at `bytes` as the reply to a request sent at
/// `t1_wall_ns` into `*out`; false when `out` is null.
///
/// # Safety
/// `bytes` must point to `len` readable bytes (or be null); a non-null `out`
/// to a writable `NanahoNtpReply`.
#[no_mangle]
pub unsafe extern "C" fn nanaho_sync_parse_reply(
    bytes: *const u8,
    len: usize,
    t1_wall_ns: i64,
    out: *mut NanahoNtpReply,
) -> bool {
    let mut r = NanahoNtpReply {
        kind: 0,
        reject: 0,
        stratum: 0,
        leap: 0,
        kod_code: 0,
        kod_backoff_s: 0,
        t2_ns: 0,
        t3_ns: 0,
    };
    // SAFETY: caller contract.
    match sy::parse_reply(unsafe { slice(bytes, len) }, t1_wall_ns) {
        Parsed::Ok(p) => {
            r.t2_ns = p.t2_ns;
            r.t3_ns = p.t3_ns;
            r.stratum = p.stratum;
            r.leap = p.leap;
        }
        Parsed::Kiss(code) => {
            r.kind = 1;
            r.kod_code = u32::from_be_bytes(code);
            r.kod_backoff_s = sy::packet::kod_backoff_s(code);
        }
        Parsed::Rejected(why) => {
            r.kind = 2;
            r.reject = why as u8;
        }
    }
    // SAFETY: caller contract.
    unsafe { put(out, r) }
}

// ---------------------------------------------------------------- render path

/// UTC ns at monotonic `mono` from a copied clock model (core
/// `ClockModel::utc_ns`); 0 when `model` is null. Pure: the per-frame read.
///
/// # Safety
/// A non-null `model` must point to a readable `NanahoClockModel`.
#[no_mangle]
pub unsafe extern "C" fn nanaho_clock_utc_ns(model: *const NanahoClockModel, mono: i64) -> i64 {
    if model.is_null() {
        return 0;
    }
    // SAFETY: caller contract.
    let m = unsafe { &*model };
    sy::ClockModel {
        utc_ref: m.utc_ref,
        mono_ref: m.mono_ref,
        drift_ppm: m.drift_ppm,
        slew_start: m.slew_start,
        slew_end: m.slew_end,
        slew_total: m.slew_total,
    }
    .utc_ns(mono)
}

// ---------------------------------------------------------------- engine

/// A fresh engine (`forced` < 0: no forced region); null when out of memory.
#[no_mangle]
pub extern "C" fn nanaho_sync_engine_new(
    mono: i64,
    wall: i64,
    detected: i32,
    forced_code: i32,
) -> *mut c_void {
    handle_out(ENGINES.insert(sy::SyncEngine::new(
        mono,
        wall,
        family(detected),
        forced(forced_code),
    )))
}

/// Frees the engine once a call in progress on it returns. Any value is
/// accepted: a stale, repeated, foreign or null handle does nothing.
#[no_mangle]
pub extern "C" fn nanaho_sync_engine_free(engine: *mut c_void) {
    ENGINES.remove(handle_in(engine));
}

fn eng(engine: *mut c_void) -> Option<Held<'static, sy::SyncEngine>> {
    ENGINES.get(handle_in(engine))
}

/// Warm start (section 10.8); false when the cache is unusable.
///
/// # Safety
/// A non-null `cache` must be readable.
#[no_mangle]
pub unsafe extern "C" fn nanaho_sync_engine_seed(
    engine: *mut c_void,
    cache: *const NanahoWarmCache,
    mono: i64,
    wall: i64,
) -> bool {
    // SAFETY: caller contract.
    let (Some(mut e), Some(c)) = (eng(engine), unsafe { warm(cache) }) else {
        return false;
    };
    e.seed(&c, mono, wall)
}

#[no_mangle]
pub extern "C" fn nanaho_sync_engine_set_detected(engine: *mut c_void, detected: i32) {
    if let Some(mut e) = eng(engine) {
        e.set_detected(family(detected));
    }
}

#[no_mangle]
pub extern "C" fn nanaho_sync_engine_set_region(
    engine: *mut c_void,
    detected: i32,
    forced_code: i32,
) {
    if let Some(mut e) = eng(engine) {
        e.set_region(family(detected), forced(forced_code));
    }
}

#[no_mangle]
pub extern "C" fn nanaho_sync_engine_request_resync(engine: *mut c_void) {
    if let Some(mut e) = eng(engine) {
        e.request_resync();
    }
}

#[no_mangle]
pub extern "C" fn nanaho_sync_engine_manual_busy(engine: *mut c_void) -> bool {
    eng(engine).is_some_and(|e| e.manual_busy())
}

/// Next action at monotonic `now` into `*out`; false for a bad engine or a
/// null `out` (the engine is not polled then).
///
/// # Safety
/// A non-null `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn nanaho_sync_engine_poll(
    engine: *mut c_void,
    now: i64,
    out: *mut NanahoSyncAction,
) -> bool {
    if out.is_null() {
        return false;
    }
    let Some(mut e) = eng(engine) else {
        return false;
    };
    let action = match e.poll(now) {
        Action::Send {
            host,
            token,
            timeout_ms,
        } => NanahoSyncAction {
            kind: 0,
            host,
            token,
            timeout_ms,
            until: 0,
        },
        Action::Done => NanahoSyncAction {
            kind: 1,
            host: 0,
            token: 0,
            timeout_ms: 0,
            until: 0,
        },
        Action::Wait { until } => NanahoSyncAction {
            kind: 2,
            host: 0,
            token: 0,
            timeout_ms: 0,
            until,
        },
    };
    // SAFETY: checked non-null above.
    unsafe { put(out, action) }
}

/// A reply to probe `token` (`len` bytes at `bytes`). Returns the core
/// `ReplyOutcome` code (0 sample, 1 KoD, 2 rejected, 3 too slow, 4 ignored), 4
/// for a bad engine.
///
/// # Safety
/// `bytes` must point to `len` readable bytes
/// (or be null).
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn nanaho_sync_engine_on_reply(
    engine: *mut c_void,
    token: u32,
    bytes: *const u8,
    len: usize,
    t1_wall: i64,
    t1_mono: i64,
    t4_wall: i64,
    t4_mono: i64,
) -> u8 {
    let Some(mut e) = eng(engine) else {
        return sy::ReplyOutcome::Ignored as u8;
    };
    // SAFETY: caller contract.
    let data = unsafe { slice(bytes, len) };
    e.on_reply(token, data, t1_wall, t1_mono, t4_wall, t4_mono) as u8
}

#[no_mangle]
pub extern "C" fn nanaho_sync_engine_on_no_reply(engine: *mut c_void, token: u32) {
    if let Some(mut e) = eng(engine) {
        e.on_no_reply(token);
    }
}

/// A detected suspend of `slept_ns` (`mono_counted`: the monotonic clock kept
/// counting); true when it counted as one (spec 10.1).
///
#[no_mangle]
pub extern "C" fn nanaho_sync_engine_on_resume(
    engine: *mut c_void,
    slept_ns: i64,
    mono_counted: bool,
    at_mono: i64,
) -> bool {
    eng(engine).is_some_and(|mut e| e.on_resume(slept_ns, mono_counted, at_mono))
}

/// The clock model into `*out`; false for a bad engine or a null `out`.
///
/// # Safety
/// A non-null `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn nanaho_sync_engine_clock(
    engine: *mut c_void,
    out: *mut NanahoClockModel,
) -> bool {
    let Some(e) = eng(engine) else {
        return false;
    };
    // SAFETY: caller contract.
    unsafe { put(out, model_c(&e.clock())) }
}

/// Status at `mono` into `*out`.
///
/// # Safety
/// A non-null `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn nanaho_sync_engine_status(
    engine: *mut c_void,
    mono: i64,
    out: *mut NanahoSyncStatus,
) -> bool {
    let Some(e) = eng(engine) else {
        return false;
    };
    // SAFETY: caller contract.
    unsafe { put(out, status_c(&e.status(mono))) }
}

/// Last round report into `*out`; false when no round finished yet.
///
/// # Safety
/// A non-null `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn nanaho_sync_engine_last_report(
    engine: *mut c_void,
    out: *mut NanahoSyncReport,
) -> bool {
    let Some(r) = eng(engine).and_then(|e| e.last_report()) else {
        return false;
    };
    let report = NanahoSyncReport {
        kind: r.kind as u8,
        family: r.family as u8,
        accepted: r.accepted,
        samples: r.samples,
        persist: r.persist,
        kept_mask: r.kept_mask,
        ended: r.ended,
        status: status_c(&r.status),
    };
    // SAFETY: caller contract.
    unsafe { put(out, report) }
}

/// Warm-start values to persist into `*out`; false when there is nothing
/// worth saving (unsynced).
///
/// # Safety
/// A non-null `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn nanaho_sync_engine_snapshot(
    engine: *mut c_void,
    mono: i64,
    wall: i64,
    out: *mut NanahoWarmCache,
) -> bool {
    let Some(c) = eng(engine).and_then(|e| e.snapshot(mono, wall)) else {
        return false;
    };
    let cache = NanahoWarmCache {
        offset_ms: c.offset_ms,
        uncertainty_ms: c.uncertainty_ms,
        drift_ppm: c.drift_ppm,
        saved_wall_ms: c.saved_wall_ms,
    };
    // SAFETY: caller contract.
    unsafe { put(out, cache) }
}

// ---------------------------------------------------------------- RoundClock

#[no_mangle]
pub extern "C" fn nanaho_round_clock_new(mono: i64, wall: i64) -> *mut c_void {
    handle_out(ROUNDS.insert(sy::RoundClock::new(mono, wall)))
}

/// Frees the clock once a call in progress on it returns; like
/// `nanaho_sync_engine_free`, any value is accepted.
#[no_mangle]
pub extern "C" fn nanaho_round_clock_free(clock: *mut c_void) {
    ROUNDS.remove(handle_in(clock));
}

fn round(clock: *mut c_void) -> Option<Held<'static, sy::RoundClock>> {
    ROUNDS.get(handle_in(clock))
}

#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub extern "C" fn nanaho_round_clock_add_exchange(
    clock: *mut c_void,
    host: u8,
    t1_wall: i64,
    t1_mono: i64,
    t2: i64,
    t3: i64,
    t4_wall: i64,
    t4_mono: i64,
) -> bool {
    round(clock)
        .is_some_and(|mut c| c.add_exchange(host, t1_wall, t1_mono, t2, t3, t4_wall, t4_mono))
}

/// Ends the round: `accepted | applied << 8`, or -1 for a bad clock.
///
#[no_mangle]
pub extern "C" fn nanaho_round_clock_end_round(clock: *mut c_void) -> i32 {
    let Some(mut c) = round(clock) else {
        return -1;
    };
    let (applied, accepted) = c.end_round();
    i32::from(accepted).saturating_add(if applied { 256 } else { 0 })
}

/// A detected suspend (see `nanaho_sync_engine_on_resume`).
///
#[no_mangle]
pub extern "C" fn nanaho_round_clock_on_resume(
    clock: *mut c_void,
    slept_ns: i64,
    mono_counted: bool,
    at_mono: i64,
) -> bool {
    round(clock).is_some_and(|mut c| c.on_resume(slept_ns, mono_counted, at_mono))
}

/// # Safety
/// A non-null `cache` must be readable.
#[no_mangle]
pub unsafe extern "C" fn nanaho_round_clock_seed(
    clock: *mut c_void,
    cache: *const NanahoWarmCache,
    mono: i64,
    wall: i64,
) -> bool {
    // SAFETY: caller contract.
    let (Some(mut c), Some(w)) = (round(clock), unsafe { warm(cache) }) else {
        return false;
    };
    c.discipline.seed(&w, mono, wall)
}

/// # Safety
/// A non-null `out` must be writable.
#[no_mangle]
pub unsafe extern "C" fn nanaho_round_clock_status(
    clock: *mut c_void,
    mono: i64,
    out: *mut NanahoSyncStatus,
) -> bool {
    let Some(c) = round(clock) else {
        return false;
    };
    // SAFETY: caller contract.
    unsafe { put(out, status_c(&c.discipline.status(mono))) }
}

#[no_mangle]
pub extern "C" fn nanaho_round_clock_utc_ns(clock: *mut c_void, mono: i64) -> i64 {
    round(clock).map_or(0, |c| c.discipline.model.utc_ns(mono))
}
