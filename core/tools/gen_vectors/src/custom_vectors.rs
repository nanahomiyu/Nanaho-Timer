//! `core/vectors/custom.json`: the customisation rules (docs/core-contracts.md
//! sections 6, 11-13) - six offsets, appearance, overlay position, rhythm aids.

use nanaho_core as core;
use nanaho_core::rhythm::*;
use serde_json::{json, Value};

/// 2026-04-08T20:00:00Z: the battle every rhythm row runs against.
pub const BATTLE_START: i64 = 1_775_678_400_000;
const END: i64 = BATTLE_START + 900_000;
const PREP_START: i64 = BATTLE_START - 180_000;

fn packed(fields: &[(usize, i32)], targets: &[i32]) -> Vec<i32> {
    let mut p = RhythmConfig::default().to_packed();
    for (i, v) in fields {
        p[*i] = *v;
    }
    p[CFG_TARGET_COUNT] = targets.len() as i32;
    for (i, t) in targets.iter().enumerate() {
        p[CFG_TARGETS + i] = *t;
    }
    p.to_vec()
}

const ALL: i32 = AID_MASK;

/// The configs every plan row refers to by index (sanitized).
fn configs() -> Vec<RhythmConfig> {
    let raw: Vec<Vec<i32>> = vec![
        // 0: the default (Window Accent, every second, :90-:80).
        packed(&[], &[]),
        // 1: every aid and the approach circle.
        packed(&[(CFG_AIDS, ALL), (CFG_RING, 1)], &[]),
        // 2: highway alone, slowest approach (four copies), right bar, lane above.
        packed(
            &[
                (CFG_AIDS, AID_HIGHWAY),
                (CFG_HIGHWAY_APPROACH_MS, 1_500),
                (CFG_HIGHWAY_SIDE, SIDE_RIGHT),
                (CFG_HIGHWAY_LANE, LANE_ABOVE),
                (CFG_HIGHWAY_SHAPE, SHAPE_STAR),
            ],
            &[],
        ),
        // 3: brackets, fastest approach, with the accent.
        packed(
            &[
                (CFG_AIDS, AID_BRACKETS | AID_ACCENT),
                (CFG_BRACKETS_APPROACH_MS, 250),
            ],
            &[],
        ),
        // 4: bounce + pulse together (shared contact), short fall, ring on.
        packed(
            &[
                (CFG_AIDS, AID_BOUNCE | AID_PULSE),
                (CFG_BOUNCE_FALL_MS, 250),
                (CFG_RING, 1),
                (CFG_RING_APPROACH_MS, 1_500),
            ],
            &[],
        ),
        // 5: pulse with no hold and no fade.
        packed(
            &[
                (CFG_AIDS, AID_PULSE),
                (CFG_PULSE_HOLD_MS, 0),
                (CFG_PULSE_FADE_MS, 0),
            ],
            &[],
        ),
        // 6: targets only, every aid.
        packed(
            &[(CFG_AIDS, ALL), (CFG_WHEN, WHEN_TARGETS), (CFG_RING, 1)],
            &[100, 56, 2],
        ),
        // 7: every second plus an emphasised target.
        packed(
            &[
                (CFG_AIDS, AID_BOUNCE | AID_PULSE | AID_ACCENT),
                (CFG_RING, 1),
            ],
            &[60],
        ),
        // 8: a window crossing into the next second (:05-:95), accent + brackets.
        packed(
            &[
                (CFG_AIDS, AID_ACCENT | AID_BRACKETS),
                (CFG_WINDOW_START_CS, 5),
                (CFG_WINDOW_END_CS, 95),
            ],
            &[],
        ),
        // 9: :00-:90, accent ready 0, no light bar, box style, highway disc.
        packed(
            &[
                (CFG_AIDS, AID_ACCENT | AID_HIGHWAY),
                (CFG_WINDOW_START_CS, 0),
                (CFG_WINDOW_END_CS, 90),
                (CFG_ACCENT_READY_MS, 0),
                (CFG_ACCENT_LIGHT_BAR, 0),
                (CFG_ACCENT_STYLE, ACCENT_BOX),
                (CFG_HIGHWAY_SHAPE, SHAPE_DISC),
            ],
            &[],
        ),
        // 10: every moving aid with allow-motion (reduced motion keeps them).
        packed(
            &[
                (CFG_AIDS, AID_MOVING),
                (CFG_ALLOW_MOTION, 1),
                (CFG_WINDOW_START_CS, 50),
                (CFG_WINDOW_END_CS, 40),
            ],
            &[],
        ),
        // 11: a target in the last seconds and one at the battle start edge.
        packed(
            &[(CFG_AIDS, AID_PULSE | AID_BOUNCE), (CFG_WHEN, WHEN_TARGETS)],
            &[899, 1],
        ),
        // 12: bounce alone (the "next motion" rows of cue_wide), ready lead set.
        packed(&[(CFG_AIDS, AID_BOUNCE), (CFG_ACCENT_READY_MS, 300)], &[]),
        // 13: the accent with a ready lead: the outline before every window.
        packed(&[(CFG_ACCENT_READY_MS, 300)], &[]),
        // 14: an 800 ms window with a 500 ms lead, which the 200 ms gap caps.
        packed(&[(CFG_WINDOW_END_CS, 10), (CFG_ACCENT_READY_MS, 500)], &[]),
        // 15: the widest window extends past both ends of a short approach.
        packed(
            &[
                (CFG_AIDS, AID_HIGHWAY),
                (CFG_WINDOW_START_CS, 0),
                (CFG_WINDOW_END_CS, 1),
                (CFG_HIGHWAY_APPROACH_MS, 300),
            ],
            &[],
        ),
    ];
    raw.iter().map(|p| RhythmConfig::from_packed(p)).collect()
}

