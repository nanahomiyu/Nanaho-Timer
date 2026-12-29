//! Time sync (spec `docs/core-contracts.md` section 10) over JNI: the sans-IO
//! engine, the sample-by-sample `RoundClock` (vector replay), the NTP codec and
//! the pool tables. Kotlin side: `NanahoCore.kt` (externals) and `SyncEngine.kt`.
//!
//! Engines and round clocks live in the generation-checked tables of
//! `handles.rs` (shared with the C binding): the `jlong` a Kotlin object holds
//! is a handle value, never a pointer, so a zero, forged, foreign, stale or
//! double-freed handle is refused without reading memory, concurrent calls on
//! one object are serialised by its busy bit, and a free waits for a call in
//! progress.
//!
//! Nothing here allocates per packet or per frame: replies are copied into a
//! stack buffer with one region copy, results go into caller-owned `long[]`
//! arrays (doubles as raw IEEE bits), and the render path calls the pure
//! [`clockUtcNs`] with primitives only.

use jni_sys::{
    jboolean, jbyteArray, jclass, jdouble, jint, jlong, jlongArray, JNIEnv, JNI_FALSE, JNI_TRUE,
};
use nanaho_core::sync::{self as sy, Action, Family, Parsed};

use crate::handles::{Held, Table};
use crate::{array_len, with_utf8};

/// Largest datagram read by `syncEngineOnReply` / `syncParseReply` (the codec
/// ignores anything past 48 bytes; extension fields and MACs fit easily).
const MAX_REPLY: usize = 512;

/// `out` layouts (mirrored in `NanahoCore.kt`).
const STATUS_WORDS: usize = 7;
const REPORT_WORDS: usize = 7 + STATUS_WORDS;
const MODEL_WORDS: usize = 6;
const SNAPSHOT_WORDS: usize = 4;
const POLL_WORDS: usize = 3;

static ENGINES: Table<sy::SyncEngine, 1> = Table::new();
static ROUNDS: Table<sy::RoundClock, 2> = Table::new();

fn engine(handle: jlong) -> Option<Held<'static, sy::SyncEngine>> {
    ENGINES.get(handle as u64)
}

fn round(handle: jlong) -> Option<Held<'static, sy::RoundClock>> {
    ROUNDS.get(handle as u64)
}

/// Writes `values` into `out` when it holds at least that many longs.
///
/// # Safety
/// `env` must be the valid JNIEnv of the calling thread.
unsafe fn put_longs(env: *mut JNIEnv, out: jlongArray, values: &[jlong]) -> bool {
    // SAFETY: valid env.
    if out.is_null() || unsafe { array_len(env, out) } < values.len() {
        return false;
    }
    let n = jint::try_from(values.len()).unwrap_or(0);
    // SAFETY: length checked above; `values` is live for the call.
    unsafe { ((**env).v1_1.SetLongArrayRegion)(env, out, 0, n, values.as_ptr()) };
    true
}

/// Copies the first `len` bytes of `bytes` (capped at the array and
/// [`MAX_REPLY`]) into `buf`; returns how many.
///
/// # Safety
/// `env` must be the valid JNIEnv of the calling thread.
unsafe fn read_bytes(
    env: *mut JNIEnv,
    bytes: jbyteArray,
    len: jint,
    buf: &mut [u8; MAX_REPLY],
) -> usize {
    if bytes.is_null() {
        return 0;
    }
    // SAFETY: valid env.
    let n = usize::try_from(len)
        .unwrap_or(0)
        .min(unsafe { array_len(env, bytes) })
        .min(MAX_REPLY);
    if n > 0 {
        // SAFETY: n is within both the Java array and `buf`.
        unsafe {
            ((**env).v1_1.GetByteArrayRegion)(
                env,
                bytes,
                0,
                jint::try_from(n).unwrap_or(0),
                buf.as_mut_ptr().cast(),
            );
        }
    }
    n
}

