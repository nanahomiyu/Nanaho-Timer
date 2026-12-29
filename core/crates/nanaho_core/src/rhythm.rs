//! Rhythm aids v2 (`docs/core-contracts.md` section 13).
//!
//! Cues are independent of the digits. The core describes them as **segments**:
//! keyframed values of one property of one drawn element (an opacity, a
//! translation in permille of the aid's own travel, a scale), with an origin on
//! the display clock, a period and an iteration count. A host with a compositor
//! hands each segment to it once (Web Animations, Core Animation) and wakes again
//! only at the plan's `valid_until_ms`; a host that draws frames itself samples
//! the same segments ([`cue_sample`]) at its own capped cue rate, only while
//! something moves ([`cue_moving`], [`cue_next_motion_ms`]). The digits keep the
//! section 9 frame grid untouched.
//!
//! Every cue lands on a **contact**: the centre of the team window of every
//! second, aligned to the battle's second grid. All math is on the display
//! clock (synced UTC plus the manual calibration lead), whole ms, integers
//! only, no allocation. Aids stay active across every phase and sync state
//! whenever at least one aid is turned on.
//!
//! Colours, sizes, opacities, shapes and sides are stored and sanitized here so
//! every host agrees on them, but they are presentation: the plan never depends
//! on them (segment values are levels and permille of host-measured geometry).

use crate::practice::sanitize_window;

// ------------------------------------------------------------------ config

/// Slot 0 of every v2 packed config.
pub const RHYTHM_CONFIG_VERSION: i32 = 2;
/// Only a packed config of exactly this length is migrated from v1.
pub const RHYTHM_V1_CONFIG_LEN: usize = 24;
/// Legacy target slots (kept for the packed layout, always cleared).
pub const MAX_TARGETS: usize = 8;

/// Aid bits (`CFG_AIDS`).
pub const AID_ACCENT: i32 = 1;
pub const AID_HIGHWAY: i32 = 2;
pub const AID_BRACKETS: i32 = 4;
pub const AID_BOUNCE: i32 = 8;
pub const AID_PULSE: i32 = 16;
pub const AID_MASK: i32 = 31;
/// The aids that move (replaced by Beat Pulse under reduced motion).
pub const AID_MOVING: i32 = AID_HIGHWAY | AID_BRACKETS | AID_BOUNCE;

/// `CFG_WHEN`, a legacy slot: always sanitized to every second.
pub const WHEN_EVERY_SECOND: i32 = 0;
pub const WHEN_TARGETS: i32 = 1;
/// `CFG_ACCENT_STYLE`.
pub const ACCENT_UNDERLINE: i32 = 0;
pub const ACCENT_BOX: i32 = 1;
pub const ACCENT_DIGITS: i32 = 2;
/// `CFG_HIGHWAY_SHAPE` (generic note shapes, no game art).
pub const SHAPE_CAPSULE: i32 = 0;
pub const SHAPE_BAR: i32 = 1;
pub const SHAPE_DISC: i32 = 2;
pub const SHAPE_RING: i32 = 3;
pub const SHAPE_DIAMOND: i32 = 4;
pub const SHAPE_CHEVRON: i32 = 5;
pub const SHAPE_STAR: i32 = 6;
pub const SHAPE_COUNT: i32 = 7;
/// `CFG_HIGHWAY_SIDE` (where the fixed judgement bar sits) and `CFG_HIGHWAY_LANE`.
pub const SIDE_LEFT: i32 = 0;
pub const SIDE_RIGHT: i32 = 1;
pub const LANE_BELOW: i32 = 0;
pub const LANE_ABOVE: i32 = 1;
/// `CFG_CUE_FPS`: the cap for moving cues (digits keep their own rate);
/// 0 = the display rate.
pub const CUE_FPS_DISPLAY: i32 = 0;
pub const CUE_FPS_PRESETS: [i32; 3] = [30, 60, CUE_FPS_DISPLAY];
pub const CUE_FPS_DEFAULT: i32 = 60;

pub const CFG_VERSION: usize = 0;
pub const CFG_AIDS: usize = 1;
pub const CFG_WHEN: usize = 2;
pub const CFG_WINDOW_START_CS: usize = 3;
pub const CFG_WINDOW_END_CS: usize = 4;
pub const CFG_CUE_FPS: usize = 5;
pub const CFG_ALLOW_MOTION: usize = 6;
pub const CFG_TARGET_RGB: usize = 7;
pub const CFG_ACCENT_RGB: usize = 8;
pub const CFG_ACCENT_OPACITY: usize = 9;
pub const CFG_ACCENT_SIZE: usize = 10;
pub const CFG_ACCENT_STYLE: usize = 11;
pub const CFG_ACCENT_READY_MS: usize = 12;
pub const CFG_ACCENT_LIGHT_BAR: usize = 13;
pub const CFG_HIGHWAY_RGB: usize = 14;
pub const CFG_HIGHWAY_OPACITY: usize = 15;
pub const CFG_HIGHWAY_SIZE: usize = 16;
pub const CFG_HIGHWAY_APPROACH_MS: usize = 17;
pub const CFG_HIGHWAY_SHAPE: usize = 18;
pub const CFG_HIGHWAY_SIDE: usize = 19;
pub const CFG_HIGHWAY_LANE: usize = 20;
pub const CFG_HIGHWAY_ZONE: usize = 21;
pub const CFG_BRACKETS_RGB: usize = 22;
pub const CFG_BRACKETS_OPACITY: usize = 23;
pub const CFG_BRACKETS_SIZE: usize = 24;
pub const CFG_BRACKETS_APPROACH_MS: usize = 25;
pub const CFG_BRACKETS_TRAVEL: usize = 26;
pub const CFG_BOUNCE_RGB: usize = 27;
pub const CFG_BOUNCE_OPACITY: usize = 28;
pub const CFG_BOUNCE_SIZE: usize = 29;
pub const CFG_BOUNCE_FALL_MS: usize = 30;
pub const CFG_PULSE_RGB: usize = 31;
pub const CFG_PULSE_OPACITY: usize = 32;
pub const CFG_PULSE_SIZE: usize = 33;
pub const CFG_PULSE_HOLD_MS: usize = 34;
pub const CFG_PULSE_FADE_MS: usize = 35;
pub const CFG_RING: usize = 36;
pub const CFG_RING_APPROACH_MS: usize = 37;
pub const CFG_RING_RGB: usize = 38;
pub const CFG_RING_OPACITY: usize = 39;
pub const CFG_RING_WIDTH: usize = 40;
pub const CFG_RING_START: usize = 41;
pub const CFG_TARGET_COUNT: usize = 42;
pub const CFG_TARGETS: usize = 43;
pub const RHYTHM_CONFIG_LEN: usize = CFG_TARGETS + MAX_TARGETS;

