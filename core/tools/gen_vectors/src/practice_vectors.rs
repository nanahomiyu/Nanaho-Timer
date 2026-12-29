//! `core/vectors/practice.json`: battle practice (docs/core-contracts.md section 14).
//!
//! Every table is a list of flat integer rows so each host parses it the same
//! way. Sessions are scripts of `poll` / `tap` / `state` calls replayed in order
//! through the host's binding; the expected record is what the core returned.

use nanaho_core::practice::*;
use serde_json::{json, Value};

const OP_POLL: i64 = 0;
const OP_TAP: i64 = 1;
const OP_STATE: i64 = 2;

/// Fixed-seed LCG (same as main.rs) so regenerating is byte-identical.
struct Lcg(u64);
impl Lcg {
    fn next(&mut self) -> u64 {
        self.0 = self
            .0
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        self.0 >> 33
    }
    fn below(&mut self, n: u64) -> i64 {
        (self.next() % n) as i64
    }
}

#[derive(Clone, Copy)]
enum Op {
    Poll(i64),
    Tap(i64, i64),
    State,
}

struct Raw {
    seed: u32,
    minutes: i64,
    cooldown: bool,
    start: i64,
    end: i64,
}

impl Raw {
    fn config(&self) -> PracticeConfig {
        PracticeConfig::new(self.seed, self.minutes, self.cooldown, self.start, self.end)
    }
    fn row(&self) -> Value {
        json!([
            self.seed,
            self.minutes,
            i64::from(self.cooldown),
            self.start,
            self.end
        ])
    }
}

/// Builds the op script of a random tap log: polls at the wakes the session
/// asks for (some late), a drain at each tap instant, the tap, a state read now
/// and then, then polls to the end.
fn script(raw: &Raw, taps: &[(i64, i64)], r: &mut Lcg, jitter: u64) -> Vec<Op> {
    let mut s = PracticeSession::new(raw.config());
    let mut ops = vec![Op::State];
    let mut wake = 0i64;
    let push_poll = |s: &mut PracticeSession, ops: &mut Vec<Op>, e: i64| -> PollEvent {
        ops.push(Op::Poll(e));
        s.poll(e)
    };
    for &(slot, e) in taps {
        loop {
            if wake > e {
                break;
            }
            match push_poll(&mut s, &mut ops, wake) {
                PollEvent::Idle { next_wake_ms } => {
                    let late = if jitter == 0 { 0 } else { r.below(jitter) };
                    wake = next_wake_ms + late;
                }
                PollEvent::Finished => {
                    wake = i64::MAX;
                }
                _ => {}
            }
        }
        // Drain at the tap instant.
        loop {
            match push_poll(&mut s, &mut ops, e) {
                PollEvent::Idle { .. } | PollEvent::Finished => break,
                _ => {}
            }
        }
        ops.push(Op::Tap(slot, e));
        let _ = s.tap(usize::try_from(slot).unwrap_or(usize::MAX), e);
        if r.below(6) == 0 {
            ops.push(Op::State);
        }
    }
    let end = raw.config().session_ms() + 5_000;
    loop {
        if push_poll(&mut s, &mut ops, end) == PollEvent::Finished {
            break;
        }
    }
    ops.push(Op::State);
    ops
}

fn random_taps(r: &mut Lcg, minutes: i64) -> Vec<(i64, i64)> {
    let mut taps = Vec::new();
    let mut e = 0;
    while e < minutes * 60_000 + 2_000 {
        let span = if r.below(3) == 0 { 9_000 } else { 2_500 };
        e += r.below(span);
        taps.push((r.below(5), e));
    }
    taps
}

