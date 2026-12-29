//! wasm-bindgen binding of `nanaho_core::practice` (spec section 14) for the
//! practice screen of the desktop (WebView2 / WebKitGTK) and browser apps. A
//! separate artifact from `nanaho_wasm`: the screen loads it on demand
//! (`ui/src/lib/practice/practiceCore.ts`, a dynamic import), so neither main
//! bundle carries it.
//!
//! Every value crosses as an f64 (all are integers well inside 2^53); the
//! records are the core's flat slot layouts (`EVENT_LEN`, `STATE_LEN`,
//! `REPORT_LEN`, ...). Elapsed instants are whole ms; a fractional value is
//! floored, a non-finite one counts as 0. A card slot must be an exact integer
//! 0-4; anything else reaches the core as a bad slot.

use nanaho_core::practice as pr;
use wasm_bindgen::prelude::*;

fn ms(v: f64) -> i64 {
    if v.is_finite() {
        // Saturating cast after the floor.
        v.floor() as i64
    } else {
        0
    }
}

/// A card slot: only an exact integer 0-4 names a card. Anything else (NaN,
/// +-Infinity, a fraction, a negative or a too-large value) becomes an index the
/// core rejects as `BadSlot`, so the core still applies its precedence and moves
/// the processed instant exactly as on every other host (spec 14.4).
fn slot_index(v: f64) -> usize {
    let in_hand = v.is_finite() && v.fract() == 0.0 && v >= 0.0 && v < pr::HAND_SIZE as f64;
    if in_hand {
        // Exact: an integer in 0..5.
        v as usize
    } else {
        usize::MAX
    }
}

fn floats(v: &[i64]) -> Vec<f64> {
    v.iter().map(|&x| x as f64).collect()
}

/// One practice round (`nanaho_core::practice::PracticeSession`).
#[wasm_bindgen]
pub struct PracticeSession {
    inner: pr::PracticeSession,
}

#[wasm_bindgen]
impl PracticeSession {
    /// Sanitizes the config (minutes 1-15 else 3, window 30-990 ms else :90-:80)
    /// and draws the clock start and the hand.
    #[wasm_bindgen(constructor)]
    pub fn new(seed: u32, minutes: f64, cooldown: bool, start_cs: f64, end_cs: f64) -> Self {
        let config = pr::PracticeConfig::new(seed, ms(minutes), cooldown, ms(start_cs), ms(end_cs));
        Self {
            inner: pr::PracticeSession::new(config),
        }
    }

    /// `poll(elapsed)`: one schedule event (`EVENT_LEN` slots).
    pub fn poll(&mut self, elapsed: f64) -> Vec<f64> {
        floats(&self.inner.poll(ms(elapsed)).to_slots())
    }

    /// `tap(slot, elapsed)`: what the tap did (`EVENT_LEN` slots).
    pub fn tap(&mut self, slot: f64, elapsed: f64) -> Vec<f64> {
        floats(&self.inner.tap(slot_index(slot), ms(elapsed)).to_slots())
    }

    /// Hand, rings, unlock and progress (`STATE_LEN` slots).
    pub fn state(&self) -> Vec<f64> {
        floats(&self.inner.state_slots())
    }

    /// Report figures (`REPORT_LEN` slots).
    pub fn report(&self) -> Vec<f64> {
        floats(&self.inner.report().to_slots())
    }

    /// Offset histogram (`HIST_LEN` bins).
    pub fn histogram(&self) -> Vec<f64> {
        self.inner
            .totals()
            .histogram
            .iter()
            .map(|&b| f64::from(b))
            .collect()
    }
}

/// Remaining ms on the practice clock at `elapsed` (1..=900000).
#[wasm_bindgen(js_name = practiceRemainingMs)]
pub fn practice_remaining_ms(r0: f64, elapsed: f64) -> f64 {
    pr::practice_remaining_ms(ms(r0), ms(elapsed)) as f64
}

/// Elapsed instant the battle shown at `elapsed` started (for the timer renderer).
#[wasm_bindgen(js_name = practiceBattleStartElapsed)]
pub fn practice_battle_start_elapsed(r0: f64, elapsed: f64) -> f64 {
    pr::practice_battle_start_elapsed(ms(r0), ms(elapsed)) as f64
}

/// Sanitized `[minutes, start_cs, end_cs, window_ms, centre_ms]`.
#[wasm_bindgen(js_name = practiceSanitize)]
pub fn practice_sanitize(minutes: f64, start_cs: f64, end_cs: f64) -> Vec<f64> {
    floats(&pr::sanitize_slots(ms(minutes), ms(start_cs), ms(end_cs)))
}

