//! Settings rules that belong to the timer contract (section 6).

/// Cap on one advanced-mode offset, plus or minus one hour.
pub const OFFSET_MS_LIMIT: i64 = 3_600_000;
/// Maximum number of offsets the UI accepts and renders.
pub const MAX_OFFSETS: usize = 6;
/// Manual calibration range, plus or minus one second.
pub const CALIBRATION_MS_LIMIT: i64 = 1_000;
/// Manual calibration step.
pub const CALIBRATION_STEP_MS: i64 = 5;
/// Every surface uses one of these frame-rate caps.
pub const OVERLAY_FPS_PRESETS: [i64; 5] = [10, 15, 30, 60, 120];
/// Overlay fps every surface starts with, and what an invalid stored value
/// (a 1.2.x smooth 0 included) degrades to.
pub const OVERLAY_FPS_DEFAULT: i64 = 10;

/// Snaps to [`CALIBRATION_STEP_MS`] (half away from zero) and clamps to
/// [`CALIBRATION_MS_LIMIT`]. Non-finite input gives 0. Hosts pass integers as
/// `f64`, so extreme `i64` values cannot overflow.
pub fn sanitize_calibration_ms(value: f64) -> i64 {
    if !value.is_finite() {
        return 0;
    }
    // Round |v| to the nearest step, half up, by comparing the remainder to
    // half a step (adding half a step first rounds 2.4999999999999996 up to
    // 5.0 in f64). |v| is capped just past the limit, so the quotient is in
    // 0..=201, truncation equals floor (no `f64::floor` in core), and
    // `capped - 5 * steps` is exact (Sterbenz: both lie within a factor of 2).
    let capped = value.abs().min(1_005.0);
    #[allow(clippy::cast_possible_truncation)]
    let mut steps = (capped / 5.0) as i64;
    #[allow(clippy::cast_precision_loss)]
    let mut rest = capped - (steps.saturating_mul(CALIBRATION_STEP_MS)) as f64;
    if rest < 0.0 {
        // capped / 5.0 rounded up to the next integer.
        steps = steps.saturating_sub(1);
        rest += 5.0;
    }
    if rest >= 2.5 {
        steps = steps.saturating_add(1);
    }
    let magnitude = steps
        .saturating_mul(CALIBRATION_STEP_MS)
        .min(CALIBRATION_MS_LIMIT);
    let ms = if value >= 0.0 {
        magnitude
    } else {
        magnitude.saturating_neg()
    };
    ms.clamp(-CALIBRATION_MS_LIMIT, CALIBRATION_MS_LIMIT)
}

/// One of [`OVERLAY_FPS_PRESETS`] as is, anything else (0, the retired
/// smooth value, included) [`OVERLAY_FPS_DEFAULT`].
pub fn sanitize_overlay_fps(value: i64) -> i64 {
    if OVERLAY_FPS_PRESETS.contains(&value) {
        value
    } else {
        OVERLAY_FPS_DEFAULT
    }
}

/// Whether one offset value is inside plus or minus [`OFFSET_MS_LIMIT`].
pub const fn offset_in_range(offset_ms: i64) -> bool {
    offset_ms >= -OFFSET_MS_LIMIT && offset_ms <= OFFSET_MS_LIMIT
}