/// The hand-written edge script (pinned ties and guards), seed 3.
fn edge_script() -> (Raw, Vec<Op>) {
    let raw = Raw {
        seed: 3,
        minutes: 1,
        cooldown: true,
        start: 90,
        end: 80,
    };
    let mut s = PracticeSession::new(raw.config());
    let mut ops = vec![
        Op::State,
        Op::Tap(0, -1),    // not started
        Op::Poll(-5),      // before the start: idle until the first call
        Op::Tap(5, 10),    // bad slot
        Op::Tap(-1, 10),   // bad slot
        Op::Tap(0, 1_500), // behind: the first call is due
        Op::Poll(1_500),   // issued at its scheduled instant
        Op::Poll(1_500),   // idle until the deadline + 1
    ];
    for op in &ops {
        match *op {
            Op::Poll(e) => {
                let _ = s.poll(e);
            }
            Op::Tap(slot, e) => {
                let _ = s.tap(usize::try_from(slot).unwrap_or(usize::MAX), e);
            }
            Op::State => {}
        }
    }
    let Some(c) = s.call() else {
        return (raw, ops);
    };
    let deadline = c.centre_elapsed_ms + LATE_MS;
    let rest = [
        Op::Poll(deadline),   // still idle at the deadline
        Op::Tap(2, deadline), // the tap at the deadline is judged
        Op::State,
        Op::Poll(deadline + 3_999), // next call (scheduled earlier) is issued
        Op::Tap(0, deadline + 3_999), // row resting
        Op::Tap(0, deadline + 10),  // earlier instant: counts as the latest
        Op::Poll(deadline + 4_000),
        Op::Tap(4, deadline + 4_000), // accepted at the unlock instant
        Op::State,
    ];
    ops.extend_from_slice(&rest);
    for op in &rest {
        match *op {
            Op::Poll(e) => {
                let _ = s.poll(e);
            }
            Op::Tap(slot, e) => {
                let _ = s.tap(usize::try_from(slot).unwrap_or(usize::MAX), e);
            }
            Op::State => {}
        }
    }
    // One late wake: the due expiries and issues come out one per poll.
    loop {
        ops.push(Op::Poll(200_000));
        if s.poll(200_000) == PollEvent::Finished {
            break;
        }
    }
    ops.extend_from_slice(&[Op::Poll(200_000), Op::Tap(1, 200_000), Op::State]);
    (raw, ops)
}

/// A hand-written trace: `ops`, a state read, then polls at the session end
/// (plus 5 s) until it finishes, and a tap after the end.
fn trace(raw: Raw, mut ops: Vec<Op>) -> (Raw, Vec<Op>) {
    let mut s = PracticeSession::new(raw.config());
    for op in &ops {
        match *op {
            Op::Poll(e) => {
                let _ = s.poll(e);
            }
            Op::Tap(slot, e) => {
                let _ = s.tap(usize::try_from(slot).unwrap_or(usize::MAX), e);
            }
            Op::State => {}
        }
    }
    ops.push(Op::State);
    let end = raw.config().session_ms() + 5_000;
    loop {
        ops.push(Op::Poll(end));
        if s.poll(end) == PollEvent::Finished {
            break;
        }
    }
    ops.extend_from_slice(&[Op::Tap(0, end), Op::State]);
    (raw, ops)
}

/// The op script of a round that taps each call at the offset `plan(index)` gives
/// from its centre (or leaves it), slot `index % 5`: polls at every wake, a drain
/// at each tap instant, the tap, then polls to the end.
fn planned_script(raw: &Raw, plan: &dyn Fn(i64) -> Option<i64>) -> Vec<Op> {
    let mut s = PracticeSession::new(raw.config());
    let mut ops = vec![Op::State];
    let mut e = 0i64;
    let mut pending: Option<(i64, i64)> = None;
    loop {
        ops.push(Op::Poll(e));
        match s.poll(e) {
            PollEvent::Idle { next_wake_ms } => match pending.take() {
                Some((slot, at)) if at <= next_wake_ms => {
                    ops.push(Op::Poll(at));
                    let _ = s.poll(at);
                    ops.push(Op::Tap(slot, at));
                    let _ = s.tap(usize::try_from(slot).unwrap_or(usize::MAX), at);
                    e = at;
                }
                keep => {
                    pending = keep;
                    e = next_wake_ms;
                }
            },
            PollEvent::CallIssued(c) => {
                pending = plan(c.index).map(|off| (c.index % 5, c.centre_elapsed_ms + off));
            }
            PollEvent::CallExpired(_) => {}
            PollEvent::Finished => break,
        }
    }
    ops.push(Op::State);
    ops
}