/// Judged taps more than the histogram range off for report slots (core
/// `far_off_slots`; a row stored before the rule reads 0).
#[wasm_bindgen(js_name = practiceFarOff)]
pub fn practice_far_off(report: &[f64]) -> f64 {
    let slots: Vec<i64> = report.iter().map(|&v| ms(v)).collect();
    pr::far_off_slots(&slots) as f64
}

/// Recommendations for report slots: `count * RECO_LEN` values (code, a, b).
#[wasm_bindgen(js_name = practiceRecommend)]
pub fn practice_recommend(
    report: &[f64],
    calibration_ms: f64,
    highway_on: bool,
    highway_approach_ms: f64,
    distraction: f64,
) -> Vec<f64> {
    let slots: Vec<i64> = report.iter().map(|&v| ms(v)).collect();
    let input = pr::RecommendInput {
        calibration_ms: ms(calibration_ms),
        highway_on,
        highway_approach_ms: ms(highway_approach_ms),
        distraction: pr::sanitize_distraction(ms(distraction)),
    };
    let mut out = [0i64; pr::MAX_RECOMMENDATIONS * pr::RECO_LEN];
    let n = pr::recommend_slots(&slots, &input, &mut out);
    floats(out.get(..n.saturating_mul(pr::RECO_LEN)).unwrap_or(&[]))
}

/// Layout constants (`CONSTANTS` order).
#[wasm_bindgen(js_name = practiceConstants)]
pub fn practice_constants() -> Vec<f64> {
    floats(&pr::CONSTANTS)
}

/// A card kind as the core takes it; `None` for anything that is not a whole
/// 0-255, which a `u8` parameter would silently wrap into a valid kind.
fn card_kind(v: f64) -> Option<u8> {
    (v.fract() == 0.0 && (0.0..=255.0).contains(&v)).then_some(v as u8)
}

/// Element of a card kind (0 fire, 1 wind, 2 water), -1 for any other kind (as
/// the C and JNI bindings).
#[wasm_bindgen(js_name = cardElement)]
pub fn card_element(kind: f64) -> i32 {
    card_kind(kind).map_or(pr::ELEMENT_NONE, pr::card_element)
}

/// Whether a card kind has the element effect (can show a ring).
#[wasm_bindgen(js_name = cardHasEffect)]
pub fn card_has_effect(kind: f64) -> bool {
    card_kind(kind).is_some_and(pr::card_has_effect)
}

/// 0-3 as is, anything else medium.
#[wasm_bindgen(js_name = sanitizeDistraction)]
pub fn sanitize_distraction(code: f64) -> i32 {
    pr::sanitize_distraction(ms(code))
}

/// The distraction plan: `count * DISTRACTION_EVENT_LEN` values.
#[wasm_bindgen(js_name = distractionPlan)]
pub fn distraction_plan(seed: u32, level: f64, session_ms: f64) -> Vec<i32> {
    let session_ms = ms(session_ms);
    let level = i32::try_from(ms(level)).unwrap_or(-1);
    let mut buf =
        vec![pr::DistractionEvent::default(); pr::distraction_capacity(level, session_ms)];
    let n = pr::distraction_plan(seed, level, session_ms, &mut buf).unwrap_or(0);
    buf.iter()
        .take(n)
        .flat_map(|e| {
            [
                e.kind,
                e.at_ms,
                e.dur_ms,
                e.x_pct,
                e.y_pct,
                e.size,
                e.hue,
                e.amp_permille,
            ]
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::{card_element, card_has_effect, slot_index};

    #[test]
    fn a_kind_out_of_range_is_no_card() {
        for kind in 0..20u8 {
            let v = f64::from(kind);
            assert_eq!(card_element(v), nanaho_core::practice::card_element(kind));
            assert!((0..=2).contains(&card_element(v)));
        }
        // 256 and 260 wrapped to kinds 0 and 4 as a `u8`.
        for v in [
            20.0,
            255.0,
            256.0,
            260.0,
            -1.0,
            0.5,
            4_294_967_296.0,
            f64::NAN,
            f64::INFINITY,
        ] {
            assert_eq!(card_element(v), -1, "{v}");
            assert!(!card_has_effect(v), "{v}");
        }
    }

    #[test]
    fn only_whole_slots_in_the_hand_name_a_card() {
        for (v, want) in [(0.0, 0), (-0.0, 0), (4.0, 4)] {
            assert_eq!(slot_index(v), want);
        }
        for v in [
            f64::NAN,
            f64::INFINITY,
            f64::NEG_INFINITY,
            4.5,
            0.5,
            -1.0,
            5.0,
            4_294_967_296.0,
            1e300,
        ] {
            assert_eq!(slot_index(v), usize::MAX, "{v}");
        }
    }
}
