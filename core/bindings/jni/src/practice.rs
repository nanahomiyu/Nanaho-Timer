//! JNI entry points for battle practice (docs/core-contracts.md section 14).
//! Sessions live in the generation-checked handle table (kind 3, spec 10.10);
//! records go into caller-owned `long[]` / `int[]` whose lengths are checked
//! first, so a poll or tap allocates nothing on either heap. The distraction
//! plan is the one bulk call: it writes the plan in place into the caller's
//! `int[]` (pinned with `GetIntArrayElements`, released with mode 0).

use jni_sys::{jboolean, jclass, jint, jintArray, jlong, jlongArray, JNIEnv};
use nanaho_core::practice as pr;

use crate::array_len;
use crate::handles::{Held, Table};

static SESSIONS: Table<pr::PracticeSession, 3> = Table::new();

fn session(handle: jlong) -> Option<Held<'static, pr::PracticeSession>> {
    SESSIONS.get(handle as u64)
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

/// Writes `values` into `out` when it holds at least that many ints.
///
/// # Safety
/// `env` must be the valid JNIEnv of the calling thread.
unsafe fn put_ints(env: *mut JNIEnv, out: jintArray, values: &[jint]) -> bool {
    // SAFETY: valid env.
    if out.is_null() || unsafe { array_len(env, out) } < values.len() {
        return false;
    }
    let n = jint::try_from(values.len()).unwrap_or(0);
    // SAFETY: length checked above; `values` is live for the call.
    unsafe { ((**env).v1_1.SetIntArrayRegion)(env, out, 0, n, values.as_ptr()) };
    true
}

/// Layout constants (`CONSTANTS` order) into `out`; false when it is short.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_practiceConstants(
    env: *mut JNIEnv,
    _class: jclass,
    out: jlongArray,
) -> jboolean {
    // SAFETY: valid env.
    unsafe { put_longs(env, out, &pr::CONSTANTS) }
}

/// A new round (config sanitized by the core); 0 when every slot is taken.
#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_practiceNew(
    _env: *mut JNIEnv,
    _class: jclass,
    seed: jint,
    minutes: jlong,
    cooldown: jboolean,
    start_cs: jlong,
    end_cs: jlong,
) -> jlong {
    let config = pr::PracticeConfig::new(seed as u32, minutes, cooldown, start_cs, end_cs);
    SESSIONS.insert(pr::PracticeSession::new(config)) as jlong
}

/// Frees a round. Any value is accepted: a stale, repeated, foreign or zero
/// handle does nothing.
#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_practiceFree(
    _env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
) {
    SESSIONS.remove(handle as u64);
}

/// `poll(elapsed)` into `out` (`EVENT_LEN` longs). False for a bad handle or a
/// short `out` (the session is not advanced then).
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_practicePoll(
    env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    elapsed: jlong,
    out: jlongArray,
) -> jboolean {
    // SAFETY: valid env.
    if out.is_null() || unsafe { array_len(env, out) } < pr::EVENT_LEN {
        return false;
    }
    let Some(mut s) = session(handle) else {
        return false;
    };
    let ev = s.poll(elapsed).to_slots();
    // SAFETY: valid env; length checked above.
    unsafe { put_longs(env, out, &ev) }
}

/// `tap(slot, elapsed)` into `out` (`EVENT_LEN` longs). False for a bad handle
/// or a short `out` (the tap is not applied then).
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_practiceTap(
    env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    slot: jlong,
    elapsed: jlong,
    out: jlongArray,
) -> jboolean {
    // SAFETY: valid env.
    if out.is_null() || unsafe { array_len(env, out) } < pr::EVENT_LEN {
        return false;
    }
    let Some(mut s) = session(handle) else {
        return false;
    };
    let slot = usize::try_from(slot).unwrap_or(usize::MAX);
    let ev = s.tap(slot, elapsed).to_slots();
    // SAFETY: valid env; length checked above.
    unsafe { put_longs(env, out, &ev) }
}

/// Session state into `out` (`STATE_LEN` longs).
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_practiceState(
    env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    out: jlongArray,
) -> jboolean {
    let Some(s) = session(handle) else {
        return false;
    };
    let st = s.state_slots();
    // SAFETY: valid env.
    unsafe { put_longs(env, out, &st) }
}