/// Where each config's interesting motion happens: a contact (display ms).
fn anchor(cfg: &RhythmConfig) -> i64 {
    let w = cfg.window();
    let t = match cfg.targets().first() {
        Some(t) if cfg.get(CFG_WHEN) == WHEN_TARGETS => i64::from(*t),
        _ => 60,
    };
    END - t * 1000 - i64::from(w.centre_ms)
}

fn sanitize_rows() -> Vec<Value> {
    let v1_default = vec![
        0, 0, 90, 100, 4, 1000, 60, 0, 400, 0, 60, 0, 300, 50, 150, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    ];
    let mut v1_full = vec![
        15, 2, 95, 160, 3, 400, 80, 30, 300, 2, 30, 1, 250, 80, 200, 3, 120, 59, 7,
    ];
    v1_full.resize(RHYTHM_V1_CONFIG_LEN, 0);
    let mut v1_wild = vec![i32::MAX; RHYTHM_V1_CONFIG_LEN];
    v1_wild[0] = -1;
    let mut v2_wild = vec![i32::MIN; RHYTHM_CONFIG_LEN];
    v2_wild[CFG_VERSION] = RHYTHM_CONFIG_VERSION;
    let mut v2_odd = packed(
        &[
            (CFG_AIDS, 0x7FFF),
            (CFG_WHEN, 7),
            (CFG_WINDOW_START_CS, 120),
            (CFG_WINDOW_END_CS, 120),
            (CFG_CUE_FPS, 45),
            (CFG_ALLOW_MOTION, 3),
            (CFG_TARGET_RGB, 0x1_000_000),
            (CFG_ACCENT_OPACITY, 7),
            (CFG_ACCENT_SIZE, 263),
            (CFG_ACCENT_STYLE, 9),
            (CFG_ACCENT_READY_MS, 125),
            (CFG_HIGHWAY_APPROACH_MS, 777),
            (CFG_HIGHWAY_SHAPE, SHAPE_COUNT),
            (CFG_BOUNCE_FALL_MS, 262),
            (CFG_PULSE_HOLD_MS, 205),
            (CFG_RING_START, 149),
        ],
        &[],
    );
    v2_odd[CFG_TARGET_COUNT] = 12;
    for (i, t) in [56, 56, 900, 0, -3, 899, 100, 2].iter().enumerate() {
        v2_odd[CFG_TARGETS + i] = *t;
    }
    // Only an exact-length array is v2 (aids 0 kept only at 51).
    let mut v2_off = packed(&[(CFG_AIDS, 0)], &[]);
    let v2_off_short = v2_off[..RHYTHM_CONFIG_LEN - 1].to_vec();
    let v2_off_exact = v2_off.clone();
    v2_off.push(0);
    // Each v1 aid bit alone, armed mode 1, "both" mode 2 (targets
    // 100 and 56 kept).
    let v1 = |cues: i32, mode: i32| {
        let mut v = vec![
            cues, mode, 90, 100, 4, 1000, 60, 0, 400, 0, 60, 0, 300, 50, 150, 2, 100, 56,
        ];
        v.resize(RHYTHM_V1_CONFIG_LEN, 0);
        v
    };
    let inputs: Vec<Vec<i32>> = vec![
        vec![2, 0],
        v2_off_short,
        v2_off_exact,
        v2_off,
        v1(1, 0),
        v1(2, 0),
        v1(4, 0),
        v1(8, 0),
        v1(8, 1),
        v1(8, 2),
        vec![],
        vec![RHYTHM_CONFIG_VERSION],
        vec![31],
        v1_default,
        v1_full,
        v1_wild,
        vec![1, 1, 0, 0],
        v2_wild,
        v2_odd,
        packed(&[(CFG_VERSION, 3)], &[]),
        packed(
            &[
                (CFG_CUE_FPS, CUE_FPS_DISPLAY),
                (CFG_WINDOW_START_CS, 5),
                (CFG_WINDOW_END_CS, 95),
            ],
            &[],
        ),
    ];
    inputs
        .iter()
        .map(|p| {
            let c = RhythmConfig::from_packed(p);
            let w = c.window();
            json!({"in": p, "out": c.to_packed().to_vec(),
                   "window": w.flat().to_vec()})
        })
        .collect()
}

