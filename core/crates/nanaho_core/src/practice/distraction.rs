//! Battle distraction plan (`docs/core-contracts.md` section 14.7): flash bursts,
//! effect blooms and screen shakes drawn up front from PRNG stream 3, so every
//! host plays the same plan for a seed. No level includes cut-ins.
//! At most 3 luminance events (flash instants and bloom peaks) in any 1 s.

use super::rng::{Xoshiro128, STREAM_DISTRACTION};

pub const DISTRACTION_OFF: i32 = 0;
pub const DISTRACTION_LOW: i32 = 1;
pub const DISTRACTION_MEDIUM: i32 = 2;
pub const DISTRACTION_REAL: i32 = 3;
pub const DISTRACTION_DEFAULT: i32 = DISTRACTION_MEDIUM;

/// Event kind breaks ties at equal start times in flash, fx, shake order.
pub const DISTRACTION_FLASH: i32 = 0;
pub const DISTRACTION_FX: i32 = 1;
pub const DISTRACTION_SHAKE: i32 = 2;

/// Fixed presentation lengths of the kinds without a drawn duration.
pub const FLASH_DURATION_MS: i32 = 170;
pub const SHAKE_DURATION_MS: i32 = 130;

/// i32 fields per event across the FFI.
pub const DISTRACTION_EVENT_LEN: usize = 8;

/// One planned event. `repr(C)`: eight `i32`, the layout the C ABI and JNI share.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct DistractionEvent {
    pub kind: i32,
    /// Elapsed ms (true clock) the event starts.
    pub at_ms: i32,
    pub dur_ms: i32,
    /// Centre as % of the field width / height.
    pub x_pct: i32,
    pub y_pct: i32,
    /// Bloom size in vmax (blooms only, else 0).
    pub size: i32,
    /// Bloom hue index 0-3 (blooms only, else 0).
    pub hue: i32,
    /// Flash amplitude (mean glow opacity) in permille (flashes only, else 0).
    pub amp_permille: i32,
}

/// Store the mean interval as `num / den` ms to avoid rounding fractional
/// rates. At 6.3 events per minute the interval is `200000 / 21` ms.
#[derive(Clone, Copy)]
struct Mean {
    num: i64,
    den: i64,
}

#[derive(Clone, Copy)]
struct Level {
    burst: Mean,
    max_flashes_per_s: u32,
    amp_permille: i32,
    fx: Mean,
    shake: Option<Mean>,
}

const fn level(code: i32) -> Option<Level> {
    match code {
        DISTRACTION_LOW => Some(Level {
            burst: Mean {
                num: 20_000,
                den: 1,
            },
            max_flashes_per_s: 1,
            amp_permille: 150,
            fx: Mean {
                num: 20_000,
                den: 3,
            },
            shake: None,
        }),
        DISTRACTION_MEDIUM => Some(Level {
            burst: Mean {
                num: 200_000,
                den: 21,
            },
            max_flashes_per_s: 2,
            amp_permille: 250,
            fx: Mean {
                num: 10_000,
                den: 3,
            },
            shake: Some(Mean {
                num: 240_000,
                den: 1,
            }),
        }),
        DISTRACTION_REAL => Some(Level {
            burst: Mean {
                num: 100_000,
                den: 21,
            },
            max_flashes_per_s: 3,
            amp_permille: 350,
            fx: Mean { num: 2_000, den: 1 },
            shake: Some(Mean {
                num: 120_000,
                den: 1,
            }),
        }),
        _ => None,
    }
}

/// 0-3 as is, anything else the default (medium).
pub const fn sanitize_distraction(code: i64) -> i32 {
    if code >= 0 && code <= 3 {
        code as i32
    } else {
        DISTRACTION_DEFAULT
    }
}

/// Burst lengths in seconds, one drawn per burst.
const BURST_SECONDS: [i64; 8] = [1, 2, 2, 2, 3, 3, 4, 5];
/// Accepted flashes are at least this far apart (in generation order).
const FLASH_GAP_MS: i64 = 334;
/// At most this many luminance peaks in any window of `BUDGET_WINDOW_MS`.
const BUDGET_PEAKS: usize = 3;
const BUDGET_WINDOW_MS: i64 = 1_000;

