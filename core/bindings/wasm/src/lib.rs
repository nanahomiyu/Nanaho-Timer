//! wasm-bindgen binding of `nanaho_core` for the TypeScript hosts (`ui/`).
//! Built by `ui/scripts/build-core.mjs`; consumed only through
//! `ui/src/lib/core.ts`. Except in `ClockModel`, instants and durations cross as
//! `f64` milliseconds (exact below 2^53). A fractional reading (a
//! `performance.now()` extrapolation) is floored to whole ms first, the
//! section 1 rule every other host applies; `as i64` then saturates and maps
//! NaN to 0.

use nanaho_core as rules;
use wasm_bindgen::prelude::*;

#[allow(clippy::cast_possible_truncation)]
fn ms(v: f64) -> i64 {
    v.floor() as i64
}

/// Fractional ms to integer ns: the whole ms exactly (as `ms`), plus the
/// floored sub-ms part (a double near 1.8e12 ms resolves about 0.24 us), so the
/// frame choice never differs from a floored-ms host.
#[allow(clippy::cast_possible_truncation)]
fn display_ns(v: f64) -> i64 {
    let whole = v.floor();
    let sub_ns = if v.is_finite() {
        ((v - whole) * 1_000_000.0).floor() as i64
    } else {
        0
    };
    ms(v)
        .saturating_mul(1_000_000)
        .saturating_add(sub_ns.clamp(0, 999_999))
}

#[allow(clippy::cast_precision_loss)]
fn num(v: i64) -> f64 {
    v as f64
}

/// [PREP, BATTLE, OFFSET_LIMIT, MAX_OFFSETS, CAL_LIMIT, CAL_STEP,
/// FRAME_OFFSET_CAPACITY, FPS_DEFAULT, ...FPS_PRESETS].
#[wasm_bindgen(js_name = constants)]
pub fn constants() -> Vec<f64> {
    let mut out = vec![
        num(rules::PREP_DURATION_MS),
        num(rules::BATTLE_DURATION_MS),
        num(rules::OFFSET_MS_LIMIT),
        num(i64::try_from(rules::MAX_OFFSETS).unwrap_or(0)),
        num(rules::CALIBRATION_MS_LIMIT),
        num(rules::CALIBRATION_STEP_MS),
        num(i64::try_from(rules::FRAME_OFFSET_CAPACITY).unwrap_or(0)),
        num(rules::OVERLAY_FPS_DEFAULT),
    ];
    out.extend(rules::OVERLAY_FPS_PRESETS.iter().map(|v| num(*v)));
    out
}

#[wasm_bindgen(js_name = formatTimer)]
pub fn format_timer(remaining_ms: f64, show_centiseconds: bool) -> String {
    rules::format_timer(ms(remaining_ms), show_centiseconds)
        .as_str()
        .to_owned()
}

#[wasm_bindgen(js_name = offsetSeconds)]
pub fn offset_seconds(remaining_ms: f64, offset_ms: f64) -> u8 {
    rules::offset_seconds(ms(remaining_ms), ms(offset_ms))
}

#[wasm_bindgen(js_name = chooseBattleStartMs)]
pub fn choose_battle_start_ms(yesterday: f64, today: f64, tomorrow: f64, now: f64) -> f64 {
    num(rules::choose_battle_start_ms(
        [ms(yesterday), ms(today), ms(tomorrow)],
        ms(now),
    ))
}

#[wasm_bindgen(js_name = scheduleNeedsRefresh)]
pub fn schedule_needs_refresh(now: f64, computed_at: f64, battle_start: f64) -> bool {
    rules::schedule_needs_refresh(ms(now), ms(computed_at), ms(battle_start))
}

/// `hour * 60 + minute`, or -1 outside the grammar.
#[wasm_bindgen(js_name = parseBattleTime)]
pub fn parse_battle_time(text: &str) -> i32 {
    rules::parse_battle_time(text)
        .map(|t| {
            i32::from(t.hour)
                .saturating_mul(60)
                .saturating_add(i32::from(t.minute))
        })
        .unwrap_or(-1)
}

#[wasm_bindgen(js_name = normalizeBattleTime)]
pub fn normalize_battle_time(text: &str) -> Option<String> {
    rules::parse_battle_time(text)
        .ok()
        .map(|t| t.to_text().as_str().to_owned())
}