/// Field kinds of [`FIELD_SPECS`].
pub const KIND_FIXED: i32 = 0;
/// Clamped into `min..=max`, then snapped to `min + k * step` (half up).
pub const KIND_RANGE: i32 = 1;
/// One of `min..=max`, else the default.
pub const KIND_CHOICE: i32 = 2;
/// sRGB `0xRRGGBB`, else the default.
pub const KIND_RGB: i32 = 3;
/// Aid bits: unknown bits dropped.
pub const KIND_MASK: i32 = 4;
/// One of [`CUE_FPS_PRESETS`], else the default.
pub const KIND_FPS: i32 = 5;
/// `CFG_WINDOW_START_CS` / `CFG_WINDOW_END_CS`: both 0-99 and the width 30-990 ms
/// (the practice rule), else `:90`-`:80` together.
pub const KIND_WINDOW: i32 = 6;
pub const FIELD_SPEC_LEN: usize = 6;

/// `[slot, kind, min, max, step, default]` for every slot before the targets,
/// in slot order (hosts build their sliders and pickers from it).
pub const FIELD_SPECS: [[i32; FIELD_SPEC_LEN]; CFG_TARGET_COUNT] = [
    [0, KIND_FIXED, 2, 2, 0, RHYTHM_CONFIG_VERSION],
    [1, KIND_MASK, 0, AID_MASK, 0, AID_ACCENT],
    [2, KIND_FIXED, 0, 0, 0, WHEN_EVERY_SECOND],
    [3, KIND_WINDOW, 0, 99, 0, 90],
    [4, KIND_WINDOW, 0, 99, 0, 80],
    [5, KIND_FPS, 0, 60, 0, CUE_FPS_DEFAULT],
    [6, KIND_CHOICE, 0, 1, 0, 0],
    [7, KIND_RGB, 0, 0xFF_FFFF, 0, 0xFF_C857],
    [8, KIND_RGB, 0, 0xFF_FFFF, 0, 0x5B_8CFF],
    [9, KIND_RANGE, 20, 100, 5, 100],
    [10, KIND_RANGE, 50, 250, 10, 100],
    [11, KIND_CHOICE, 0, 2, 0, ACCENT_UNDERLINE],
    [12, KIND_RANGE, 0, 500, 50, 0],
    [13, KIND_CHOICE, 0, 1, 0, 1],
    [14, KIND_RGB, 0, 0xFF_FFFF, 0, 0xF4_F7FF],
    [15, KIND_RANGE, 20, 100, 5, 90],
    [16, KIND_RANGE, 50, 150, 10, 100],
    [17, KIND_RANGE, 300, 1500, 50, 700],
    [18, KIND_CHOICE, 0, SHAPE_COUNT - 1, 0, SHAPE_CAPSULE],
    [19, KIND_CHOICE, 0, 1, 0, SIDE_LEFT],
    [20, KIND_CHOICE, 0, 1, 0, LANE_BELOW],
    [21, KIND_CHOICE, 0, 1, 0, 1],
    [22, KIND_RGB, 0, 0xFF_FFFF, 0, 0xF4_F7FF],
    [23, KIND_RANGE, 20, 100, 5, 85],
    [24, KIND_RANGE, 50, 150, 10, 100],
    [25, KIND_RANGE, 250, 1500, 50, 500],
    [26, KIND_RANGE, 50, 200, 10, 100],
    [27, KIND_RGB, 0, 0xFF_FFFF, 0, 0xF4_F7FF],
    [28, KIND_RANGE, 20, 100, 5, 60],
    [29, KIND_RANGE, 50, 150, 10, 100],
    [30, KIND_RANGE, 250, 450, 25, 400],
    [31, KIND_RGB, 0, 0xFF_FFFF, 0, 0xF4_F7FF],
    [32, KIND_RANGE, 20, 100, 5, 60],
    [33, KIND_RANGE, 50, 150, 10, 100],
    [34, KIND_RANGE, 0, 200, 10, 50],
    [35, KIND_RANGE, 0, 500, 10, 150],
    [36, KIND_CHOICE, 0, 1, 0, 0],
    [37, KIND_RANGE, 300, 1500, 50, 600],
    [38, KIND_RGB, 0, 0xFF_FFFF, 0, 0xF4_F7FF],
    [39, KIND_RANGE, 20, 100, 5, 80],
    [40, KIND_RANGE, 50, 200, 10, 100],
    [41, KIND_RANGE, 150, 500, 10, 300],
];

/// Window presets offered by every setup screen (`[start_cs, end_cs]`).
pub const WINDOW_PRESETS: [[i32; 2]; 5] = [[90, 80], [95, 85], [0, 90], [95, 80], [50, 40]];

/// Sanitized rhythm config (the packed v2 form).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RhythmConfig {
    packed: [i32; RHYTHM_CONFIG_LEN],
}

impl Default for RhythmConfig {
    fn default() -> Self {
        let mut packed = [0i32; RHYTHM_CONFIG_LEN];
        for spec in FIELD_SPECS.iter() {
            set(&mut packed, slot_of(spec), spec_default(spec));
        }
        Self { packed }
    }
}

fn get(packed: &[i32], index: usize, default: i32) -> i32 {
    packed.get(index).copied().unwrap_or(default)
}

fn set(packed: &mut [i32], index: usize, value: i32) {
    if let Some(slot) = packed.get_mut(index) {
        *slot = value;
    }
}

fn slot_of(spec: &[i32; FIELD_SPEC_LEN]) -> usize {
    usize::try_from(spec.first().copied().unwrap_or(0)).unwrap_or(0)
}

fn spec_default(spec: &[i32; FIELD_SPEC_LEN]) -> i32 {
    spec.get(5).copied().unwrap_or(0)
}

fn sanitize_field(spec: &[i32; FIELD_SPEC_LEN], raw: Option<i32>) -> i32 {
    let kind = spec.get(1).copied().unwrap_or(KIND_FIXED);
    let min = spec.get(2).copied().unwrap_or(0);
    let max = spec.get(3).copied().unwrap_or(0);
    let step = spec.get(4).copied().unwrap_or(0);
    let default = spec_default(spec);
    let Some(v) = raw else {
        return default;
    };
    match kind {
        KIND_RANGE => {
            let c = i64::from(v.clamp(min, max));
            let lo = i64::from(min);
            let st = i64::from(step.max(1));
            let k = c
                .saturating_sub(lo)
                .saturating_mul(2)
                .saturating_add(st)
                .div_euclid(st.saturating_mul(2));
            let snapped = lo.saturating_add(k.saturating_mul(st)).min(i64::from(max));
            i32::try_from(snapped).unwrap_or(default)
        }
        KIND_CHOICE | KIND_RGB => {
            if (min..=max).contains(&v) {
                v
            } else {
                default
            }
        }
        KIND_MASK => v & AID_MASK,
        KIND_FPS => {
            if CUE_FPS_PRESETS.contains(&v) {
                v
            } else {
                default
            }
        }
        _ => default,
    }
}

/// Snap `v` into `lo..=hi` on `step` (half up) - the migration's own helper.
fn snap(v: i32, lo: i32, hi: i32, step: i32) -> i32 {
    let spec = [0, KIND_RANGE, lo, hi, step, lo];
    sanitize_field(&spec, Some(v))
}

