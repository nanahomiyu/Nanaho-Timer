//! Expected outputs of the sync traces, from `nanaho_core::sync`. Every host
//! replays the same inputs through its binding and must match exactly.
//!
//! The simulation uses exact device clocks (`mono = MONO_START + t`,
//! `wall = base + t`). Poll at `t` until `Wait`. A `Send` to a reachable
//! host whose `rtt_ms` fits the timeout is answered at `t + trunc(rtt_ms * 1e6)`
//! with stratum 1 (or the configured kiss code),
//! `t2 = wall(t) + trunc(rtt_ms * 1e6) / 2 + trunc(err_ms * 1e6)`,
//! `t3 = t2 + 30_000`; otherwise `on_no_reply` at `t + timeout`. Then advance to
//! the earliest of `until`, the next delivery and the next user event (at
//! `at_ms * 1e6`, else `at_s * 1e9`); deliver (in send order), apply user
//! events (in order: `manual` -> `request_resync`, `resume_ms` ->
//! `on_resume(resume_ms * 1e6, counted, mono(t))`, `region` -> `set_region`,
//! `net` patch, `read`), poll again. Stop at `duration_s`.
//!
//! A resume with `counted: false` is a sleep the monotonic clock missed: true
//! time (and the device wall clock) jumps `resume_ms` ahead of `mono`, so from
//! then on `wall(t) = base + t + skew` and servers stamp from that wall;
//! `skew` starts at 0 and adds up. A reply carries the `t1` wall and server
//! stamps of its send (the reply to a pre-sleep request stays pre-sleep).
//! `read` appends `[t_ms, state, uncertainty_ms, utc_ns(mono(t)) - wall(t)]`
//! to `reads`.
//!
//! Estimator events: `init`, `seed`, `round` (`add_exchange` per sample, then
//! `end_round`), `read`, `status`, `resume` (`[slept_ns, counted, at_mono]` ->
//! `on_resume`, output `{"resumed": bool}`).
#![allow(clippy::cast_possible_truncation, clippy::cast_precision_loss)]

use nanaho_core::sync::{self, Action, Family, Parsed, RoundClock, WarmCache};
use serde_json::{json, Value};

use crate::sync_traces::{MONO_START, WALL_BASE_MS};

const BASE: i64 = WALL_BASE_MS * 1_000_000;

fn i(v: &Value) -> i64 {
    v.as_i64().unwrap_or(0)
}

fn f(v: &Value) -> f64 {
    v.as_f64().unwrap_or(0.0)
}