#[wasm_bindgen(js_name = composeBattleTime)]
pub fn compose_battle_time(hour_12: &str, minute: &str, meridiem: &str) -> Option<String> {
    rules::compose_battle_time(hour_12, minute, meridiem)
        .ok()
        .map(|t| t.to_text().as_str().to_owned())
}

#[wasm_bindgen(js_name = defaultBattleTime)]
pub fn default_battle_time(local_hour: u8) -> String {
    rules::default_battle_time(local_hour)
        .to_text()
        .as_str()
        .to_owned()
}

#[wasm_bindgen(js_name = sanitizeCalibrationMs)]
pub fn sanitize_calibration_ms(value: f64) -> f64 {
    num(rules::sanitize_calibration_ms(value))
}

#[wasm_bindgen(js_name = sanitizeOverlayFps)]
pub fn sanitize_overlay_fps(value: f64) -> f64 {
    if value.is_finite() && value.fract() == 0.0 {
        num(rules::sanitize_overlay_fps(ms(value)))
    } else {
        num(rules::OVERLAY_FPS_DEFAULT)
    }
}

#[wasm_bindgen(js_name = offsetInRange)]
pub fn offset_in_range(value: f64) -> bool {
    value.is_finite() && rules::offset_in_range(ms(value))
}

/// Frame grid (section 9) as `[frame_ms, render_ms, next_frame_ms, wait_ms]`
/// (allocates; the per-frame path uses `FrameRenderer.renderTick`).
#[wasm_bindgen(js_name = frameTick)]
pub fn frame_tick(utc_ms: f64, lead_ms: f64, fps: f64) -> Vec<f64> {
    let t = rules::frame_tick(display_ns(utc_ms), ms(lead_ms), ms(fps));
    vec![
        num(t.frame_ms),
        num(t.render_ms),
        num(t.next_frame_ms),
        num(t.wait_ns) / 1_000_000.0,
    ]
}

#[wasm_bindgen(js_name = snapUtcMsToCentisecond)]
pub fn snap_utc_ms_to_centisecond(utc_ms: f64) -> f64 {
    num(rules::snap_utc_ms_to_centisecond(ms(utc_ms)))
}

/// Per-frame renderer: offsets are set once (`setOffsets`), then each frame is
/// one `render` call that writes into this object; the getters only read it.
/// Nothing allocates per frame except `text()`, which the caller invokes only
/// when `render` reports a change.
#[wasm_bindgen]
pub struct FrameRenderer {
    offsets: [i64; rules::FRAME_OFFSET_CAPACITY],
    offset_count: usize,
    frame: Option<rules::Frame>,
    tick: Option<rules::FrameTick>,
}

impl Default for FrameRenderer {
    fn default() -> Self {
        Self::new()
    }
}

#[wasm_bindgen]
impl FrameRenderer {
    #[wasm_bindgen(constructor)]
    pub fn new() -> Self {
        Self {
            offsets: [0; rules::FRAME_OFFSET_CAPACITY],
            offset_count: 0,
            frame: None,
            tick: None,
        }
    }

    #[wasm_bindgen(js_name = setOffsets)]
    pub fn set_offsets(&mut self, offsets: &[f64]) {
        self.offset_count = 0;
        for (slot, v) in self.offsets.iter_mut().zip(offsets.iter()) {
            *slot = ms(*v);
            self.offset_count = self.offset_count.saturating_add(1);
        }
    }

    /// Classifies and formats one frame; true when the readout text changed.
    pub fn render(&mut self, now_ms: f64, battle_start_ms: f64, show_centiseconds: bool) -> bool {
        let offsets = self.offsets.get(..self.offset_count).unwrap_or(&[]);
        let frame =
            rules::render_frame(ms(now_ms), ms(battle_start_ms), show_centiseconds, offsets);
        let changed = self.frame.is_none_or(|old| old.text != frame.text);
        self.frame = Some(frame);
        changed
    }