impl RhythmConfig {
    /// Sanitizes a packed config. A packed config of exactly
    /// [`RHYTHM_V1_CONFIG_LEN`] items is a v1 config and is migrated
    /// ([`RhythmConfig::from_v1`]); a v2 config is exactly [`RHYTHM_CONFIG_LEN`]
    /// items with slot 0 = [`RHYTHM_CONFIG_VERSION`]; anything else (another
    /// length, another version, the empty slice) gives the defaults. Every
    /// field follows [`FIELD_SPECS`] and the window pair the practice window
    /// rule. Aids run every second, so the legacy "when" and target slots are
    /// always cleared to 0.
    pub fn from_packed(packed: &[i32]) -> Self {
        Self::from_packed_len(packed, packed.len())
    }

    /// [`RhythmConfig::from_packed`] for a host that copied only the first
    /// slots of a longer array (JNI, C: at most [`RHYTHM_CONFIG_LEN`] into a
    /// stack buffer): `head` is that copy, `total_len` the array's true length,
    /// which alone decides v1 / v2 / default. Slots past `head` take their
    /// defaults.
    pub fn from_packed_len(head: &[i32], total_len: usize) -> Self {
        if total_len == RHYTHM_V1_CONFIG_LEN {
            return Self::from_v1(head);
        }
        if total_len != RHYTHM_CONFIG_LEN || head.first().copied() != Some(RHYTHM_CONFIG_VERSION) {
            return Self::default();
        }
        let packed = head;
        let mut out = [0i32; RHYTHM_CONFIG_LEN];
        for spec in FIELD_SPECS.iter() {
            let slot = slot_of(spec);
            set(
                &mut out,
                slot,
                sanitize_field(spec, packed.get(slot).copied()),
            );
        }
        let (s, e) = sanitize_window(
            i64::from(get(packed, CFG_WINDOW_START_CS, 90)),
            i64::from(get(packed, CFG_WINDOW_END_CS, 80)),
        );
        set(
            &mut out,
            CFG_WINDOW_START_CS,
            i32::try_from(s).unwrap_or(90),
        );
        set(&mut out, CFG_WINDOW_END_CS, i32::try_from(e).unwrap_or(80));
        // Aids always run every second; legacy "when" / targets slots clear to 0.
        set(&mut out, CFG_WHEN, WHEN_EVERY_SECOND);
        set(&mut out, CFG_TARGET_COUNT, 0);
        Self { packed: out }
    }

    /// Migrates a packed v1 config. The 24 `i32` slots hold
    /// `cues, mode, window_start_cs, window_ms, lead_beats, lead_period_ms,
    /// opacity_pct, aid_offset_ms, fall_ms, rebound, motion_fps, allow_motion,
    /// ready_ms, pulse_hold_ms, pulse_fade_ms, target_count, targets[8]`.
    ///
    /// Kept: the aids (beat pulse, bounce dot, closing brackets; the removed
    /// sweep band becomes the note highway) with Window Accent always on, the
    /// window (start and width -> start and end), allow-motion, the bounce fall
    /// (clamped into 250-450) and the pulse hold / fade. Dropped (v2 defaults):
    /// opacity, aid offset, lead-in, rebound, motion fps and ready lead; the
    /// mode and the targets, since aids run every second. A v1 default config
    /// migrates to the v2 default exactly.
    pub fn from_v1(v1: &[i32]) -> Self {
        let cues = get(v1, 0, 0);
        let mut aids = AID_ACCENT;
        for (from, to) in [
            (1, AID_PULSE),
            (2, AID_BOUNCE),
            (4, AID_BRACKETS),
            (8, AID_HIGHWAY),
        ] {
            if cues & from != 0 {
                aids |= to;
            }
        }
        let start = get(v1, 2, 90).clamp(0, 99);
        let width = snap(get(v1, 3, 100), 50, 200, 10);
        let end = start.saturating_sub(width.div_euclid(10)).rem_euclid(100);
        let mut p = Self::default().packed;
        set(&mut p, CFG_AIDS, aids);
        set(&mut p, CFG_WINDOW_START_CS, start);
        set(&mut p, CFG_WINDOW_END_CS, end);
        set(&mut p, CFG_ALLOW_MOTION, i32::from(get(v1, 11, 0) != 0));
        set(&mut p, CFG_BOUNCE_FALL_MS, get(v1, 8, 400));
        set(&mut p, CFG_PULSE_HOLD_MS, get(v1, 13, 50));
        set(&mut p, CFG_PULSE_FADE_MS, get(v1, 14, 150));
        Self::from_packed(&p)
    }

    /// The packed form (sanitized; unused target slots 0).
    pub fn to_packed(&self) -> [i32; RHYTHM_CONFIG_LEN] {
        self.packed
    }

    /// One sanitized slot (0 outside the config).
    pub fn get(&self, slot: usize) -> i32 {
        get(&self.packed, slot, 0)
    }

    fn ms(&self, slot: usize) -> i64 {
        i64::from(self.get(slot))
    }

    /// The legacy target list: empty for every sanitized config.
    pub fn targets(&self) -> &[i32] {
        let n = usize::try_from(self.get(CFG_TARGET_COUNT)).unwrap_or(0);
        self.packed
            .get(CFG_TARGETS..CFG_TARGETS.saturating_add(n))
            .unwrap_or(&[])
    }

    /// The team window ([`window_geometry`] of the stored ends).
    pub fn window(&self) -> WindowGeometry {
        window_geometry(self.get(CFG_WINDOW_START_CS), self.get(CFG_WINDOW_END_CS))
    }
}

// ------------------------------------------------------------------ window

/// The team window of every second, in remaining-ms terms of the second `S`
/// that contains its start: it opens at `S * 1000 + start_cs * 10` and is
/// half-open, `centre - W/2 < remaining <= centre + W/2`, so the readout
/// (nearest centisecond) shows `:start` at its top edge and `:end` at its
/// bottom edge.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct WindowGeometry {
    pub start_cs: i32,
    pub end_cs: i32,
    /// `W = ((start - end) mod 100) * 10`, 30-990.
    pub width_ms: i32,
    /// `start * 10 - W / 2`: the centre within the second (850 for `:90-:80`;
    /// negative when the window crosses into the next second).
    pub centre_ms: i32,
    /// The window ends in the next second down (`:05 -> :95`).
    pub crosses: bool,
}

impl WindowGeometry {
    /// The FFI record (`WINDOW_LEN`).
    pub const fn flat(&self) -> [i32; WINDOW_LEN] {
        [
            self.start_cs,
            self.end_cs,
            self.width_ms,
            self.centre_ms,
            self.crosses as i32,
        ]
    }
}

/// Window geometry of a (sanitized) window pair.
///
/// `:00` as the window start is the top edge of the called second (1000 ms,
/// e.g. `00:57:00` down to `00:56:90` for a call of `56` with `:00-:90`),
/// continuous with `:99` (`990 ms`).
pub fn window_geometry(start_cs: i32, end_cs: i32) -> WindowGeometry {
    let (s, e) = sanitize_window(i64::from(start_cs), i64::from(end_cs));
    let s = i32::try_from(s).unwrap_or(90);
    let e = i32::try_from(e).unwrap_or(80);
    let width = s.saturating_sub(e).rem_euclid(100).saturating_mul(10);
    let start_ms = if s == 0 { 1_000 } else { s.saturating_mul(10) };
    let centre = start_ms.saturating_sub(width.div_euclid(2));
    WindowGeometry {
        start_cs: s,
        end_cs: e,
        width_ms: width,
        centre_ms: centre,
        crosses: start_ms < width,
    }
}

