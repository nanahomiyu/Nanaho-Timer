//! Writes the golden vectors shared by every host to
//! `core/vectors/{timer,sync,custom,practice}.json`.
//!
//! Expected outputs come from `nanaho_core`; `chrono-tz` only resolves the
//! rollover candidates (docs/core-contracts.md section 3: gap -> pre-transition
//! offset, overlap -> earlier instant). Usage (from core/):
//!   cargo run -p gen_vectors -- vectors/timer.json
//!   cargo run -p gen_vectors -- --check vectors/timer.json
//! Deterministic: no clock reads, no randomness beyond a fixed LCG seed.
#![allow(clippy::arithmetic_side_effects, clippy::indexing_slicing)]

use chrono::{Days, LocalResult, NaiveDate, NaiveDateTime, NaiveTime, Offset, TimeZone};
use chrono_tz::Tz;
use nanaho_core as core;
use serde_json::{json, Value};

mod custom_vectors;
mod practice_vectors;
mod sync_traces;
mod sync_vectors;

/// Attaches `out` (computed by `f`) to every case of a trace family.
fn with_out(cases: Value, f: fn(&Value) -> Value) -> Value {
    let mut cases = cases;
    if let Value::Array(items) = &mut cases {
        for case in items {
            let out = f(case);
            if let Value::Object(map) = case {
                map.insert("out".into(), out);
            }
        }
    }
    cases
}

/// `core/vectors/sync.json`: the scripted NTP traces (inputs) of every sync family.
fn build_sync() -> Result<Value, String> {
    Ok(json!({
        "constants": {"WALL_BASE_MS": sync_traces::WALL_BASE_MS, "MONO_START": sync_traces::MONO_START},
        "packet_traces": with_out(sync_traces::packet_traces(), sync_vectors::packet_out),
        "estimator_traces": with_out(sync_traces::estimator_traces(), sync_vectors::estimator_out),
        "policy_traces": with_out(sync_traces::policy_traces(), sync_vectors::policy_out),
    }))
}

const MIN: i64 = 60_000;

/// Fixed-seed LCG so regenerating is byte-identical.
struct Lcg(u64);
impl Lcg {
    fn next(&mut self) -> u64 {
        self.0 = self
            .0
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        self.0 >> 33
    }
    fn range(&mut self, lo: i64, hi: i64) -> i64 {
        lo + (self.next() % ((hi - lo) as u64 + 1)) as i64
    }
}

/// Section 3 rule: the instant of `time` on local `date` in `tz`.
fn resolve(tz: Tz, date: NaiveDate, time: NaiveTime) -> Result<i64, String> {
    let naive = NaiveDateTime::new(date, time);
    match tz.from_local_datetime(&naive) {
        LocalResult::Single(dt) => Ok(dt.timestamp_millis()),
        LocalResult::Ambiguous(earlier, _) => Ok(earlier.timestamp_millis()),
        LocalResult::None => {
            // Offset in force before the gap (a day earlier is outside any gap).
            let before = naive
                .checked_sub_days(Days::new(1))
                .ok_or("date underflow")?;
            let offset = match tz.from_local_datetime(&before) {
                LocalResult::Single(dt) => dt.offset().fix(),
                LocalResult::Ambiguous(dt, _) => dt.offset().fix(),
                LocalResult::None => return Err(format!("no offset before gap at {naive}")),
            };
            Ok(
                (naive - chrono::Duration::seconds(i64::from(offset.local_minus_utc())))
                    .and_utc()
                    .timestamp_millis(),
            )
        }
    }
}

fn local_date(tz: Tz, utc_ms: i64) -> Result<NaiveDate, String> {
    let dt = tz
        .timestamp_millis_opt(utc_ms)
        .single()
        .ok_or("bad instant")?;
    Ok(dt.date_naive())
}

