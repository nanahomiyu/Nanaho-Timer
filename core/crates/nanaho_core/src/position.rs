//! Android overlay position (`docs/core-contracts.md` section 12).
//!
//! A stored position is a pair of fractions of the overlay's free travel
//! (usable area minus the box), each `0..=POSITION_SCALE`: 0 is flush left /
//! top, `POSITION_SCALE` flush right / bottom. A fraction of the free travel
//! (not of the screen) keeps the box fully on screen after a rotation, a
//! resolution change or a different overlay size, and keeps a box parked at
//! an edge at that edge. Unset ([`crate::UNSET`] on either axis) means the
//! host's default placement, so Reset and a fresh install use the same position.

use crate::appearance::UNSET;

/// Full scale of a stored position axis.
pub const POSITION_SCALE: i64 = 10_000;

/// One stored axis: `0..=POSITION_SCALE` kept, anything else unset.
pub const fn sanitize_position_axis(value: i64) -> i64 {
    if value >= 0 && value <= POSITION_SCALE {
        value
    } else {
        UNSET
    }
}

/// A stored position: both axes valid, or both unset (a half-set position
/// is a corrupt store, never half a default).
pub const fn sanitize_position(x: i64, y: i64) -> (i64, i64) {
    let sx = sanitize_position_axis(x);
    let sy = sanitize_position_axis(y);
    if sx == UNSET || sy == UNSET {
        (UNSET, UNSET)
    } else {
        (sx, sy)
    }
}

/// Free travel on one axis: `area - box`, never negative.
fn travel(area_px: i64, box_px: i64) -> i64 {
    area_px.saturating_sub(box_px).max(0)
}

/// Clamps a box origin on one axis into `0..=area - box` (0 when the box is
/// larger than the area).
pub fn clamp_axis_px(origin_px: i64, area_px: i64, box_px: i64) -> i64 {
    origin_px.clamp(0, travel(area_px, box_px))
}

/// Stored fraction of a box origin on one axis (`round(origin * SCALE /
/// travel)`, half up, origin clamped first). No travel gives the centre.
pub fn position_from_px(origin_px: i64, area_px: i64, box_px: i64) -> i64 {
    let room = travel(area_px, box_px);
    if room == 0 {
        return POSITION_SCALE.div_euclid(2);
    }
    let origin = clamp_axis_px(origin_px, area_px, box_px);
    if room <= FROM_PX_MAX_TRAVEL {
        return origin
            .saturating_mul(POSITION_SCALE)
            .saturating_add(room.div_euclid(2))
            .checked_div(room)
            .unwrap_or(0)
            .clamp(0, POSITION_SCALE);
    }
    // `origin * SCALE` overflows i64 past about 4.6e14 px of travel (a
    // saturated product read the far edge of a huge axis as 1; shifting both
    // sides right lost the interior rounding). Long division instead, exact
    // for every i64 travel. No i128: its division pulls in compiler-builtins
    // code that references `rust_eh_personality`, which the no_std Android
    // `.so` does not define on 64-bit ABIs.
    exact_fraction(origin.unsigned_abs(), room.unsigned_abs())
}

/// `round(origin * SCALE / room)` half up for `0 <= origin <= room`, `room >
/// 0`, without a 128-bit product: four decimal digits of long division, each
/// `rem * 10 = digit * room + rem'` by repeated addition. Every sum stays
/// below `2 * room < 2^64`.
fn exact_fraction(origin: u64, room: u64) -> i64 {
    if origin >= room {
        return POSITION_SCALE;
    }
    let mut quotient: i64 = 0;
    let mut rem = origin;
    for _ in 0..4 {
        let mut digit: i64 = 0;
        let mut acc: u64 = 0;
        for _ in 0..10 {
            acc = acc.saturating_add(rem);
            if acc >= room {
                acc = acc.saturating_sub(room);
                digit = digit.saturating_add(1);
            }
        }
        quotient = quotient.saturating_mul(10).saturating_add(digit);
        rem = acc;
    }
    // Half up: the remainder is at least half the divisor.
    if rem >= room.saturating_sub(rem) {
        quotient = quotient.saturating_add(1);
    }
    quotient.clamp(0, POSITION_SCALE)
}

/// Largest travel `position_from_px` rounds without overflow.
const FROM_PX_MAX_TRAVEL: i64 = i64::MAX.div_euclid(2 * POSITION_SCALE);

/// Box origin of a stored fraction on one axis (`round(fraction * travel /
/// SCALE)`, half up), always inside `0..=travel`. An invalid fraction gives
/// the centre (hosts check for unset first and use their default placement).
pub fn position_to_px(fraction: i64, area_px: i64, box_px: i64) -> i64 {
    let f = match sanitize_position_axis(fraction) {
        UNSET => POSITION_SCALE.div_euclid(2),
        v => v,
    };
    let room = travel(area_px, box_px);
    // `room = q * SCALE + r`, so `f * room / SCALE = q * f + r * f / SCALE`:
    // exact for every i64 travel (the plain product overflows past about
    // 9.2e14 px).
    let (q, r) = (
        room.div_euclid(POSITION_SCALE),
        room.rem_euclid(POSITION_SCALE),
    );
    q.saturating_mul(f)
        .saturating_add(
            r.saturating_mul(f)
                .saturating_add(POSITION_SCALE.div_euclid(2))
                .div_euclid(POSITION_SCALE),
        )
        .clamp(0, room)
}

/// The overlay starts locked so touches pass through to the game.
pub const OVERLAY_LOCKED_DEFAULT: bool = true;
