//! Scripted NTP traces (`core/vectors/sync.json`, the `*_traces` families).
//!
//! These inputs describe the network and device clocks. The generator uses
//! the core to compute the expected output for each case.
//!
//! Time encoding (exact in JavaScript): wall-clock and server stamps are ns
//! relative to `WALL_BASE_MS` (absolute = `WALL_BASE_MS * 1e6 + rel`), monotonic
//! readings are ns relative to an arbitrary origin, starting at `MONO_START` so
//! a 61 s backdate never goes below zero. Packet cases carry absolute instants
//! split as `[ms, sub_ms_ns]`.
#![allow(clippy::cast_possible_truncation, clippy::cast_precision_loss)]

use serde_json::{json, Value};

/// 2026-05-28T21:46:40Z.
pub const WALL_BASE_MS: i64 = 1_780_000_000_000;
/// Monotonic origin of every trace (1000 s).
pub const MONO_START: i64 = 1_000_000_000_000;
const MS: i64 = 1_000_000;
const S: i64 = 1_000_000_000;
const NTP_UNIX_DELTA_S: i64 = 2_208_988_800;

/// The simulated device: wall clock `wall_off` ns off true UTC, monotonic clock
/// running `mono_ppm` fast, both read at true instant `t` (ns rel. to the base).
#[derive(Clone, Copy)]
struct Device {
    wall_off: i64,
    mono_ppm: f64,
}

impl Device {
    fn wall(self, t: i64) -> i64 {
        t + self.wall_off
    }
    fn mono(self, t: i64) -> i64 {
        MONO_START + t + (t as f64 * self.mono_ppm / 1e6) as i64
    }
}

/// One exchange: sent at true `t`, path `rtt_ms` with the uplink `asym_ms`
/// longer than the downlink, server clock `err_ms` off. Returns
/// `[server, t1_wall, t1_mono, t2, t3, t4_wall, t4_mono]`.
fn exchange(dev: Device, server: &str, t: i64, rtt_ms: f64, asym_ms: f64, err_ms: f64) -> Value {
    let up = ((rtt_ms + asym_ms) / 2.0 * MS as f64) as i64;
    let down = ((rtt_ms - asym_ms) / 2.0 * MS as f64) as i64;
    let proc_ = 30_000; // 30 us server turnaround
    let err = (err_ms * MS as f64) as i64;
    let t2 = t + up + err;
    let t3 = t2 + proc_;
    let t4 = t + up + proc_ + down;
    json!([
        server,
        dev.wall(t),
        dev.mono(t),
        t2,
        t3,
        dev.wall(t4),
        dev.mono(t4)
    ])
}

/// `(server, err_ms, [rtt per probe])`; probes `spacing_ms` apart from `t0`.
type Plan<'a> = &'a [(&'a str, f64, &'a [f64])];

fn round(dev: Device, t0: i64, spacing_ms: i64, plan: Plan<'_>) -> Value {
    let mut out = Vec::new();
    for (server, err, rtts) in plan {
        for (i, rtt) in rtts.iter().enumerate() {
            let t = t0 + i as i64 * spacing_ms * MS;
            out.push(exchange(dev, server, t, *rtt, 0.0, *err));
        }
    }
    Value::Array(out)
}

fn round_asym(dev: Device, t0: i64, plan: &[(&str, f64, f64, f64)]) -> Value {
    Value::Array(
        plan.iter()
            .map(|(server, err, rtt, asym)| exchange(dev, server, t0, *rtt, *asym, *err))
            .collect(),
    )
}

/// Instant a round of `plan` completes (last probe answered), plus 1 ms.
fn done(dev: Device, t0: i64, spacing_ms: i64, plan: Plan<'_>) -> i64 {
    let mut last = t0;
    for (_, _, rtts) in plan {
        for (i, rtt) in rtts.iter().enumerate() {
            let end = t0 + i as i64 * spacing_ms * MS + (rtt * MS as f64) as i64 + 30_000;
            last = last.max(end);
        }
    }
    dev.mono(last + MS)
}

fn init(dev: Device, t: i64) -> Value {
    json!({"init": {"mono": dev.mono(t), "wall": dev.wall(t)}})
}

fn status(dev: Device, t: i64) -> Value {
    json!({"status": dev.mono(t)})
}

fn read(dev: Device, t: i64) -> Value {
    json!({"read": dev.mono(t)})
}