fn cfg_names() -> Value {
    let slots: [(&str, usize); 44] = [
        ("VERSION", CFG_VERSION),
        ("AIDS", CFG_AIDS),
        ("WHEN", CFG_WHEN),
        ("WINDOW_START_CS", CFG_WINDOW_START_CS),
        ("WINDOW_END_CS", CFG_WINDOW_END_CS),
        ("CUE_FPS", CFG_CUE_FPS),
        ("ALLOW_MOTION", CFG_ALLOW_MOTION),
        ("TARGET_RGB", CFG_TARGET_RGB),
        ("ACCENT_RGB", CFG_ACCENT_RGB),
        ("ACCENT_OPACITY", CFG_ACCENT_OPACITY),
        ("ACCENT_SIZE", CFG_ACCENT_SIZE),
        ("ACCENT_STYLE", CFG_ACCENT_STYLE),
        ("ACCENT_READY_MS", CFG_ACCENT_READY_MS),
        ("ACCENT_LIGHT_BAR", CFG_ACCENT_LIGHT_BAR),
        ("HIGHWAY_RGB", CFG_HIGHWAY_RGB),
        ("HIGHWAY_OPACITY", CFG_HIGHWAY_OPACITY),
        ("HIGHWAY_SIZE", CFG_HIGHWAY_SIZE),
        ("HIGHWAY_APPROACH_MS", CFG_HIGHWAY_APPROACH_MS),
        ("HIGHWAY_SHAPE", CFG_HIGHWAY_SHAPE),
        ("HIGHWAY_SIDE", CFG_HIGHWAY_SIDE),
        ("HIGHWAY_LANE", CFG_HIGHWAY_LANE),
        ("HIGHWAY_ZONE", CFG_HIGHWAY_ZONE),
        ("BRACKETS_RGB", CFG_BRACKETS_RGB),
        ("BRACKETS_OPACITY", CFG_BRACKETS_OPACITY),
        ("BRACKETS_SIZE", CFG_BRACKETS_SIZE),
        ("BRACKETS_APPROACH_MS", CFG_BRACKETS_APPROACH_MS),
        ("BRACKETS_TRAVEL", CFG_BRACKETS_TRAVEL),
        ("BOUNCE_RGB", CFG_BOUNCE_RGB),
        ("BOUNCE_OPACITY", CFG_BOUNCE_OPACITY),
        ("BOUNCE_SIZE", CFG_BOUNCE_SIZE),
        ("BOUNCE_FALL_MS", CFG_BOUNCE_FALL_MS),
        ("PULSE_RGB", CFG_PULSE_RGB),
        ("PULSE_OPACITY", CFG_PULSE_OPACITY),
        ("PULSE_SIZE", CFG_PULSE_SIZE),
        ("PULSE_HOLD_MS", CFG_PULSE_HOLD_MS),
        ("PULSE_FADE_MS", CFG_PULSE_FADE_MS),
        ("RING", CFG_RING),
        ("RING_APPROACH_MS", CFG_RING_APPROACH_MS),
        ("RING_RGB", CFG_RING_RGB),
        ("RING_OPACITY", CFG_RING_OPACITY),
        ("RING_WIDTH", CFG_RING_WIDTH),
        ("RING_START", CFG_RING_START),
        ("TARGET_COUNT", CFG_TARGET_COUNT),
        ("TARGETS", CFG_TARGETS),
    ];
    Value::Object(
        slots
            .iter()
            .map(|(k, v)| (k.to_string(), json!(v)))
            .collect(),
    )
}