fn unhex(h: &str) -> Vec<u8> {
    (0..h.len() / 2)
        .filter_map(|k| u8::from_str_radix(&h[2 * k..2 * k + 2], 16).ok())
        .collect()
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

fn split(ns: i64) -> Value {
    json!([ns.div_euclid(1_000_000), ns.rem_euclid(1_000_000)])
}

pub fn packet_out(case: &Value) -> Value {
    let t1 = i(&case["t1"][0]) * 1_000_000 + i(&case["t1"][1]);
    let reply = unhex(case["reply"].as_str().unwrap_or(""));
    let parsed = match sync::parse_reply(&reply, t1) {
        Parsed::Ok(r) => {
            json!({"ok": {"t2": split(r.t2_ns), "t3": split(r.t3_ns), "stratum": r.stratum, "leap": r.leap}})
        }
        Parsed::Kiss(code) => {
            json!({"kod": String::from_utf8_lossy(&code), "backoff_s": sync::packet::kod_backoff_s(code)})
        }
        Parsed::Rejected(r) => json!({"reject": r.name()}),
    };
    json!({"request": hex(&sync::request_packet(t1)), "result": parsed})
}

fn status_json(s: &sync::Status) -> Value {
    json!({"state": s.state.name(), "uncertainty_ms": s.uncertainty_ms, "network_bound_ms": s.network_bound_ms,
           "drift_ppm": s.drift_ppm, "last_offset_ms": s.last_offset_ms})
}

pub fn estimator_out(case: &Value) -> Value {
    let mut clock = RoundClock::new(MONO_START, BASE);
    let mut out = Vec::new();
    for ev in case["events"].as_array().into_iter().flatten() {
        if let Some(init) = ev.get("init") {
            clock = RoundClock::new(i(&init["mono"]), BASE + i(&init["wall"]));
            out.push(Value::Null);
        } else if let Some(sd) = ev.get("seed") {
            let cache = WarmCache {
                offset_ms: f(&sd["offset_ms"]),
                uncertainty_ms: f(&sd["uncertainty_ms"]),
                drift_ppm: f(&sd["drift_ppm"]),
                saved_wall_ms: (BASE + i(&sd["saved_wall"])).div_euclid(1_000_000),
            };
            out.push(json!({"seeded": clock.discipline.seed(&cache, i(&ev["mono"]), BASE + i(&ev["wall"]))}));
        } else if let Some(round) = ev.get("round") {
            let mut kept = 0;
            for s in round.as_array().into_iter().flatten() {
                let host = sync::HOSTS
                    .iter()
                    .position(|h| Some(*h) == s[0].as_str())
                    .unwrap_or(255) as u8;
                if clock.add_exchange(
                    host,
                    BASE + i(&s[1]),
                    i(&s[2]),
                    BASE + i(&s[3]),
                    BASE + i(&s[4]),
                    BASE + i(&s[5]),
                    i(&s[6]),
                ) {
                    kept += 1;
                }
            }
            let (applied, accepted) = clock.end_round();
            out.push(
                json!({"kept": kept, "applied": applied, "accepted": accepted,
                            "status": status_json(&clock.discipline.status(i(&ev["at"])))}),
            );
        } else if let Some(m) = ev.get("read") {
            out.push(json!({"utc": split(clock.discipline.model.utc_ns(i(m)) - BASE)}));
        } else if let Some(m) = ev.get("status") {
            out.push(json!({"status": status_json(&clock.discipline.status(i(m)))}));
        } else if let Some(r) = ev.get("resume") {
            out.push(json!({"resumed": clock.on_resume(
                i(&r[0]),
                r[1].as_bool().unwrap_or(false),
                i(&r[2])
            )}));
        }
    }
    Value::Array(out)
}

struct Delivery {
    at: i64,
    token: u32,
    reply: Option<(Vec<u8>, i64, i64)>, // bytes, t1 wall (abs), t1 rel
}

fn event_ns(e: &Value) -> i64 {
    e["at_ms"]
        .as_i64()
        .map_or_else(|| i(&e["at_s"]) * 1_000_000_000, |ms| ms * 1_000_000)
}

/// Runs one policy trace; see the module doc for the loop every host mirrors.
pub fn policy_out(case: &Value) -> Value {
    let mut net = case["net"].clone();
    let mono = |t: i64| MONO_START + t;
    let mut skew = 0_i64;
    let wall = |t: i64, skew: i64| BASE + t + skew;
    let tz = case["tz"].as_str().unwrap_or("");
    let region = case["region"].as_str().unwrap_or("detect");
    let mut engine = sync::SyncEngine::new(
        mono(0),
        wall(0, 0),
        sync::select_pool_by_tz(tz),
        sync::forced_family(region),
    );
    let end = i(&case["duration_s"]) * 1_000_000_000;
    let mut events: Vec<Value> = case["events"].as_array().cloned().unwrap_or_default();
    events.sort_by_key(event_ns);
    let mut events = std::collections::VecDeque::from(events);
    let mut deliveries: Vec<Delivery> = Vec::new();
    let mut sends: Vec<Value> = Vec::new();
    let mut counts = serde_json::Map::new();
    let mut rounds: Vec<Value> = Vec::new();
    let mut reads: Vec<Value> = Vec::new();
    let mut t = 0_i64;
    loop {
        let until = loop {
            match engine.poll(mono(t)) {
                Action::Send {
                    host,
                    token,
                    timeout_ms,
                } => {
                    let name = sync::host_name(host);
                    if sends.len() < 400 {
                        sends.push(json!([t / 1_000_000, host]));
                    }
                    let c = counts.entry(name.to_string()).or_insert(json!(0));
                    *c = json!(c.as_i64().unwrap_or(0) + 1);
                    let n = &net[name];
                    let rtt = (f(&n["rtt_ms"]) * 1e6) as i64;
                    let timeout = i64::from(timeout_ms) * 1_000_000;
                    if n["reachable"].as_bool().unwrap_or(false) && rtt <= timeout {
                        let mut p = [0_u8; 48];
                        p[0] = 0x24;
                        p[1] = 1;
                        if let Some(code) = n["kod"].as_str() {
                            p[1] = 0;
                            p[12..16].copy_from_slice(&code.as_bytes()[..4]);
                        }
                        let t2 = wall(t, skew) + rtt / 2 + (f(&n["err_ms"]) * 1e6) as i64;
                        p[24..32].copy_from_slice(&sync::encode_timestamp(wall(t, skew)));
                        p[32..40].copy_from_slice(&sync::encode_timestamp(t2));
                        p[40..48].copy_from_slice(&sync::encode_timestamp(t2 + 30_000));
                        deliveries.push(Delivery {
                            at: t + rtt,
                            token,
                            reply: Some((p.to_vec(), wall(t, skew), t)),
                        });
                    } else {
                        deliveries.push(Delivery {
                            at: t + timeout,
                            token,
                            reply: None,
                        });
                    }
                }
                Action::Done => {
                    if let Some(r) = engine.last_report() {
                        rounds.push(json!([
                            t / 1_000_000,
                            r.kind.name(),
                            r.family.name(),
                            r.status.state.name(),
                            r.status.uncertainty_ms,
                            r.accepted,
                            r.samples,
                            r.persist
                        ]));
                    }
                }
                Action::Wait { until } => break until,
            }
        };
        let next_delivery = deliveries.iter().map(|d| d.at).min().unwrap_or(i64::MAX);
        let next_event = events.front().map_or(i64::MAX, event_ns);
        let next = (until.saturating_sub(MONO_START))
            .min(next_delivery)
            .min(next_event);
        if next >= end {
            break;
        }
        t = next.max(t);
        let (due, rest): (Vec<Delivery>, Vec<Delivery>) =
            deliveries.into_iter().partition(|d| d.at <= t);
        deliveries = rest;
        for d in due {
            match d.reply {
                Some((bytes, w1, t1)) => {
                    engine.on_reply(d.token, &bytes, w1, mono(t1), wall(d.at, skew), mono(d.at));
                }
                None => engine.on_no_reply(d.token),
            }
        }
        while events.front().is_some_and(|e| event_ns(e) <= t) {
            let Some(ev) = events.pop_front() else { break };
            if ev.get("manual").is_some() {
                engine.request_resync();
            }
            if let Some(ms) = ev["resume_ms"].as_i64() {
                let counted = ev["counted"].as_bool().unwrap_or(false);
                if !counted {
                    skew += ms * 1_000_000;
                }
                engine.on_resume(ms * 1_000_000, counted, mono(t));
            }
            if let Some(r) = ev["region"].as_str() {
                engine.set_region(sync::select_pool_by_tz(tz), sync::forced_family(r));
            }
            if let Some(patch) = ev["net"].as_object() {
                for (h, p) in patch {
                    for (k, v) in p.as_object().into_iter().flatten() {
                        net[h][k] = v.clone();
                    }
                }
            }
            if ev.get("read").is_some() {
                let st = engine.status(mono(t));
                reads.push(json!([
                    t / 1_000_000,
                    st.state.name(),
                    st.uncertainty_ms,
                    engine.clock().utc_ns(mono(t)) - wall(t, skew)
                ]));
            }
        }
    }
    let _ = Family::Auto;
    json!({"sends": sends, "counts": counts, "rounds": rounds, "reads": reads})
}
