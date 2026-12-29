//! JNI entry points for the customisation rules (docs/core-contracts.md
//! sections 11-13): appearance, overlay position, rhythm aids. Same rules as
//! the timer entry points: every array length is checked before a region
//! copy, nothing allocates, no Java exception is left pending.

use crate::{array_len, with_utf8};
use jni_sys::{jboolean, jbyteArray, jclass, jint, jintArray, jlong, jlongArray, JNIEnv};
use nanaho_core as rules;
use nanaho_core::rhythm;

/// Reads up to `RHYTHM_CONFIG_LEN` ints of a packed config and sanitizes it
/// by the array's true length (the core's v1 / v2 / default rule).
unsafe fn read_config(env: *mut JNIEnv, config: jintArray) -> rules::RhythmConfig {
    let mut buf = [0 as jint; rhythm::RHYTHM_CONFIG_LEN];
    // SAFETY: valid env.
    let total = unsafe { array_len(env, config) };
    let n = total.min(buf.len());
    if n > 0 {
        // SAFETY: n <= array length and <= buffer length.
        unsafe {
            ((**env).v1_1.GetIntArrayRegion)(
                env,
                config,
                0,
                jint::try_from(n).unwrap_or(0),
                buf.as_mut_ptr(),
            );
        }
    }
    rules::RhythmConfig::from_packed_len(buf.get(..n).unwrap_or(&[]), total)
}

/// Writes `values` into `out` when it is long enough; returns the count, or
/// -1 (nothing written).
unsafe fn write_ints(env: *mut JNIEnv, out: jintArray, values: &[jint]) -> jint {
    // SAFETY: valid env.
    if unsafe { array_len(env, out) } < values.len() {
        return -1;
    }
    let n = jint::try_from(values.len()).unwrap_or(0);
    // SAFETY: length checked; live source slice.
    unsafe { ((**env).v1_1.SetIntArrayRegion)(env, out, 0, n, values.as_ptr()) };
    n
}

unsafe fn write_longs(env: *mut JNIEnv, out: jlongArray, values: &[jlong]) -> jint {
    // SAFETY: valid env.
    if unsafe { array_len(env, out) } < values.len() {
        return -1;
    }
    let n = jint::try_from(values.len()).unwrap_or(0);
    // SAFETY: length checked; live source slice.
    unsafe { ((**env).v1_1.SetLongArrayRegion)(env, out, 0, n, values.as_ptr()) };
    n
}

/// `[UNSET, POSITION_SCALE, OUTLINE_BELOW_OPACITY_PCT, CONTRAST_LOW_X100,
/// RHYTHM_CONFIG_LEN, PLAN_FLAT_LEN, MAX_TARGETS, FONT_COUNT,
/// ...DIGIT_PRESETS(7), ...GROUND_PRESETS(8)]`; returns the count or -1.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_customConstants(
    env: *mut JNIEnv,
    _class: jclass,
    out: jlongArray,
) -> jint {
    let as_long = |v: usize| jlong::try_from(v).unwrap_or(0);
    let mut values = [0 as jlong; 8 + rules::DIGIT_PRESETS.len() + rules::GROUND_PRESETS.len()];
    let head = [
        rules::UNSET,
        rules::POSITION_SCALE,
        rules::OUTLINE_BELOW_OPACITY_PCT,
        rules::CONTRAST_LOW_X100,
        as_long(rhythm::RHYTHM_CONFIG_LEN),
        as_long(rhythm::PLAN_FLAT_LEN),
        as_long(rhythm::MAX_TARGETS),
        as_long(rules::TIMER_FONT_IDS.len()),
    ];
    let presets = rules::DIGIT_PRESETS
        .iter()
        .chain(rules::GROUND_PRESETS.iter())
        .map(|v| jlong::from(*v));
    for (slot, v) in values.iter_mut().zip(head.iter().copied().chain(presets)) {
        *slot = v;
    }
    // SAFETY: valid env.
    unsafe { write_longs(env, out, &values) }
}