/// `max(1, floor(mean * (500 + rand(1001)) / 1000))`: the mean jittered by +-50 %.
fn jitter(r: &mut Xoshiro128, mean: Mean) -> i64 {
    let k = 500i64.saturating_add(i64::from(r.below(1_001)));
    mean.num
        .saturating_mul(k)
        .checked_div(mean.den.saturating_mul(1_000))
        .unwrap_or(1)
        .max(1)
}

/// Longest round a plan is drawn for (15 minutes, `MINUTES_MAX`). A duration
/// outside `1..=DISTRACTION_MAX_MS` has an empty plan, so nothing is ever sized
/// from an unchecked duration.
pub const DISTRACTION_MAX_MS: i64 = 900_000;

/// Whether `level_code` (sanitized) and `session_ms` draw any event.
fn plays(level_code: i32, session_ms: i64) -> bool {
    sanitize_distraction(i64::from(level_code)) != DISTRACTION_OFF
        && (1..=DISTRACTION_MAX_MS).contains(&session_ms)
}

/// Buffer length that always holds the plan of a `session_ms` round at
/// `level_code`, before the budget drops events: accepted flashes are at least
/// 334 ms apart, bloom starts at least 1000 ms and shakes 60 000 ms (the shortest
/// jittered intervals). 0 when the plan is empty without drawing (level off, or a
/// duration outside `1..=DISTRACTION_MAX_MS`), so a host allocates nothing then;
/// at most 3612 otherwise.
pub fn distraction_capacity(level_code: i32, session_ms: i64) -> usize {
    if !plays(level_code, session_ms) {
        return 0;
    }
    let len = session_ms;
    let n = len
        .saturating_div(FLASH_GAP_MS)
        .saturating_add(len.saturating_div(1_000))
        .saturating_add(len.saturating_div(60_000))
        .saturating_add(3);
    usize::try_from(n).unwrap_or(0)
}

struct Out<'a> {
    buf: &'a mut [DistractionEvent],
    len: usize,
}

impl Out<'_> {
    fn push(&mut self, ev: DistractionEvent) -> bool {
        match self.buf.get_mut(self.len) {
            Some(slot) => {
                *slot = ev;
                self.len = self.len.saturating_add(1);
                true
            }
            None => false,
        }
    }
}

fn to_i32(v: i64) -> i32 {
    i32::try_from(v).unwrap_or(if v < 0 { i32::MIN } else { i32::MAX })
}

/// Bloom peak (35 % into the bloom) or the flash instant: what the budget counts.
fn peak(ev: &DistractionEvent) -> i64 {
    let at = i64::from(ev.at_ms);
    if ev.kind == DISTRACTION_FX {
        at.saturating_add(i64::from(ev.dur_ms).saturating_mul(35).div_euclid(100))
    } else {
        at
    }
}

/// Stable insertion sort (no allocation, tiny code; the generated order is
/// nearly sorted, and this runs once per round).
fn sort_by_key<K: Ord>(items: &mut [DistractionEvent], key: impl Fn(&DistractionEvent) -> K) {
    let mut i = 1;
    while i < items.len() {
        let mut j = i;
        while j > 0 {
            let prev = j.saturating_sub(1);
            let (Some(a), Some(b)) = (items.get(prev), items.get(j)) else {
                break;
            };
            if key(a) <= key(b) {
                break;
            }
            items.swap(prev, j);
            j = prev;
        }
        i = i.saturating_add(1);
    }
}