const AUTO_NO_NICT: [&str; 7] = [
    "time.cloudflare.com",
    "time.google.com",
    "time.apple.com",
    "time.nist.gov",
    "time1.google.com",
    "time2.google.com",
    "ntp.aliyun.com",
];

/// Sample filter + disciplined clock traces.
pub fn estimator_traces() -> Value {
    let mut cases = Vec::new();
    let dev = Device {
        wall_off: 230 * MS,
        mono_ppm: 0.0,
    };
    let cf3: Plan<'_> = &[("time.cloudflare.com", 0.3, &[20.0, 22.0, 40.0])];

    // 1. Steady state, Cloudflare only: a 230 ms wall error is stepped, then
    //    the clock coasts; HOLDOVER after 60 s.
    cases.push(json!({"name": "steady_cloudflare_step", "events": [
        init(dev, 0),
        {"round": round(dev, S, 90, cf3), "at": done(dev, S, 90, cf3)},
        read(dev, 2 * S), read(dev, 30 * S), status(dev, 30 * S), status(dev, 62 * S),
    ]}));

    // 2. Cold start on `auto` (4 probes, 2 s apart) with one falseticker
    //    (aliyun 9 ms off, outside the 8 ms floor) and one RTT outlier per host.
    let auto: Plan<'_> = &[
        ("time.cloudflare.com", 0.4, &[18.0, 19.0, 60.0, 18.5]),
        ("time.google.com", -0.2, &[35.0, 36.0, 34.0, 90.0]),
        ("time.apple.com", 0.1, &[40.0, 41.0, 39.5, 42.0]),
        ("time.nist.gov", -1.0, &[150.0, 160.0, 155.0, 152.0]),
        ("time1.google.com", 0.2, &[22.0, 23.0, 22.5, 24.0]),
        ("time2.google.com", 0.2, &[50.0, 51.0, 49.0, 52.0]),
        ("ntp.nict.jp", 0.6, &[12.0, 12.5, 13.0, 12.2]),
        ("ntp.aliyun.com", -9.5, &[60.0, 61.0, 62.0, 59.0]),
    ];
    cases.push(json!({"name": "cold_auto_falseticker", "events": [
        init(dev, 0),
        {"round": round(dev, S, 2000, auto), "at": done(dev, S, 2000, auto)},
        status(dev, 9 * S), read(dev, 9 * S), read(dev, 20 * S),
    ]}));

    // 3. Leap smear, widened steady path (NICT skipped): the three Google names
    //    are one smeared upstream, 250 ms off; four other operators out-vote them.
    let smear_out: Vec<(&str, f64, &[f64])> = AUTO_NO_NICT
        .iter()
        .map(|h| {
            let err = if h.contains("google") { 250.0 } else { 0.2 };
            (*h, err, &[30.0, 31.0, 32.0, 33.0, 34.0][..])
        })
        .collect();
    cases.push(json!({"name": "smear_bloc_outvoted", "events": [
        init(Device { wall_off: 0, mono_ppm: 0.0 }, 0),
        {"round": round(Device { wall_off: 0, mono_ppm: 0.0 }, S, 90, &smear_out),
         "at": done(Device { wall_off: 0, mono_ppm: 0.0 }, S, 90, &smear_out)},
        status(Device { wall_off: 0, mono_ppm: 0.0 }, 3 * S),
        read(Device { wall_off: 0, mono_ppm: 0.0 }, 3 * S),
    ]}));

    // 4. Same smear, but NIST and aliyun do not answer: three Google names
    //    against two independent operators; the bloc is the median.
    let smear_win: Vec<(&str, f64, &[f64])> = smear_out
        .iter()
        .filter(|(h, _, _)| *h != "time.nist.gov" && *h != "ntp.aliyun.com")
        .copied()
        .collect();
    let d0 = Device {
        wall_off: 0,
        mono_ppm: 0.0,
    };
    cases.push(json!({"name": "smear_bloc_wins", "events": [
        init(d0, 0),
        {"round": round(d0, S, 90, &smear_win), "at": done(d0, S, 90, &smear_win)},
        status(d0, 3 * S), read(d0, 3 * S),
    ]}));

    // 5. RTT cap: everything above 200 ms is dropped; a round with only such
    //    samples has zero consensus.
    let slow: Plan<'_> = &[
        ("time.cloudflare.com", 0.0, &[210.0, 250.0]),
        ("time.nist.gov", 0.0, &[300.0, 199.0]),
    ];
    let all_slow: Plan<'_> = &[("time.cloudflare.com", 0.0, &[201.0, 230.0, 400.0])];
    cases.push(json!({"name": "rtt_cap", "events": [
        init(dev, 0),
        {"round": round(dev, S, 90, slow), "at": done(dev, S, 90, slow)},
        status(dev, 2 * S),
        {"round": round(dev, 20 * S, 90, all_slow), "at": done(dev, 20 * S, 90, all_slow)},
        status(dev, 21 * S),
    ]}));

    // 6. The OS steps the wall clock between rounds (230 ms -> 0): history
    //    stored against the old wall clock must not leak into the new round.
    let dev_after = Device {
        wall_off: 0,
        mono_ppm: 0.0,
    };
    cases.push(json!({"name": "wall_step_between_rounds", "events": [
        init(dev, 0),
        {"round": round(dev, S, 90, cf3), "at": done(dev, S, 90, cf3)},
        {"round": round(dev_after, 60 * S, 90, &[("time.cloudflare.com", 0.3, &[30.0, 31.0, 32.0])]),
         "at": done(dev_after, 60 * S, 90, &[("time.cloudflare.com", 0.3, &[30.0, 31.0, 32.0])])},
        read(dev_after, 61 * S), read(dev_after, 75 * S), status(dev_after, 75 * S),
    ]}));

    // 7. Slew bands: residual 3 ms (0.75 s slew), 30 ms (7.5 s slew), 120 ms (step).
    for (name, err) in [
        ("slew_small", 3.0),
        ("slew_medium", 30.0),
        ("step_large", 120.0),
    ] {
        let d = Device {
            wall_off: 0,
            mono_ppm: 0.0,
        };
        let p: Vec<(&str, f64, &[f64])> = vec![("time.cloudflare.com", err, &[10.0, 10.0, 10.0])];
        let end = done(d, S, 90, &p);
        let mut ev = vec![init(d, 0), json!({"round": round(d, S, 90, &p), "at": end})];
        for ms in [1_250, 1_600, 2_000, 3_000, 5_000, 9_000, 12_000] {
            ev.push(read(d, ms * MS));
        }
        cases.push(json!({"name": name, "events": ev}));
    }

    // 8. Warm start: fresh cache (slewed seed), large offset (stepped seed),
    //    8-day-old cache (ignored), then the first live round.
    let d = Device {
        wall_off: 0,
        mono_ppm: 0.0,
    };
    for (name, offset, age_s) in [
        ("seed_fresh", 12.5, 3_600_i64),
        ("seed_large_offset", -480.0, 600),
        ("seed_stale", 12.5, 8 * 86_400),
    ] {
        let p: Vec<(&str, f64, &[f64])> = vec![("time.cloudflare.com", 0.0, &[20.0, 21.0, 22.0])];
        cases.push(json!({"name": name, "events": [
            init(d, 0),
            {"seed": {"offset_ms": offset, "uncertainty_ms": 3.0, "drift_ppm": 10.0,
                      "saved_wall": d.wall(0) - age_s * S}, "mono": d.mono(0), "wall": d.wall(0)},
            status(d, 0), read(d, 500 * MS), read(d, 2 * S),
            {"round": round(d, 3 * S, 90, &p), "at": done(d, 3 * S, 90, &p)},
            status(d, 4 * S), read(d, 4 * S),
        ]}));
    }

    // 9. A round whose newest sample predates the last re-anchor (a late
    //    round finishing after a newer one).
    let p: Vec<(&str, f64, &[f64])> = vec![("time.cloudflare.com", 5.0, &[20.0, 21.0, 22.0])];
    let late: Vec<(&str, f64, &[f64])> = vec![("time.cloudflare.com", 40.0, &[20.0])];
    cases.push(json!({"name": "out_of_order_round", "events": [
        init(d, 0),
        {"round": round(d, 10 * S, 90, &p), "at": done(d, 10 * S, 90, &p)},
        {"round": round(d, 5 * S, 90, &late), "at": d.mono(11 * S)},
        status(d, 11 * S), read(d, 12 * S),
    ]}));

    // 10. Drift: the monotonic clock runs 40 ppm fast; six rounds over 5 min.
    let dd = Device {
        wall_off: 50 * MS,
        mono_ppm: 40.0,
    };
    let mut ev = vec![init(dd, 0)];
    for k in 0..6_i64 {
        let t0 = S + k * 60 * S;
        let p: Vec<(&str, f64, &[f64])> = vec![("time.cloudflare.com", 0.0, &[15.0, 15.5, 16.0])];
        ev.push(json!({"round": round(dd, t0, 90, &p), "at": done(dd, t0, 90, &p)}));
        ev.push(status(dd, t0 + 2 * S));
    }
    ev.push(read(dd, 400 * S));
    cases.push(json!({"name": "drift_40ppm", "events": ev}));

    // 10b. At +34,760 ppm the simulated clock needs a step of about 0.5 s
    //      every 15 s, clearing the drift history each time. The bound needs
    //      two agreeing rate measurements, so it covers this drift from the
    //      third round on. It starts near the network bound at each update
    //      and reaches RED within 2 s.
    let df = Device {
        wall_off: -120 * MS,
        mono_ppm: 34_760.0,
    };
    let mut ev = vec![init(df, 0)];
    for k in 0..5_i64 {
        let t0 = S + k * 15 * S;
        let p: Vec<(&str, f64, &[f64])> = vec![("time.cloudflare.com", 0.0, &[15.0, 15.5, 16.0])];
        ev.push(json!({"round": round(df, t0, 90, &p), "at": done(df, t0, 90, &p)}));
        ev.push(status(df, t0 + 2 * S));
        ev.push(status(df, t0 + 14 * S));
    }
    ev.push(read(df, 80 * S));
    cases.push(json!({"name": "fast_clock_34760ppm", "events": ev}));

    // 11. Suspend: a monotonic source that pauses in sleep (the mono reading
    //     advances 10 s while 310 s pass); the next round must step it back.
    let dz = Device {
        wall_off: 0,
        mono_ppm: 0.0,
    };
    let p: Vec<(&str, f64, &[f64])> = vec![("time.cloudflare.com", 0.0, &[15.0, 15.0, 15.0])];
    let after = |t: i64| MONO_START + t - 300 * S;
    let wake_round = Value::Array(
        [0_i64, 90, 180]
            .iter()
            .map(|off| {
                let t = 320 * S + off * MS;
                let v = exchange(dz, "time.cloudflare.com", t, 15.0, 0.0, 0.0);
                let a = v.as_array().cloned().unwrap_or_default();
                json!([
                    a[0],
                    a[1],
                    after(t),
                    a[3],
                    a[4],
                    a[5],
                    after(t + 15 * MS + 30_000)
                ])
            })
            .collect(),
    );
    cases.push(json!({"name": "suspend_paused_mono", "events": [
        init(dz, 0),
        {"round": round(dz, S, 90, &p), "at": done(dz, S, 90, &p)},
        {"read": after(315 * S)}, {"status": after(315 * S)},
        {"round": wake_round, "at": after(321 * S)},
        {"read": after(322 * S)},
    ]}));

    // 12. Two camps 30 ms apart (two servers each), then an asymmetric path
    //     (offset error = half the up/down difference).
    let camps: Plan<'_> = &[
        ("time.cloudflare.com", 15.0, &[20.0, 21.0, 22.0]),
        ("time.apple.com", 15.0, &[25.0, 26.0, 27.0]),
        ("time.nist.gov", -15.0, &[30.0, 31.0, 32.0]),
        ("ntp.nict.jp", -15.0, &[12.0, 12.0, 12.0]),
    ];
    cases.push(json!({"name": "two_camps", "events": [
        init(d0, 0),
        {"round": round(d0, S, 90, camps), "at": done(d0, S, 90, camps)},
        status(d0, 2 * S), read(d0, 2 * S),
    ]}));
    let asym = [
        ("time.cloudflare.com", 0.0, 40.0, 10.0),
        ("time.google.com", 0.0, 60.0, -20.0),
        ("time.apple.com", 0.0, 50.0, 0.0),
    ];
    cases.push(json!({"name": "asymmetric_paths", "events": [
        init(d0, 0),
        {"round": round_asym(d0, S, &asym), "at": d0.mono(S + 70 * MS)},
        status(d0, 2 * S), read(d0, 2 * S),
    ]}));

    // 13. The OS steps the wall clock by +-1 s inside every exchange (between
    //     the send and the receive): the local interval is the monotonic one,
    //     so the clock does not move.
    for (name, step) in [
        ("wall_step_inside_exchange_back", -S),
        ("wall_step_inside_exchange_fwd", S),
    ] {
        let p: Vec<(&str, f64, &[f64])> = vec![("time.cloudflare.com", 0.0, &[20.0, 21.0, 22.0])];
        let stepped = Value::Array(
            round(d0, S, 90, &p)
                .as_array()
                .cloned()
                .unwrap_or_default()
                .into_iter()
                .map(|mut x| {
                    x[5] = json!(x[5].as_i64().unwrap_or(0) + step);
                    x
                })
                .collect(),
        );
        cases.push(json!({"name": name, "events": [
            init(d0, 0),
            {"round": stepped, "at": done(d0, S, 90, &p)},
            status(d0, 2 * S), read(d0, 2 * S),
        ]}));
    }

    // 14. The reported bound covers the slew still to land: 45 ms off, read
    //     at the observation, halfway, and after the 10 s slew.
    let p: Vec<(&str, f64, &[f64])> = vec![("time.cloudflare.com", 45.0, &[2.0, 2.0, 2.0])];
    let end = done(d0, S, 90, &p);
    let mut ev = vec![
        init(d0, 0),
        json!({"round": round(d0, S, 90, &p), "at": end}),
    ];
    for ms in [1_200, 6_200, 12_000] {
        ev.push(status(d0, ms * MS));
        ev.push(read(d0, ms * MS));
    }
    cases.push(json!({"name": "slew_bound", "events": ev}));

    // 15. Resume: an app switch (0.5 s, ignored), a 10 min sleep the
    //     monotonic clock counted (crystal floor), a 5 min one it did not
    //     (the bound covers all of it); a live round clears HOLDOVER. A resume
    //     is `[slept_ns, mono_counted, noticed at mono]`.
    let p: Vec<(&str, f64, &[f64])> = vec![("time.cloudflare.com", 0.0, &[10.0, 10.0, 10.0])];
    cases.push(json!({"name": "resume", "events": [
        init(d0, 0),
        {"resume": [600 * S, true, d0.mono(0)]},
        {"round": round(d0, S, 90, &p), "at": done(d0, S, 90, &p)},
        {"resume": [500 * MS, true, d0.mono(3 * S)]}, status(d0, 3 * S),
        {"resume": [600 * S, true, d0.mono(3 * S)]}, status(d0, 3 * S),
        {"resume": [300 * S, false, d0.mono(4 * S)]}, status(d0, 4 * S),
        {"round": round(d0, 10 * S, 90, &p), "at": done(d0, 10 * S, 90, &p)},
        status(d0, 11 * S),
    ]}));

    // 16. The monotonic clock misses a 300 s sleep after an exchange at 2 s.
    //     Resume detection 5 ms after waking advances the reading by 300 s.
    //     Reject the pre-sleep reply to keep HOLDOVER. A coarse clock can
    //     give a pre-sleep send and the resume check the same stamp, so the
    //     first new exchange, tied with the resume, is also refused. The two
    //     later exchanges step the clock onto true time.
    let p: Vec<(&str, f64, &[f64])> = vec![("time.cloudflare.com", 0.0, &[2.0, 2.0, 2.0])];
    let slept = 300 * S;
    let woke = |x: Value| -> Value {
        // Sent at true time t + 300 s on a monotonic clock that missed it.
        let mut x = x;
        x[2] = json!(x[2].as_i64().unwrap_or(0) - slept);
        x[6] = json!(x[6].as_i64().unwrap_or(0) - slept);
        x
    };
    let notice = 2 * S + 5 * MS;
    cases.push(json!({"name": "resume_late_reply", "events": [
        init(d0, 0),
        {"round": round(d0, S, 90, &p), "at": done(d0, S, 90, &p)},
        status(d0, 2 * S),
        {"resume": [slept, false, d0.mono(notice)]},
        status(d0, notice + MS),
        {"round": [exchange(d0, "time.cloudflare.com", 2 * S, 2.0, 0.0, 0.0)], "at": d0.mono(notice + 2 * MS)},
        read(d0, notice + 2 * MS),
        {"round": [
            woke(exchange(d0, "time.cloudflare.com", slept + notice, 2.0, 0.0, 0.0)),
            woke(exchange(d0, "time.cloudflare.com", slept + notice + 120 * MS, 2.0, 0.0, 0.0)),
            woke(exchange(d0, "time.cloudflare.com", slept + notice + 240 * MS, 2.0, 0.0, 0.0)),
         ], "at": d0.mono(notice + 300 * MS)},
        read(d0, notice + 300 * MS),
    ]}));

    // 24. A non-causal reply: the server's transmit stamp is
    //     150 ms past its receive stamp inside a 20 ms round trip (a clock
    //     stepped between the two). Its delay would clamp to 0 and outweigh
    //     the honest samples; it is refused and the clock follows the rest.
    let stalled = |mut x: Value| {
        x[4] = json!(x[3].as_i64().unwrap_or(0) + 150 * MS);
        x
    };
    cases.push(json!({"name": "noncausal_dwell", "events": [
        init(dev, 0),
        {"round": [
            exchange(dev, "time.cloudflare.com", S, 20.0, 0.0, 0.3),
            stalled(exchange(dev, "time.cloudflare.com", S + 90 * MS, 20.0, 0.0, 0.3)),
            exchange(dev, "time.cloudflare.com", S + 180 * MS, 22.0, 0.0, 0.3),
         ], "at": dev.mono(S + 250 * MS)},
        status(dev, 2 * S), read(dev, 2 * S),
    ]}));
    Value::Array(cases)
}

