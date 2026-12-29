//! Frame grid: when a live surface wakes and which instant it renders
//! (`docs/core-contracts.md` section 9).
//!
//! Every capped render loop wakes on a grid phase-locked to the display
//! clock's second (the calibrated, synced clock), restarting every second at
//! `GRID_PHASE_MS` past the whole UTC second: that is the instant the
//! nearest-centisecond display (section 5) flips its seconds field, so the
//! seconds digit changes on a frame start at every rate. A surface renders
//! the frame's own instant, never its (late or early) wake instant, so two
//! devices on the same rate show the same text over the same true-time
//! interval whatever their scheduling jitter.

use crate::timer::{snap_utc_ms_to_centisecond, NS_PER_CENTISECOND};

/// Offset of each grid second from the whole UTC second, in ms. With the
/// display snap `floor((ms + 5) / 10)` the seconds field changes at
/// `ms = 5 (mod 1000)`.
pub const GRID_PHASE_MS: i64 = 5;
/// Grid rate (frames per second) for any rate the centisecond display cannot
/// resolve (the 120 preset): one frame per centisecond.
pub const GRID_MAX_HZ: i64 = 100;

const MS_PER_SECOND: i64 = 1_000;
const NS_PER_MS: i64 = 1_000_000;

/// One scheduling decision.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct FrameTick {
    /// Start of the grid frame containing the display instant (UTC ms).
    pub frame_ms: i64,
    /// The instant to render: the frame start under the centisecond snap.
    /// Pass it to `render_frame` (it is already snapped).
    pub render_ms: i64,
    /// Start of the next grid frame: the wake deadline (UTC ms on the
    /// display clock).
    pub next_frame_ms: i64,
    /// Nanoseconds from the display instant to `next_frame_ms`, at least 1.
    pub wait_ns: i64,
}

/// The grid rate for an overlay fps value: 1-99 run their own grid; any rate
/// of 100 or more (the 120 preset) and anything invalid (0 included) run the
/// centisecond grid, since the readout cannot change more often than that.
pub const fn grid_rate_hz(fps: i64) -> i64 {
    if fps >= 1 && fps < GRID_MAX_HZ {
        fps
    } else {
        GRID_MAX_HZ
    }
}

/// Offset in ms of frame `index` from its grid second's start:
/// `floor(index * 1000 / rate)` (15 fps: 0, 66, 133, ...).
fn frame_offset_ms(index: i64, rate: i64) -> i64 {
    index
        .saturating_mul(MS_PER_SECOND)
        .checked_div(rate)
        .unwrap_or(0)
}

/// The grid frame containing `display_ms` (the calibrated display clock,
/// floored to whole ms, NOT snapped) at overlay rate `fps`, and the next one.
/// Grid starts are whole ms, so a floored reading picks the same frame as the
/// exact one.
pub fn frame_grid(display_ms: i64, fps: i64) -> (i64, i64) {
    let rate = grid_rate_hz(fps);
    let shifted = display_ms.saturating_sub(GRID_PHASE_MS);
    let second_start = shifted
        .div_euclid(MS_PER_SECOND)
        .saturating_mul(MS_PER_SECOND)
        .saturating_add(GRID_PHASE_MS);
    let into = shifted.rem_euclid(MS_PER_SECOND); // 0..=999
                                                  // Largest j with floor(j * 1000 / rate) <= into, i.e. j * 1000 <
                                                  // (into + 1) * rate: j = floor(((into + 1) * rate - 1) / 1000). The naive
                                                  // floor(into * rate / 1000) is wrong for periods that are not whole ms
                                                  // (15 fps, into = 66 gives 0, but frame 1 starts at 66).
    let index = into
        .saturating_add(1)
        .saturating_mul(rate)
        .saturating_sub(1)
        .div_euclid(MS_PER_SECOND);
    let frame = second_start.saturating_add(frame_offset_ms(index, rate));
    // frame_offset_ms(rate, rate) = 1000: the last frame's successor is the
    // next second's first frame.
    let next = second_start.saturating_add(frame_offset_ms(index.saturating_add(1), rate));
    (frame, next)
}

/// The per-wake call: given a raw synced reading (`utc_ns`, as for
/// `display_utc_ms`) and the manual-calibration lead, the frame to render
/// now and how long to sleep until the next one. The host renders
/// `render_ms` (never the instant it woke at) and re-arms its timer for
/// `wait_ns`, rounded UP to its timer's unit so it never wakes early.
pub fn frame_tick(utc_ns: i64, lead_ms: i64, fps: i64) -> FrameTick {
    let display_ns = utc_ns.saturating_add(lead_ms.saturating_mul(NS_PER_MS));
    let display_ms = display_ns.div_euclid(NS_PER_MS);
    let (frame_ms, next_frame_ms) = frame_grid(display_ms, fps);
    // From the whole-ms distance and the sub-ms remainder, never from the
    // deadline in ns: near the ends of i64 that deadline does not fit, and a
    // saturated one gave a 1 ns wait (a loop spinning on minimum waits).
    let wait_ns = next_frame_ms
        .saturating_sub(display_ms)
        .saturating_mul(NS_PER_MS)
        .saturating_sub(display_ns.rem_euclid(NS_PER_MS))
        .clamp(1, MS_PER_SECOND.saturating_mul(NS_PER_MS));
    FrameTick {
        frame_ms,
        render_ms: snap_utc_ms_to_centisecond(frame_ms),
        next_frame_ms,
        wait_ns,
    }
}

// The 100 Hz grid is one frame per display centisecond.
const _: () = assert!(GRID_MAX_HZ * NS_PER_CENTISECOND == 1_000_000_000);
