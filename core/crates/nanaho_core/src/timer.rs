//! Phase math, rollover choice, display formatting and the per-frame call
//! (`docs/core-contracts.md` sections 3-5 and 7).

use crate::text::TimerText;

/// Length of the PREP phase before the battle start.
pub const PREP_DURATION_MS: i64 = 180_000;
/// Length of the BATTLE phase.
pub const BATTLE_DURATION_MS: i64 = 900_000;
/// Nanoseconds per centisecond (display snap unit).
pub const NS_PER_CENTISECOND: i64 = 10_000_000;
/// Offset capacity of one [`render_frame`] call. The UI limits readouts
/// separately to [`crate::MAX_OFFSETS`].
pub const FRAME_OFFSET_CAPACITY: usize = 8;

const CS_PER_MINUTE: i64 = 6_000;
const NS_PER_MS: i64 = 1_000_000;

/// Timer phase. The `u8` values are the FFI codes.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[repr(u8)]
pub enum Phase {
    Waiting = 0,
    Prep = 1,
    Battle = 2,
    Done = 3,
}

impl Phase {
    /// Upper-case name (`WAITING` / `PREP` / `BATTLE` / `DONE`).
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Waiting => "WAITING",
            Self::Prep => "PREP",
            Self::Battle => "BATTLE",
            Self::Done => "DONE",
        }
    }

    /// FFI code.
    pub const fn code(self) -> u8 {
        self as u8
    }
}

/// Absolute phase boundaries of one battle, UTC ms.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Boundaries {
    pub prep_start_ms: i64,
    pub battle_start_ms: i64,
    pub battle_end_ms: i64,
}

/// Phase and remaining time at one instant.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Snapshot {
    pub phase: Phase,
    pub remaining_ms: i64,
    pub boundaries: Boundaries,
}

/// Boundaries of the battle starting at `battle_start_ms`.
pub const fn boundaries(battle_start_ms: i64) -> Boundaries {
    Boundaries {
        prep_start_ms: battle_start_ms.saturating_sub(PREP_DURATION_MS),
        battle_start_ms,
        battle_end_ms: battle_start_ms.saturating_add(BATTLE_DURATION_MS),
    }
}

/// Whether `candidate` is a real instant, not a host's out-of-range sentinel
/// (`i64::MIN` / `i64::MAX`; docs/core-contracts.md section 3).
pub const fn is_representable_candidate(candidate: i64) -> bool {
    candidate != i64::MIN && candidate != i64::MAX
}

/// Rollover rule: the earliest representable of `candidates` (yesterday, today,
/// tomorrow, in that order, each resolved independently by the host) whose
/// battle window has not ended at `now_ms` (`now_ms <= start +
/// BATTLE_DURATION_MS`). Falls back to tomorrow when it is representable, else
/// to a start that reads DONE (or WAITING within one battle of `i64::MIN`): a
/// sentinel is never treated as a battle start.
pub fn choose_battle_start_ms(candidates: [i64; 3], now_ms: i64) -> i64 {
    for candidate in candidates {
        if is_representable_candidate(candidate)
            && now_ms <= candidate.saturating_add(BATTLE_DURATION_MS)
        {
            return candidate;
        }
    }
    let [_, _, tomorrow] = candidates;
    if is_representable_candidate(tomorrow) {
        tomorrow
    } else if now_ms >= i64::MIN.saturating_add(BATTLE_DURATION_MS) {
        i64::MIN
    } else {
        i64::MAX
    }
}

/// Whether a cached battle start chosen at `computed_at_ms` must be recomputed
/// for `now_ms` (it stays valid on `[computed_at_ms, battle end]`). A sentinel
/// start ("no battle") is never valid: its end saturates, so caching it would
/// hold forever.
pub const fn schedule_needs_refresh(
    now_ms: i64,
    computed_at_ms: i64,
    battle_start_ms: i64,
) -> bool {
    !is_representable_candidate(battle_start_ms)
        || now_ms < computed_at_ms
        || now_ms > battle_start_ms.saturating_add(BATTLE_DURATION_MS)
}

/// Phase table of section 4.
pub const fn snapshot(battle_start_ms: i64, now_ms: i64) -> Snapshot {
    let b = boundaries(battle_start_ms);
    let (phase, remaining_ms) = if now_ms < b.prep_start_ms {
        (Phase::Waiting, b.prep_start_ms.saturating_sub(now_ms))
    } else if now_ms < b.battle_start_ms {
        (Phase::Prep, b.battle_start_ms.saturating_sub(now_ms))
    } else if now_ms < b.battle_end_ms {
        (Phase::Battle, b.battle_end_ms.saturating_sub(now_ms))
    } else {
        (Phase::Done, 0)
    };
    Snapshot {
        phase,
        remaining_ms,
        boundaries: b,
    }
}

/// Centiseconds of `ms` under the display snap `floor((ms + 5) / 10)`, exact
/// for every `i64` (split into quotient and remainder first, so the `+ 5`
/// never saturates: `floor((10q + r + 5) / 10) = q + (r >= 5)`).
pub(crate) const fn snapped_centiseconds(ms: i64) -> i64 {
    let q = ms.div_euclid(10);
    if ms.rem_euclid(10) >= 5 {
        q.saturating_add(1) // q <= i64::MAX / 10: never saturates
    } else {
        q
    }
}