// ------------------------------------------------------------------ targets

/// [`parse_target`] errors (negative return values).
pub const TARGET_ERR_EMPTY: i32 = -1;
/// Not `M:SS` / `MM:SS` (bare numbers, decimals, letters).
pub const TARGET_ERR_FORMAT: i32 = -2;
/// The seconds field is 60 or more.
pub const TARGET_ERR_SECONDS: i32 = -3;
/// Outside BATTLE: `00:00` or `15:00` and later.
pub const TARGET_ERR_RANGE: i32 = -4;
/// [`target_add_check`]: already in the list.
pub const TARGET_ERR_DUPLICATE: i32 = -5;
/// [`target_add_check`]: the list already holds [`MAX_TARGETS`].
pub const TARGET_ERR_FULL: i32 = -6;

/// One typed target as a BATTLE timer value: `M:SS` or `MM:SS` (ASCII
/// whitespace trimmed; the colon may be the full-width `：` a CJK keyboard
/// types). Returns the seconds left (1-899) or a `TARGET_ERR_*` code.
pub fn parse_target(text: &[u8]) -> i32 {
    let text = trim_ascii(text);
    if text.is_empty() {
        return TARGET_ERR_EMPTY;
    }
    // Split at the one colon (ASCII or U+FF1A).
    let (head, tail) = if let Some(i) = text.iter().position(|b| *b == b':') {
        (text.get(..i), text.get(i.saturating_add(1)..))
    } else if let Some(i) = text.windows(3).position(|w| *w == [0xEF, 0xBC, 0x9A]) {
        (text.get(..i), text.get(i.saturating_add(3)..))
    } else {
        return TARGET_ERR_FORMAT;
    };
    let (Some(head), Some(tail)) = (head, tail) else {
        return TARGET_ERR_FORMAT;
    };
    if !(1..=2).contains(&head.len()) || tail.len() != 2 {
        return TARGET_ERR_FORMAT;
    }
    let (Some(m), Some(s)) = (digits(head), digits(tail)) else {
        return TARGET_ERR_FORMAT;
    };
    if s >= 60 {
        return TARGET_ERR_SECONDS;
    }
    let total = m.saturating_mul(60).saturating_add(s);
    if (1..=899).contains(&total) {
        total
    } else {
        TARGET_ERR_RANGE
    }
}

/// Whether `seconds` can join `existing`: 0, or [`TARGET_ERR_DUPLICATE`] /
/// [`TARGET_ERR_FULL`] / [`TARGET_ERR_RANGE`].
pub fn target_add_check(existing: &[i32], seconds: i32) -> i32 {
    if !(1..=899).contains(&seconds) {
        TARGET_ERR_RANGE
    } else if existing.contains(&seconds) {
        TARGET_ERR_DUPLICATE
    } else if existing.len() >= MAX_TARGETS {
        TARGET_ERR_FULL
    } else {
        0
    }
}

fn trim_ascii(mut s: &[u8]) -> &[u8] {
    while let [first, rest @ ..] = s {
        if first.is_ascii_whitespace() {
            s = rest;
        } else {
            break;
        }
    }
    while let [rest @ .., last] = s {
        if last.is_ascii_whitespace() {
            s = rest;
        } else {
            break;
        }
    }
    s
}

fn digits(s: &[u8]) -> Option<i32> {
    let mut v = 0i32;
    for b in s {
        if !b.is_ascii_digit() {
            return None;
        }
        v = v
            .saturating_mul(10)
            .saturating_add(i32::from(b.saturating_sub(b'0')));
    }
    Some(v)
}

// ------------------------------------------------------------------ plan

/// The OS asks for reduced motion.
pub const ENV_REDUCED_MOTION: i32 = 1;
/// Retained for ABI compatibility. Enabled cues are always on, including
/// while the clock is UNSYNCED or in HOLDOVER.
pub const ENV_SYNC_VOID: i32 = 2;

/// Drawn elements. Values per element and property:
/// - `EL_ACCENT` opacity: the accent mark (underline / box / seconds digits; the
///   host also lights the highway judgement bar and the bounce-dot / floor tint
///   from it; beat pulse keeps its own `pulse_rgb`).
/// - `EL_READY` opacity: the ready outline before the window.
/// - `EL_NOTE` translate-x: permille of the lane travel from the judgement bar
///   (1000 = the far end, 0 = on the bar, negative = past it); the window zone
///   rides along it (`W / approach` of the travel wide).
/// - `EL_BRACKET` translate-x (permille of the bracket travel, 1000 = open, 0 =
///   closed on the seconds digits; the host mirrors it for the right bracket) and
///   opacity. `EL_BRACKET_FLASH` opacity: the closed pair at the contact.
/// - `EL_DOT` translate-y (permille of the bounce height, 1000 = top, 0 = on the
///   floor) and opacity. `EL_FLOOR_FLASH` opacity.
/// - `EL_PIP` opacity and scale (permille, 1000 = resting size).
/// - `EL_RING` scale (permille of its closed size, the popped pip) and opacity.
pub const EL_ACCENT: u8 = 0;
pub const EL_READY: u8 = 1;
pub const EL_NOTE: u8 = 2;
pub const EL_BRACKET: u8 = 3;
pub const EL_BRACKET_FLASH: u8 = 4;
pub const EL_DOT: u8 = 5;
pub const EL_FLOOR_FLASH: u8 = 6;
pub const EL_PIP: u8 = 7;
pub const EL_RING: u8 = 8;
pub const EL_COUNT: u8 = 9;

/// Animated properties. Opacity values are levels (1000 = the aid's configured
/// opacity; the host multiplies).
pub const PROP_OPACITY: u8 = 0;
pub const PROP_TX: u8 = 1;
pub const PROP_TY: u8 = 2;
pub const PROP_SCALE: u8 = 3;

/// Easing from a key to the next: linear, hold (step at the next key), and the
/// exact quadratic curves of the bounce (`cubic-bezier(1/3, 0, 2/3, 1/3)` is
/// `y = x^2`, `cubic-bezier(1/3, 2/3, 2/3, 1)` is `y = 1 - (1 - x)^2`).
pub const EASE_LINEAR: u8 = 0;
pub const EASE_STEP: u8 = 1;
pub const EASE_QUAD_IN: u8 = 2;
pub const EASE_QUAD_OUT: u8 = 3;

pub const MAX_KEYS: usize = 5;
/// Staggered copies of an every-second segment whose life is longer than a
/// second (copy `k` starts `k * 1000` ms after copy 0; period = copies * 1000).
pub const MAX_COPIES: usize = 4;
/// Segments one plan has room for. Every aid together needs 14; the rest is
/// room the flat layout keeps for hosts built against it.
pub const PLAN_CAPACITY: usize = 72;
/// Legacy layout constant: no plan has one-shot (target) segments any more.
pub const ONE_SHOT_LEAD_MS: i64 = 2_000;