/// Writes the plan for `seed` at `level` over a `session_ms` round into `out`,
/// sorted by start instant (then kind), and returns how many events it wrote.
/// `Err(capacity)` when `out` is shorter than [`distraction_capacity`]. The level
/// goes through [`sanitize_distraction`] (an unknown code plays medium); off, or a
/// duration outside `1..=DISTRACTION_MAX_MS`, is an empty plan that needs no buffer.
pub fn distraction_plan(
    seed: u32,
    level_code: i32,
    session_ms: i64,
    out: &mut [DistractionEvent],
) -> Result<usize, usize> {
    let capacity = distraction_capacity(level_code, session_ms);
    if capacity == 0 {
        return Ok(0);
    }
    if out.len() < capacity {
        return Err(capacity);
    }
    let Some(p) = level(sanitize_distraction(i64::from(level_code))) else {
        return Ok(0);
    };
    let len = session_ms;
    let mut r = Xoshiro128::new(seed, STREAM_DISTRACTION);
    let mut o = Out { buf: out, len: 0 };

    // Flash bursts: one burst every jittered mean, 1-5 s long, 1..=max flashes
    // per second spread over the second with up to 119 ms of jitter.
    let mut last_flash: Option<i64> = None;
    let mut e = jitter(&mut r, p.burst);
    while e < len {
        let seconds = BURST_SECONDS
            .get(usize::try_from(r.below(8)).unwrap_or(0))
            .copied()
            .unwrap_or(1);
        for s in 0..seconds {
            let f = 1i64.saturating_add(i64::from(r.below(p.max_flashes_per_s)));
            for i in 0..f {
                let t = e
                    .saturating_add(s.saturating_mul(1_000))
                    .saturating_add(i.saturating_mul(1_000).checked_div(f).unwrap_or(0))
                    .saturating_add(i64::from(r.below(120)));
                let x = 15i64.saturating_add(i64::from(r.below(71)));
                let y = 25i64.saturating_add(i64::from(r.below(46)));
                if t >= len || last_flash.is_some_and(|l| t.saturating_sub(l) < FLASH_GAP_MS) {
                    continue;
                }
                last_flash = Some(t);
                let ev = DistractionEvent {
                    kind: DISTRACTION_FLASH,
                    at_ms: to_i32(t),
                    dur_ms: FLASH_DURATION_MS,
                    x_pct: to_i32(x),
                    y_pct: to_i32(y),
                    size: 0,
                    hue: 0,
                    amp_permille: p.amp_permille,
                };
                if !o.push(ev) {
                    return Err(capacity);
                }
            }
        }
        e = e.saturating_add(jitter(&mut r, p.burst));
    }

    // Effect blooms.
    let mut e = jitter(&mut r, p.fx);
    while e < len {
        let x = 10i64.saturating_add(i64::from(r.below(81)));
        let y = 22i64.saturating_add(i64::from(r.below(51)));
        let size = 18i64.saturating_add(i64::from(r.below(23)));
        let d = 400i64.saturating_add(i64::from(r.below(401)));
        let hue = i64::from(r.below(4));
        let ev = DistractionEvent {
            kind: DISTRACTION_FX,
            at_ms: to_i32(e),
            dur_ms: to_i32(d),
            x_pct: to_i32(x),
            y_pct: to_i32(y),
            size: to_i32(size),
            hue: to_i32(hue),
            amp_permille: 0,
        };
        if !o.push(ev) {
            return Err(capacity);
        }
        e = e.saturating_add(jitter(&mut r, p.fx));
    }

    // Shakes.
    if let Some(mean) = p.shake {
        let mut e = jitter(&mut r, mean);
        while e < len {
            let ev = DistractionEvent {
                kind: DISTRACTION_SHAKE,
                at_ms: to_i32(e),
                dur_ms: SHAKE_DURATION_MS,
                ..DistractionEvent::default()
            };
            if !o.push(ev) {
                return Err(capacity);
            }
            e = e.saturating_add(jitter(&mut r, mean));
        }
    }

    let count = o.len;
    let Some(events) = o.buf.get_mut(..count) else {
        return Err(capacity);
    };

    // Budget: walk flashes and blooms by peak (then start); keep one only while
    // fewer than 3 kept peaks lie in the second before it. (peak, start) is a
    // total order on them: no two flashes or two blooms share a start.
    sort_by_key(events, |ev| (peak(ev), ev.at_ms));
    let mut kept_peaks = [i64::MIN; BUDGET_PEAKS];
    let mut kept = 0usize;
    for i in 0..count {
        let Some(ev) = events.get(i).copied() else {
            break;
        };
        if ev.kind == DISTRACTION_SHAKE {
            events.swap(kept, i);
            kept = kept.saturating_add(1);
            continue;
        }
        let t = peak(&ev);
        // kept_peaks holds the last three kept peaks, oldest first.
        let oldest = kept_peaks.first().copied().unwrap_or(i64::MIN);
        if oldest > t.saturating_sub(BUDGET_WINDOW_MS) {
            continue;
        }
        kept_peaks.rotate_left(1);
        if let Some(last) = kept_peaks.last_mut() {
            *last = t;
        }
        events.swap(kept, i);
        kept = kept.saturating_add(1);
    }
    let Some(events) = events.get_mut(..kept) else {
        return Err(capacity);
    };
    sort_by_key(events, |ev| (ev.at_ms, ev.kind));
    Ok(kept)
}
