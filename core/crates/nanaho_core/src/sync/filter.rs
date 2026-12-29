//! One round's samples to one clock observation (spec 10.3).
#![allow(clippy::cast_precision_loss, clippy::cast_possible_truncation)]

/// Falseticker floor: a server further than this from the median (and further
/// than 3 MAD) is rejected.
pub const FALSETICKER_FLOOR_MS: f64 = 8.0;
const FALSETICKER_FLOOR_NS: u64 = 8_000_000;
/// Capacity of one round (manual: 2 x 5 probes x 6 hosts = 60).
pub const MAX_ROUND_SAMPLES: usize = 64;
const MAX_SERVERS: usize = super::pools::HOST_COUNT;
const NS_PER_MS: f64 = 1e6;

/// One valid exchange: true UTC at `t4_mono` read as `t4_wall + offset`.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Sample {
    pub host: u8,
    pub t4_mono: i64,
    pub utc_at_t4: i64,
    pub delay_ns: i64,
}

impl Sample {
    /// One answered exchange of `host`: sent at `(t1_wall, t1_mono)`, server
    /// stamps `t2` / `t3`, received at monotonic `t4_mono`. The local interval
    /// is the monotonic one, so the receive-side wall reading is `t1_wall +
    /// (t4_mono - t1_mono)`: an OS wall-clock step between the send and the
    /// receive cannot bend the sample (a receive wall stamp is not needed).
    /// `None` when the server's dwell `t3 - t2` is negative or not below the
    /// local round trip (not causal: its delay would clamp to 0, the round's
    /// best weight), when the server is further from the local clock than i64
    /// can tell, or when the delay exceeds the 200 ms cap.
    pub fn from_exchange(
        host: u8,
        t1_wall: i64,
        t1_mono: i64,
        t2: i64,
        t3: i64,
        t4_mono: i64,
    ) -> Option<Self> {
        let elapsed = t4_mono.saturating_sub(t1_mono).max(0);
        if t3 < t2 || t3.saturating_sub(t2) >= elapsed {
            return None;
        }
        let t4_wall = t1_wall.checked_add(elapsed)?;
        t2.checked_sub(t1_wall)?;
        t3.checked_sub(t4_wall)?;
        let (offset, delay) = super::packet::offset_delay_ns(t1_wall, t2, t3, t4_wall);
        if delay > super::packet::HARD_MAX_DELAY_NS {
            return None;
        }
        Some(Sample {
            host,
            t4_mono: t1_mono.max(t4_mono),
            utc_at_t4: t4_wall.saturating_add(offset),
            delay_ns: delay,
        })
    }
}

/// The round's answer: true UTC `utc` at monotonic `mono`.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Observation {
    pub mono: i64,
    pub utc: i64,
    pub network_bound_ms: f64,
    pub accepted: u8,
    /// Bit `h` set when host id `h` was kept (ids below 32).
    pub kept_mask: u32,
    /// How far, on average, the samples behind `utc` were carried to `mono`
    /// (ns, weighted as `utc` is): the carry has no drift term, so on a host
    /// clock running at `D` ppm `utc` is off by `D * carry_ns`, while
    /// `(mono - carry_ns, utc - carry_ns)` is a point on the true line
    /// (spec 10.3, the rate evidence of 10.4).
    pub carry_ns: i64,
}

/// Sorts `v` ascending by `f64::total_cmp`. Insertion sort: a round has at
/// most [`MAX_ROUND_SAMPLES`] values, and the library sorts would add several
/// KB to every no_std binary (the Android `.so`, the Apple static library).
/// The order is total, so the result equals any other sort's.
fn sort_total(v: &mut [f64]) {
    for i in 1..v.len() {
        let mut j = i;
        while j > 0 {
            let (Some(&a), Some(&b)) = (v.get(j.wrapping_sub(1)), v.get(j)) else {
                break;
            };
            if a.total_cmp(&b).is_le() {
                break;
            }
            v.swap(j.wrapping_sub(1), j);
            j = j.wrapping_sub(1);
        }
    }
}

/// Median of `v` (sorted in place); 0 for an empty slice.
pub(crate) fn median(v: &mut [f64]) -> f64 {
    sort_total(v);
    let n = v.len();
    let mid = n / 2;
    match (v.get(mid.wrapping_sub(1)), v.get(mid)) {
        (_, None) => 0.0,
        (Some(a), Some(b)) if n % 2 == 0 => (a + b) / 2.0,
        (_, Some(b)) => *b,
    }
}

/// Median absolute deviation of `v` (does not reorder `v`).
pub(crate) fn mad(v: &[f64]) -> f64 {
    let mut buf = [0.0_f64; MAX_ROUND_SAMPLES];
    let n = v.len().min(MAX_ROUND_SAMPLES);
    let (Some(dst), Some(src)) = (buf.get_mut(..n), v.get(..n)) else {
        return 0.0;
    };
    dst.copy_from_slice(src);
    let center = median(dst);
    for x in dst.iter_mut() {
        *x = (*x - center).abs();
    }
    median(dst)
}

#[derive(Clone, Copy, Default)]
struct Server {
    host: u8,
    reading: f64,
    bound: f64,
    /// Weighted carry of the samples behind `reading`, ms.
    carry: f64,
}