/// Plan flags: reduced motion replaced the moving aids by Beat Pulse; the
/// sync-void bit is legacy and never set.
pub const PLAN_REDUCED: i32 = 1;
pub const PLAN_SYNC_VOID: i32 = 2;
/// Segment flag of a target's emphasised cue: legacy, never set.
pub const SEG_EMPH: i32 = 1;

/// Fixed aid timings (ms) and levels (permille).
pub const BRACKET_FLASH_MS: i64 = 80;
pub const FLOOR_FLASH_MS: i64 = 50;
pub const PIP_REST: i32 = 260;
pub const PIP_POP_SCALE: i32 = 1300;
pub const PIP_MIN_POP_MS: i64 = 20;
pub const TARGET_PIP_MS: i64 = 220;
pub const TARGET_PIP_SCALE: i32 = 1500;

/// Flat record lengths across the FFI.
pub const PLAN_HEADER_LEN: usize = 4;
pub const SEG_HEADER_LEN: usize = 8;
pub const SEG_LEN: usize = SEG_HEADER_LEN + 3 * MAX_KEYS;
pub const PLAN_FLAT_LEN: usize = PLAN_HEADER_LEN + PLAN_CAPACITY * SEG_LEN;
pub const SAMPLE_LEN: usize = PLAN_CAPACITY * MAX_COPIES;
/// [`cue_sample`]: the element copy is not drawn at this instant.
pub const SAMPLE_NONE: i32 = i32::MIN;

/// Layout constants every binding checks at load time, in this order.
pub const CONSTANTS: [i64; CONSTANT_COUNT] = [
    RHYTHM_CONFIG_VERSION as i64,
    RHYTHM_CONFIG_LEN as i64,
    RHYTHM_V1_CONFIG_LEN as i64,
    MAX_TARGETS as i64,
    PLAN_CAPACITY as i64,
    PLAN_HEADER_LEN as i64,
    SEG_HEADER_LEN as i64,
    SEG_LEN as i64,
    MAX_KEYS as i64,
    MAX_COPIES as i64,
    PLAN_FLAT_LEN as i64,
    SAMPLE_LEN as i64,
    ONE_SHOT_LEAD_MS,
    SAMPLE_NONE as i64,
    FIELD_SPEC_LEN as i64,
    CFG_TARGET_COUNT as i64,
];
/// Length of [`CONSTANTS`].
pub const CONSTANT_COUNT: usize = 16;
/// [`window_geometry`] across the FFI: `[start_cs, end_cs, width_ms, centre_ms,
/// crosses (0/1)]`.
pub const WINDOW_LEN: usize = 5;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Key {
    /// ms from the iteration start.
    pub at_ms: i32,
    pub value: i32,
    /// Easing towards the next key.
    pub ease: u8,
}

/// One keyframed property of one element. Copy `k` (`0..copies`) starts at
/// `origin_ms + k * 1000` and plays `ceil((count - k) / copies)` iterations of
/// `period_ms`; outside them the copy is not drawn. Keys start at 0 and the
/// last key is at `period_ms`. Times are ms relative to the plan's `t_ms`
/// (`origin_ms` and every `rel` argument), as the flat form carries them.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Segment {
    pub element: u8,
    pub prop: u8,
    pub flags: i32,
    pub copies: u8,
    pub count: i32,
    pub period_ms: i32,
    pub origin_ms: i64,
    pub key_count: u8,
    pub keys: [Key; MAX_KEYS],
}

impl Segment {
    pub fn keys(&self) -> &[Key] {
        self.keys.get(..usize::from(self.key_count)).unwrap_or(&[])
    }

    /// Iterations played by copy `k`.
    pub fn iterations(&self, copy: usize) -> i64 {
        let copies = i64::from(self.copies.max(1));
        let k = i64::try_from(copy).unwrap_or(i64::MAX);
        let left = i64::from(self.count).saturating_sub(k);
        if left <= 0 {
            0
        } else {
            left.saturating_add(copies.saturating_sub(1))
                .div_euclid(copies)
        }
    }

    /// Start of copy `k`'s first iteration.
    pub fn copy_origin(&self, copy: usize) -> i64 {
        let k = i64::try_from(copy).unwrap_or(0);
        self.origin_ms.saturating_add(k.saturating_mul(1000))
    }

    /// The value copy `k` draws at `rel` (ms after the plan's `t_ms`), or
    /// `None` when it is not drawn.
    pub fn value_at(&self, copy: usize, rel: i64) -> Option<i32> {
        if copy >= usize::from(self.copies) {
            return None;
        }
        let u = self.local(copy, rel)?;
        Some(eval(self.keys(), u))
    }

    /// Time into the current iteration of copy `k` at `rel`.
    fn local(&self, copy: usize, rel: i64) -> Option<i64> {
        let period = i64::from(self.period_ms);
        if period <= 0 {
            return None;
        }
        let since = rel.checked_sub(self.copy_origin(copy))?;
        if since < 0 || since.div_euclid(period) >= self.iterations(copy) {
            return None;
        }
        Some(since.rem_euclid(period))
    }

    /// Moving property (translate or scale) with a continuous change: the part
    /// of each iteration that changes, `[start, end)`.
    pub fn motion_range(&self) -> Option<(i64, i64)> {
        if self.prop == PROP_OPACITY {
            return None;
        }
        let keys = self.keys();
        let mut range: Option<(i64, i64)> = None;
        for pair in keys.windows(2) {
            let [a, b] = pair else { continue };
            if a.ease != EASE_STEP && a.value != b.value {
                let (s, e) = (i64::from(a.at_ms), i64::from(b.at_ms));
                range = Some(match range {
                    None => (s, e),
                    Some((s0, _)) => (s0, e),
                });
            }
        }
        range
    }
}

/// Value of a key list at `u` ms into the iteration.
fn eval(keys: &[Key], u: i64) -> i32 {
    let mut prev: Option<&Key> = None;
    for k in keys {
        if i64::from(k.at_ms) > u {
            let Some(a) = prev else {
                return k.value;
            };
            return interpolate(a, k, u);
        }
        prev = Some(k);
    }
    prev.map(|k| k.value).unwrap_or(0)
}

fn interpolate(a: &Key, b: &Key, u: i64) -> i32 {
    let span = i64::from(b.at_ms).saturating_sub(i64::from(a.at_ms));
    let d = u.saturating_sub(i64::from(a.at_ms)).clamp(0, span.max(0));
    let dv = i64::from(b.value).saturating_sub(i64::from(a.value));
    if span <= 0 || a.ease == EASE_STEP {
        return a.value;
    }
    let (num, den) = match a.ease {
        EASE_QUAD_IN => (
            dv.saturating_mul(d).saturating_mul(d),
            span.saturating_mul(span),
        ),
        EASE_QUAD_OUT => {
            let r = span.saturating_sub(d);
            (
                dv.saturating_mul(
                    span.saturating_mul(span)
                        .saturating_sub(r.saturating_mul(r)),
                ),
                span.saturating_mul(span),
            )
        }
        _ => (dv.saturating_mul(d), span),
    };
    let step = round_div(num, den);
    i32::try_from(i64::from(a.value).saturating_add(step)).unwrap_or(a.value)
}