/// Writes `src` at `at` into `out` when it fits; returns the bytes written or
/// -1.
///
/// # Safety
/// `env` must be the valid JNIEnv of the calling thread.
unsafe fn put_bytes(env: *mut JNIEnv, out: jbyteArray, at: jint, src: &[u8]) -> jint {
    let Ok(start) = usize::try_from(at) else {
        return -1;
    };
    // SAFETY: valid env.
    if out.is_null() || unsafe { array_len(env, out) } < start.saturating_add(src.len()) {
        return -1;
    }
    let n = jint::try_from(src.len()).unwrap_or(0);
    // SAFETY: range checked above; `src` is live for the call.
    unsafe { ((**env).v1_1.SetByteArrayRegion)(env, out, at, n, src.as_ptr().cast()) };
    n
}

fn family(code: jint) -> Family {
    Family::from_code(u8::try_from(code).unwrap_or(0))
}

fn forced(code: jint) -> Option<Family> {
    (code >= 0).then(|| family(code))
}

fn status_words(s: &sy::Status) -> [jlong; STATUS_WORDS] {
    [
        jlong::from(s.state as u8),
        s.uncertainty_ms.to_bits() as jlong,
        s.network_bound_ms.to_bits() as jlong,
        s.drift_bound_ms.to_bits() as jlong,
        s.drift_ppm.to_bits() as jlong,
        s.age_ms.to_bits() as jlong,
        s.last_offset_ms.to_bits() as jlong,
    ]
}

fn model_words(m: &sy::ClockModel) -> [jlong; MODEL_WORDS] {
    [
        m.utc_ref,
        m.mono_ref,
        m.drift_ppm.to_bits() as jlong,
        m.slew_start,
        m.slew_end,
        m.slew_total,
    ]
}

/// Stable names: kind 0 host, 1 family, 2 round kind, 3 state, 4 reject
/// reason. Empty for an unknown code.
fn name(kind: jint, code: jint) -> &'static str {
    let Ok(c) = u8::try_from(code) else {
        return "";
    };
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

/// ASCII name (see [`name`]) into `out`; returns its length, or -1 when `out`
/// is too short. 0 for an unknown code.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncName(
    env: *mut JNIEnv,
    _class: jclass,
    kind: jint,
    code: jint,
    out: jbyteArray,
) -> jint {
    // SAFETY: valid env.
    unsafe { put_bytes(env, out, 0, name(kind, code).as_bytes()) }
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncHostCount(
    _env: *mut JNIEnv,
    _class: jclass,
) -> jint {
    jint::try_from(sy::HOST_COUNT).unwrap_or(0)
}

/// Cold-start family code of an IANA zone (UTF-8); `auto` (0) for null or
/// unreadable text.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_selectPoolByTzUtf8(
    env: *mut JNIEnv,
    _class: jclass,
    tz: jbyteArray,
) -> jint {
    // SAFETY: valid env.
    unsafe { with_utf8(env, tz, |s| jint::from(sy::select_pool_by_tz(s) as u8)) }.unwrap_or(0)
}

/// Family code a Sync Region value forces, or -1 (`detect`, unknown, null).
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_forcedFamilyUtf8(
    env: *mut JNIEnv,
    _class: jclass,
    region: jbyteArray,
) -> jint {
    // SAFETY: valid env.
    unsafe {
        with_utf8(env, region, |s| {
            sy::forced_family(s).map_or(-1, |f| jint::from(f as u8))
        })
    }
    .unwrap_or(-1)
}

// ---------------------------------------------------------------- codec

/// The 48-byte request for `t1_wall_ns` into `out`; returns 48 or -1.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncRequestPacket(
    env: *mut JNIEnv,
    _class: jclass,
    t1_wall_ns: jlong,
    out: jbyteArray,
) -> jint {
    // SAFETY: valid env.
    unsafe { put_bytes(env, out, 0, &sy::request_packet(t1_wall_ns)) }
}

/// NTP timestamp of `utc_ns` into `out[at..at + 8]`; returns 8 or -1.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncEncodeTimestamp(
    env: *mut JNIEnv,
    _class: jclass,
    utc_ns: jlong,
    out: jbyteArray,
    at: jint,
) -> jint {
    // SAFETY: valid env.
    unsafe { put_bytes(env, out, at, &sy::encode_timestamp(utc_ns)) }
}