fn candidates(tz: Tz, time: NaiveTime, now_ms: i64) -> Result<[i64; 3], String> {
    let d = local_date(tz, now_ms)?;
    let y = d.pred_opt().ok_or("date underflow")?;
    let t = d.succ_opt().ok_or("date overflow")?;
    Ok([
        resolve(tz, y, time)?,
        resolve(tz, d, time)?,
        resolve(tz, t, time)?,
    ])
}

fn text(t: core::TimerText) -> String {
    t.as_str().to_owned()
}

fn build() -> Result<Value, String> {
    let mut rng = Lcg(20_261_203);

    // --- format_timer
    let mut timer_inputs: Vec<i64> = vec![];
    for base in [
        0, 1, 4, 5, 6, 9, 10, 11, 995, 1_000, 59_994, 59_995, 60_000, 899_994, 899_995, 900_000,
        5_999_995, 6_000_000, 14_399_995, 86_399_000, 86_400_000,
    ] {
        timer_inputs.extend([base - 1, base, base + 1]);
    }
    timer_inputs.extend([-1, -5, -6, -10, -999, -1_000_000]);
    timer_inputs.extend((0..300).map(|_| rng.range(0, 1_000_000)));
    timer_inputs.extend((0..200).map(|_| rng.range(0, 90_000_000)));
    let format_timer: Vec<Value> = timer_inputs
        .iter()
        .map(|&ms| json!({"in": ms, "cs": text(core::format_timer(ms, true)), "nocs": text(core::format_timer(ms, false))}))
        .collect();

    // --- format_offset
    let mut offset_cases = vec![];
    for remaining in [0, 1, 5, 999, 1_000, 8_000, 60_000, 900_000, 86_400_000] {
        for offset in [
            -core::OFFSET_MS_LIMIT,
            -8_000,
            -1,
            0,
            1,
            4,
            5,
            6,
            7_999,
            8_000,
            8_001,
            60_000,
            core::OFFSET_MS_LIMIT,
        ] {
            offset_cases.push((remaining, offset));
        }
    }
    offset_cases.extend((0..300).map(|_| {
        (
            rng.range(0, 1_200_000),
            rng.range(-core::OFFSET_MS_LIMIT, core::OFFSET_MS_LIMIT),
        )
    }));
    let format_offset: Vec<Value> = offset_cases
        .iter()
        .map(|&(r, o)| json!({"remaining": r, "offset": o, "out": core::offset_seconds(r, o)}))
        .collect();

    // --- calibration (f64 inputs; extremes stand in for i64::MIN / MAX)
    let mut calib: Vec<f64> = vec![
        0.0,
        2.0,
        2.5,
        3.0,
        7.0,
        7.5,
        8.0,
        120.0,
        -2.5,
        -3.0,
        -7.0,
        -8.0,
        999.0,
        1_000.0,
        1_002.4,
        1_002.5,
        1_003.0,
        5_000.0,
        -5_000.0,
        1e300,
        -1e300,
        0.1,
        -0.1,
        4.999_999,
        -9_223_372_036_854_775_808.0,
        9_223_372_036_854_775_807.0,
    ];
    calib.extend((0..100).map(|_| rng.range(-1_200_000, 1_200_000) as f64 / 1_000.0));
    // One ulp either side of signed half steps (an add-then-truncate rule
    // rounds 2.4999999999999996 up).
    for half in [2.5f64, 7.5, 502.5, 997.5] {
        for v in [
            f64::from_bits(half.to_bits() - 1),
            f64::from_bits(half.to_bits() + 1),
        ] {
            calib.extend([v, -v]);
        }
    }
    let calibration: Vec<Value> = calib
        .iter()
        .map(|&v| json!({"in": v, "out": core::sanitize_calibration_ms(v)}))
        .collect();

    let fps: Vec<Value> = [
        0, 10, 15, 30, 60, 120, 24, 90, -10, 1_000, 1, 11, 59, 61, 121,
    ]
    .iter()
    .map(|&v| json!({"in": v, "out": core::sanitize_overlay_fps(v)}))
    .collect();

    let mut snap_ms = vec![
        0i64,
        1,
        4,
        5,
        6,
        9,
        10,
        -1,
        -4,
        -5,
        -6,
        1_775_678_400_004,
        1_775_678_400_005,
    ];
    snap_ms.extend((0..50).map(|_| rng.range(0, 4_000_000_000_000)));
    let snap: Vec<Value> = snap_ms
        .iter()
        .map(|&v| json!({"in": v, "out": core::snap_utc_ms_to_centisecond(v)}))
        .collect();
    let mut ns = vec![
        0i64,
        1,
        4_999_999,
        5_000_000,
        123_004_999,
        125_000_000,
        130_000_000,
        1_775_649_600_123_456_789,
        -1,
        -5_000_000,
        -5_000_001,
    ];
    ns.extend((0..50).map(|_| rng.range(0, 1 << 62)));
    let snap_ns: Vec<Value> = ns
        .iter()
        .map(|&v| json!({"in": v, "snap": core::snap_utc_ns_to_centisecond(v), "until": core::ms_until_next_centisecond(v)}))
        .collect();

    // --- parse
    let parse_inputs = [
        "20:00",
        "8:00 pm",
        "08:00 PM",
        " 8:05 am ",
        "12:00 AM",
        "12:00 PM",
        "00:00",
        "23:59",
        "24:00",
        "13:00 PM",
        "0:30 AM",
        "0:30",
        "8:0",
        "08:00:30",
        "8:00:59 pm",
        "8:00PM",
        "8.00",
        "",
        "  ",
        "abc",
        "08:60",
        "8:00 p.m.",
        "7:5 AM",
        "007:00",
        "20:00:59",
        "20:00:60",
        "20:00:61",
        "1:2:3",
        "1:2:3:4",
        "12:30\tpm",
        "8:",
        ":00",
        "+8:00",
        "8 :00",
        "11:59 pm",
        "12:01 am",
        "9:15PM",
    ];
    let parse: Vec<Value> = parse_inputs
        .iter()
        .map(|s| {
            let out = core::parse_battle_time(s).ok().map(|b| text(b.to_text()));
            json!({"in": s, "out": out})
        })
        .collect();

    let compose_inputs = [
        ("08", "00", "PM"),
        ("8", "5", " am "),
        ("12", "00", "AM"),
        ("12", "30", "pm"),
        ("13", "00", "AM"),
        ("0", "00", "AM"),
        ("x", "00", "AM"),
        ("01", "60", "AM"),
        ("01", "00", "XM"),
        ("1", "59", "PM"),
    ];
    let compose: Vec<Value> = compose_inputs
        .iter()
        .map(|(h, m, p)| {
            json!({"hour": h, "minute": m, "meridiem": p,
            "out": core::compose_battle_time(h, m, p).ok().map(|b| text(b.to_text()))})
        })
        .collect();
    let default_battle: Vec<Value> = (0u8..24)
        .map(|h| json!({"local_hour": h, "out": text(core::default_battle_time(h).to_text())}))
        .collect();

    // --- schedule + candidates on historical transition days and plain days
    let days: [(&str, (i32, u32, u32)); 11] = [
        ("America/Los_Angeles", (2026, 3, 8)),
        ("America/Los_Angeles", (2025, 11, 2)),
        ("Europe/London", (2025, 3, 30)),
        ("Europe/London", (2025, 10, 26)),
        ("America/St_Johns", (2024, 3, 10)),
        ("America/St_Johns", (2024, 11, 3)),
        ("Australia/Lord_Howe", (2025, 4, 6)),
        ("Australia/Lord_Howe", (2025, 10, 5)),
        ("Asia/Shanghai", (2026, 4, 8)),
        ("Asia/Tokyo", (2026, 12, 31)),
        ("UTC", (2024, 2, 29)),
    ];
    let battle_times = [
        "02:30 AM", "01:30 AM", "02:15 AM", "01:55 AM", "11:50 PM", "12:00 AM", "08:00 PM",
        "11:46 PM",
    ];
    let mut schedule = vec![];
    let mut candidate_rows = vec![];
    let mut choose_rows = vec![];
    for (zone_name, (y, m, d)) in days {
        let tz: Tz = zone_name.parse().map_err(|_| format!("zone {zone_name}"))?;
        let day = NaiveDate::from_ymd_opt(y, m, d).ok_or("bad date")?;
        for bt_text in battle_times {
            let bt = core::parse_battle_time(bt_text).map_err(|e| e.message().to_owned())?;
            let time = NaiveTime::from_hms_opt(u32::from(bt.hour), u32::from(bt.minute), 0)
                .ok_or("bad time")?;
            for offset_days in [-1i64, 0, 1] {
                let date = if offset_days < 0 {
                    day.pred_opt()
                } else if offset_days > 0 {
                    day.succ_opt()
                } else {
                    Some(day)
                }
                .ok_or("date")?;
                candidate_rows.push(
                    json!({"zone": zone_name, "date": date.format("%Y-%m-%d").to_string(),
                    "battle_time": bt_text, "utc_ms": resolve(tz, date, time)?}),
                );
            }
            // Instants: the local day before through two days after, on a coarse
            // grid plus +-1 ms around every candidate boundary.
            let start_ms = resolve(tz, day.pred_opt().ok_or("date")?, NaiveTime::MIN)?;
            let mut nows: Vec<i64> = (0..=36)
                .map(|i| start_ms + i * 97 * MIN + rng.range(0, 999))
                .collect();
            for c in candidates(tz, time, start_ms + 24 * 60 * MIN)?
                .into_iter()
                .chain(candidates(tz, time, start_ms + 48 * 60 * MIN)?)
            {
                let b = core::boundaries(c);
                for edge in [b.prep_start_ms, b.battle_start_ms, b.battle_end_ms] {
                    nows.extend([edge - 1, edge, edge + 1]);
                }
            }
            nows.sort_unstable();
            nows.dedup();
            let mut cases = vec![];
            for now in nows {
                let cands = candidates(tz, time, now)?;
                let start = core::choose_battle_start_ms(cands, now);
                let snap = core::snapshot(start, now);
                choose_rows.push(json!([cands[0], cands[1], cands[2], now, start]));
                cases.push(json!([
                    now,
                    start,
                    snap.phase.as_str(),
                    snap.remaining_ms,
                    text(core::format_timer(snap.remaining_ms, true)),
                    text(core::format_timer(snap.remaining_ms, false))
                ]));
            }
            // cases: [now, battle_start, phase, remaining, cs, nocs]
            schedule.push(json!({"zone": zone_name, "battle_time": bt_text, "cases": cases}));
        }
    }
    choose_rows.truncate(400);
    // Out-of-range sentinels (section 3 rule 3): chrono cannot reach these
    // instants, so the rows are literal. Every host replays them.
    let low = i64::MIN + 10_000;
    let high = i64::MAX - 10_000;
    for (cands, now) in [
        (
            [i64::MIN, low + 11_565_808, low + 11_565_808 + 1_440 * MIN],
            low,
        ),
        (
            [
                high - 3 * 60 * MIN - 1_440 * MIN,
                high - 3 * 60 * MIN,
                i64::MAX,
            ],
            high,
        ),
        ([i64::MIN, i64::MAX, i64::MAX], 0),
        ([i64::MIN, i64::MIN, i64::MAX], i64::MIN),
        ([i64::MIN, i64::MIN, i64::MAX], low),
        ([i64::MAX, i64::MAX, i64::MAX], i64::MAX),
    ] {
        let start = core::choose_battle_start_ms(cands, now);
        choose_rows.push(json!([cands[0], cands[1], cands[2], now, start]));
    }

    // --- frame grid (section 9)
    let grid_t: i64 = 1_775_678_400_000;
    let mut grid_in: Vec<(i64, i64, i64)> = Vec::new();
    for fps in [0i64, 10, 15, 30, 60, 120, 7, -3] {
        for delta_us in [
            -5_001i64, -5_000, -4_999, 0, 4_999, 5_000, 5_001, 65_999, 66_000, 70_500, 99_999,
            104_999, 105_000, 995_000, 999_999,
        ] {
            for lead in [0i64, 5, -35] {
                grid_in.push((grid_t * 1_000_000 + delta_us * 1_000, lead, fps));
            }
        }
        grid_in.push((-1, 0, fps));
        grid_in.push((-5_500_000, 0, fps));
        grid_in.push((0, 1_000, fps));
        for _ in 0..8 {
            grid_in.push((
                rng.range(0, 4_000_000_000_000_000_000),
                rng.range(-1_000, 1_000),
                fps,
            ));
        }
    }
    let grid: Vec<Value> = grid_in
        .iter()
        .map(|&(ns, lead, fps)| {
            let t = core::frame_tick(ns, lead, fps);
            // Instants split into whole ms + sub-ms ns: every column stays
            // exact in a JavaScript number.
            json!([
                ns.div_euclid(1_000_000),
                ns.rem_euclid(1_000_000),
                lead,
                fps,
                t.frame_ms,
                t.render_ms,
                t.next_frame_ms,
                t.wait_ns
            ])
        })
        .collect();

    // --- scripted scheduler run (section 9): each host drives its own
    // scheduler step with these clock readings (late, early, a backward
    // re-anchor step, a forward jump, a calibration edit) and must render the
    // same text and ask for the same wait.
    let scenario_battle = grid_t + 61_000;
    let scenario_offsets = [1_500i64, -250];
    let jitter_ns = [300_000i64, 7_000_000, -400_000, 0, 2_500_000];
    let mut grid_scenario: Vec<Value> = Vec::new();
    for fps in [10i64, 15, 30, 60, 120] {
        let mut lead = 0i64;
        let mut ns = (scenario_battle - 2_000) * 1_000_000 + 123_456;
        for step in 0..40usize {
            if step == 28 {
                lead = 35;
            }
            let t = core::frame_tick(ns, lead, fps);
            let frame = core::render_frame(t.render_ms, scenario_battle, true, &scenario_offsets);
            let nocs = core::render_frame(t.render_ms, scenario_battle, false, &[]);
            grid_scenario.push(json!([
                ns.div_euclid(1_000_000),
                ns.rem_euclid(1_000_000),
                lead,
                fps,
                t.render_ms,
                t.wait_ns,
                text(frame.text),
                text(nocs.text),
                frame.offset_seconds[0],
                frame.offset_seconds[1]
            ]));
            // Next reading: the requested deadline (display clock back to
            // raw) plus this step's scheduling error.
            ns = t.next_frame_ms * 1_000_000 - lead * 1_000_000 + jitter_ns[step % jitter_ns.len()];
            if step == 12 {
                ns -= 50_000_000; // re-anchor steps the clock back 50 ms
            }
            if step == 20 {
                ns += 250_000_000; // resume after a stall / forward step
            }
        }
    }

    Ok(json!({
        "spec": "docs/core-contracts.md",
        "generator": "core/tools/gen_vectors (regenerate: core/scripts/gen_vectors.sh)",
        "constants": {
            "PREP_DURATION_MS": core::PREP_DURATION_MS, "BATTLE_DURATION_MS": core::BATTLE_DURATION_MS,
            "OFFSET_MS_LIMIT": core::OFFSET_MS_LIMIT, "MAX_OFFSETS": core::MAX_OFFSETS,
            "CALIBRATION_MS_LIMIT": core::CALIBRATION_MS_LIMIT, "CALIBRATION_STEP_MS": core::CALIBRATION_STEP_MS,
            "OVERLAY_FPS_PRESETS": core::OVERLAY_FPS_PRESETS,
            "FRAME_OFFSET_CAPACITY": core::FRAME_OFFSET_CAPACITY,
            "OVERLAY_FPS_DEFAULT": core::OVERLAY_FPS_DEFAULT,
            "GRID_PHASE_MS": core::GRID_PHASE_MS, "GRID_MAX_HZ": core::GRID_MAX_HZ,
        },
        "format_timer": format_timer,
        "format_offset": format_offset,
        "calibration": calibration,
        "fps": fps,
        "snap_ms": snap,
        "snap_ns": snap_ns,
        "grid_columns": ["utc_ms", "sub_ms_ns", "lead_ms", "fps", "frame_ms", "render_ms", "next_frame_ms", "wait_ns"],
        "grid": grid,
        "grid_scenario_battle_start": scenario_battle,
        "grid_scenario_offsets": scenario_offsets,
        "grid_scenario_columns": ["utc_ms", "sub_ms_ns", "lead_ms", "fps", "render_ms", "wait_ns", "cs", "nocs", "offset0", "offset1"],
        "grid_scenario": grid_scenario,
        "parse": parse,
        "compose": compose,
        "default_battle_time": default_battle,
        "choose_columns": ["yesterday", "today", "tomorrow", "now", "out"],
        "choose": choose_rows,
        "candidates": candidate_rows,
        "schedule_columns": ["now", "battle_start", "phase", "remaining", "cs", "nocs"],
        "schedule": schedule,
    }))
}