    /// [`Self::render`] after the display snap of `now_ms` (one call per frame
    /// for hosts that read an unsnapped clock).
    #[wasm_bindgen(js_name = renderSnapped)]
    pub fn render_snapped(
        &mut self,
        now_ms: f64,
        battle_start_ms: f64,
        show_centiseconds: bool,
    ) -> bool {
        let snapped = rules::snap_utc_ms_to_centisecond(ms(now_ms));
        self.render(num(snapped), battle_start_ms, show_centiseconds)
    }

    /// Frame grid (section 9) then [`Self::render`]: picks the grid frame
    /// containing `display_ms` (the calibrated display clock, fractional ms
    /// allowed) at overlay rate `fps`, renders that frame's own instant and
    /// keeps the wait for [`Self::wait_ms`]. True when the readout changed.
    #[wasm_bindgen(js_name = renderTick)]
    pub fn render_tick(
        &mut self,
        display_ms: f64,
        fps: f64,
        battle_start_ms: f64,
        show_centiseconds: bool,
    ) -> bool {
        let tick = rules::frame_tick(display_ns(display_ms), 0, ms(fps));
        self.tick = Some(tick);
        self.render(num(tick.render_ms), battle_start_ms, show_centiseconds)
    }

    /// Milliseconds (fractional) from the last `renderTick` reading to the
    /// next grid frame; the host rounds up.
    #[wasm_bindgen(js_name = waitMs)]
    pub fn wait_ms(&self) -> f64 {
        self.tick.map_or(10.0, |t| num(t.wait_ns) / 1_000_000.0)
    }

    /// The instant the last `renderTick` rendered (UTC ms, snapped).
    #[wasm_bindgen(js_name = tickRenderMs)]
    pub fn tick_render_ms(&self) -> f64 {
        self.tick.map_or(0.0, |t| num(t.render_ms))
    }

    pub fn text(&self) -> String {
        self.frame
            .map(|f| f.text.as_str().to_owned())
            .unwrap_or_default()
    }

    /// Phase code: 0 WAITING, 1 PREP, 2 BATTLE, 3 DONE.
    pub fn phase(&self) -> u8 {
        self.frame.map_or(0, |f| f.phase.code())
    }

    #[wasm_bindgen(js_name = remainingMs)]
    pub fn remaining_ms(&self) -> f64 {
        self.frame.map_or(0.0, |f| num(f.remaining_ms))
    }

    /// Seconds (0-59) of offset readout `index`; 0 when out of range.
    #[wasm_bindgen(js_name = offsetSeconds)]
    pub fn offset_seconds(&self, index: usize) -> u8 {
        self.frame
            .and_then(|f| f.offset_seconds.get(index).copied())
            .unwrap_or(0)
    }
}

// ------------------------------------------------------------- customisation

/// [UNSET, POSITION_SCALE, OUTLINE_BELOW_OPACITY_PCT, CONTRAST_LOW_X100,
/// RHYTHM_CONFIG_LEN, PLAN_FLAT_LEN, MAX_TARGETS, FONT_COUNT,
/// ...DIGIT_PRESETS(7), ...GROUND_PRESETS(8)] (the C / JNI order).
#[wasm_bindgen(js_name = customConstants)]
pub fn custom_constants() -> Vec<f64> {
    let len = |v: usize| num(i64::try_from(v).unwrap_or(0));
    let mut out = vec![
        num(rules::UNSET),
        num(rules::POSITION_SCALE),
        num(rules::OUTLINE_BELOW_OPACITY_PCT),
        num(rules::CONTRAST_LOW_X100),
        len(rules::rhythm::RHYTHM_CONFIG_LEN),
        len(rules::rhythm::PLAN_FLAT_LEN),
        len(rules::rhythm::MAX_TARGETS),
        len(rules::TIMER_FONT_IDS.len()),
    ];
    out.extend(
        rules::DIGIT_PRESETS
            .iter()
            .chain(rules::GROUND_PRESETS.iter())
            .map(|v| f64::from(*v)),
    );
    out
}

#[wasm_bindgen(js_name = timerFontIndex)]
pub fn timer_font_index(id: &str) -> u8 {
    rules::timer_font_index(id)
}

#[wasm_bindgen(js_name = timerFontId)]
pub fn timer_font_id(index: f64) -> String {
    rules::timer_font_id(ms(index)).to_owned()
}