/// Validates the first `len` bytes of `bytes` as the reply to a request sent at
/// `t1_wall_ns`. Returns 0 ok (`out` = t2, t3, stratum, leap), 1 Kiss-o'-Death
/// (`out` = code as a big-endian u32, backoff s), 2 rejected (`out[0]` =
/// reason code), -1 when `out` is shorter than 4.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncParseReply(
    env: *mut JNIEnv,
    _class: jclass,
    bytes: jbyteArray,
    len: jint,
    t1_wall_ns: jlong,
    out: jlongArray,
) -> jint {
    let mut buf = [0u8; MAX_REPLY];
    // SAFETY: valid env.
    let n = unsafe { read_bytes(env, bytes, len, &mut buf) };
    let (kind, words): (jint, [jlong; 4]) =
        match sy::parse_reply(buf.get(..n).unwrap_or(&[]), t1_wall_ns) {
            Parsed::Ok(r) => (
                0,
                [
                    r.t2_ns,
                    r.t3_ns,
                    jlong::from(r.stratum),
                    jlong::from(r.leap),
                ],
            ),
            Parsed::Kiss(code) => (
                1,
                [
                    jlong::from(u32::from_be_bytes(code)),
                    sy::packet::kod_backoff_s(code),
                    0,
                    0,
                ],
            ),
            Parsed::Rejected(r) => (2, [jlong::from(r as u8), 0, 0, 0]),
        };
    // SAFETY: valid env.
    if unsafe { put_longs(env, out, &words) } {
        kind
    } else {
        -1
    }
}

// ---------------------------------------------------------------- render path

/// UTC ns at monotonic `mono` from a copied clock model (core
/// `ClockModel::utc_ns`). Pure and primitive-only: the per-frame read.
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_clockUtcNs(
    _env: *mut JNIEnv,
    _class: jclass,
    utc_ref: jlong,
    mono_ref: jlong,
    drift_ppm: jdouble,
    slew_start: jlong,
    slew_end: jlong,
    slew_total: jlong,
    mono: jlong,
) -> jlong {
    sy::ClockModel {
        utc_ref,
        mono_ref,
        drift_ppm,
        slew_start,
        slew_end,
        slew_total,
    }
    .utc_ns(mono)
}

// ---------------------------------------------------------------- engine

/// A fresh engine (`forced` < 0: no forced region); 0 when out of memory.
#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncEngineNew(
    _env: *mut JNIEnv,
    _class: jclass,
    mono: jlong,
    wall: jlong,
    detected: jint,
    forced_code: jint,
) -> jlong {
    ENGINES.insert(sy::SyncEngine::new(
        mono,
        wall,
        family(detected),
        forced(forced_code),
    )) as jlong
}

/// Frees the engine once a call in progress on it returns. Any value is
/// accepted: a stale, repeated, foreign or zero handle does nothing.
#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncEngineFree(
    _env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
) {
    ENGINES.remove(handle as u64);
}