/// Timer face index of a stored id (UTF-8 bytes); unknown or invalid 0.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_timerFontIndexUtf8(
    env: *mut JNIEnv,
    _class: jclass,
    id: jbyteArray,
) -> jint {
    // SAFETY: valid env.
    unsafe { with_utf8(env, id, |s| jint::from(rules::timer_font_index(s))) }.unwrap_or(0)
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_sanitizeRgba(
    _env: *mut JNIEnv,
    _class: jclass,
    value: jlong,
) -> jlong {
    rules::sanitize_rgba(value)
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_sanitizeGroundRgba(
    _env: *mut JNIEnv,
    _class: jclass,
    value: jlong,
) -> jlong {
    rules::sanitize_ground_rgba(value)
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_sanitizeOpacityPct(
    _env: *mut JNIEnv,
    _class: jclass,
    value: jlong,
) -> jlong {
    rules::sanitize_opacity_pct(value)
}

/// Resolves a stored look; writes `[font, digit_rgba, ground_rgba,
/// opacity_pct, outline (0/1), contrast_x100]` into `out` (length >= 6);
/// returns 6, or -1 when `out` is too short.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_resolveLook(
    env: *mut JNIEnv,
    _class: jclass,
    surface: jint,
    font: jint,
    digit_rgba: jlong,
    ground_rgba: jlong,
    opacity_pct: jlong,
    host_digit_rgba: jlong,
    host_ground_rgba: jlong,
    host_opacity_pct: jint,
    out: jlongArray,
) -> jint {
    let r = rules::resolve_look(
        rules::Surface::from_code(jlong::from(surface)),
        rules::StoredLook {
            font: u8::try_from(font).unwrap_or(u8::MAX),
            digit_rgba,
            ground_rgba,
            opacity_pct,
        },
        rules::HostLook {
            digit_rgba: u32::try_from(host_digit_rgba).unwrap_or(0),
            ground_rgba: u32::try_from(host_ground_rgba).unwrap_or(0),
            opacity_pct: u8::try_from(host_opacity_pct.clamp(0, 100)).unwrap_or(100),
        },
    );
    let values = [
        jlong::from(r.font),
        jlong::from(r.digit_rgba),
        jlong::from(r.ground_rgba),
        jlong::from(r.opacity_pct),
        jlong::from(r.outline),
        jlong::from(r.contrast_x100),
    ];
    // SAFETY: valid env.
    unsafe { write_longs(env, out, &values) }
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_contrastX100(
    _env: *mut JNIEnv,
    _class: jclass,
    a_rgba: jlong,
    b_rgba: jlong,
) -> jint {
    let c = |v: jlong| u32::try_from(v & 0xFFFF_FFFF).unwrap_or(0);
    jint::from(rules::contrast_x100(c(a_rgba), c(b_rgba)))
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_sanitizeOffsetLayout(
    _env: *mut JNIEnv,
    _class: jclass,
    value: jlong,
) -> jlong {
    rules::sanitize_offset_layout(value)
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_sanitizeOffsetTags(
    _env: *mut JNIEnv,
    _class: jclass,
    value: jlong,
) -> jlong {
    rules::sanitize_offset_tags(value)
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_offsetTagsVisible(
    _env: *mut JNIEnv,
    _class: jclass,
    setting: jlong,
    offset_count: jlong,
    surface: jint,
) -> jboolean {
    rules::offset_tags_visible(
        setting,
        offset_count,
        rules::Surface::from_code(jlong::from(surface)),
    )
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_sanitizePositionAxis(
    _env: *mut JNIEnv,
    _class: jclass,
    value: jlong,
) -> jlong {
    rules::sanitize_position_axis(value)
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_positionFromPx(
    _env: *mut JNIEnv,
    _class: jclass,
    origin_px: jlong,
    area_px: jlong,
    box_px: jlong,
) -> jlong {
    rules::position_from_px(origin_px, area_px, box_px)
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_positionToPx(
    _env: *mut JNIEnv,
    _class: jclass,
    fraction: jlong,
    area_px: jlong,
    box_px: jlong,
) -> jlong {
    rules::position_to_px(fraction, area_px, box_px)
}

#[no_mangle]
pub extern "system" fn Java_com_allbtimer_overlay_NanahoCore_clampAxisPx(
    _env: *mut JNIEnv,
    _class: jclass,
    origin_px: jlong,
    area_px: jlong,
    box_px: jlong,
) -> jlong {
    rules::clamp_axis_px(origin_px, area_px, box_px)
}

/// Reads up to `MAX_TARGETS` ints (existing targets).
unsafe fn read_targets(env: *mut JNIEnv, arr: jintArray) -> ([jint; rhythm::MAX_TARGETS], usize) {
    let mut buf = [0 as jint; rhythm::MAX_TARGETS];
    // SAFETY: valid env.
    let n = unsafe { array_len(env, arr) }.min(buf.len());
    if n > 0 {
        // SAFETY: n <= array length and <= buffer length.
        unsafe {
            ((**env).v1_1.GetIntArrayRegion)(
                env,
                arr,
                0,
                jint::try_from(n).unwrap_or(0),
                buf.as_mut_ptr(),
            );
        }
    }
    (buf, n)
}

/// `rhythm::CONSTANTS` into `out`; returns the count or -1.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_rhythmConstants(
    env: *mut JNIEnv,
    _class: jclass,
    out: jlongArray,
) -> jint {
    // SAFETY: valid env.
    unsafe { write_longs(env, out, &rhythm::CONSTANTS) }
}

/// `FIELD_SPECS` flat (`[slot, kind, min, max, step, default]` per field);
/// returns the count or -1.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_rhythmFieldSpecs(
    env: *mut JNIEnv,
    _class: jclass,
    out: jintArray,
) -> jint {
    // SAFETY: valid env.
    unsafe { write_ints(env, out, rhythm::FIELD_SPECS.as_flattened()) }
}

/// Sanitizes a packed rhythm config (v2, or a 24-int v1 config, which
/// migrates) into `out` (length >= RHYTHM_CONFIG_LEN); returns the count, or
/// -1 when `out` is too short.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_rhythmSanitize(
    env: *mut JNIEnv,
    _class: jclass,
    config: jintArray,
    out: jintArray,
) -> jint {
    // SAFETY: valid env.
    let c = unsafe { read_config(env, config) };
    // SAFETY: valid env.
    unsafe { write_ints(env, out, &c.to_packed()) }
}

/// The cue plan at display instant `t_ms`, flat (section 13) into `out`
/// (length >= PLAN_FLAT_LEN is always enough); returns the ints written, or -1
/// when `out` is too short for this plan.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_cuePlan(
    env: *mut JNIEnv,
    _class: jclass,
    t_ms: jlong,
    battle_start_ms: jlong,
    config: jintArray,
    env_flags: jint,
    out: jintArray,
) -> jint {
    // SAFETY: valid env.
    let c = unsafe { read_config(env, config) };
    let plan = rules::cue_plan(t_ms, battle_start_ms, &c, env_flags);
    let mut flat = [0 as jint; rhythm::PLAN_FLAT_LEN];
    let n = plan.write_flat(&mut flat);
    // SAFETY: valid env.
    unsafe { write_ints(env, out, flat.get(..n).unwrap_or(&[])) }
}

/// Every element copy's value at `t_ms` for the plan of `plan_t_ms`
/// (`MAX_COPIES` per segment, `SAMPLE_NONE` = not drawn) into `out`; returns
/// the ints written, or -1 when `out` is too short.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_cueSample(
    env: *mut JNIEnv,
    _class: jclass,
    plan_t_ms: jlong,
    battle_start_ms: jlong,
    config: jintArray,
    env_flags: jint,
    t_ms: jlong,
    out: jintArray,
) -> jint {
    // SAFETY: valid env.
    let c = unsafe { read_config(env, config) };
    let plan = rules::cue_plan(plan_t_ms, battle_start_ms, &c, env_flags);
    let n = plan.segments().len().saturating_mul(rhythm::MAX_COPIES);
    let sample = rules::cue_sample(&plan, t_ms);
    // SAFETY: valid env.
    unsafe { write_ints(env, out, sample.get(..n).unwrap_or(&[])) }
}

/// The next instant at or after `t_ms` when something moves in the plan of
/// `plan_t_ms` (`t_ms` while moving; `Long.MAX_VALUE` = never).
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_cueNextMotion(
    env: *mut JNIEnv,
    _class: jclass,
    plan_t_ms: jlong,
    battle_start_ms: jlong,
    config: jintArray,
    env_flags: jint,
    t_ms: jlong,
) -> jlong {
    // SAFETY: valid env.
    let c = unsafe { read_config(env, config) };
    let plan = rules::cue_plan(plan_t_ms, battle_start_ms, &c, env_flags);
    rules::cue_next_motion_ms(&plan, t_ms)
}

/// The aids a surface draws under `env_flags` (reduced motion without
/// allow-motion turns the moving aids into the beat pulse): the aid bits, plus
/// `1 << 8` when the approach circle is drawn. A host lays its surface out
/// from this before any plan exists.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_drawnAids(
    env: *mut JNIEnv,
    _class: jclass,
    config: jintArray,
    env_flags: jint,
) -> jint {
    // SAFETY: valid env.
    let c = unsafe { read_config(env, config) };
    let (aids, ring) = rules::drawn_aids(&c, env_flags);
    aids | if ring { 1 << 8 } else { 0 }
}

/// A typed target (`MM:SS`, UTF-8 bytes): seconds left or a negative
/// `TARGET_ERR_*` code.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_parseTargetUtf8(
    env: *mut JNIEnv,
    _class: jclass,
    text: jbyteArray,
) -> jint {
    // SAFETY: valid env.
    unsafe { with_utf8(env, text, |s| rules::parse_target(s.as_bytes())) }
        .unwrap_or(rhythm::TARGET_ERR_FORMAT)
}

/// Whether `seconds` can join `existing`: 0, or a negative `TARGET_ERR_*` code.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_targetAddCheck(
    env: *mut JNIEnv,
    _class: jclass,
    existing: jintArray,
    seconds: jint,
) -> jint {
    // SAFETY: valid env.
    let (buf, n) = unsafe { read_targets(env, existing) };
    rules::target_add_check(buf.get(..n).unwrap_or(&[]), seconds)
}

/// `[start_cs, end_cs, width_ms, centre_ms, crosses]` of a window pair into
/// `out` (length >= WINDOW_LEN); returns the count or -1.
///
/// # Safety
/// Called by the JVM with a valid env.
#[no_mangle]
pub unsafe extern "system" fn Java_com_allbtimer_overlay_NanahoCore_windowGeometry(
    env: *mut JNIEnv,
    _class: jclass,
    start_cs: jint,
    end_cs: jint,
    out: jintArray,
) -> jint {
    // SAFETY: valid env.
    unsafe { write_ints(env, out, &rules::window_geometry(start_cs, end_cs).flat()) }
}
