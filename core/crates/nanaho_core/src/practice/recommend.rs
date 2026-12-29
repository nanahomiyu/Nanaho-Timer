//! Report recommendations (`docs/core-contracts.md` section 14.6): deterministic
//! rules over the round's integer totals. Each output is a code plus two integer
//! parameters; hosts localise the sentence and map the code to a one-tap action.
//! Every threshold is an exact integer inequality (no floats, no square roots),
//! except the window-fit width, which reads the floored `sd_x100`.

use super::distraction::{DISTRACTION_MEDIUM, DISTRACTION_REAL};
use super::{div_round, PracticeReport, PracticeTotals, Spread, WINDOW_MIN_MS};
use crate::settings::{sanitize_calibration_ms, CALIBRATION_MS_LIMIT, CALIBRATION_STEP_MS};

/// Fewer timed taps than 8 and not more far-off ones, or fewer calls than 8 and
/// none of the advice missed calls get: only "play longer" (a = taps, b = 8).
pub const RECO_MORE_TAPS: i32 = 1;
/// Calibration nudge (a = new calibration ms, b = the nudge).
pub const RECO_CALIBRATION: i32 = 2;
/// Turn on the note highway (a = approach ms).
pub const RECO_HIGHWAY_ON: i32 = 3;
/// Change the highway approach (a = suggested ms, b = current ms).
pub const RECO_HIGHWAY_APPROACH: i32 = 4;
/// Informational, a team decision: a window this wide would catch 80 % of the
/// taps (a = width ms, b = the current width).
pub const RECO_WINDOW_WIDER: i32 = 5;
/// Informational: very steady, a tighter team window is within reach
/// (a = sd_x100, b = hit rate permille).
pub const RECO_WINDOW_TIGHTER: i32 = 6;
/// Offer the next distraction level (a = level code).
pub const RECO_NEXT_DISTRACTION: i32 = 7;
/// Calls missed because a card used just before kept the row resting (a = count).
pub const RECO_ROW_RESTING: i32 = 8;
/// Nothing to change: no other rule fired and the round earned it.
pub const RECO_NO_CHANGE: i32 = 9;
/// In place of [`RECO_NO_CHANGE`]: too many calls were not hit (a = those
/// calls, b = all calls).
pub const RECO_MISSED_CALLS: i32 = 10;
/// In place of [`RECO_NO_CHANGE`]: the taps are clearly biased but the
/// calibration already sits at its limit (a = the current calibration ms, b =
/// the nudge that no longer fits).
pub const RECO_CALIBRATION_LIMIT: i32 = 11;

pub const MAX_RECOMMENDATIONS: usize = 4;
/// Fields per recommendation across the FFI: code, a, b.
pub const RECO_LEN: usize = 3;
pub const MIN_TAPS_FOR_ADVICE: i64 = 8;
pub const HIGHWAY_APPROACH_SUGGESTED_MS: i64 = 700;
pub const HIGHWAY_APPROACH_MIN_OK_MS: i64 = 550;
pub const HIGHWAY_APPROACH_MAX_OK_MS: i64 = 900;
/// Calls neither hit nor tapped in time, in percent of all calls, from which a round is
/// "too many missed".
const MISSED_CALLS_MIN_PCT: i64 = 25;
/// In-window hits, in percent of all calls, below which it is too.
const HIT_RATE_MIN_PCT: i64 = 60;
/// Mean bias worth naming when the calibration cannot follow it.
const LIMIT_BIAS_MIN_MS: i64 = 15;
/// Largest calibration change one round suggests.
const NUDGE_CAP_MS: i64 = 100;
/// Shrinkage toward 0 for small samples: nudge = mean * n / (n + 10).
const SHRINK_TAPS: i64 = 10;

/// One recommendation.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Recommendation {
    pub code: i32,
    pub a: i64,
    pub b: i64,
}

/// The host's current settings the rules read.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RecommendInput {
    /// Current manual calibration (sanitized to 5 ms steps within +-1000).
    pub calibration_ms: i64,
    pub highway_on: bool,
    pub highway_approach_ms: i64,
    /// Distraction level of the round (`DISTRACTION_*`).
    pub distraction: i32,
}

struct Outs {
    items: [Recommendation; MAX_RECOMMENDATIONS],
    len: usize,
}

impl Outs {
    fn push(&mut self, code: i32, a: i64, b: i64) {
        if let Some(slot) = self.items.get_mut(self.len) {
            *slot = Recommendation { code, a, b };
            self.len = self.len.saturating_add(1);
        }
    }
}