/// A round with a cluster 20-35 ms early, three taps about 520 ms early (a misread
/// second) and some calls left untapped.
fn misread_offset(i: i64) -> Option<i64> {
    const CLUSTER: [i64; 12] = [-20, -35, -27, -31, -22, -33, -25, -29, -24, -34, -21, -30];
    let cluster = CLUSTER.get(usize::try_from(i % 12).unwrap_or(0)).copied();
    match i % 12 {
        2 | 10 if i < 16 => Some(-520 - (i % 3) * 5),
        4 | 5 | 7 => None,
        _ => cluster,
    }
}

fn trace_config(seed: u32) -> Raw {
    Raw {
        seed,
        minutes: 1,
        cooldown: true,
        start: 90,
        end: 80,
    }
}

/// Replays `ops` and returns the step rows of session `sid`.
fn run(sid: usize, raw: &Raw, ops: &[Op]) -> (Vec<Value>, PracticeSession) {
    let mut s = PracticeSession::new(raw.config());
    let mut rows = Vec::new();
    for op in ops {
        let (code, a, b, out): (i64, i64, i64, Vec<i64>) = match *op {
            Op::Poll(e) => (OP_POLL, e, 0, s.poll(e).to_slots().to_vec()),
            Op::Tap(slot, e) => {
                let ev = s.tap(usize::try_from(slot).unwrap_or(usize::MAX), e);
                (OP_TAP, slot, e, ev.to_slots().to_vec())
            }
            Op::State => (OP_STATE, 0, 0, s.state_slots().to_vec()),
        };
        let mut row = vec![sid as i64, code, a, b];
        row.extend(out);
        rows.push(json!(row));
    }
    (rows, s)
}

fn recommend_row(report: &[i64], input: &RecommendInput) -> Value {
    let mut out = [0i64; MAX_RECOMMENDATIONS * RECO_LEN];
    let n = recommend_slots(report, input, &mut out);
    let mut row = report.to_vec();
    row.extend([
        input.calibration_ms,
        i64::from(input.highway_on),
        input.highway_approach_ms,
        i64::from(input.distraction),
        n as i64,
    ]);
    row.extend(out);
    json!(row)
}

/// Report slots of `offsets` tapped out of `calls`: offsets outside the histogram
/// range are far off (judged, not timed), as in a session.
fn far_off_row(report: &[i64]) -> Value {
    let mut row = report.to_vec();
    row.push(far_off_slots(report));
    json!(row)
}

fn synthetic_report(offsets: &[i64], calls: i64, hits: i64, resting: i64, window: i64) -> Vec<i64> {
    let timed: Vec<i64> = offsets
        .iter()
        .copied()
        .filter(|o| (-HIST_RANGE_MS..HIST_RANGE_MS).contains(o))
        .collect();
    let mut t = PracticeReport::totals_from_slots(&[]);
    t.calls = calls;
    t.taps = timed.len() as i64;
    t.sum_ms = timed.iter().sum();
    t.sum_sq_ms = timed.iter().map(|o| o * o).sum();
    t.hits = hits;
    t.row_resting = resting;
    t.no_tap = calls - offsets.len() as i64 - resting;
    t.window_ms = window;
    for &o in offsets {
        let (j, p, _) = judge(window, o);
        t.score += p;
        match j {
            JUDGE_PERFECT => t.perfect += 1,
            JUDGE_GREAT => t.great += 1,
            JUDGE_GOOD => t.good += 1,
            _ => t.miss += 1,
        }
    }
    t.miss += calls - offsets.len() as i64;
    PracticeReport::from_totals(&t).to_slots().to_vec()
}