/// Every packed-layout index and code the hosts mirror, by name.
fn names() -> Value {
    json!({
        "AID": {"ACCENT": AID_ACCENT, "HIGHWAY": AID_HIGHWAY, "BRACKETS": AID_BRACKETS,
                "BOUNCE": AID_BOUNCE, "PULSE": AID_PULSE, "MASK": AID_MASK, "MOVING": AID_MOVING},
        "WHEN": {"EVERY_SECOND": WHEN_EVERY_SECOND, "TARGETS": WHEN_TARGETS},
        "ACCENT": {"UNDERLINE": ACCENT_UNDERLINE, "BOX": ACCENT_BOX, "DIGITS": ACCENT_DIGITS},
        "SHAPE": {"CAPSULE": SHAPE_CAPSULE, "BAR": SHAPE_BAR, "DISC": SHAPE_DISC,
                  "RING": SHAPE_RING, "DIAMOND": SHAPE_DIAMOND, "CHEVRON": SHAPE_CHEVRON,
                  "STAR": SHAPE_STAR, "COUNT": SHAPE_COUNT},
        "SIDE": {"LEFT": SIDE_LEFT, "RIGHT": SIDE_RIGHT},
        "LANE": {"BELOW": LANE_BELOW, "ABOVE": LANE_ABOVE},
        "CUE_FPS": {"DISPLAY": CUE_FPS_DISPLAY, "DEFAULT": CUE_FPS_DEFAULT,
                    "PRESETS": CUE_FPS_PRESETS},
        "ENV": {"REDUCED_MOTION": ENV_REDUCED_MOTION, "SYNC_VOID": ENV_SYNC_VOID},
        "EL": {"ACCENT": EL_ACCENT, "READY": EL_READY, "NOTE": EL_NOTE, "BRACKET": EL_BRACKET,
               "BRACKET_FLASH": EL_BRACKET_FLASH, "DOT": EL_DOT, "FLOOR_FLASH": EL_FLOOR_FLASH,
               "PIP": EL_PIP, "RING": EL_RING, "COUNT": EL_COUNT},
        "PROP": {"OPACITY": PROP_OPACITY, "TX": PROP_TX, "TY": PROP_TY, "SCALE": PROP_SCALE},
        "EASE": {"LINEAR": EASE_LINEAR, "STEP": EASE_STEP, "QUAD_IN": EASE_QUAD_IN,
                 "QUAD_OUT": EASE_QUAD_OUT},
        "PLAN": {"REDUCED": PLAN_REDUCED, "SYNC_VOID": PLAN_SYNC_VOID},
        "SEG": {"EMPH": SEG_EMPH},
        "KIND": {"FIXED": KIND_FIXED, "RANGE": KIND_RANGE, "CHOICE": KIND_CHOICE,
                 "RGB": KIND_RGB, "MASK": KIND_MASK, "FPS": KIND_FPS, "WINDOW": KIND_WINDOW},
        "TARGET_ERR": {"EMPTY": TARGET_ERR_EMPTY, "FORMAT": TARGET_ERR_FORMAT,
                       "SECONDS": TARGET_ERR_SECONDS, "RANGE": TARGET_ERR_RANGE,
                       "DUPLICATE": TARGET_ERR_DUPLICATE, "FULL": TARGET_ERR_FULL},
        "CFG": cfg_names(),
        "SURFACE": {"OVERLAY": 0, "FULLSCREEN": 1, "PIP": 2},
        "OFFSET_LAYOUT": {"AUTO": core::OFFSET_LAYOUT_AUTO, "BELOW": core::OFFSET_LAYOUT_BELOW,
                          "SIDES": core::OFFSET_LAYOUT_SIDES},
        "OFFSET_TAGS": {"OFF": core::OFFSET_TAGS_OFF, "ON": core::OFFSET_TAGS_ON},
    })
}

fn flat_plan(t: i64, c: &RhythmConfig, env: i32) -> Vec<i32> {
    let plan = cue_plan(t, BATTLE_START, c, env);
    let mut out = vec![0i32; PLAN_FLAT_LEN];
    let n = plan.write_flat(&mut out);
    out.truncate(n);
    out
}

fn sample(plan_t: i64, c: &RhythmConfig, env: i32, t: i64) -> Vec<i32> {
    let plan = cue_plan(plan_t, BATTLE_START, c, env);
    let n = plan.segments().len() * MAX_COPIES;
    cue_sample(&plan, t)[..n].to_vec()
}

