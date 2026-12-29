//! Nanaho Timer shared core: the canonical timer rules of `docs/core-contracts.md`.
//!
//! Sans-IO by design. Nothing here reads a clock, opens a socket, allocates on the
//! per-frame path, or consults a time-zone database: hosts pass UTC milliseconds in
//! and, for rollover, the three candidate battle-start instants their own tz
//! database resolved (yesterday, today, tomorrow).
//!
//! No function in this crate can panic: indexing, unwrap, unchecked arithmetic and
//! friends are denied by the workspace lints, and every arithmetic step saturates.
//! The release profile is `panic = "abort"` (see `core/Cargo.toml`).
//!
//! `no_std` (core only, no allocator), so a binding that is itself `no_std`
//! (the Android JNI library) links neither std nor its panic and backtrace
//! machinery.

#![no_std]
#![forbid(unsafe_code)]

mod appearance;
mod battle_time;
mod grid;
mod position;
pub mod practice;
pub mod rhythm;
mod settings;
pub mod sync;
mod text;
mod timer;

// Keep rustfmt from traversing the verification-only module in normal builds.
#[cfg(kani)]
#[rustfmt::skip]
mod kani;

pub use appearance::{
    contrast_x100, digit_outline, offset_tags_visible, resolve_look, sanitize_ground_rgba,
    sanitize_offset_layout, sanitize_offset_tags, sanitize_opacity_pct, sanitize_rgba,
    timer_font_id, timer_font_index, HostLook, ResolvedLook, StoredLook, Surface,
    CONTRAST_LOW_X100, DIGIT_PRESETS, GROUND_PRESETS, OFFSET_LAYOUT_AUTO, OFFSET_LAYOUT_BELOW,
    OFFSET_LAYOUT_SIDES, OFFSET_TAGS_OFF, OFFSET_TAGS_ON, OUTLINE_BELOW_OPACITY_PCT,
    TIMER_FONT_DEFAULT, TIMER_FONT_IDS, UNSET,
};
pub use battle_time::{
    compose_battle_time, default_battle_time, parse_battle_time, BattleTime, BattleTimeError,
};
pub use grid::{frame_grid, frame_tick, grid_rate_hz, FrameTick, GRID_MAX_HZ, GRID_PHASE_MS};
pub use position::{
    clamp_axis_px, position_from_px, position_to_px, sanitize_position, sanitize_position_axis,
    OVERLAY_LOCKED_DEFAULT, POSITION_SCALE,
};
pub use rhythm::{
    cue_moving, cue_next_motion, cue_next_motion_ms, cue_plan, cue_sample, drawn_aids,
    parse_target, target_add_check, window_geometry, CuePlan, Key, RhythmConfig, Segment,
    WindowGeometry,
};
pub use settings::{
    offset_in_range, sanitize_calibration_ms, sanitize_overlay_fps, CALIBRATION_MS_LIMIT,
    CALIBRATION_STEP_MS, MAX_OFFSETS, OFFSET_MS_LIMIT, OVERLAY_FPS_DEFAULT, OVERLAY_FPS_PRESETS,
};
pub use text::TimerText;
pub use timer::{
    boundaries, choose_battle_start_ms, display_utc_ms, format_timer, is_representable_candidate,
    ms_until_next_centisecond, offset_seconds, render_frame, schedule_needs_refresh,
    snap_utc_ms_to_centisecond, snap_utc_ns_to_centisecond, snapshot, Boundaries, Frame, Phase,
    Snapshot, BATTLE_DURATION_MS, FRAME_OFFSET_CAPACITY, NS_PER_CENTISECOND, PREP_DURATION_MS,
};