#[wasm_bindgen(js_name = sanitizeRgba)]
pub fn sanitize_rgba(value: f64) -> f64 {
    num(rules::sanitize_rgba(ms(value)))
}

#[wasm_bindgen(js_name = sanitizeGroundRgba)]
pub fn sanitize_ground_rgba(value: f64) -> f64 {
    num(rules::sanitize_ground_rgba(ms(value)))
}

#[wasm_bindgen(js_name = sanitizeOpacityPct)]
pub fn sanitize_opacity_pct(value: f64) -> f64 {
    num(rules::sanitize_opacity_pct(ms(value)))
}

/// `[font, digit_rgba, ground_rgba, opacity_pct, outline (0/1), contrast_x100]`.
#[wasm_bindgen(js_name = resolveLook)]
#[allow(clippy::too_many_arguments)]
pub fn resolve_look(
    surface: f64,
    font: f64,
    digit_rgba: f64,
    ground_rgba: f64,
    opacity_pct: f64,
    host_digit_rgba: f64,
    host_ground_rgba: f64,
    host_opacity_pct: f64,
) -> Vec<f64> {
    let r = rules::resolve_look(
        rules::Surface::from_code(ms(surface)),
        rules::StoredLook {
            font: u8::try_from(ms(font)).unwrap_or(u8::MAX),
            digit_rgba: ms(digit_rgba),
            ground_rgba: ms(ground_rgba),
            opacity_pct: ms(opacity_pct),
        },
        rules::HostLook {
            digit_rgba: u32::try_from(ms(host_digit_rgba)).unwrap_or(0),
            ground_rgba: u32::try_from(ms(host_ground_rgba)).unwrap_or(0),
            opacity_pct: u8::try_from(ms(host_opacity_pct).clamp(0, 100)).unwrap_or(100),
        },
    );
    vec![
        f64::from(r.font),
        f64::from(r.digit_rgba),
        f64::from(r.ground_rgba),
        f64::from(r.opacity_pct),
        f64::from(u8::from(r.outline)),
        f64::from(r.contrast_x100),
    ]
}

#[wasm_bindgen(js_name = contrastX100)]
pub fn contrast_x100(a_rgba: f64, b_rgba: f64) -> u16 {
    let c = |v: f64| u32::try_from(ms(v) & 0xFFFF_FFFF).unwrap_or(0);
    rules::contrast_x100(c(a_rgba), c(b_rgba))
}

#[wasm_bindgen(js_name = sanitizeOffsetLayout)]
pub fn sanitize_offset_layout(value: f64) -> f64 {
    num(rules::sanitize_offset_layout(ms(value)))
}

#[wasm_bindgen(js_name = sanitizeOffsetTags)]
pub fn sanitize_offset_tags(value: f64) -> f64 {
    num(rules::sanitize_offset_tags(ms(value)))
}

#[wasm_bindgen(js_name = offsetTagsVisible)]
pub fn offset_tags_visible(setting: f64, offset_count: f64, surface: f64) -> bool {
    rules::offset_tags_visible(
        ms(setting),
        ms(offset_count),
        rules::Surface::from_code(ms(surface)),
    )
}

/// The sanitized packed config.
#[wasm_bindgen(js_name = rhythmSanitize)]
pub fn rhythm_sanitize(config: &[i32]) -> Vec<i32> {
    rules::RhythmConfig::from_packed(config)
        .to_packed()
        .to_vec()
}

/// `rhythm::CONSTANTS` (layout constants checked at load, the C / JNI order).
#[wasm_bindgen(js_name = rhythmConstants)]
pub fn rhythm_constants() -> Vec<f64> {
    rules::rhythm::CONSTANTS.iter().map(|v| num(*v)).collect()
}

/// `FIELD_SPECS` flat: `[slot, kind, min, max, step, default]` per slot.
#[wasm_bindgen(js_name = rhythmFieldSpecs)]
pub fn rhythm_field_specs() -> Vec<i32> {
    rules::rhythm::FIELD_SPECS.as_flattened().to_vec()
}

/// The cue plan at one display instant (section 13), held so the host can
/// ask about motion without re-planning: `flat()` once per plan, `moving` /
/// `nextMotion` only at motion-span edges, `sample` for per-copy values.
#[wasm_bindgen]
pub struct CueTrack {
    plan: rules::CuePlan,
}