/// Filters one round (samples in arrival order; servers in order of first
/// appearance). `None` when the round has no sample.
pub fn filter_round(samples: &[Sample]) -> Option<Observation> {
    let first = samples.first()?;
    let m = samples
        .iter()
        .map(|s| s.t4_mono)
        .max()
        .unwrap_or(first.t4_mono);
    // Readings at M, relative to the first one (ms, f64 keeps sub-ns detail).
    let base = first
        .utc_at_t4
        .saturating_add(m.saturating_sub(first.t4_mono));
    let at_m = |s: &Sample| s.utc_at_t4.saturating_add(m.saturating_sub(s.t4_mono));
    let rel = |s: &Sample| at_m(s).saturating_sub(base) as f64 / NS_PER_MS;

    let mut servers = [Server::default(); MAX_SERVERS];
    let mut n_servers = 0_usize;
    let mut seen = [false; 256];
    for s in samples.iter().take(MAX_ROUND_SAMPLES) {
        let Some(flag) = seen.get_mut(usize::from(s.host)) else {
            continue;
        };
        if *flag {
            continue;
        }
        *flag = true;
        // The three lowest-delay samples of this host, ties to the earlier.
        let mut best: [Option<&Sample>; 3] = [None; 3];
        for c in samples.iter().filter(|c| c.host == s.host) {
            let mut cur = Some(c);
            for slot in best.iter_mut() {
                match (*slot, cur) {
                    (None, Some(x)) => {
                        *slot = Some(x);
                        cur = None;
                    }
                    (Some(b), Some(x)) if x.delay_ns < b.delay_ns => {
                        *slot = Some(x);
                        cur = Some(b);
                    }
                    _ => {}
                }
            }
        }
        // An honest reading is within half its delay of the truth, so two honest
        // ones are never further apart than half their delays together: a slow
        // reply is no evidence against a fast one. Past that (and the floor
        // the servers get below), one of three against two that agree is out.
        // In whole ns: a float's last digit made honest readings at the edge
        // disagree. Rounded up, since the codec floors the halved offset.
        let apart = |x: &Sample, y: &Sample| at_m(x).abs_diff(at_m(y));
        let reach = |x: &Sample, y: &Sample| {
            let delays = x.delay_ns.saturating_add(y.delay_ns);
            delays.max(0).unsigned_abs().div_ceil(2)
        };
        if let [Some(x), Some(y), Some(z)] = best {
            let agree =
                |x: &Sample, y: &Sample| apart(x, y) <= reach(x, y).max(FALSETICKER_FLOOR_NS);
            best = match (agree(x, y), agree(x, z), agree(y, z)) {
                (true, false, false) => [Some(x), Some(y), None],
                (false, true, false) => [Some(x), Some(z), None],
                (false, false, true) => [Some(y), Some(z), None],
                _ => best,
            };
        }
        let mut wsum = 0.0;
        let mut acc = 0.0;
        let mut carry = 0.0;
        let mut vals = [0.0_f64; 3];
        let mut k = 0_usize;
        for b in best.iter().flatten() {
            let d = (b.delay_ns as f64 / NS_PER_MS).max(1.0);
            let w = 1.0 / (d * d);
            let r = rel(b);
            wsum += w;
            acc += w * r;
            carry += w * m.saturating_sub(b.t4_mono) as f64 / NS_PER_MS;
            if let Some(slot) = vals.get_mut(k) {
                *slot = r;
            }
            k = k.saturating_add(1);
        }
        let Some(b0) = best.first().copied().flatten() else {
            continue;
        };
        let reading = acc / wsum;
        let mut bound = (b0.delay_ns as f64 / NS_PER_MS / 2.0)
            .max(mad(vals.get(..k).unwrap_or(&[])))
            .max(1.0);
        // Kept readings their own delays cannot reconcile: one of them is wrong
        // and nothing says which, so the bound reaches the furthest.
        let mut kept = best.iter().flatten();
        while let Some(x) = kept.next() {
            if kept.clone().any(|y| apart(x, y) > reach(x, y)) {
                bound = vals
                    .iter()
                    .take(k)
                    .fold(bound, |far, r| far.max((r - reading).abs()));
            }
        }
        if let Some(slot) = servers.get_mut(n_servers) {
            *slot = Server {
                host: s.host,
                reading,
                bound,
                carry: carry / wsum,
            };
            n_servers = n_servers.saturating_add(1);
        }
    }
    let servers = servers.get(..n_servers)?;
    if servers.is_empty() {
        return None;
    }

    let mut readings = [0.0_f64; MAX_SERVERS];
    for (dst, s) in readings.iter_mut().zip(servers) {
        *dst = s.reading;
    }
    let readings = readings.get_mut(..n_servers)?;
    let deviation = mad(readings);
    let med = median(readings);
    let threshold = (3.0 * deviation).max(FALSETICKER_FLOOR_MS);
    let any_kept = servers.iter().any(|s| (s.reading - med).abs() <= threshold);
    let kept = |s: &&Server| !any_kept || (s.reading - med).abs() <= threshold;

    let mut wsum = 0.0;
    let mut acc = 0.0;
    let mut carry = 0.0;
    let mut accepted = 0_u8;
    let mut kept_mask = 0_u32;
    let mut bounds = [0.0_f64; MAX_SERVERS];
    for s in servers.iter().filter(kept) {
        let b = s.bound.max(1.0);
        let w = 1.0 / (b * b);
        wsum += w;
        acc += w * s.reading;
        carry += w * s.carry;
        if let Some(slot) = bounds.get_mut(usize::from(accepted)) {
            *slot = s.bound;
        }
        accepted = accepted.saturating_add(1);
        kept_mask |= 1_u32.checked_shl(u32::from(s.host)).unwrap_or(0);
    }
    let round = acc / wsum;
    let spread = servers
        .iter()
        .filter(kept)
        .map(|s| (s.reading - round).abs())
        .fold(0.0_f64, f64::max);
    let network_bound_ms = median(bounds.get_mut(..usize::from(accepted))?).max(spread);
    Some(Observation {
        mono: m,
        utc: base.saturating_add((round * NS_PER_MS) as i64),
        network_bound_ms,
        accepted,
        kept_mask,
        carry_ns: (carry / wsum * NS_PER_MS) as i64,
    })
}