fn render(value: &Value) -> Result<String, String> {
    // One case per line: small diffs, still valid JSON.
    let Value::Object(map) = value else {
        return Err("not an object".into());
    };
    let mut out = String::from("{\n");
    let len = map.len();
    for (i, (key, v)) in map.iter().enumerate() {
        out.push_str(&format!("{}: ", Value::String(key.clone())));
        match v {
            Value::Array(items) => {
                out.push_str("[\n");
                for (j, item) in items.iter().enumerate() {
                    out.push_str(&item.to_string());
                    out.push_str(if j + 1 < items.len() { ",\n" } else { "\n" });
                }
                out.push(']');
            }
            other => out.push_str(&other.to_string()),
        }
        out.push_str(if i + 1 < len { ",\n" } else { "\n" });
    }
    out.push_str("}\n");
    Ok(out)
}

fn main() -> std::process::ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let (check, path) = match args.as_slice() {
        [flag, path] if flag == "--check" => (true, path.clone()),
        [path] => (false, path.clone()),
        _ => {
            eprintln!("usage: gen_vectors [--check] <path>");
            return std::process::ExitCode::from(2);
        }
    };
    let built = if path.ends_with("sync.json") {
        build_sync()
    } else if path.ends_with("custom.json") {
        custom_vectors::build_custom()
    } else if path.ends_with("practice.json") {
        practice_vectors::build_practice()
    } else {
        build()
    };
    let rendered = match built.and_then(|v| render(&v)) {
        Ok(s) => s,
        Err(e) => {
            eprintln!("gen_vectors: {e}");
            return std::process::ExitCode::FAILURE;
        }
    };
    if check {
        let current = std::fs::read_to_string(&path).unwrap_or_default();
        if current != rendered {
            eprintln!("{path} is stale: run core/scripts/gen_vectors.sh");
            return std::process::ExitCode::FAILURE;
        }
        return std::process::ExitCode::SUCCESS;
    }
    if let Err(e) = std::fs::write(&path, rendered) {
        eprintln!("gen_vectors: {path}: {e}");
        return std::process::ExitCode::FAILURE;
    }
    std::process::ExitCode::SUCCESS
}