pub fn build_practice() -> Result<Value, String> {
    let mut r = Lcg(20_261_204);
    let mut sessions: Vec<(Raw, Vec<Op>)> = Vec::new();

    // 0: no taps, polled exactly at every wake.
    let raw = Raw {
        seed: 1,
        minutes: 3,
        cooldown: true,
        start: 90,
        end: 80,
    };
    let ops = script(&raw, &[], &mut r, 0);
    sessions.push((raw, ops));
    // 1-2: random taps with cooldown off, then with a window crossing zero.
    for (seed, minutes, cooldown, start, end) in
        [(42u32, 2, false, 95, 85), (20_261_204, 1, true, 5, 95)]
    {
        let raw = Raw {
            seed,
            minutes,
            cooldown,
            start,
            end,
        };
        let taps = random_taps(&mut r, minutes);
        let ops = script(&raw, &taps, &mut r, 0);
        sessions.push((raw, ops));
    }
    // 3: edge script.
    sessions.push(edge_script());
    // 4: a clock that rolls from 00:00 to 15:00 mid-session.
    let roll_seed = (1_000u32..)
        .find(|&s| PracticeSession::new(PracticeConfig::new(s, 2, true, 90, 80)).r0() < 80_000)
        .unwrap_or(1_000);
    let raw = Raw {
        seed: roll_seed,
        minutes: 2,
        cooldown: true,
        start: 90,
        end: 80,
    };
    let taps = random_taps(&mut r, 2);
    let ops = script(&raw, &taps, &mut r, 300);
    sessions.push((raw, ops));
    // 5-11: random configs (invalid ones included), some with late wakes.
    for k in 0..7 {
        let raw = Raw {
            seed: r.next() as u32,
            minutes: [1, 2, 0, 1, 16, 2, 1][k],
            cooldown: r.below(4) != 0,
            start: r.below(102) - 1,
            end: r.below(100),
        };
        let taps = random_taps(&mut r, raw.config().minutes);
        let jitter = if k % 2 == 0 { 0 } else { 700 };
        let ops = script(&raw, &taps, &mut r, jitter);
        sessions.push((raw, ops));
    }

    // 12: a bad slot still moves the processed instant: the
    // tap stamped at the centre afterwards counts as 7360 (+600, MISS).
    sessions.push(trace(
        trace_config(1),
        vec![
            Op::Poll(1_500),
            Op::Tap(5, 7_360),
            Op::Tap(0, 6_760),
            Op::State,
            Op::Tap(-1, 9_000),
            Op::Tap(1, 8_000),
        ],
    ));

    // 13: once no further call fits, the round is finished at
    // the last call's result: the tap at 60001 (past the 1-minute session) is
    // Ended, draws no card and counts no stray.
    {
        let raw = Raw {
            cooldown: false,
            ..trace_config(1)
        };
        let mut s = PracticeSession::new(raw.config());
        let mut ops = Vec::new();
        loop {
            ops.push(Op::Poll(60_001));
            if s.poll(60_001) == PollEvent::Finished {
                break;
            }
        }
        ops.extend_from_slice(&[Op::Tap(0, 60_001), Op::Tap(1, 59_000)]);
        sessions.push(trace(raw, ops));
    }

    // 14: the expiry-side Behind protocol. The deadline is
    // 7360: the tap at 7361 is Behind, the poll expires the call, idles until the
    // next call (7896), and the retried tap is a stray.
    sessions.push(trace(
        trace_config(1),
        vec![
            Op::Poll(1_500),
            Op::Tap(0, 7_361),
            Op::Poll(7_361),
            Op::Poll(7_361),
            Op::Tap(0, 7_361),
        ],
    ));
    // 15-18: seeds across the signed 32-bit boundary (JNI passes them as an int)
    // up to u32::MAX, with random tap logs.
    for seed in [0x7FFF_FFFFu32, 0x8000_0000, 0xFFFF_FFFE, u32::MAX] {
        let raw = Raw {
            seed,
            minutes: 1,
            cooldown: seed % 2 == 0,
            start: 90,
            end: 80,
        };
        let taps = random_taps(&mut r, 1);
        let ops = script(&raw, &taps, &mut r, 0);
        sessions.push((raw, ops));
    }

    // 19: three far-off taps (a misread second) beside a cluster 20-35 ms early;
    // the timing figures follow the cluster.
    let raw = Raw {
        seed: 20_261_205,
        minutes: 3,
        cooldown: true,
        start: 90,
        end: 80,
    };
    let ops = planned_script(&raw, &misread_offset);
    sessions.push((raw, ops));
    // 20: a 900 ms window: taps 300 ms off are GREAT hits yet far off (outside
    // the histogram range), the edges -250 (timed) and +250 (far off), and
    // taps at the judgement range's ends.
    let raw = Raw {
        seed: 77,
        minutes: 2,
        cooldown: false,
        start: 90,
        end: 0,
    };
    let edges = [300, -300, -250, 250, 249, -251, -1_000, 600, 40, -40];
    let ops = planned_script(&raw, &|i| {
        edges
            .get(usize::try_from(i).unwrap_or(usize::MAX))
            .copied()
            .or(Some(i % 7 * 10 - 30))
    });
    sessions.push((raw, ops));

    let mut configs = Vec::new();
    let mut steps = Vec::new();
    let mut reports = Vec::new();
    let mut recommend_rows = Vec::new();
    let mut far_off_rows = Vec::new();
    let inputs = [
        RecommendInput {
            calibration_ms: 0,
            highway_on: false,
            highway_approach_ms: 700,
            distraction: DISTRACTION_MEDIUM,
        },
        RecommendInput {
            calibration_ms: 995,
            highway_on: true,
            highway_approach_ms: 500,
            distraction: DISTRACTION_OFF,
        },
        RecommendInput {
            calibration_ms: -1000,
            highway_on: true,
            highway_approach_ms: 700,
            distraction: DISTRACTION_REAL,
        },
    ];
    for (sid, (raw, ops)) in sessions.iter().enumerate() {
        configs.push(raw.row());
        let (rows, s) = run(sid, raw, ops);
        steps.extend(rows);
        let report = s.report();
        let slots = report.to_slots();
        far_off_rows.push(far_off_row(&slots));
        let mut row = vec![sid as i64];
        row.extend(slots);
        row.extend(report.totals.histogram.iter().map(|&b| i64::from(b)));
        reports.push(json!(row));
        for input in &inputs {
            recommend_rows.push(recommend_row(&slots, input));
        }
    }

    // Synthetic reports: every rule and its edges.
    let base = inputs[0];
    let wide: Vec<i64> = (0..20).map(|i| if i % 2 == 0 { -60 } else { 60 }).collect();
    let steady: Vec<i64> = (0..10).map(|i| i % 3 - 1).collect();
    let mid: Vec<i64> = (0..10).map(|i| (i % 5) * 10 - 20).collect();
    let lots: Vec<i64> = (0..20).map(|i| if i % 2 == 0 { 0 } else { 200 }).collect();
    let at = |calibration_ms| RecommendInput {
        calibration_ms,
        distraction: DISTRACTION_REAL,
        ..base
    };
    let synth: Vec<(Vec<i64>, RecommendInput)> = vec![
        (synthetic_report(&[30; 7], 9, 0, 2, 100), base),
        (synthetic_report(&[30; 10], 10, 10, 0, 100), base),
        (
            synthetic_report(&[-40; 10], 10, 10, 0, 100),
            RecommendInput {
                calibration_ms: -990,
                ..base
            },
        ),
        (
            synthetic_report(&[-40; 10], 10, 10, 0, 100),
            RecommendInput {
                calibration_ms: -1000,
                ..base
            },
        ),
        (
            synthetic_report(&[-40; 10], 10, 10, 0, 100),
            RecommendInput {
                calibration_ms: -997,
                ..base
            },
        ),
        (
            synthetic_report(&[22, 23, 22, 23, 22, 23, 22, 23], 8, 8, 0, 100),
            base,
        ),
        (
            synthetic_report(&[-22, -23, -22, -23, -22, -23, -22, -23], 8, 8, 0, 100),
            base,
        ),
        (
            synthetic_report(&[11, 11, 11, 11, 11, 11, 11, 10], 8, 8, 0, 100),
            base,
        ),
        (synthetic_report(&[9; 12], 12, 12, 0, 100), base),
        (synthetic_report(&[400; 30], 30, 0, 0, 100), base),
        (synthetic_report(&[240; 30], 30, 0, 0, 100), base),
        // A misread second beside a tight cluster: only the cluster is timed.
        (
            synthetic_report(
                &[
                    -20, -35, -520, -27, -31, -22, -525, -33, -25, -29, -530, -24,
                ],
                14,
                9,
                0,
                100,
            ),
            base,
        ),
        (synthetic_report(&wide, 20, 0, 0, 100), base),
        (
            synthetic_report(&wide, 20, 0, 0, 100),
            RecommendInput {
                highway_on: true,
                highway_approach_ms: 1000,
                ..base
            },
        ),
        (
            synthetic_report(&wide, 20, 0, 0, 100),
            RecommendInput {
                highway_on: true,
                highway_approach_ms: 549,
                ..base
            },
        ),
        (
            synthetic_report(&wide, 20, 0, 0, 100),
            RecommendInput {
                highway_on: true,
                highway_approach_ms: 550,
                ..base
            },
        ),
        (
            synthetic_report(&wide, 20, 0, 0, 990),
            RecommendInput {
                highway_on: true,
                highway_approach_ms: 900,
                ..base
            },
        ),
        (synthetic_report(&steady, 10, 10, 2, 100), base),
        (
            synthetic_report(&steady, 10, 10, 0, 100),
            RecommendInput {
                distraction: DISTRACTION_LOW,
                ..base
            },
        ),
        (
            synthetic_report(&mid, 10, 5, 0, 100),
            RecommendInput {
                distraction: DISTRACTION_REAL,
                ..base
            },
        ),
        (synthetic_report(&lots, 20, 20, 1, 100), base),
        (synthetic_report(&[0; 8], 8, 8, 0, 100), base),
        // Too many missed calls: unanswered, far off, and at the edges.
        (synthetic_report(&[0; 8], 30, 8, 0, 100), at(0)),
        (
            synthetic_report(&[[0; 8].as_slice(), &[400; 22]].concat(), 30, 8, 0, 100),
            at(0),
        ),
        (synthetic_report(&mid[..9], 12, 9, 0, 100), at(0)),
        (synthetic_report(&mid, 13, 9, 0, 100), at(0)),
        (synthetic_report(&mid, 10, 6, 0, 100), at(0)),
        // The calibration at its limit, alone and with missed calls.
        (synthetic_report(&[40; 20], 20, 20, 0, 100), at(1_000)),
        (synthetic_report(&[40; 20], 20, 20, 0, 100), at(-1_000)),
        (synthetic_report(&[-15; 10], 10, 10, 0, 100), at(-1_000)),
        (synthetic_report(&[-14; 10], 10, 10, 0, 100), at(-1_000)),
        (synthetic_report(&[40; 20], 40, 20, 0, 100), at(1_000)),
        // Steady in the narrowest window, and one step above it.
        (synthetic_report(&steady, 10, 10, 0, 30), at(0)),
        (synthetic_report(&steady, 10, 10, 0, 40), at(0)),
        (synthetic_report(&[], 0, 0, 0, 100), base),
        // Below 8 timed taps: mostly far off, as many as timed, none.
        (synthetic_report(&[400; 14], 14, 0, 0, 100), base),
        (
            synthetic_report(&[[0; 3].as_slice(), &[-600; 4]].concat(), 9, 3, 0, 100),
            base,
        ),
        (
            synthetic_report(&[[0; 3].as_slice(), &[-600; 3]].concat(), 9, 3, 0, 100),
            base,
        ),
        (synthetic_report(&[], 14, 0, 0, 100), base),
        // A window wider than the timed range: hits far off are not missed.
        (synthetic_report(&[300; 15], 15, 15, 0, 900), at(0)),
        (synthetic_report(&[300; 15], 15, 15, 0, 900), base),
        (synthetic_report(&[300; 10], 15, 10, 0, 900), at(0)),
        (
            synthetic_report(&[[0; 8].as_slice(), &[300; 7]].concat(), 15, 15, 0, 900),
            at(0),
        ),
        // The same with fewer calls than advice needs, and with just enough.
        (synthetic_report(&[300; 7], 7, 7, 0, 900), base),
        (synthetic_report(&[300; 8], 8, 8, 0, 900), base),
    ];
    for (report, input) in &synth {
        recommend_rows.push(recommend_row(report, input));
    }
    // Far off: a row stored before the rule (every judged tap counted as timed)
    // reads 0, and a count that would go negative clamps to 0.
    let mut old_row = [0i64; REPORT_LEN];
    old_row[RP_CALLS] = 12;
    old_row[RP_TAPS] = 10;
    old_row[RP_NO_TAP] = 1;
    old_row[RP_ROW_RESTING] = 1;
    let mut short = old_row;
    short[RP_TAPS] = 14;
    let mut far = old_row;
    far[RP_TAPS] = 7;
    for report in [old_row, short, far] {
        far_off_rows.push(far_off_row(&report));
    }

    let sanitize: Vec<Value> = [
        (3, 90, 80),
        (0, 90, 80),
        (16, 90, 80),
        (15, 90, 80),
        (1, 90, 80),
        (-3, 90, 80),
        (3, 90, 88),
        (3, 90, 87),
        (3, 90, 0),
        (3, 0, 1),
        (3, 1, 0),
        (3, 5, 95),
        (3, 100, 90),
        (3, -1, 90),
        (3, 50, 50),
        (3, 99, 0),
        (3, 95, 85),
        (3, 0, 90),
    ]
    .iter()
    .map(|&(m, a, b)| {
        let mut row = vec![m, a, b];
        row.extend(sanitize_slots(m, a, b));
        json!(row)
    })
    .collect();

    let mut remaining = Vec::new();
    for (r0, e) in [
        (663_610, 0),
        (663_610, 1),
        (60_000, 59_999),
        (60_000, 60_000),
        (60_000, 60_001),
        (900_000, 0),
        (900_000, 900_000),
        (60_000, 960_000),
        (123_450, -1),
        (123_450, 5_000_000),
        // Exact at the extremes and past 5,000,000 ms (JS
        // replays the rows within +-(2^53 - 1) only).
        (123_450, 5_000_001),
        (663_610, 86_400_000),
        (663_610, 123_456_789_012),
        (60_000, (1 << 53) - 1),
        (60_000, -(1 << 53) + 1),
        ((1 << 53) - 1, 0),
        (-(1 << 53) + 1, 900_001),
        (60_000, i64::MIN),
        (60_000, i64::MIN + 899_999),
        (60_000, i64::MAX),
        (663_610, i64::MAX - 1),
        (i64::MIN, 0),
        (i64::MAX, i64::MAX),
        (i64::MIN, i64::MIN),
        (i64::MAX, i64::MIN),
    ] {
        remaining.push(json!([
            r0,
            e,
            practice_remaining_ms(r0, e),
            practice_battle_start_elapsed(r0, e)
        ]));
    }

    let cards: Vec<Value> = (0..CARD_KINDS as u8)
        .map(|k| json!([k, card_element(k), i64::from(card_has_effect(k))]))
        .collect();

    let mut prng = Vec::new();
    for (seed, stream) in [(1u32, 1u32), (1, 2), (1, 3), (0, 0), (42, 1), (u32::MAX, 2)] {
        let mut x = Xoshiro128::new(seed, stream);
        let mut row = vec![i64::from(seed), i64::from(stream)];
        row.extend((0..8).map(|_| i64::from(x.next_u32())));
        prng.push(json!(row));
    }
    let mut bounded = Vec::new();
    for (seed, stream, n) in [
        (1u32, 2u32, 8u32),
        (1, 1, 20),
        (7, 2, 84_001),
        (9, 3, 1_201),
        (3, 3, 1),
    ] {
        let mut x = Xoshiro128::new(seed, stream);
        let mut row = vec![i64::from(seed), i64::from(stream), i64::from(n)];
        row.extend((0..8).map(|_| i64::from(x.below(n))));
        bounded.push(json!(row));
    }

    let mut plan_counts = Vec::new();
    let mut plan_events = Vec::new();
    let mut buf = vec![
        DistractionEvent::default();
        distraction_capacity(DISTRACTION_REAL, DISTRACTION_MAX_MS)
    ];
    let mut plans: Vec<(u32, i32, i64)> = Vec::new();
    for seed in [1u32, 42, 20_261_204] {
        for level in [DISTRACTION_LOW, DISTRACTION_MEDIUM, DISTRACTION_REAL] {
            plans.push((seed, level, 180_000));
        }
    }
    plans.extend([
        (7, DISTRACTION_REAL, 900_000),
        (5, DISTRACTION_OFF, 180_000),
        (9, 4, 60_000),
        (11, DISTRACTION_MEDIUM, 60_000),
        // Sizing is bounded before any buffer (empty plans).
        (1, DISTRACTION_MEDIUM, i64::MAX),
        (1, DISTRACTION_REAL, DISTRACTION_MAX_MS + 1),
        (1, DISTRACTION_MEDIUM, 0),
        (1, DISTRACTION_MEDIUM, -1),
        (1, DISTRACTION_MEDIUM, i64::MIN),
        (1, DISTRACTION_OFF, i64::MAX),
        (1, 9, DISTRACTION_MAX_MS + 1),
        (13, 9, 1),
    ]);
    for (pid, &(seed, level, len)) in plans.iter().enumerate() {
        let n = distraction_plan(seed, level, len, &mut buf)
            .map_err(|c| format!("plan capacity {c}"))?;
        let mut k = [0i64; 3];
        for ev in &buf[..n] {
            if let Some(c) = k.get_mut(ev.kind as usize) {
                *c += 1;
            }
        }
        plan_counts.push(json!([
            pid,
            seed,
            level,
            len,
            distraction_capacity(level, len),
            n,
            k[0],
            k[1],
            k[2]
        ]));
        // Every event of the 3-minute plans; the 15-minute one is pinned by counts
        // and its first and last events.
        for (i, ev) in buf[..n].iter().enumerate() {
            if len <= 180_000 || i < 8 || i + 8 >= n {
                plan_events.push(json!([
                    pid,
                    i,
                    ev.kind,
                    ev.at_ms,
                    ev.dur_ms,
                    ev.x_pct,
                    ev.y_pct,
                    ev.size,
                    ev.hue,
                    ev.amp_permille
                ]));
            }
        }
    }

    Ok(json!({
        "constants": CONSTANTS.to_vec(),
        "configs_columns": ["seed", "minutes", "cooldown", "window_start_cs", "window_end_cs"],
        "configs": configs,
        "steps_columns": ["session", "op (0 poll(a), 1 tap(slot a, at b), 2 state)", "a", "b", "out (EVENT_LEN or STATE_LEN)"],
        "steps": steps,
        "reports_columns": ["session", "report (REPORT_LEN)", "histogram (HIST_LEN)"],
        "reports": reports,
        "far_off_columns": ["report (REPORT_LEN)", "far_off"],
        "far_off": far_off_rows,
        "recommend_columns": ["report (REPORT_LEN)", "calibration_ms", "highway_on", "highway_approach_ms", "distraction", "count", "out (MAX_RECOMMENDATIONS x RECO_LEN, zero padded)"],
        "recommend": recommend_rows,
        "sanitize_columns": ["minutes", "start_cs", "end_cs", "out (SANITIZED_LEN)"],
        "sanitize": sanitize,
        "remaining_columns": ["r0", "elapsed", "remaining", "battle_start_elapsed"],
        "remaining": remaining,
        "cards_columns": ["kind", "element", "effect"],
        "cards": cards,
        "prng_columns": ["seed", "stream", "next_u32 x 8"],
        "prng": prng,
        "bounded_columns": ["seed", "stream", "n", "below(n) x 8"],
        "bounded": bounded,
        "plan_counts_columns": ["plan", "seed", "level", "session_ms", "capacity", "count", "flash", "fx", "shake"],
        "plan_counts": plan_counts,
        "plan_events_columns": ["plan", "index", "kind", "at_ms", "dur_ms", "x_pct", "y_pct", "size", "hue", "amp_permille"],
        "plan_events": plan_events,
    }))
}
