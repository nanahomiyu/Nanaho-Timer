//! C entry points for the customisation rules (docs/core-contracts.md
//! sections 11-13). Same contract as the timer functions: caller-owned
//! buffers with explicit lengths, null-checked, nothing allocates.

use crate::{slice, text, write_bytes};
use nanaho_core as rules;
use nanaho_core::rhythm;

/// Writes `values` into `out` up to `capacity`; returns the full count.
///
/// # Safety
/// A non-null `out` must point to `capacity` writable items.
unsafe fn write_all<T: Copy>(values: &[T], out: *mut T, capacity: usize) -> usize {
    if !out.is_null() {
        for (i, v) in values.iter().enumerate().take(capacity) {
            // SAFETY: i < capacity (caller contract).
            unsafe { out.add(i).write(*v) };
        }
    }
    values.len()
}

/// # Safety
/// `out` must point to `capacity` writable `i64` (or be null).
#[no_mangle]
pub unsafe extern "C" fn nanaho_custom_constants(out: *mut i64, capacity: usize) -> usize {
    let as_long = |v: usize| i64::try_from(v).unwrap_or(0);
    let mut values = [0i64; 8 + rules::DIGIT_PRESETS.len() + rules::GROUND_PRESETS.len()];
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
        .map(|v| i64::from(*v));
    for (slot, v) in values.iter_mut().zip(head.iter().copied().chain(presets)) {
        *slot = v;
    }
    // SAFETY: caller contract.
    unsafe { write_all(&values, out, capacity) }
}

/// # Safety
/// `id` must point to `len` readable bytes (or be null).
#[no_mangle]
pub unsafe extern "C" fn nanaho_timer_font_index(id: *const u8, len: usize) -> u8 {
    // SAFETY: caller contract.
    unsafe { text(id, len) }.map_or(rules::TIMER_FONT_DEFAULT, rules::timer_font_index)
}

/// # Safety
/// `out` must point to `capacity` writable bytes (or be null).
#[no_mangle]
pub unsafe extern "C" fn nanaho_timer_font_id(index: i64, out: *mut u8, capacity: usize) -> usize {
    // SAFETY: caller contract.
    unsafe { write_bytes(rules::timer_font_id(index).as_bytes(), out, capacity) }
}

#[no_mangle]
pub extern "C" fn nanaho_sanitize_rgba(value: i64) -> i64 {
    rules::sanitize_rgba(value)
}

#[no_mangle]
pub extern "C" fn nanaho_sanitize_ground_rgba(value: i64) -> i64 {
    rules::sanitize_ground_rgba(value)
}

#[no_mangle]
pub extern "C" fn nanaho_sanitize_opacity_pct(value: i64) -> i64 {
    rules::sanitize_opacity_pct(value)
}

/// Mirrors `NanahoLook` in `nanaho_core.h`.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct NanahoLook {
    pub digit_rgba: u32,
    pub ground_rgba: u32,
    pub contrast_x100: u16,
    pub font: u8,
    pub opacity_pct: u8,
    pub outline: bool,
}

/// # Safety
/// `out` must point to a writable `NanahoLook` (or be null).
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn nanaho_resolve_look(
    surface: u8,
    font: u8,
    digit_rgba: i64,
    ground_rgba: i64,
    opacity_pct: i64,
    host_digit_rgba: u32,
    host_ground_rgba: u32,
    host_opacity_pct: u8,
    out: *mut NanahoLook,
) {
    if out.is_null() {
        return;
    }
    let r = rules::resolve_look(
        rules::Surface::from_code(i64::from(surface)),
        rules::StoredLook {
            font,
            digit_rgba,
            ground_rgba,
            opacity_pct,
        },
        rules::HostLook {
            digit_rgba: host_digit_rgba,
            ground_rgba: host_ground_rgba,
            opacity_pct: host_opacity_pct,
        },
    );
    // SAFETY: non-null and writable (caller contract).
    unsafe {
        out.write(NanahoLook {
            digit_rgba: r.digit_rgba,
            ground_rgba: r.ground_rgba,
            contrast_x100: r.contrast_x100,
            font: r.font,
            opacity_pct: r.opacity_pct,
            outline: r.outline,
        });
    }
}

#[no_mangle]
pub extern "C" fn nanaho_contrast_x100(a_rgba: u32, b_rgba: u32) -> u16 {
    rules::contrast_x100(a_rgba, b_rgba)
}

#[no_mangle]
pub extern "C" fn nanaho_sanitize_offset_layout(value: i64) -> i64 {
    rules::sanitize_offset_layout(value)
}