#[wasm_bindgen]
impl CueTrack {
    #[wasm_bindgen(constructor)]
    pub fn new(t_ms: f64, battle_start_ms: f64, config: &[i32], env: i32) -> CueTrack {
        let c = rules::RhythmConfig::from_packed(config);
        CueTrack {
            plan: rules::cue_plan(ms(t_ms), ms(battle_start_ms), &c, env),
        }
    }

    /// Flat plan: header + segments, origins and `valid_until` relative to
    /// the planning instant.
    pub fn flat(&self) -> Vec<i32> {
        let mut out = vec![0i32; rules::rhythm::PLAN_FLAT_LEN];
        let n = self.plan.write_flat(&mut out);
        out.truncate(n);
        out
    }

    /// Every element copy's value at `t_ms` (`SAMPLE_NONE` = not drawn).
    pub fn sample(&self, t_ms: f64) -> Vec<i32> {
        let n = self
            .plan
            .segments()
            .len()
            .saturating_mul(rules::rhythm::MAX_COPIES);
        let mut out = rules::cue_sample(&self.plan, ms(t_ms)).to_vec();
        out.truncate(n);
        out
    }

    /// A non-opacity property is changing at `t_ms`.
    pub fn moving(&self, t_ms: f64) -> bool {
        rules::cue_moving(&self.plan, ms(t_ms))
    }

    /// The next instant at or after `t_ms` when something moves (`t_ms` while
    /// moving), `Infinity` when nothing moves later in this plan (never a
    /// finite instant: -1 is an ordinary timestamp).
    #[wasm_bindgen(js_name = nextMotion)]
    pub fn next_motion(&self, t_ms: f64) -> f64 {
        rules::cue_next_motion(&self.plan, ms(t_ms)).map_or(f64::INFINITY, num)
    }
}

/// `[aids, approach circle (0/1)]` a surface draws under `env` (section 13:
/// reduced motion turns the moving aids into Beat Pulse).
#[wasm_bindgen(js_name = drawnAids)]
pub fn drawn_aids(config: &[i32], env: i32) -> Vec<i32> {
    let (aids, ring) = rules::drawn_aids(&rules::RhythmConfig::from_packed(config), env);
    vec![aids, i32::from(ring)]
}

/// A typed target (`MM:SS`): seconds left (1-899) or a negative error code.
#[wasm_bindgen(js_name = parseTarget)]
pub fn parse_target(text: &str) -> i32 {
    rules::parse_target(text.as_bytes())
}

#[wasm_bindgen(js_name = targetAddCheck)]
pub fn target_add_check(existing: &[i32], seconds: f64) -> i32 {
    rules::target_add_check(existing, i32::try_from(ms(seconds)).unwrap_or(0))
}

/// `[start_cs, end_cs, width_ms, centre_ms, crosses (0/1)]` of a window pair.
#[wasm_bindgen(js_name = windowGeometry)]
pub fn window_geometry(start_cs: f64, end_cs: f64) -> Vec<i32> {
    let i = |v: f64| i32::try_from(ms(v)).unwrap_or(-1);
    rules::window_geometry(i(start_cs), i(end_cs))
        .flat()
        .to_vec()
}

/// The desktop host's disciplined clock (section 10), projected between two
/// captures. Its nanoseconds need `i64` (JS `BigInt`): Unix ns are far above
/// 2^53.
#[wasm_bindgen]
pub struct ClockModel(rules::sync::ClockModel);

#[wasm_bindgen]
impl ClockModel {
    #[wasm_bindgen(constructor)]
    pub fn new(
        utc_ref: i64,
        mono_ref: i64,
        drift_ppm: f64,
        slew_start: i64,
        slew_end: i64,
        slew_total: i64,
    ) -> Self {
        Self(rules::sync::ClockModel {
            utc_ref,
            mono_ref,
            drift_ppm,
            slew_start,
            slew_end,
            slew_total,
        })
    }

    #[wasm_bindgen(js_name = utcNs)]
    pub fn utc_ns(&self, mono_ns: i64) -> i64 {
        self.0.utc_ns(mono_ns)
    }
}