/// `num / den` rounded half away from zero (`den > 0`).
fn round_div(num: i64, den: i64) -> i64 {
    if den <= 0 {
        return 0;
    }
    let half = den.div_euclid(2);
    if num >= 0 {
        num.saturating_add(half).div_euclid(den)
    } else {
        num.saturating_neg()
            .saturating_add(half)
            .div_euclid(den)
            .saturating_neg()
    }
}

/// What a host draws from `t_ms` until `valid_until_ms` (then it asks again).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct CuePlan {
    pub t_ms: i64,
    /// ms from `t_ms` to the end of the plan ([`PLAN_HORIZON_MS`]), always > 0
    /// and exact; `None` = not until an input changes. Every segment time is
    /// relative to `t_ms` too, so a plan is exact over all of `i64`
    /// (nothing saturates before the contact math).
    pub valid_for_ms: Option<i64>,
    pub flags: i32,
    count: usize,
    overflow: bool,
    segments: [Segment; PLAN_CAPACITY],
}

impl CuePlan {
    fn empty(t_ms: i64, valid_for_ms: Option<i64>, flags: i32) -> Self {
        Self {
            t_ms,
            valid_for_ms,
            flags,
            count: 0,
            overflow: false,
            segments: [Segment::default(); PLAN_CAPACITY],
        }
    }

    pub fn segments(&self) -> &[Segment] {
        self.segments.get(..self.count).unwrap_or(&[])
    }

    /// The absolute instant the plan changes (`t_ms + valid_for_ms`,
    /// saturating at `i64::MAX`, which is then still a finite deadline: a
    /// host wakes early and re-plans); `None` = never.
    pub fn valid_until_ms(&self) -> Option<i64> {
        self.valid_for_ms.map(|d| self.t_ms.saturating_add(d))
    }

    /// True if a segment did not fit. All supported aid combinations fit.
    pub fn overflowed(&self) -> bool {
        self.overflow
    }

    fn push(&mut self, seg: Segment) {
        if let Some(slot) = self.segments.get_mut(self.count) {
            *slot = seg;
            self.count = self.count.saturating_add(1);
        } else {
            self.overflow = true;
        }
    }

    /// Writes the plan as flat `i32`: header `[count, wait, flags, never]`
    /// (`never` 1: valid until an input changes, `wait` is then `i32::MAX`;
    /// `never` 0: valid for `wait` ms, `valid_for_ms` capped at `i32::MAX`, so a
    /// far deadline wakes the host early and never reads as "never"), then per
    /// segment `[element, prop, flags, copies, count, period_ms, origin - t,
    /// key_count, (at, value, ease) x MAX_KEYS]`. Returns the items written (0
    /// when `out` is shorter than the plan).
    pub fn write_flat(&self, out: &mut [i32]) -> usize {
        let segs = self.segments();
        let need = PLAN_HEADER_LEN.saturating_add(segs.len().saturating_mul(SEG_LEN));
        if out.len() < need {
            return 0;
        }
        let rel =
            |x: i64| -> i32 { i32::try_from(x).unwrap_or(if x > 0 { i32::MAX } else { i32::MIN }) };
        let (wait, never) = match self.valid_for_ms {
            Some(d) => (rel(d), 0),
            None => (i32::MAX, 1),
        };
        let header = [
            i32::try_from(segs.len()).unwrap_or(0),
            wait,
            self.flags,
            never,
        ];
        let mut i = 0usize;
        let mut put = |v: i32| {
            if let Some(slot) = out.get_mut(i) {
                *slot = v;
            }
            i = i.saturating_add(1);
        };
        for v in header {
            put(v);
        }
        for s in segs {
            for v in [
                i32::from(s.element),
                i32::from(s.prop),
                s.flags,
                i32::from(s.copies),
                s.count,
                s.period_ms,
                rel(s.origin_ms),
                i32::from(s.key_count),
            ] {
                put(v);
            }
            for k in s.keys.iter() {
                put(k.at_ms);
                put(k.value);
                put(i32::from(k.ease));
            }
        }
        need
    }
}

/// Builder for one segment's keys.
struct Seg {
    seg: Segment,
}

impl Seg {
    fn new(element: u8, prop: u8, emph: bool) -> Self {
        Self {
            seg: Segment {
                element,
                prop,
                flags: if emph { SEG_EMPH } else { 0 },
                copies: 1,
                count: 1,
                ..Segment::default()
            },
        }
    }

    /// Adds a key; a key at or before the previous one is dropped (callers
    /// build strictly increasing times, so this only collapses zero lengths).
    fn key(mut self, at: i64, value: i32, ease: u8) -> Self {
        let n = usize::from(self.seg.key_count);
        let at = i32::try_from(at).unwrap_or(i32::MAX);
        let last = n
            .checked_sub(1)
            .and_then(|i| self.seg.keys.get(i))
            .map(|k| k.at_ms);
        if last.is_some_and(|l| at <= l) {
            return self;
        }
        if let Some(slot) = self.seg.keys.get_mut(n) {
            *slot = Key {
                at_ms: at,
                value,
                ease,
            };
            self.seg.key_count = self.seg.key_count.saturating_add(1);
        }
        self
    }

    /// Closes the key list at `period` (holding the last value) and sets the
    /// timing: every-second (`count` contacts, copies from the period) or one-shot.
    fn finish(mut self, origin: i64, period: i64, count: i64, copies: i64) -> Segment {
        let last = self.seg.keys().last().copied().unwrap_or(Key::default());
        if i64::from(last.at_ms) < period {
            self = self.key(period, last.value, EASE_STEP);
        }
        // A key list that only holds its value once more is ended at the period.
        self.seg.origin_ms = origin;
        self.seg.period_ms = i32::try_from(period).unwrap_or(0);
        self.seg.count = i32::try_from(count).unwrap_or(0);
        self.seg.copies = u8::try_from(copies.clamp(1, MAX_COPIES as i64)).unwrap_or(1);
        self.seg
    }
}

/// Copies an every-second segment needs: its life (ms from its origin while it
/// is drawn differently from rest) over whole seconds.
fn copies_for(life: i64) -> i64 {
    life.saturating_add(999).div_euclid(1000).max(1)
}

/// The aids a host draws under `env`: `(aids, approach circle)` (reduced
/// motion without allow-motion turns the moving aids into Beat Pulse and the
/// approach circle off), so it renders the elements the plan animates.
pub fn drawn_aids(cfg: &RhythmConfig, env: i32) -> (i32, bool) {
    let (aids, ring, _) = effective_aids(cfg, env);
    (aids, ring)
}