#[no_mangle]
pub extern "C" fn nanaho_sanitize_offset_tags(value: i64) -> i64 {
    rules::sanitize_offset_tags(value)
}

#[no_mangle]
pub extern "C" fn nanaho_offset_tags_visible(setting: i64, offset_count: i64, surface: u8) -> bool {
    rules::offset_tags_visible(
        setting,
        offset_count,
        rules::Surface::from_code(i64::from(surface)),
    )
}

#[no_mangle]
pub extern "C" fn nanaho_sanitize_position_axis(value: i64) -> i64 {
    rules::sanitize_position_axis(value)
}

#[no_mangle]
pub extern "C" fn nanaho_position_from_px(origin_px: i64, area_px: i64, box_px: i64) -> i64 {
    rules::position_from_px(origin_px, area_px, box_px)
}

#[no_mangle]
pub extern "C" fn nanaho_position_to_px(fraction: i64, area_px: i64, box_px: i64) -> i64 {
    rules::position_to_px(fraction, area_px, box_px)
}

#[no_mangle]
pub extern "C" fn nanaho_clamp_axis_px(origin_px: i64, area_px: i64, box_px: i64) -> i64 {
    rules::clamp_axis_px(origin_px, area_px, box_px)
}

/// The core's length rule sees the caller's true `len` (only the first
/// `RHYTHM_CONFIG_LEN` items are read): a 52-item array is not v2.
///
/// # Safety
/// `config` must point to `len` readable `i32` (or be null).
unsafe fn config(config: *const i32, len: usize) -> rules::RhythmConfig {
    let len = if config.is_null() { 0 } else { len };
    // SAFETY: caller contract; at most RHYTHM_CONFIG_LEN items are read.
    let head = unsafe { slice(config, len.min(rhythm::RHYTHM_CONFIG_LEN)) };
    rules::RhythmConfig::from_packed_len(head, len)
}

/// `rhythm::CONSTANTS`; returns `CONSTANT_COUNT`.
///
/// # Safety
/// `out` must point to `capacity` writable `i64` (or be null).
#[no_mangle]
pub unsafe extern "C" fn nanaho_rhythm_constants(out: *mut i64, capacity: usize) -> usize {
    // SAFETY: caller contract.
    unsafe { write_all(&rhythm::CONSTANTS, out, capacity) }
}

/// `FIELD_SPECS` flat; returns `FIELD_SPEC_LEN * CFG_TARGET_COUNT`.
///
/// # Safety
/// `out` must point to `capacity` writable `i32` (or be null).
#[no_mangle]
pub unsafe extern "C" fn nanaho_rhythm_field_specs(out: *mut i32, capacity: usize) -> usize {
    // SAFETY: caller contract.
    unsafe { write_all(rhythm::FIELD_SPECS.as_flattened(), out, capacity) }
}

/// Sanitizes a packed config (v2, or a 24-int v1 config, which migrates).
/// Returns `RHYTHM_CONFIG_LEN`, the length the sanitized config needs; writes
/// all of it when `out` is non-null and `capacity >= RHYTHM_CONFIG_LEN`, and
/// nothing otherwise. The v1-era `nanaho_rhythm_sanitize` (no capacity, a
/// 24-int output, warning bits returned) is gone on purpose: a stale caller
/// fails to link instead of getting 51 ints into a 24-int buffer.
///
/// # Safety
/// `input` must point to `len` readable `i32` (or be null); a non-null `out`
/// must point to `capacity` writable `i32`.
#[no_mangle]
pub unsafe extern "C" fn nanaho_rhythm_sanitize_v2(
    input: *const i32,
    len: usize,
    out: *mut i32,
    capacity: usize,
) -> usize {
    // SAFETY: caller contract.
    let c = unsafe { config(input, len) };
    if out.is_null() || capacity < rhythm::RHYTHM_CONFIG_LEN {
        return rhythm::RHYTHM_CONFIG_LEN;
    }
    // SAFETY: capacity checked above; caller contract.
    unsafe { write_all(&c.to_packed(), out, capacity) }
}

/// The aids a surface draws under `env` (reduced motion without allow-motion
/// turns the moving aids into the beat pulse): the aid bits, plus `1 << 8`
/// when the approach circle is drawn (the JNI `drawnAids` packing). A host
/// lays its surface out from this before any plan exists.
///
/// # Safety
/// `cfg` must point to `len` readable `i32` (or be null).
#[no_mangle]
pub unsafe extern "C" fn nanaho_drawn_aids(cfg: *const i32, len: usize, env: i32) -> i32 {
    // SAFETY: caller contract.
    let c = unsafe { config(cfg, len) };
    let (aids, ring) = rules::drawn_aids(&c, env);
    aids | if ring { 1 << 8 } else { 0 }
}