/// Report into `out` (`REPORT_LEN` longs) and the histogram into `histogram`
/// (`HIST_LEN` ints).
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_practiceReport(
    env: *mut JNIEnv,
    _class: jclass,
    handle: jlong,
    out: jlongArray,
    histogram: jintArray,
) -> jboolean {
    // SAFETY: valid env.
    if histogram.is_null() || unsafe { array_len(env, histogram) } < pr::HIST_LEN {
        return false;
    }
    let Some(s) = session(handle) else {
        return false;
    };
    let report = s.report().to_slots();
    let hist = s.totals().histogram.map(jint::from);
    drop(s);
    // SAFETY: valid env; lengths checked in put_*.
    unsafe { put_longs(env, out, &report) && put_ints(env, histogram, &hist) }
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_practiceRemainingMs(
    _env: *mut JNIEnv,
    _class: jclass,
    r0: jlong,
    elapsed: jlong,
) -> jlong {
    pr::practice_remaining_ms(r0, elapsed)
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_practiceBattleStartElapsed(
    _env: *mut JNIEnv,
    _class: jclass,
    r0: jlong,
    elapsed: jlong,
) -> jlong {
    pr::practice_battle_start_elapsed(r0, elapsed)
}

/// Sanitized `[minutes, start_cs, end_cs, window_ms, centre_ms]` into `out`.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_practiceSanitize(
    env: *mut JNIEnv,
    _class: jclass,
    minutes: jlong,
    start_cs: jlong,
    end_cs: jlong,
    out: jlongArray,
) -> jboolean {
    let v = pr::sanitize_slots(minutes, start_cs, end_cs);
    // SAFETY: valid env.
    unsafe { put_longs(env, out, &v) }
}

/// Judged taps more than the histogram range off for `report` (core
/// `far_off_slots`; up to `REPORT_LEN` longs read, missing slots 0, a null
/// array 0).
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_practiceFarOff(
    env: *mut JNIEnv,
    _class: jclass,
    report: jlongArray,
) -> jlong {
    let mut slots = [0 as jlong; pr::REPORT_LEN];
    // SAFETY: valid env; a null array reads as length 0.
    let n = unsafe { array_len(env, report) }.min(pr::REPORT_LEN);
    if n > 0 {
        // SAFETY: n <= the array's length and <= the buffer.
        unsafe {
            ((**env).v1_1.GetLongArrayRegion)(
                env,
                report,
                0,
                jint::try_from(n).unwrap_or(0),
                slots.as_mut_ptr(),
            );
        }
    }
    pr::far_off_slots(&slots)
}

/// Recommendations for `report` (`REPORT_LEN` longs) into `out`
/// (`MAX_RECOMMENDATIONS * RECO_LEN` longs, zero padded); returns the count,
/// -1 when an array is short.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_practiceRecommend(
    env: *mut JNIEnv,
    _class: jclass,
    report: jlongArray,
    calibration_ms: jlong,
    highway_on: jboolean,
    highway_approach_ms: jlong,
    distraction: jint,
    out: jlongArray,
) -> jint {
    let mut slots = [0 as jlong; pr::REPORT_LEN];
    // SAFETY: valid env.
    if report.is_null() || unsafe { array_len(env, report) } < pr::REPORT_LEN {
        return -1;
    }
    // SAFETY: length checked above; the buffer holds REPORT_LEN longs.
    unsafe {
        ((**env).v1_1.GetLongArrayRegion)(
            env,
            report,
            0,
            jint::try_from(pr::REPORT_LEN).unwrap_or(0),
            slots.as_mut_ptr(),
        );
    }
    let input = pr::RecommendInput {
        calibration_ms,
        highway_on,
        highway_approach_ms,
        distraction: pr::sanitize_distraction(i64::from(distraction)),
    };
    let mut recs = [0 as jlong; pr::MAX_RECOMMENDATIONS * pr::RECO_LEN];
    let n = pr::recommend_slots(&slots, &input, &mut recs);
    // SAFETY: valid env.
    if unsafe { put_longs(env, out, &recs) } {
        jint::try_from(n).unwrap_or(-1)
    } else {
        -1
    }
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_practiceCardElement(
    _env: *mut JNIEnv,
    _class: jclass,
    kind: jint,
) -> jint {
    u8::try_from(kind).map_or(pr::ELEMENT_NONE, pr::card_element)
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_practiceCardHasEffect(
    _env: *mut JNIEnv,
    _class: jclass,
    kind: jint,
) -> jboolean {
    u8::try_from(kind).is_ok_and(pr::card_has_effect)
}

/// Ints the plan of a `session_ms` round at `level` needs: `capacity *
/// DISTRACTION_EVENT_LEN` (0 for off or a duration outside the 15-minute bound).
#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_distractionCapacity(
    _env: *mut JNIEnv,
    _class: jclass,
    level: jint,
    session_ms: jlong,
) -> jint {
    jint::try_from(
        pr::distraction_capacity(level, session_ms).saturating_mul(pr::DISTRACTION_EVENT_LEN),
    )
    .unwrap_or(jint::MAX)
}

/// Writes the plan into `out` (`DISTRACTION_EVENT_LEN` ints per event) and
/// returns the event count; -1 when `out` is shorter than `distractionCapacity`.
/// An empty plan (capacity 0) returns 0 without touching `out`.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_distractionPlan(
    env: *mut JNIEnv,
    _class: jclass,
    seed: jint,
    level: jint,
    session_ms: jlong,
    out: jintArray,
) -> jint {
    let need = pr::distraction_capacity(level, session_ms);
    if need == 0 {
        return 0;
    }
    if out.is_null() {
        return -1;
    }
    // SAFETY: valid env, non-null array.
    let len = unsafe { array_len(env, out) };
    let events = len / pr::DISTRACTION_EVENT_LEN;
    if events < need {
        return -1;
    }
    // SAFETY: valid env, non-null array; the JVM pins or copies the elements.
    let ptr = unsafe { ((**env).v1_1.GetIntArrayElements)(env, out, core::ptr::null_mut()) };
    if ptr.is_null() {
        // Out of memory: the JVM has an exception pending for the caller.
        return -1;
    }
    // SAFETY: `ptr` points to `len` ints (>= events * 8), 4-byte aligned, and
    // nothing else touches them until the release below. `DistractionEvent` is
    // `repr(C)` of eight i32.
    let buf =
        unsafe { core::slice::from_raw_parts_mut(ptr.cast::<pr::DistractionEvent>(), events) };
    let n = pr::distraction_plan(seed as u32, level, session_ms, buf);
    // SAFETY: releases (copying back, mode 0) the elements obtained above.
    unsafe { ((**env).v1_1.ReleaseIntArrayElements)(env, out, ptr, 0) };
    n.map_or(-1, |n| jint::try_from(n).unwrap_or(-1))
}