fn ntp_ts(abs_ns: i128) -> [u8; 8] {
    let secs = abs_ns.div_euclid(1_000_000_000) + i128::from(NTP_UNIX_DELTA_S);
    let nanos = abs_ns.rem_euclid(1_000_000_000);
    let frac = (nanos << 32) / 1_000_000_000;
    let s = (secs & 0xFFFF_FFFF) as u32;
    let f = (frac & 0xFFFF_FFFF) as u32;
    let mut out = [0_u8; 8];
    out[..4].copy_from_slice(&s.to_be_bytes());
    out[4..].copy_from_slice(&f.to_be_bytes());
    out
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn split(abs_ns: i128) -> Value {
    json!([
        abs_ns.div_euclid(1_000_000) as i64,
        abs_ns.rem_euclid(1_000_000) as i64
    ])
}

/// A server reply to a request sent at `t1`. `edit` patches the bytes.
fn reply(t1: i128, t2: i128, t3: i128, edit: impl Fn(&mut Vec<u8>)) -> String {
    let mut p = vec![0_u8; 48];
    p[0] = 0x24; // LI 0, VN 4, mode 4 (server)
    p[1] = 1; // stratum 1
    p[2] = 6;
    p[3] = 0xEC; // precision -20
    p[12..16].copy_from_slice(b"GPS\0");
    p[16..24].copy_from_slice(&ntp_ts(t2 - 1_000_000_000));
    p[24..32].copy_from_slice(&ntp_ts(t1));
    p[32..40].copy_from_slice(&ntp_ts(t2));
    p[40..48].copy_from_slice(&ntp_ts(t3));
    edit(&mut p);
    hex(&p)
}

/// Packet codec cases: request encoding and reply validation.
pub fn packet_traces() -> Value {
    let base = i128::from(WALL_BASE_MS) * 1_000_000;
    let t1 = base + 123_456_789;
    let t2 = t1 + 10_250_000 + 3_000_000;
    let t3 = t2 + 40_000;
    let after_2036 = (2_085_978_496_i128 + 86_400) * 1_000_000_000 + 7; // 2036-02-08
    let mut cases = Vec::new();
    let mut add = |name: &str, t1: i128, reply_hex: String| {
        cases.push(json!({"name": name, "t1": split(t1), "reply": reply_hex}));
    };
    add("good", t1, reply(t1, t2, t3, |_| {}));
    add(
        "good_t1_whole_second",
        base,
        reply(
            base,
            base + 5 * 1_000_000,
            base + 5 * 1_000_000 + 10,
            |_| {},
        ),
    );
    add("good_extension_fields", t1, {
        let mut h = reply(t1, t2, t3, |_| {});
        h.push_str(&"00".repeat(20));
        h
    });
    add("short_47", t1, reply(t1, t2, t3, |p| p.truncate(47)));
    add("empty", t1, String::new());
    add(
        "origin_off_by_one_fraction",
        t1,
        reply(t1, t2, t3, |p| p[31] ^= 1),
    );
    add("origin_off_1ms", t1, reply(t1 + 1_000_000, t2, t3, |_| {}));
    add("origin_zero", t1, reply(t1, t2, t3, |p| p[24..32].fill(0)));
    for code in ["RATE", "DENY", "RSTR", "ACST"] {
        add(
            &format!("kod_{}", code.to_lowercase()),
            t1,
            reply(t1, t2, t3, |p| {
                p[1] = 0;
                p[12..16].copy_from_slice(code.as_bytes());
            }),
        );
    }
    add(
        "kod_rate_bad_origin",
        t1,
        reply(t1 + 5_000_000, t2, t3, |p| {
            p[1] = 0;
            p[12..16].copy_from_slice(b"RATE");
        }),
    );
    add(
        "li_alarm_unsynchronized",
        t1,
        reply(t1, t2, t3, |p| p[0] = 0xE4),
    );
    add("stratum_16", t1, reply(t1, t2, t3, |p| p[1] = 16));
    add("mode_client_echo", t1, reply(t1, t2, t3, |p| p[0] = 0x23));
    add(
        "transmit_zero",
        t1,
        reply(t1, t2, t3, |p| p[40..48].fill(0)),
    );
    add(
        "transmit_before_receive",
        t1,
        reply(t1, t2, t2 - 5_000_000, |_| {}),
    );
    add("version_3_reply", t1, reply(t1, t2, t3, |p| p[0] = 0x1C));
    add(
        "era1_after_2036",
        after_2036,
        reply(
            after_2036,
            after_2036 + 9_000_000,
            after_2036 + 9_050_000,
            |_| {},
        ),
    );
    add(
        "server_one_hour_ahead",
        t1,
        reply(t1, t2 + 3_600_000_000_000, t3 + 3_600_000_000_000, |_| {}),
    );
    Value::Array(cases)
}

/// Network models for policy traces: per host `[rtt_ms, err_ms, reachable, kod]`.
fn net(default: (f64, f64), overrides: &[(&str, Value)]) -> Value {
    let hosts = [
        "time.cloudflare.com",
        "time.google.com",
        "time.apple.com",
        "time.nist.gov",
        "time1.google.com",
        "time2.google.com",
        "ntp.nict.jp",
        "ntp.aliyun.com",
        "ntp.tencent.com",
        "cn.pool.ntp.org",
        "stdtime.gov.hk",
        "time.smg.gov.mo",
        "time.stdtime.gov.tw",
        "tock.stdtime.gov.tw",
        "mst.sirim.my",
        "0.my.pool.ntp.org",
        "0.au.pool.ntp.org",
        "1.au.pool.ntp.org",
        "0.us.pool.ntp.org",
    ];
    let mut map = serde_json::Map::new();
    for (i, h) in hosts.iter().enumerate() {
        let rtt = default.0 + (i as f64) * 1.5;
        map.insert(
            (*h).into(),
            json!({"rtt_ms": rtt, "err_ms": default.1, "reachable": true, "kod": null}),
        );
    }
    for (h, v) in overrides {
        if let (Some(Value::Object(entry)), Value::Object(patch)) = (map.get_mut(*h), v) {
            for (k, val) in patch {
                entry.insert(k.clone(), val.clone());
            }
        }
    }
    Value::Object(map)
}

fn dead() -> Value {
    json!({"reachable": false})
}

/// Sync-policy traces: a network, a configuration and user events over a
/// simulated hour; the output is every packet sent and every status.
pub fn policy_traces() -> Value {
    let good = (20.0, 0.0);
    let slow = (95.0, 0.0);
    let hour = 3_600;
    let all_dead_but = |keep: &[&str]| -> Vec<(&'static str, Value)> {
        [
            "time.google.com",
            "time.apple.com",
            "time.nist.gov",
            "time1.google.com",
            "time2.google.com",
            "ntp.nict.jp",
            "ntp.aliyun.com",
            "ntp.tencent.com",
            "cn.pool.ntp.org",
            "stdtime.gov.hk",
            "time.stdtime.gov.tw",
            "tock.stdtime.gov.tw",
            "time.cloudflare.com",
        ]
        .iter()
        .filter(|h| !keep.contains(h))
        .map(|h| (*h, dead()))
        .collect()
    };
    let cn_weak = all_dead_but(&["ntp.aliyun.com", "time.google.com", "time.nist.gov"]);
    let jp_dead = all_dead_but(&[
        "time.cloudflare.com",
        "time.google.com",
        "time.apple.com",
        "time.nist.gov",
        "time1.google.com",
        "time2.google.com",
        "ntp.aliyun.com",
    ]);
    let nist_kod = vec![("time.nist.gov", json!({"kod": "RATE"}))];
    json!([
        {"name": "detect_jp_green", "tz": "Asia/Tokyo", "region": "detect", "duration_s": hour,
         "net": net(good, &[]), "events": []},
        {"name": "detect_jp_regional_dead", "tz": "Asia/Tokyo", "region": "detect", "duration_s": 600,
         "net": net(good, &jp_dead.iter().map(|(h, v)| (*h, v.clone())).collect::<Vec<_>>()), "events": []},
        {"name": "forced_cn_weak", "tz": "Europe/Berlin", "region": "cn", "duration_s": 600,
         "net": net(good, &cn_weak.iter().map(|(h, v)| (*h, v.clone())).collect::<Vec<_>>()), "events": []},
        {"name": "forced_jp_green", "tz": "Europe/Berlin", "region": "jp", "duration_s": hour,
         "net": net(good, &[]), "events": []},
        {"name": "detect_auto_red", "tz": "Europe/Berlin", "region": "detect", "duration_s": hour,
         "net": net(slow, &[]), "events": []},
        {"name": "forced_tw_manual_taps", "tz": "Asia/Taipei", "region": "tw", "duration_s": 1_200,
         "net": net(good, &[]),
         "events": [{"at_s": 600, "manual": true}, {"at_s": 601, "manual": true},
                    {"at_s": 660, "manual": true}, {"at_s": 720, "manual": true}]},
        {"name": "detect_us_nist_kod", "tz": "America/New_York", "region": "detect", "duration_s": 1_800,
         "net": net(good, &nist_kod), "events": []},
        {"name": "detect_us_cold", "tz": "America/Chicago", "region": "detect", "duration_s": 300,
         "net": net(good, &[]), "events": []},
        {"name": "steady_cloudflare_dead", "tz": "Europe/Berlin", "region": "detect", "duration_s": 900,
         "net": net(good, &[]),
         "events": [{"at_s": 120, "net": {"time.cloudflare.com": {"reachable": false}}}]},
        {"name": "region_change_mid_session", "tz": "Asia/Hong_Kong", "region": "detect", "duration_s": 900,
         "net": net(good, &[]), "events": [{"at_s": 300, "region": "cn"}, {"at_s": 600, "region": "detect"}]},
        {"name": "region_change_during_manual", "tz": "Asia/Tokyo", "region": "detect", "duration_s": 900,
         "net": net(good, &[("ntp.nict.jp", dead())]),
         "events": [{"at_s": 600, "manual": true}, {"at_s": 601, "region": "cn"}]},
        {"name": "resume_from_sleep", "tz": "Asia/Tokyo", "region": "detect", "duration_s": 1_200,
         "net": net(good, &[]),
         "events": [{"at_s": 300, "resume_ms": 500, "counted": true},
                    {"at_s": 400, "resume_ms": 600_000, "counted": true},
                    {"at_s": 401, "manual": true},
                    {"at_s": 800, "resume_ms": 300_000, "counted": false}]},
        // A resume during a weak regional cold round
        // (only Cloudflare answers in `tw`, unforced, so it would widen).
        // The cold round is abandoned and exactly one manual round on `auto`
        // follows; the cold start and its widen are not run again.
        {"name": "resume_during_weak_cold", "tz": "Asia/Taipei", "region": "detect", "duration_s": 120,
         "net": net(good, &[("time.google.com", dead()), ("time.apple.com", dead()),
                            ("time.stdtime.gov.tw", dead()), ("tock.stdtime.gov.tw", dead())]),
         "events": [{"at_ms": 3_000, "resume_ms": 5_000, "counted": true},
                    {"at_ms": 3_000, "read": true},
                    {"at_s": 60, "read": true}]},
        // A manual round's requests are out when the
        // device sleeps 300 s without the monotonic clock counting it; their
        // pre-sleep replies arrive after the resume and must not clear
        // HOLDOVER. One manual round on fresh exchanges steps the clock.
        {"name": "resume_drops_late_reply", "tz": "Asia/Tokyo", "region": "detect", "duration_s": 900,
         "net": net(good, &[]),
         "events": [{"at_s": 600, "manual": true},
                    {"at_ms": 600_010, "resume_ms": 300_000, "counted": false},
                    {"at_ms": 600_011, "read": true},
                    {"at_ms": 600_025, "read": true},
                    {"at_s": 615, "read": true}]},
    ])
}