/// Plan, sample and motion rows for every config.
fn rhythm_rows(cfgs: &[RhythmConfig]) -> (Vec<Value>, Vec<Value>, Vec<Value>) {
    let (mut plans, mut samples, mut motion) = (Vec::new(), Vec::new(), Vec::new());
    for (index, c) in cfgs.iter().enumerate() {
        let a = anchor(c);
        let envs: &[i32] = if index == 1 || index == 10 {
            &[0, ENV_REDUCED_MOTION, ENV_SYNC_VOID]
        } else {
            &[0]
        };
        for env in envs.iter().copied() {
            let mut plan_ts = vec![
                PREP_START - 1,
                PREP_START,
                PREP_START + 1,
                a - 1_500,
                BATTLE_START - 700,
                END - 1_200,
                END - 1,
                END,
            ];
            if index == 6 || index == 11 {
                plan_ts.extend([a - 2_600, a - 2_000 - 1_500, a + 600]);
            }
            for pt in plan_ts.iter().copied() {
                let mut row = vec![json!(index), json!(env), json!(pt)];
                row.extend(flat_plan(pt, c, env).into_iter().map(|v| json!(v)));
                plans.push(Value::Array(row));
            }
            // Samples and motion gates over 2.3 s of one held plan.
            for pt in [a - 1_500, BATTLE_START - 700] {
                let plan = cue_plan(pt, BATTLE_START, c, env);
                let until = plan.valid_until_ms().unwrap_or(i64::MAX);
                let stop = pt.saturating_add(2_300).min(until);
                let mut ts: Vec<i64> = (pt..stop).step_by(23).collect();
                ts.extend([a - 1, a, a + 1]);
                ts.retain(|t| *t >= pt && *t < until);
                for t in ts {
                    let mut row = vec![json!(index), json!(env), json!(pt), json!(t)];
                    row.extend(sample(pt, c, env, t).into_iter().map(|v| json!(v)));
                    samples.push(Value::Array(row));
                    motion.push(json!([
                        index,
                        env,
                        pt,
                        t,
                        cue_moving(&plan, t),
                        cue_next_motion(&plan, t)
                    ]));
                }
            }
        }
    }
    (plans, samples, motion)
}

/// Plans against other battle starts: a finite
/// deadline past `i32::MAX` ms, battles next to `i64::MIN` / `i64::MAX` (the
/// flat plan is relative to `t`, so it equals the same plan near
/// `BATTLE_START`), and a next motion at -1 ms. `battle_start`, `plan_t` and
/// `t` are decimal strings (most are not exact in a JS number); `next` is
/// `next - t` (null = nothing moves later).
fn wide_rows(cfgs: &[RhythmConfig]) -> (Vec<Value>, Vec<Value>, Vec<Value>) {
    let (mut plans, mut samples, mut motion) = (Vec::new(), Vec::new(), Vec::new());
    let s = |v: i64| json!(v.to_string());
    // (config, battle_start, plan instants)
    let cases: Vec<(usize, i64, Vec<i64>)> = vec![
        (0, 2_147_663_647, vec![0, 2_147_483_646, 2_147_483_647]),
        (0, 9_000_000_000, vec![0]),
        (12, 249, vec![-2, -179_751, 650_249]),
        (1, i64::MIN + 100_000, vec![i64::MIN, i64::MIN + 99_000]),
        (0, i64::MIN + 180_000, vec![i64::MIN, i64::MIN + 1_079_999]),
        (
            13,
            i64::MIN + 1,
            vec![i64::MIN, i64::MIN + 899_999, i64::MIN + 900_001],
        ),
        (
            1,
            i64::MAX - 1,
            vec![i64::MAX - 1_000, i64::MAX - 180_000, i64::MAX],
        ),
        (
            6,
            i64::MAX - 100_000,
            vec![i64::MAX - 100_000 - 900_000 + 100_000],
        ),
        (0, i64::MAX, vec![i64::MIN, i64::MIN + 1]),
        (0, i64::MIN, vec![i64::MAX]),
    ];
    for (index, start, ts) in cases {
        let c = &cfgs[index];
        for pt in ts {
            let plan = cue_plan(pt, start, c, 0);
            let mut out = vec![0i32; PLAN_FLAT_LEN];
            let n = plan.write_flat(&mut out);
            let mut row = vec![json!(index), json!(0), s(start), s(pt)];
            row.extend(out[..n].iter().map(|v| json!(v)));
            plans.push(Value::Array(row));
            for dt in [0i64, 1, 150, 407, 999] {
                let Some(t) = pt.checked_add(dt) else {
                    continue;
                };
                let mut row = vec![json!(index), json!(0), s(start), s(pt), s(t)];
                let k = plan.segments().len() * MAX_COPIES;
                row.extend(cue_sample(&plan, t)[..k].iter().map(|v| json!(v)));
                samples.push(Value::Array(row));
                let next = cue_next_motion(&plan, t)
                    .map(|n| i64::try_from(i128::from(n) - i128::from(t)).unwrap_or(i64::MAX));
                motion.push(json!([
                    index,
                    0,
                    s(start),
                    s(pt),
                    s(t),
                    cue_moving(&plan, t),
                    next
                ]));
            }
        }
    }
    (plans, samples, motion)
}