/// Warm start (section 10.8); false when the cache is unusable.
///
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncEngineSeed(
    _env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    offset_ms: jdouble,
    uncertainty_ms: jdouble,
    drift_ppm: jdouble,
    saved_wall_ms: jlong,
    mono: jlong,
    wall: jlong,
) -> jboolean {
    let cache = sy::WarmCache {
        offset_ms,
        uncertainty_ms,
        drift_ppm,
        saved_wall_ms,
    };
    engine(handle).is_some_and(|mut e| e.seed(&cache, mono, wall))
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncEngineSetDetected(
    _env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    detected: jint,
) {
    if let Some(mut e) = engine(handle) {
        e.set_detected(family(detected));
    }
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncEngineSetRegion(
    _env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    detected: jint,
    forced_code: jint,
) {
    if let Some(mut e) = engine(handle) {
        e.set_region(family(detected), forced(forced_code));
    }
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncEngineRequestResync(
    _env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
) {
    if let Some(mut e) = engine(handle) {
        e.request_resync();
    }
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncEngineManualBusy(
    _env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
) -> jboolean {
    engine(handle).is_some_and(|e| e.manual_busy())
}

/// Next action at monotonic `now`: 0 send (`out` = host, token, timeout_ms),
/// 1 round done, 2 wait (`out[0]` = until). -1 for a bad handle or an `out`
/// shorter than 3 (the engine is not polled then).
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncEnginePoll(
    env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    now: jlong,
    out: jlongArray,
) -> jint {
    // SAFETY: valid env.
    if out.is_null() || unsafe { array_len(env, out) } < POLL_WORDS {
        return -1;
    }
    let Some(mut e) = engine(handle) else {
        return -1;
    };
    let (kind, words): (jint, [jlong; POLL_WORDS]) = match e.poll(now) {
        Action::Send {
            host,
            token,
            timeout_ms,
        } => (
            0,
            [
                jlong::from(host),
                jlong::from(token),
                jlong::from(timeout_ms),
            ],
        ),
        Action::Done => (1, [0; POLL_WORDS]),
        Action::Wait { until } => (2, [until, 0, 0]),
    };
    // SAFETY: valid env; length checked above.
    unsafe { put_longs(env, out, &words) };
    kind
}

/// A reply to probe `token` (the first `len` bytes of `bytes`). Returns the
/// core `ReplyOutcome` code (0 sample, 1 KoD, 2 rejected, 3 too slow, 4
/// ignored), or 4 for a bad handle.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncEngineOnReply(
    env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    token: jint,
    bytes: jbyteArray,
    len: jint,
    t1_wall: jlong,
    t1_mono: jlong,
    t4_wall: jlong,
    t4_mono: jlong,
) -> jint {
    let Some(mut e) = engine(handle) else {
        return sy::ReplyOutcome::Ignored as jint;
    };
    let mut buf = [0u8; MAX_REPLY];
    // SAFETY: valid env.
    let n = unsafe { read_bytes(env, bytes, len, &mut buf) };
    #[allow(clippy::cast_sign_loss)]
    let token = token as u32;
    e.on_reply(
        token,
        buf.get(..n).unwrap_or(&[]),
        t1_wall,
        t1_mono,
        t4_wall,
        t4_mono,
    ) as jint
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncEngineOnNoReply(
    _env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    token: jint,
) {
    if let Some(mut e) = engine(handle) {
        #[allow(clippy::cast_sign_loss)]
        e.on_no_reply(token as u32);
    }
}

/// A detected suspend of `slept_ns` (`mono_counted`: the monotonic clock kept
/// counting); true when it counted as one (spec 10.1).
///
#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncEngineOnResume(
    _env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    slept_ns: jlong,
    mono_counted: jboolean,
    at_mono: jlong,
) -> jboolean {
    let Some(mut e) = engine(handle) else {
        return JNI_FALSE;
    };
    if e.on_resume(slept_ns, mono_counted != JNI_FALSE, at_mono) {
        JNI_TRUE
    } else {
        JNI_FALSE
    }
}

/// The clock model (`utc_ref, mono_ref, drift_ppm bits, slew_start, slew_end,
/// slew_total`) into `out`; false for a bad handle or a short `out`.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncEngineClock(
    env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    out: jlongArray,
) -> jboolean {
    let Some(e) = engine(handle) else {
        return false;
    };
    // SAFETY: valid env.
    unsafe { put_longs(env, out, &model_words(&e.clock())) }
}

/// Status at `mono` (`state, uncertainty, network bound, drift bound, drift
/// ppm, age, last offset`, doubles as bits) into `out`.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncEngineStatus(
    env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    mono: jlong,
    out: jlongArray,
) -> jboolean {
    let Some(e) = engine(handle) else {
        return false;
    };
    // SAFETY: valid env.
    unsafe { put_longs(env, out, &status_words(&e.status(mono))) }
}

/// Last round report (`kind, family, accepted, kept_mask, samples, persist,
/// ended`, then the status words) into `out`; false when no round finished yet.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncEngineLastReport(
    env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    out: jlongArray,
) -> jboolean {
    let Some(r) = engine(handle).and_then(|e| e.last_report()) else {
        return false;
    };
    let mut words = [0 as jlong; REPORT_WORDS];
    let head = [
        jlong::from(r.kind as u8),
        jlong::from(r.family as u8),
        jlong::from(r.accepted),
        jlong::from(r.kept_mask),
        jlong::from(r.samples),
        jlong::from(r.persist),
        r.ended,
    ];
    for (slot, v) in words
        .iter_mut()
        .zip(head.iter().chain(status_words(&r.status).iter()))
    {
        *slot = *v;
    }
    // SAFETY: valid env.
    unsafe { put_longs(env, out, &words) }
}