/// The aids actually drawn under `env` (reduced motion without allow-motion:
/// the moving aids become Beat Pulse).
fn effective_aids(cfg: &RhythmConfig, env: i32) -> (i32, bool, bool) {
    let mut aids = cfg.get(CFG_AIDS) & AID_MASK;
    let reduced = env & ENV_REDUCED_MOTION != 0 && cfg.get(CFG_ALLOW_MOTION) == 0;
    let mut replaced = false;
    if reduced && aids & AID_MOVING != 0 {
        aids = (aids & !AID_MOVING) | AID_PULSE;
        replaced = true;
    }
    let ring_set = aids & AID_PULSE != 0 && cfg.get(CFG_RING) != 0;
    // The approach circle moves too: off under reduced motion.
    (
        aids,
        ring_set && !reduced,
        replaced || (reduced && ring_set),
    )
}

/// Pulse pop length (hold + fade, never under [`PIP_MIN_POP_MS`]).
fn pulse_times(cfg: &RhythmConfig) -> (i64, i64) {
    let hold = cfg.ms(CFG_PULSE_HOLD_MS);
    let fade = cfg.ms(CFG_PULSE_FADE_MS);
    if hold.saturating_add(fade) < PIP_MIN_POP_MS {
        (PIP_MIN_POP_MS.saturating_sub(fade), fade)
    } else {
        (hold, fade)
    }
}

/// Rolling horizon (ms) of every non-empty every-second plan (1 hour).
pub const PLAN_HORIZON_MS: i64 = 3_600_000;

/// The cue plan at display instant `t_ms` for the battle starting at
/// `battle_start_ms` (section 13). Pure; allocation-free.
///
/// Aids are always active (every phase, every sync state) whenever at least one
/// aid is enabled, firing every second aligned to `battle_start_ms`. Contacts
/// are anchored mod 4000 ms so all segments keep their copy slots
/// across replans and every plan is exact and translation-invariant over all of
/// `i64`.
pub fn cue_plan(t_ms: i64, battle_start_ms: i64, cfg: &RhythmConfig, env: i32) -> CuePlan {
    let (aids, ring, replaced) = effective_aids(cfg, env);
    let flags = if replaced { PLAN_REDUCED } else { 0 };
    if aids == 0 {
        return CuePlan::empty(t_ms, None, flags);
    }
    let w = cfg.window();
    let off = i64::from(w.centre_ms);
    // Contacts satisfy (battle_start_ms - c) ≡ off (mod 1000). Anchoring mod
    // Reduce before subtracting so opposite i64 extremes are exact.
    let phase = battle_start_ms
        .rem_euclid(4_000)
        .saturating_sub(t_ms.rem_euclid(4_000))
        .saturating_sub(off.rem_euclid(4_000))
        .rem_euclid(4_000);
    let mut plan = CuePlan::empty(t_ms, Some(PLAN_HORIZON_MS), flags);
    every_second(&mut plan, cfg, aids, ring, phase);
    plan
}

fn every_second(plan: &mut CuePlan, cfg: &RhythmConfig, aids: i32, ring: bool, phase: i64) {
    // Preserve the original two-slot anchor and count for all other aids.
    let c = phase.rem_euclid(2_000).saturating_sub(4_000);
    let n = PLAN_HORIZON_MS.div_euclid(1_000).saturating_add(8);
    let w = cfg.window();
    let width = i64::from(w.width_ms);
    let half = width.div_euclid(2);
    if aids & AID_ACCENT != 0 {
        plan.push(
            Seg::new(EL_ACCENT, PROP_OPACITY, false)
                .key(0, 1000, EASE_STEP)
                .key(width, 0, EASE_STEP)
                .finish(c.saturating_sub(half), 1000, n, 1),
        );
        // Never longer than the gap between two windows: the outline would
        // still be lit while the accent of the window before it is.
        let gap = 1_000i64.saturating_sub(width).max(0);
        let ready = cfg.ms(CFG_ACCENT_READY_MS).min(gap);
        if ready > 0 {
            plan.push(
                Seg::new(EL_READY, PROP_OPACITY, false)
                    .key(0, 1000, EASE_STEP)
                    .key(ready, 0, EASE_STEP)
                    .finish(c.saturating_sub(half).saturating_sub(ready), 1000, n, 1),
            );
        }
    }
    if aids & AID_HIGHWAY != 0 {
        let at = cfg.ms(CFG_HIGHWAY_APPROACH_MS);
        // A fifth of the lane clears even the largest shape. Round a wider
        // half-window out to exact integer keys: A is a multiple of 50 ms,
        // so A/50 ms is exactly 20 permille. No speed change at either edge.
        let step = at.div_euclid(50).max(1);
        let steps = if cfg.get(CFG_HIGHWAY_ZONE) != 0 {
            half.saturating_add(step.saturating_sub(1))
                .div_euclid(step)
                .max(10)
        } else {
            10
        };
        let lead = steps.saturating_mul(step);
        let extra = i32::try_from(steps.saturating_mul(20)).unwrap_or(200);
        // Hosts keep the bar inset <= 1/4 of the line, hence <= 1/3 of
        // travel from the far edge to the bar. Round out to 17/50 of A.
        let life = at
            .saturating_add(lead.saturating_mul(2))
            .saturating_add(step.saturating_mul(17));
        // A life over two seconds needs a period dividing the 4 s anchor.
        // Start all four copies before t and cover approaches past the horizon.
        let copies = if life > 2000 { 4 } else { copies_for(life) };
        let period = copies.saturating_mul(1000);
        let origin = phase
            .saturating_sub(8_000)
            .saturating_sub(at)
            .saturating_sub(lead);
        let count = n.saturating_add(4);
        plan.push(
            Seg::new(EL_NOTE, PROP_TX, false)
                .key(0, 1000i32.saturating_add(extra), EASE_LINEAR)
                .key(life, (-340i32).saturating_sub(extra), EASE_STEP)
                .finish(origin, period, count, copies),
        );
        plan.push(
            Seg::new(EL_NOTE, PROP_OPACITY, false)
                .key(0, 1000, EASE_STEP)
                .key(life, 0, EASE_STEP)
                .finish(origin, period, count, copies),
        );
    }
    if aids & AID_BRACKETS != 0 {
        let at = cfg.ms(CFG_BRACKETS_APPROACH_MS);
        let copies = copies_for(at.saturating_add(1));
        let period = copies.saturating_mul(1000);
        let origin = c.saturating_sub(at);
        plan.push(
            Seg::new(EL_BRACKET, PROP_TX, false)
                .key(0, 1000, EASE_LINEAR)
                .key(at, 0, EASE_STEP)
                .finish(origin, period, n, copies),
        );
        plan.push(
            bracket_opacity(Seg::new(EL_BRACKET, PROP_OPACITY, false), at)
                .finish(origin, period, n, copies),
        );
        plan.push(
            Seg::new(EL_BRACKET_FLASH, PROP_OPACITY, false)
                .key(0, 1000, EASE_STEP)
                .key(BRACKET_FLASH_MS, 0, EASE_STEP)
                .finish(c, 1000, n, 1),
        );
    }
    if aids & AID_BOUNCE != 0 {
        let f = cfg.ms(CFG_BOUNCE_FALL_MS);
        plan.push(bounce_keys(Seg::new(EL_DOT, PROP_TY, false), f).finish(
            c.saturating_sub(f),
            1000,
            n,
            1,
        ));
        plan.push(
            Seg::new(EL_DOT, PROP_OPACITY, false)
                .key(0, 1000, EASE_STEP)
                .finish(c.saturating_sub(f), 1000, n, 1),
        );
        plan.push(
            Seg::new(EL_FLOOR_FLASH, PROP_OPACITY, false)
                .key(0, 1000, EASE_STEP)
                .key(FLOOR_FLASH_MS, 0, EASE_STEP)
                .finish(c, 1000, n, 1),
        );
    }
    if aids & AID_PULSE != 0 {
        let (hold, fade) = pulse_times(cfg);
        plan.push(
            pop_keys(
                Seg::new(EL_PIP, PROP_OPACITY, false),
                hold,
                fade,
                1000,
                PIP_REST,
            )
            .finish(c, 1000, n, 1),
        );
        plan.push(
            pop_keys(
                Seg::new(EL_PIP, PROP_SCALE, false),
                hold,
                fade,
                PIP_POP_SCALE,
                1000,
            )
            .finish(c, 1000, n, 1),
        );
    }
    if ring {
        let a = cfg.ms(CFG_RING_APPROACH_MS);
        let copies = copies_for(a.saturating_add(1));
        let period = copies.saturating_mul(1000);
        let origin = c.saturating_sub(a);
        plan.push(
            ring_scale(Seg::new(EL_RING, PROP_SCALE, false), cfg, a)
                .finish(origin, period, n, copies),
        );
        plan.push(
            ring_opacity(Seg::new(EL_RING, PROP_OPACITY, false), a, true)
                .finish(origin, period, n, copies),
        );
    }
}