fn target_rows() -> (Vec<Value>, Vec<Value>) {
    let texts = [
        "00:56", "0:56", "01:40", "1:40", "14:59", "15:00", "00:00", "00:01", " 02:05 ", "02：05",
        "56", "120", "", "   ", "xx", "0:56.5", "1:60", "1:5", "001:40", "1:40:00", "-0:56",
        "+0:56", "1 :40", ":40", "1:", "１:40", "99:59", "00:60",
    ];
    let parse: Vec<Value> = texts
        .iter()
        .map(|t| json!([t, parse_target(t.as_bytes())]))
        .collect();
    let full: Vec<i32> = vec![800, 700, 600, 500, 400, 300, 200, 100];
    let add: Vec<Value> = [
        (vec![], 56),
        (vec![56], 56),
        (vec![100, 56], 60),
        (full.clone(), 50),
        (full.clone(), 800),
        (vec![], 0),
        (vec![], 900),
        (vec![], 899),
        (vec![], TARGET_ERR_FORMAT),
    ]
    .iter()
    .map(|(e, s)| json!([e, s, target_add_check(e, *s)]))
    .collect();
    (parse, add)
}

fn window_rows() -> Vec<Value> {
    let pairs = [
        (90, 80),
        (95, 85),
        (0, 90),
        (95, 80),
        (50, 40),
        (5, 95),
        (3, 0),
        (2, 0),
        (99, 0),
        (90, 90),
        (90, 91),
        (-1, 80),
        (100, 80),
        (i32::MIN, i32::MAX),
        (10, 7),
        (1, 98),
    ];
    pairs
        .iter()
        .map(|(s, e)| {
            let mut row = vec![json!(s), json!(e)];
            row.extend(window_geometry(*s, *e).flat().iter().map(|v| json!(v)));
            Value::Array(row)
        })
        .collect()
}