/// Warm-start values to persist (`offset_ms bits, uncertainty_ms bits,
/// drift_ppm bits, saved_wall_ms`) into `out`; false when there is nothing
/// worth saving (unsynced).
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_syncEngineSnapshot(
    env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    mono: jlong,
    wall: jlong,
    out: jlongArray,
) -> jboolean {
    let Some(c) = engine(handle).and_then(|e| e.snapshot(mono, wall)) else {
        return false;
    };
    let words: [jlong; SNAPSHOT_WORDS] = [
        c.offset_ms.to_bits() as jlong,
        c.uncertainty_ms.to_bits() as jlong,
        c.drift_ppm.to_bits() as jlong,
        c.saved_wall_ms,
    ];
    // SAFETY: valid env.
    unsafe { put_longs(env, out, &words) }
}

// ---------------------------------------------------------------- RoundClock

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_roundClockNew(
    _env: *mut JNIEnv,
    _class: jclass,
    mono: jlong,
    wall: jlong,
) -> jlong {
    ROUNDS.insert(sy::RoundClock::new(mono, wall)) as jlong
}

/// Frees the clock once a call in progress on it returns; like
/// `syncEngineFree`, any value is accepted.
#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_roundClockFree(
    _env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
) {
    ROUNDS.remove(handle as u64);
}

#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_roundClockAddExchange(
    _env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    host: jint,
    t1_wall: jlong,
    t1_mono: jlong,
    t2: jlong,
    t3: jlong,
    t4_wall: jlong,
    t4_mono: jlong,
) -> jboolean {
    let id = u8::try_from(host).unwrap_or(u8::MAX);
    round(handle)
        .is_some_and(|mut c| c.add_exchange(id, t1_wall, t1_mono, t2, t3, t4_wall, t4_mono))
}

/// Ends the round: `accepted | applied << 8`, or -1 for a bad handle.
///
#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_roundClockEndRound(
    _env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
) -> jint {
    let Some(mut c) = round(handle) else {
        return -1;
    };
    let (applied, accepted) = c.end_round();
    jint::from(accepted).saturating_add(if applied { 256 } else { 0 })
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_roundClockOnResume(
    _env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    slept_ns: jlong,
    mono_counted: jboolean,
    at_mono: jlong,
) -> jboolean {
    let Some(mut c) = round(handle) else {
        return JNI_FALSE;
    };
    if c.on_resume(slept_ns, mono_counted != JNI_FALSE, at_mono) {
        JNI_TRUE
    } else {
        JNI_FALSE
    }
}

#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_roundClockSeed(
    _env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    offset_ms: jdouble,
    uncertainty_ms: jdouble,
    drift_ppm: jdouble,
    saved_wall_ms: jlong,
    mono: jlong,
    wall: jlong,
) -> jboolean {
    let cache = sy::WarmCache {
        offset_ms,
        uncertainty_ms,
        drift_ppm,
        saved_wall_ms,
    };
    round(handle).is_some_and(|mut c| c.discipline.seed(&cache, mono, wall))
}

/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_roundClockStatus(
    env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    mono: jlong,
    out: jlongArray,
) -> jboolean {
    let Some(c) = round(handle) else {
        return false;
    };
    // SAFETY: valid env.
    unsafe { put_longs(env, out, &status_words(&c.discipline.status(mono))) }
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_roundClockUtcNs(
    _env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    mono: jlong,
) -> jlong {
    round(handle).map_or(0, |c| c.discipline.model.utc_ns(mono))
}