/// Up to four recommendations, in rule order: calibration, spread (highway),
/// window fit, next distraction level, row-resting misses. When none applies:
/// too many missed calls, then the calibration limit, and "nothing to change"
/// only for a round that has neither. Only "play longer" below 8 timed taps,
/// unless more were far off: more of those teach nothing, so such a round gets
/// the missed calls, or, when it hit them in a wide window, the rules without
/// timing, from 8 calls on.
/// Totals whose spread cannot be computed (damaged data) give no timing advice.
pub fn recommend(
    totals: &PracticeTotals,
    input: &RecommendInput,
) -> ([Recommendation; MAX_RECOMMENDATIONS], usize) {
    let mut out = Outs {
        items: [Recommendation::default(); MAX_RECOMMENDATIONS],
        len: 0,
    };
    let n = totals.taps;
    let mut limited = None;
    if n >= MIN_TAPS_FOR_ADVICE {
        limited = Spread::of(totals).and_then(|s| timing_advice(totals, input, s, &mut out));
    } else if totals.far_off() <= n {
        out.push(RECO_MORE_TAPS, n, MIN_TAPS_FOR_ADVICE);
        return (out.items, out.len);
    } else if let Some((missed, calls)) = missed_calls(totals) {
        out.push(RECO_MISSED_CALLS, missed, calls);
        return (out.items, out.len);
    } else if totals.calls < MIN_TAPS_FOR_ADVICE {
        out.push(RECO_MORE_TAPS, n, MIN_TAPS_FOR_ADVICE);
        return (out.items, out.len);
    }

    // Difficulty: 80 % in the window below Real -> the next level.
    if input.distraction < DISTRACTION_REAL
        && totals.hits.saturating_mul(10) >= totals.calls.saturating_mul(8)
    {
        let next = if input.distraction < DISTRACTION_MEDIUM {
            DISTRACTION_MEDIUM
        } else {
            DISTRACTION_REAL
        };
        out.push(RECO_NEXT_DISTRACTION, i64::from(next), 0);
    }

    if totals.row_resting > 0 {
        out.push(RECO_ROW_RESTING, totals.row_resting, 0);
    }
    if out.len == 0 {
        if let Some((missed, calls)) = missed_calls(totals) {
            out.push(RECO_MISSED_CALLS, missed, calls);
        }
        if let Some((current, nudge)) = limited {
            out.push(RECO_CALIBRATION_LIMIT, current, nudge);
        }
    }
    if out.len == 0 {
        out.push(RECO_NO_CHANGE, 0, 0);
    }
    (out.items, out.len)
}

/// `(missed, calls)` when at least a quarter of the calls were neither hit nor
/// tapped in time (unanswered, row resting or far off) or under 60 % were hit
/// in the window. `missed` is the calls not hit, so it is never 0 here. In a
/// window of up to 500 ms every hit is timed and in a wider one every timed tap
/// is a hit, so the smaller of the two counts is the calls that are in both.
fn missed_calls(t: &PracticeTotals) -> Option<(i64, i64)> {
    let untimed = t.calls.saturating_sub(t.taps).max(0);
    let not_hit = t.calls.saturating_sub(t.hits).max(0);
    let many =
        untimed.min(not_hit).saturating_mul(100) >= t.calls.saturating_mul(MISSED_CALLS_MIN_PCT);
    let poor = t.hits.saturating_mul(100) < t.calls.saturating_mul(HIT_RATE_MIN_PCT);
    (t.calls > 0 && (many || poor)).then_some((not_hit, t.calls))
}

/// The rules over the timed taps: calibration, highway, window fit. Returns
/// `(current calibration, nudge)` when a clear bias cannot be corrected because
/// the calibration is at its limit.
fn timing_advice(
    totals: &PracticeTotals,
    input: &RecommendInput,
    spread: Spread,
    out: &mut Outs,
) -> Option<(i64, i64)> {
    let Spread { dev, den } = spread;
    let (n, sum) = (totals.taps, totals.sum_ms);
    let mut limited = None;

    // Bias -> calibration: |mean| >= 10 ms and |mean| > 2 SE, i.e.
    // |sum| >= 10 n and sum^2 (n - 1) > 4 (n sum_sq - sum^2).
    let sum_sq = sum.saturating_mul(sum);
    let significant = sum_sq.saturating_mul(n.saturating_sub(1)) > dev.saturating_mul(4);
    if sum.saturating_abs() >= n.saturating_mul(10) && significant {
        // round5(sum / (n + 10)), half away from zero, capped at +-100.
        let steps = div_round(
            sum,
            n.saturating_add(SHRINK_TAPS)
                .saturating_mul(CALIBRATION_STEP_MS),
        );
        let nudge = steps
            .saturating_mul(CALIBRATION_STEP_MS)
            .clamp(-NUDGE_CAP_MS, NUDGE_CAP_MS);
        #[allow(clippy::cast_precision_loss)]
        let current = sanitize_calibration_ms(input.calibration_ms as f64);
        let to = current
            .saturating_add(nudge)
            .clamp(-CALIBRATION_MS_LIMIT, CALIBRATION_MS_LIMIT);
        if nudge != 0 && to != current {
            out.push(RECO_CALIBRATION, to, nudge);
        } else if nudge != 0 && sum.saturating_abs() >= n.saturating_mul(LIMIT_BIAS_MIN_MS) {
            limited = Some((current, nudge));
        }
    }

    // Spread -> highway: SD > 45 ms, i.e. dev > 2025 den.
    if dev > den.saturating_mul(2_025) {
        if !input.highway_on {
            out.push(RECO_HIGHWAY_ON, HIGHWAY_APPROACH_SUGGESTED_MS, 0);
        } else if input.highway_approach_ms < HIGHWAY_APPROACH_MIN_OK_MS
            || input.highway_approach_ms > HIGHWAY_APPROACH_MAX_OK_MS
        {
            out.push(
                RECO_HIGHWAY_APPROACH,
                HIGHWAY_APPROACH_SUGGESTED_MS,
                input.highway_approach_ms,
            );
        }
    }

    // Window fit: the width that catches 80 % of normal taps, 2 x 1.2816 SD,
    // rounded up to 10 ms (from the floored sd_x100).
    let report = PracticeReport::from_totals(totals);
    let need = report
        .sd_x100
        .saturating_mul(25_632)
        .saturating_add(9_999_999)
        .checked_div(10_000_000)
        .unwrap_or(0)
        .saturating_mul(10);
    if need > totals.window_ms {
        out.push(RECO_WINDOW_WIDER, need, totals.window_ms);
    } else if totals.window_ms > WINDOW_MIN_MS
        && dev > 0
        && dev <= den.saturating_mul(625)
        && totals.hits.saturating_mul(100) >= totals.calls.saturating_mul(85)
    {
        out.push(
            RECO_WINDOW_TIGHTER,
            report.sd_x100,
            report.hit_rate_permille,
        );
    }
    limited
}