/// A pop: `top` held for `hold` ms, then a linear fall to `rest` over `fade`
/// ms (either may be 0; their sum is at least [`PIP_MIN_POP_MS`]).
fn pop_keys(s: Seg, hold: i64, fade: i64, top: i32, rest: i32) -> Seg {
    let end = hold.saturating_add(fade);
    if fade == 0 {
        s.key(0, top, EASE_STEP).key(end, rest, EASE_STEP)
    } else if hold == 0 {
        s.key(0, top, EASE_LINEAR).key(end, rest, EASE_STEP)
    } else {
        s.key(0, top, EASE_STEP)
            .key(hold, top, EASE_LINEAR)
            .key(end, rest, EASE_STEP)
    }
}

fn bracket_opacity(s: Seg, at: i64) -> Seg {
    let fade_in = at.div_euclid(4).min(80);
    s.key(0, 0, EASE_LINEAR)
        .key(fade_in, 1000, EASE_STEP)
        .key(at.saturating_add(1), 0, EASE_STEP)
}

fn bounce_keys(s: Seg, f: i64) -> Seg {
    s.key(0, 1000, EASE_QUAD_IN)
        .key(f, 0, EASE_QUAD_OUT)
        .key(f.saturating_mul(2), 1000, EASE_STEP)
}

fn ring_scale(s: Seg, cfg: &RhythmConfig, a: i64) -> Seg {
    let start = cfg.get(CFG_RING_START).saturating_mul(10);
    s.key(0, start, EASE_LINEAR).key(a, 1000, EASE_STEP)
}

/// The ring is drawn through `[c - a, c]` (closed at the contact instant).
fn ring_opacity(s: Seg, a: i64, periodic: bool) -> Seg {
    let fade_in = a.div_euclid(4).min(100);
    let s = s.key(0, 0, EASE_LINEAR).key(fade_in, 1000, EASE_STEP);
    if periodic {
        s.key(a.saturating_add(1), 0, EASE_STEP)
    } else {
        s
    }
}

/// Every element copy's value at `t` (`SAMPLE_NONE` = not drawn), segment by
/// segment, [`MAX_COPIES`] per segment.
pub fn cue_sample(plan: &CuePlan, t: i64) -> [i32; SAMPLE_LEN] {
    let mut out = [SAMPLE_NONE; SAMPLE_LEN];
    // Saturating: a `t` more than i64 away from the plan is outside every
    // (small, relative) segment either way.
    let rel = t.saturating_sub(plan.t_ms);
    for (i, s) in plan.segments().iter().enumerate() {
        for k in 0..usize::from(s.copies) {
            if let Some(v) = s.value_at(k, rel) {
                set(&mut out, i.saturating_mul(MAX_COPIES).saturating_add(k), v);
            }
        }
    }
    out
}

/// Whether any translate / scale segment is changing at `t` (a frame host
/// draws at its cue rate only while this holds).
pub fn cue_moving(plan: &CuePlan, t: i64) -> bool {
    moving_rel(plan, t.saturating_sub(plan.t_ms))
}

fn moving_rel(plan: &CuePlan, rel: i64) -> bool {
    plan.segments().iter().any(|s| {
        let Some((a, b)) = s.motion_range() else {
            return false;
        };
        (0..usize::from(s.copies)).any(|k| s.local(k, rel).is_some_and(|u| u >= a && u < b))
    })
}

/// `t` while something moves, else the next instant a motion starts within
/// the plan; `None` when nothing moves later in it (no instant is reused
/// as "never"). An instant past `i64::MAX` saturates.
pub fn cue_next_motion(plan: &CuePlan, t: i64) -> Option<i64> {
    let rel = t.saturating_sub(plan.t_ms);
    if moving_rel(plan, rel) {
        return Some(t);
    }
    next_motion_rel(plan, rel).map(|n| plan.t_ms.saturating_add(n))
}

/// [`cue_next_motion`] for the C / JNI ABIs: `t` while something moves,
/// `i64::MAX` = nothing moves later, a later instant capped at `i64::MAX - 1`.
/// The sentinel only meets a real answer at the end of `i64` time (`t` of
/// `i64::MAX - 1` or `i64::MAX`), where it reads as "moving": a spurious frame,
/// never a missed one.
pub fn cue_next_motion_ms(plan: &CuePlan, t: i64) -> i64 {
    match cue_next_motion(plan, t) {
        Some(n) if n == t => t,
        Some(n) => n.min(i64::MAX.saturating_sub(1)),
        None => i64::MAX,
    }
}

fn next_motion_rel(plan: &CuePlan, t: i64) -> Option<i64> {
    let mut best: Option<i64> = None;
    for s in plan.segments() {
        let Some((a, _)) = s.motion_range() else {
            continue;
        };
        let period = i64::from(s.period_ms);
        if period <= 0 {
            continue;
        }
        for k in 0..usize::from(s.copies) {
            let origin = s.copy_origin(k);
            let n = s.iterations(k);
            let mut i = if t < origin {
                0
            } else {
                t.saturating_sub(origin).div_euclid(period)
            };
            let mut start = origin
                .saturating_add(i.saturating_mul(period))
                .saturating_add(a);
            if start <= t {
                i = i.saturating_add(1);
                start = start.saturating_add(period);
            }
            if i < n {
                best = Some(best.map_or(start, |b| b.min(start)));
            }
        }
    }
    best
}