/// `MM:SS:CC` (or `MM:SS` without centiseconds). Minutes grow past two digits.
pub fn format_timer(remaining_ms: i64, show_centiseconds: bool) -> TimerText {
    let total_cs = snapped_centiseconds(remaining_ms).max(0);
    let minutes = total_cs.div_euclid(CS_PER_MINUTE);
    let rest = total_cs.rem_euclid(CS_PER_MINUTE);
    let mut text = TimerText::new();
    text.push_min2(minutes.unsigned_abs());
    text.push(b':');
    text.push2(two_digits(rest.div_euclid(100)));
    if show_centiseconds {
        text.push(b':');
        text.push2(two_digits(rest.rem_euclid(100)));
    }
    text
}

/// Seconds field (0-59) of the timer state `offset_ms` in the future; 0 when that
/// state is at or past zero.
///
/// Exact for every pair of `i64` inputs: the difference is never formed. With
/// `r = 10 qr + rr` and `o = 10 qo + ro` (Euclidean), the snapped centiseconds
/// of `r - o` are `qr - qo + floor((rr - ro + 5) / 10)`, and only that value
/// modulo one minute matters.
pub fn offset_seconds(remaining_ms: i64, offset_ms: i64) -> u8 {
    if remaining_ms <= offset_ms {
        return 0;
    }
    let carry = remaining_ms
        .rem_euclid(10)
        .saturating_sub(offset_ms.rem_euclid(10))
        .saturating_add(5)
        .div_euclid(10); // -1, 0 or 1
    let cs_in_minute = remaining_ms
        .div_euclid(10)
        .rem_euclid(CS_PER_MINUTE)
        .saturating_sub(offset_ms.div_euclid(10).rem_euclid(CS_PER_MINUTE))
        .saturating_add(carry)
        .rem_euclid(CS_PER_MINUTE);
    two_digits(cs_in_minute.div_euclid(100))
}

/// Everything one rendered frame needs, from one call.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Frame {
    pub phase: Phase,
    pub remaining_ms: i64,
    pub text: TimerText,
    /// Number of valid entries in `offset_seconds`.
    pub offset_count: u8,
    pub offset_seconds: [u8; FRAME_OFFSET_CAPACITY],
}

/// The per-frame call: classify `now_ms` against the battle at
/// `battle_start_ms` once, format the main readout and every offset readout.
/// Offsets beyond [`FRAME_OFFSET_CAPACITY`] are ignored.
pub fn render_frame(
    now_ms: i64,
    battle_start_ms: i64,
    show_centiseconds: bool,
    offsets_ms: &[i64],
) -> Frame {
    let snap = snapshot(battle_start_ms, now_ms);
    let mut offset_secs = [0u8; FRAME_OFFSET_CAPACITY];
    let mut count = 0u8;
    for (slot, offset) in offset_secs.iter_mut().zip(offsets_ms.iter()) {
        *slot = offset_seconds(snap.remaining_ms, *offset);
        count = count.saturating_add(1);
    }
    Frame {
        phase: snap.phase,
        remaining_ms: snap.remaining_ms,
        text: format_timer(snap.remaining_ms, show_centiseconds),
        offset_count: count,
        offset_seconds: offset_secs,
    }
}

/// `floor((ms + 5) / 10) * 10`.
pub const fn snap_utc_ms_to_centisecond(utc_ms: i64) -> i64 {
    snapped_centiseconds(utc_ms).saturating_mul(10)
}

/// The instant a live surface displays: the clock reading floored to whole ms
/// (section 1), plus the manual-calibration lead, under the centisecond snap
/// (section 5). Every host's render clock calls this, so a negative or
/// fractional reading snaps the same everywhere.
pub const fn display_utc_ms(utc_ns: i64, lead_ms: i64) -> i64 {
    snap_utc_ms_to_centisecond(utc_ns.div_euclid(NS_PER_MS).saturating_add(lead_ms))
}

/// Nanosecond form of the centisecond snap (round half up).
pub const fn snap_utc_ns_to_centisecond(utc_ns: i64) -> i64 {
    utc_ns
        .saturating_add(NS_PER_CENTISECOND / 2)
        .div_euclid(NS_PER_CENTISECOND)
        .saturating_mul(NS_PER_CENTISECOND)
}

/// Whole milliseconds (at least 1) until the next centisecond boundary; 10 when
/// `utc_ns` is exactly on one.
pub const fn ms_until_next_centisecond(utc_ns: i64) -> i64 {
    let rem = utc_ns.rem_euclid(NS_PER_CENTISECOND);
    if rem == 0 {
        return 10;
    }
    let ms = NS_PER_CENTISECOND
        .saturating_sub(rem)
        .saturating_add(NS_PER_MS - 1)
        .div_euclid(NS_PER_MS);
    if ms < 1 {
        1
    } else {
        ms
    }
}

/// Narrows a value the caller already bounded to 0..=99.
fn two_digits(value: i64) -> u8 {
    u8::try_from(value.clamp(0, 99)).unwrap_or(0)
}