pub fn build_custom() -> Result<Value, String> {
    // Six offsets through the per-frame call.
    let offsets6 = [1_000i64, 2_000, 5_000, 8_000, 10_000, 59_000];
    let offset_rows: Vec<Value> = [1i64, 59_995, 180_000, 299_999, 900_004, 905_000]
        .iter()
        .map(|d| {
            let now = BATTLE_START - 180_000 + d;
            let f = core::render_frame(now, BATTLE_START, true, &offsets6);
            json!([now, f.text.as_str(), f.offset_seconds[..6].to_vec()])
        })
        .collect();

    let fonts: Vec<Value> = core::TIMER_FONT_IDS
        .iter()
        .copied()
        .chain([
            "",
            "Inter",
            "gsf",
            "timer-seg7",
            " seg7 ",
            "flex\t",
            "comic",
            "INTER",
        ])
        .map(|id| json!([id, core::timer_font_index(id)]))
        .collect();

    let rgba_in = [
        -2i64,
        -1,
        0,
        0xFF,
        0x1234_5600,
        0xFFFF_FFFF,
        0x1_0000_0000,
        i64::MAX,
        i64::MIN,
    ];
    let rgba: Vec<Value> = rgba_in
        .iter()
        .map(|v| json!([v, core::sanitize_rgba(*v), core::sanitize_ground_rgba(*v)]))
        .collect();
    let opacity: Vec<Value> = [-1i64, 0, 44, 45, 100, 101, i64::MIN]
        .iter()
        .map(|v| {
            json!([
                v,
                core::sanitize_opacity_pct(*v),
                core::digit_outline(core::sanitize_opacity_pct(*v))
            ])
        })
        .collect();

    // Host looks: Windows, Android, macOS (82 %), iOS PiP.
    let hosts: [(u32, u32, u8); 4] = [
        (0xF8FB_FFFF, 0x0F14_1FFF, 100),
        (0xF8FB_FFFF, 0x0B0E_15FF, 100),
        (0xFFFF_FFFF, 0x0000_00FF, 82),
        (0xFFFF_FFFF, 0x0000_00FF, 100),
    ];
    let stored: [(u8, i64, i64, i64); 8] = [
        (0, -1, -1, -1),
        (7, 0xF7ED_6CFF, 0x0000_00FF, 44),
        (3, 0x0B1C_45FF, 0xF8F8_FEFF, 45),
        (2, 0xFAFA_FE80, 0x1229_5500, 0),
        (9, -7, 0x1_0000_0000, 101),
        (1, 0x97DB_FFFF, -1, 92),
        (5, -1, 0xDCDC_F2FF, -1),
        (6, 0xF44F_62FF, 0x050A_1AFF, 100),
    ];
    let mut look = Vec::new();
    for surface in [0i64, 1, 2] {
        for h in hosts {
            for s in stored {
                let r = core::resolve_look(
                    core::Surface::from_code(surface),
                    core::StoredLook {
                        font: s.0,
                        digit_rgba: s.1,
                        ground_rgba: s.2,
                        opacity_pct: s.3,
                    },
                    core::HostLook {
                        digit_rgba: h.0,
                        ground_rgba: h.1,
                        opacity_pct: h.2,
                    },
                );
                look.push(json!([
                    surface,
                    s.0,
                    s.1,
                    s.2,
                    s.3,
                    h.0,
                    h.1,
                    h.2,
                    r.font,
                    r.digit_rgba,
                    r.ground_rgba,
                    r.opacity_pct,
                    r.outline,
                    r.contrast_x100
                ]));
            }
        }
    }
    let mut contrast = Vec::new();
    for d in core::DIGIT_PRESETS {
        for g in core::GROUND_PRESETS {
            contrast.push(json!([d, g, core::contrast_x100(d, g)]));
        }
    }
    for (a, b) in [
        (0x7676_76FFu32, 0xFFFF_FFFFu32),
        (0x0000_0000, 0xFFFF_FF00),
        (0x0101_01FF, 0x0202_02FF),
    ] {
        contrast.push(json!([a, b, core::contrast_x100(a, b)]));
    }
    let mut tags = Vec::new();
    for setting in [-1i64, 0, 1, 2, 3] {
        for count in [0i64, 1, 2, 3, 6] {
            for surface in [0i64, 1, 2] {
                tags.push(json!([
                    setting,
                    count,
                    surface,
                    core::sanitize_offset_tags(setting),
                    core::offset_tags_visible(setting, count, core::Surface::from_code(surface))
                ]));
            }
        }
    }
    let layout: Vec<Value> = [-1i64, 0, 1, 2, 3]
        .iter()
        .map(|v| json!([v, core::sanitize_offset_layout(*v)]))
        .collect();

    let mut position = Vec::new();
    for (area, bx) in [
        (1080i64, 400i64),
        (2400, 400),
        (1080, 1080),
        (300, 400),
        (1, 0),
    ] {
        for origin in [-50i64, 0, 1, 339, 340, 341, 680, 681, 2000, 9_999] {
            let f = core::position_from_px(origin, area, bx);
            position.push(json!([
                "from",
                origin,
                area,
                bx,
                f,
                core::clamp_axis_px(origin, area, bx)
            ]));
        }
        for fraction in [-2i64, -1, 0, 1, 4_999, 5_000, 5_001, 9_999, 10_000, 10_001] {
            position.push(json!([
                "to",
                fraction,
                area,
                bx,
                core::position_to_px(fraction, area, bx),
                core::sanitize_position_axis(fraction)
            ]));
        }
    }
    // Travel beyond the plain product (about 4.6e14 px): exact rounding
    // around half steps (the first is just above the 0 / 1 midpoint).
    for (origin, area, bx) in [
        (461_168_601_842_739i64, i64::MAX, 0i64),
        (461_168_601_842_738, i64::MAX, 0),
        (i64::MAX / 2, i64::MAX, 0),
        (i64::MAX - 1, i64::MAX, 0),
        (i64::MAX, i64::MAX, 0),
        (461_168_601_842_739, i64::MAX, 1_000),
    ] {
        position.push(json!([
            "from",
            origin,
            area,
            bx,
            core::position_from_px(origin, area, bx),
            core::clamp_axis_px(origin, area, bx)
        ]));
    }
    let pairs: Vec<Value> = [
        (5_000i64, 2_500i64),
        (-1, 3),
        (3, -1),
        (0, 10_000),
        (10_001, 0),
    ]
    .iter()
    .map(|(x, y)| {
        let (a, b) = core::sanitize_position(*x, *y);
        json!([x, y, a, b])
    })
    .collect();

    // Rhythm v2: plans, samples, motion gates, targets, windows.
    let cfgs = configs();
    let (plans, samples, motion) = rhythm_rows(&cfgs);
    let (wide_plans, wide_samples, wide_motion) = wide_rows(&cfgs);
    let (target_parse, target_add) = target_rows();

    let mut out = json!({
        "spec": "docs/core-contracts.md sections 6, 11-13",
        "generator": "core/tools/gen_vectors (regenerate: core/scripts/gen_vectors.sh)",
        "constants": {
            "MAX_OFFSETS": core::MAX_OFFSETS, "UNSET": core::UNSET,
            "TIMER_FONT_IDS": core::TIMER_FONT_IDS, "TIMER_FONT_DEFAULT": core::TIMER_FONT_DEFAULT,
            "OUTLINE_BELOW_OPACITY_PCT": core::OUTLINE_BELOW_OPACITY_PCT,
            "CONTRAST_LOW_X100": core::CONTRAST_LOW_X100,
            "DIGIT_PRESETS": core::DIGIT_PRESETS, "GROUND_PRESETS": core::GROUND_PRESETS,
            "POSITION_SCALE": core::POSITION_SCALE, "OVERLAY_LOCKED_DEFAULT": core::OVERLAY_LOCKED_DEFAULT,
            "RHYTHM_CONSTANTS": CONSTANTS,
            "RHYTHM_DEFAULT": RhythmConfig::default().to_packed().to_vec(),
            "RHYTHM_FIELD_SPECS": FIELD_SPECS.iter().map(|r| r.to_vec()).collect::<Vec<_>>(),
            "RHYTHM_WINDOW_PRESETS": WINDOW_PRESETS,
            "BATTLE_START": BATTLE_START,
        },
        "names": names(),
        "offsets6_battle_start": BATTLE_START,
        "offsets6_offsets": offsets6,
        "offsets6_columns": ["now", "cs", "offset_seconds"],
        "offsets6": offset_rows,
        "fonts_columns": ["id", "index"],
        "fonts": fonts,
        "rgba_columns": ["in", "rgba", "ground"],
        "rgba": rgba,
        "opacity_columns": ["in", "out", "outline"],
        "opacity": opacity,
        "look_columns": ["surface", "font", "digit", "ground", "opacity", "host_digit", "host_ground",
                         "host_opacity", "out_font", "out_digit", "out_ground", "out_opacity",
                         "out_outline", "out_contrast_x100"],
        "look": look,
        "contrast_columns": ["a", "b", "x100"],
        "contrast": contrast,
        "offset_tags_columns": ["setting", "count", "surface", "sanitized", "visible"],
        "offset_tags": tags,
        "offset_layout": layout,
        "position_columns": ["dir", "in", "area", "box", "out", "clamped_or_sanitized"],
        "position": position,
        "position_pairs": pairs,
        "rhythm_sanitize": sanitize_rows(),
        "rhythm_configs": cfgs.iter().map(|c| c.to_packed().to_vec()).collect::<Vec<_>>(),
        "cue_plan_columns": ["config", "env", "t", "flat..."],
        "cue_plan": plans,
        "cue_sample_columns": ["config", "env", "plan_t", "t", "values..."],
        "cue_sample": samples,
        "cue_motion_columns": ["config", "env", "plan_t", "t", "moving", "next (null = never)"],
        "cue_motion": motion,
        "target_parse_columns": ["text", "result"],
        "target_parse": target_parse,
        "target_add_columns": ["existing", "seconds", "result"],
        "target_add": target_add,
        "window_columns": ["start_cs", "end_cs", "out_start", "out_end", "width_ms", "centre_ms", "crosses"],
        "window": window_rows(),
    });
    let wide = [
        (
            "cue_wide_note",
            json!("battle_start / plan_t / t are decimal strings (i64); next = next motion - t"),
        ),
        (
            "cue_wide_plan_columns",
            json!(["config", "env", "battle_start", "plan_t", "flat..."]),
        ),
        ("cue_wide_plan", json!(wide_plans)),
        (
            "cue_wide_sample_columns",
            json!(["config", "env", "battle_start", "plan_t", "t", "values..."]),
        ),
        ("cue_wide_sample", json!(wide_samples)),
        (
            "cue_wide_motion_columns",
            json!([
                "config",
                "env",
                "battle_start",
                "plan_t",
                "t",
                "moving",
                "next - t (null = never)"
            ]),
        ),
        ("cue_wide_motion", json!(wide_motion)),
    ];
    if let Value::Object(map) = &mut out {
        for (k, v) in wide {
            map.insert(k.to_string(), v);
        }
    }
    Ok(out)
}