/// The cue plan at display instant `t_ms`, flat (section 13). Writes at most
/// `capacity` ints (`PLAN_FLAT_LEN` is always enough) and returns the plan's
/// full length.
///
/// # Safety
/// `cfg` must point to `len` readable `i32` (or be null); `out` to `capacity`
/// writable `i32` (or be null).
#[no_mangle]
pub unsafe extern "C" fn nanaho_cue_plan(
    t_ms: i64,
    battle_start_ms: i64,
    cfg: *const i32,
    len: usize,
    env: i32,
    out: *mut i32,
    capacity: usize,
) -> usize {
    // SAFETY: caller contract.
    let c = unsafe { config(cfg, len) };
    let plan = rules::cue_plan(t_ms, battle_start_ms, &c, env);
    let mut flat = [0i32; rhythm::PLAN_FLAT_LEN];
    let n = plan.write_flat(&mut flat);
    // SAFETY: caller contract.
    unsafe { write_all(flat.get(..n).unwrap_or(&[]), out, capacity) }
}

/// Every element copy's value at `t_ms` for the plan of `plan_t_ms`
/// (`MAX_COPIES` per segment, `SAMPLE_NONE` = not drawn). Writes at most
/// `capacity` ints and returns the full count.
///
/// # Safety
/// `cfg` must point to `len` readable `i32` (or be null); `out` to `capacity`
/// writable `i32` (or be null).
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn nanaho_cue_sample(
    plan_t_ms: i64,
    battle_start_ms: i64,
    cfg: *const i32,
    len: usize,
    env: i32,
    t_ms: i64,
    out: *mut i32,
    capacity: usize,
) -> usize {
    // SAFETY: caller contract.
    let c = unsafe { config(cfg, len) };
    let plan = rules::cue_plan(plan_t_ms, battle_start_ms, &c, env);
    let n = plan.segments().len().saturating_mul(rhythm::MAX_COPIES);
    let sample = rules::cue_sample(&plan, t_ms);
    // SAFETY: caller contract.
    unsafe { write_all(sample.get(..n).unwrap_or(&[]), out, capacity) }
}

/// The next instant at or after `t_ms` when something moves in the plan of
/// `plan_t_ms` (`t_ms` while moving; `INT64_MAX` = never; a later instant is
/// at most `INT64_MAX - 1`; at `t_ms = INT64_MAX` "never" reads as moving).
///
/// # Safety
/// `cfg` must point to `len` readable `i32` (or be null).
#[no_mangle]
pub unsafe extern "C" fn nanaho_cue_next_motion(
    plan_t_ms: i64,
    battle_start_ms: i64,
    cfg: *const i32,
    len: usize,
    env: i32,
    t_ms: i64,
) -> i64 {
    // SAFETY: caller contract.
    let c = unsafe { config(cfg, len) };
    let plan = rules::cue_plan(plan_t_ms, battle_start_ms, &c, env);
    rules::cue_next_motion_ms(&plan, t_ms)
}

/// A typed target (`MM:SS`, UTF-8 bytes): seconds left or a negative
/// `TARGET_ERR_*` code.
///
/// # Safety
/// `bytes` must point to `len` readable bytes (or be null).
#[no_mangle]
pub unsafe extern "C" fn nanaho_parse_target(bytes: *const u8, len: usize) -> i32 {
    // SAFETY: caller contract.
    rules::parse_target(unsafe { slice(bytes, len) })
}

/// Whether `seconds` can join `existing`: 0, or a negative `TARGET_ERR_*` code.
///
/// # Safety
/// `existing` must point to `len` readable `i32` (or be null).
#[no_mangle]
pub unsafe extern "C" fn nanaho_target_add_check(
    existing: *const i32,
    len: usize,
    seconds: i32,
) -> i32 {
    // SAFETY: caller contract.
    rules::target_add_check(unsafe { slice(existing, len) }, seconds)
}

/// `[start_cs, end_cs, width_ms, centre_ms, crosses]` of a window pair.
///
/// # Safety
/// `out` must point to `WINDOW_LEN` writable `i32` (or be null).
#[no_mangle]
pub unsafe extern "C" fn nanaho_window_geometry(start_cs: i32, end_cs: i32, out: *mut i32) {
    // SAFETY: caller contract.
    unsafe {
        write_all(
            &rules::window_geometry(start_cs, end_cs).flat(),
            out,
            rhythm::WINDOW_LEN,
        )
    };
}
