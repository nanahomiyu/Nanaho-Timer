//! Readers for settings files earlier releases wrote. They only read: the
//! store in `settings` owns every write.
//!
//! Read fields independently so an invalid value resets only its own field.
//! Preserve earlier type conversions so upgrades keep the same settings.
//! Edits from a page go through the strict checks in `settings`.

use std::{borrow::Cow, collections::BTreeMap};

use serde_json::{Map, Value};

use nanaho_core::{
    default_battle_time, offset_in_range,
    rhythm::{
        CFG_ACCENT_LIGHT_BAR, CFG_ALLOW_MOTION, CFG_HIGHWAY_ZONE, CFG_RING, CFG_TARGETS,
        CFG_TARGET_COUNT, CFG_VERSION, MAX_TARGETS, RHYTHM_CONFIG_LEN, RHYTHM_V1_CONFIG_LEN,
    },
    sanitize_calibration_ms, sanitize_ground_rgba, sanitize_offset_layout, sanitize_offset_tags,
    sanitize_opacity_pct, sanitize_overlay_fps, sanitize_rgba,
    sync::WarmCache,
    timer_font_id, timer_font_index, RhythmConfig, MAX_OFFSETS, OVERLAY_FPS_DEFAULT, UNSET,
};

use crate::{
    dto::{
        LocaleTag, MascotPrefs, MascotTopic, OrderLayout, OrderPrefs, PracticeRecords, SidePrefs,
        SizeKey, StoredLook, SyncRegion, ThemeKey,
    },
    settings::{LegacyPosition, Place, Placement, Settings},
};

// ------------------------------------------------------------------- text

/// Far above any real file (a full practice history is about 30 kB).
pub const MAX_FILE_BYTES: usize = 4 * 1024 * 1024;
/// Below serde_json's own limit of 128.
pub const MAX_DEPTH: usize = 64;

/// Why the bytes of a settings file are not a settings object.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Damage {
    TooLarge,
    TooDeep,
    NotUtf8,
    Syntax,
    NotAnObject,
}

/// Stands for a number `serde_json` cannot hold (`1e999`, a 30-digit integer)
/// or Python's `NaN` / `Infinity`: a string of this prefix and the token. A
/// key this version does not know keeps its number that way, see [`write`].
const NUMBER_MARK: &str = "\0nanaho-number:";
const NUMBER_MARK_JSON: &str = "\"\\u0000nanaho-number:";

/// The object in a settings file.
pub fn parse(bytes: &[u8]) -> Result<Map<String, Value>, Damage> {
    if bytes.len() > MAX_FILE_BYTES {
        return Err(Damage::TooLarge);
    }
    let text = std::str::from_utf8(bytes).map_err(|_| Damage::NotUtf8)?;
    // Notepad's byte order mark.
    let text = text.strip_prefix('\u{feff}').unwrap_or(text);
    match serde_json::from_str(&readable(text)?) {
        Ok(Value::Object(map)) => Ok(map),
        Ok(_) => Err(Damage::NotAnObject),
        Err(_) => Err(Damage::Syntax),
    }
}

/// `text` with the two things Python's decoder took and `serde_json` refuses:
/// numbers out of range become a [`NUMBER_MARK`] string, and an escaped lone
/// surrogate, which no Rust string can hold, becomes U+FFFD. Nothing else
/// inside quotes changes.
fn readable(text: &str) -> Result<Cow<'_, str>, Damage> {
    let bytes = text.as_bytes();
    let mut out = String::new();
    // Everything before `done` is in `out`.
    let mut done = 0;
    let mut depth = 0usize;
    let mut at = 0;
    while let Some(&byte) = bytes.get(at) {
        match byte {
            b'"' => at = string_end(text, at + 1, &mut out, &mut done),
            b'[' | b'{' => {
                depth += 1;
                if depth > MAX_DEPTH {
                    return Err(Damage::TooDeep);
                }
                at += 1;
            }
            b']' | b'}' => {
                depth = depth.saturating_sub(1);
                at += 1;
            }
            _ if is_token_byte(byte) => {
                let rest = &bytes[at..];
                let len = rest
                    .iter()
                    .position(|b| !is_token_byte(*b))
                    .unwrap_or(rest.len());
                let token = &text[at..at + len];
                // Before a colon it would become a key: leave that broken.
                let is_key = rest[len..].iter().find(|b| !b.is_ascii_whitespace()) == Some(&b':');
                if !is_key && needs_mark(token) {
                    out.push_str(&text[done..at]);
                    out.push_str(NUMBER_MARK_JSON);
                    out.push_str(token);
                    out.push('"');
                    done = at + len;
                }
                at += len;
            }
            _ => at += 1,
        }
    }
    if done == 0 {
        return Ok(Cow::Borrowed(text));
    }
    out.push_str(&text[done..]);
    Ok(Cow::Owned(out))
}

const fn is_token_byte(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || matches!(byte, b'+' | b'-' | b'.')
}

/// The index after the string whose content starts at `at`.
fn string_end(text: &str, mut at: usize, out: &mut String, done: &mut usize) -> usize {
    let bytes = text.as_bytes();
    let unit = |at: usize| -> Option<u32> {
        if bytes.get(at..at + 2)? != b"\\u" {
            return None;
        }
        let digits = text.get(at + 2..at + 6)?;
        // `from_str_radix` alone would take a sign.
        digits
            .bytes()
            .all(|b| b.is_ascii_hexdigit())
            .then(|| u32::from_str_radix(digits, 16).ok())?
    };
    while let Some(&byte) = bytes.get(at) {
        match byte {
            b'"' => return at + 1,
            b'\\' => match unit(at) {
                Some(0xD800..=0xDBFF) if matches!(unit(at + 6), Some(0xDC00..=0xDFFF)) => at += 12,
                Some(0xD800..=0xDFFF) => {
                    out.push_str(&text[*done..at]);
                    out.push_str("\\ufffd");
                    at += 6;
                    *done = at;
                }
                _ => at += 2,
            },
            _ => at += 1,
        }
    }
    at
}

fn needs_mark(token: &str) -> bool {
    if matches!(token, "NaN" | "Infinity" | "-Infinity") {
        return true;
    }
    if !is_json_number(token) {
        return false;
    }
    if is_integer(token) {
        token.parse::<i64>().is_err() && token.parse::<u64>().is_err()
    } else {
        token.parse::<f64>().is_ok_and(f64::is_infinite)
    }
}

fn is_integer(token: &str) -> bool {
    !token.contains(['.', 'e', 'E'])
}

fn is_json_number(token: &str) -> bool {
    let digits = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit());
    let rest = token.strip_prefix('-').unwrap_or(token);
    let (mantissa, exponent) = match rest.split_once(['e', 'E']) {
        Some((mantissa, exponent)) => (mantissa, Some(exponent)),
        None => (rest, None),
    };
    let (whole, fraction) = match mantissa.split_once('.') {
        Some((whole, fraction)) => (whole, Some(fraction)),
        None => (mantissa, None),
    };
    digits(whole)
        && (whole.len() == 1 || !whole.starts_with('0'))
        && fraction.is_none_or(digits)
        && exponent.is_none_or(|e| digits(e.strip_prefix(['+', '-']).unwrap_or(e)))
}

/// The number a [`NUMBER_MARK`] string stands for.
fn marked(text: &str) -> Option<&str> {
    text.strip_prefix(NUMBER_MARK)
        .filter(|token| needs_mark(token))
}

/// The file text of a settings object: two-space indents, marked numbers as
/// they were.
pub fn write(document: &Map<String, Value>) -> String {
    let mut out = String::new();
    write_object(&mut out, document, 0);
    out
}

fn write_object(out: &mut String, map: &Map<String, Value>, depth: usize) {
    write_items(
        out,
        ('{', '}'),
        map.iter(),
        depth,
        |out, (key, value), depth| {
            write_string(out, key);
            out.push_str(": ");
            write_value(out, value, depth);
        },
    );
}

fn write_value(out: &mut String, value: &Value, depth: usize) {
    match value {
        Value::Object(map) => write_object(out, map, depth),
        Value::Array(items) => write_items(out, ('[', ']'), items.iter(), depth, write_value),
        Value::String(text) => match marked(text) {
            Some(token) => out.push_str(token),
            None => write_string(out, text),
        },
        Value::Null | Value::Bool(_) | Value::Number(_) => out.push_str(&value.to_string()),
    }
}

fn write_string(out: &mut String, text: &str) {
    out.push_str(&Value::from(text).to_string());
}

fn write_items<T>(
    out: &mut String,
    (open, close): (char, char),
    items: impl ExactSizeIterator<Item = T>,
    depth: usize,
    write_one: impl Fn(&mut String, T, usize),
) {
    let line = |out: &mut String, depth: usize| {
        out.push('\n');
        (0..depth).for_each(|_| out.push_str("  "));
    };
    let empty = items.len() == 0;
    out.push(open);
    for (index, item) in items.enumerate() {
        if index > 0 {
            out.push(',');
        }
        line(out, depth + 1);
        write_one(out, item, depth + 1);
    }
    if !empty {
        line(out, depth);
    }
    out.push(close);
}

// ----------------------------------------------------------------- numbers

/// A number as the file wrote it; an integer past i128 is held at its end.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Num {
    Int(i128),
    Float(f64),
}

impl Num {
    fn of(value: &Value) -> Option<Num> {
        match value {
            Value::Number(n) => Some(match (n.as_i64(), n.as_u64()) {
                (Some(i), _) => Num::Int(i.into()),
                (None, Some(u)) => Num::Int(u.into()),
                (None, None) => Num::Float(n.as_f64()?),
            }),
            Value::String(text) => marked(text).map(Num::token),
            _ => None,
        }
    }

    /// Like [`Num::of`], with the numbers Python's `int()` / `float()` also
    /// made of booleans.
    fn loose(value: &Value) -> Option<Num> {
        match value {
            Value::Bool(b) => Some(Num::Int((*b).into())),
            other => Num::of(other),
        }
    }

    fn token(token: &str) -> Num {
        if is_integer(token) && token.bytes().any(|b| b.is_ascii_digit()) {
            let end = if token.starts_with('-') {
                i128::MIN
            } else {
                i128::MAX
            };
            Num::Int(token.parse().unwrap_or(end))
        } else {
            // Rust reads "NaN" and "Infinity" too.
            Num::Float(token.parse().unwrap_or(f64::NAN))
        }
    }

    fn as_f64(self) -> f64 {
        match self {
            Num::Int(i) => i as f64,
            Num::Float(f) => f,
        }
    }

    /// Python's `int()`: the fraction dropped, nothing for NaN or infinity.
    fn truncated(self) -> Option<i128> {
        match self {
            Num::Int(i) => Some(i),
            // A cast past the end saturates.
            Num::Float(f) => f.is_finite().then_some(f as i128),
        }
    }

    fn integral(self) -> Option<i128> {
        match self {
            Num::Float(f) if f.fract() != 0.0 => None,
            other => other.truncated(),
        }
    }
}

/// Text as Python's `int()` / `float()` accept it: digits may be grouped by
/// single underscores, white space around them does not count.
fn number_text(text: &str) -> Option<String> {
    let text = text.trim_matches(is_space);
    let bytes = text.as_bytes();
    let grouped = |at: usize| {
        at > 0
            && bytes[at - 1].is_ascii_digit()
            && bytes.get(at + 1).is_some_and(u8::is_ascii_digit)
    };
    let fine = bytes
        .iter()
        .enumerate()
        .all(|(at, b)| *b != b'_' || grouped(at));
    fine.then(|| text.replace('_', ""))
}

fn loose_int(value: &Value) -> Option<i128> {
    match (Num::loose(value), value) {
        (Some(num), _) => num.truncated(),
        (None, Value::String(text)) => number_text(text)?.parse().ok(),
        _ => None,
    }
}

fn loose_f64(value: &Value) -> Option<f64> {
    match (Num::loose(value), value) {
        (Some(num), _) => Some(num.as_f64()),
        (None, Value::String(text)) => number_text(text)?.parse().ok(),
        _ => None,
    }
}

/// A whole number that fits; no booleans, no text, nothing cut off.
fn strict_i64(value: Option<&Value>) -> Option<i64> {
    i64::try_from(Num::of(value?)?.integral()?).ok()
}

/// Python's `bool()`.
fn truthy(value: &Value) -> bool {
    match value {
        Value::Null => false,
        Value::Bool(b) => *b,
        Value::Number(n) => n.as_f64() != Some(0.0),
        Value::String(s) => !s.is_empty(),
        Value::Array(a) => !a.is_empty(),
        Value::Object(o) => !o.is_empty(),
    }
}

// ------------------------------------------------------------ battle time

/// Python's `str.isspace` for one character.
fn is_space(c: char) -> bool {
    c.is_whitespace() || ('\u{1c}'..='\u{1f}').contains(&c)
}

pub use crate::schedule::migrate_battle_time;

// ---------------------------------------------------------- customisation

/// The rhythm config's stored names in core slot order. The targets, the last
/// slots, are stored as the list `targets`.
pub const RHYTHM_FIELDS: [&str; CFG_TARGET_COUNT] = [
    "version",
    "aids",
    "when",
    "window_start_cs",
    "window_end_cs",
    "cue_fps",
    "allow_motion",
    "target_rgb",
    "accent_rgb",
    "accent_opacity",
    "accent_size",
    "accent_style",
    "accent_ready_ms",
    "accent_light_bar",
    "highway_rgb",
    "highway_opacity",
    "highway_size",
    "highway_approach_ms",
    "highway_shape",
    "highway_side",
    "highway_lane",
    "highway_zone",
    "brackets_rgb",
    "brackets_opacity",
    "brackets_size",
    "brackets_approach_ms",
    "brackets_travel",
    "bounce_rgb",
    "bounce_opacity",
    "bounce_size",
    "bounce_fall_ms",
    "pulse_rgb",
    "pulse_opacity",
    "pulse_size",
    "pulse_hold_ms",
    "pulse_fade_ms",
    "ring",
    "ring_approach_ms",
    "ring_rgb",
    "ring_opacity",
    "ring_width",
    "ring_start",
];
const RHYTHM_SWITCHES: [usize; 4] = [
    CFG_ALLOW_MOTION,
    CFG_ACCENT_LIGHT_BAR,
    CFG_HIGHWAY_ZONE,
    CFG_RING,
];

/// Rhythm v1 field names in packed order, with their defaults.
const RHYTHM_V1_FIELDS: [(&str, i32); 15] = [
    ("cues", 0),
    ("mode", 0),
    ("window_start_cs", 90),
    ("window_ms", 100),
    ("lead_beats", 4),
    ("lead_period_ms", 1000),
    ("opacity_pct", 60),
    ("aid_offset_ms", 0),
    ("fall_ms", 400),
    ("rebound", 0),
    ("motion_fps", 60),
    ("allow_motion", 0),
    ("ready_ms", 300),
    ("pulse_hold_ms", 50),
    ("pulse_fade_ms", 150),
];

fn slot(value: Option<&Value>, default: i32) -> i32 {
    let whole = match value {
        Some(Value::Bool(b)) => Some(i128::from(*b)),
        Some(value) => Num::of(value).and_then(Num::integral),
        None => None,
    };
    whole.map_or(default, |v| {
        v.clamp(i32::MIN.into(), i32::MAX.into()) as i32
    })
}

/// The stored rhythm config, sanitized by the core.
pub fn rhythm(raw: Option<&Value>) -> RhythmConfig {
    match raw {
        Some(Value::Object(fields)) => rhythm_fields(fields),
        _ => RhythmConfig::default(),
    }
}

pub fn rhythm_fields(fields: &Map<String, Value>) -> RhythmConfig {
    let mut targets: Vec<i32> = match fields.get("targets") {
        Some(Value::Array(items)) => items
            .iter()
            .take(4 * MAX_TARGETS)
            .map(|item| i32::try_from(strict_i64(Some(item)).unwrap_or(0)).unwrap_or(0))
            .filter(|seconds| (1..900).contains(seconds))
            .collect(),
        _ => Vec::new(),
    };
    targets.sort_unstable_by(|a, b| b.cmp(a));
    targets.dedup();
    targets.truncate(MAX_TARGETS);

    let has = |name: &str| fields.contains_key(name);
    if !has("version") && !has("aids") && has("cues") {
        let mut packed = [0; RHYTHM_V1_CONFIG_LEN];
        for (at, (name, default)) in RHYTHM_V1_FIELDS.into_iter().enumerate() {
            packed[at] = slot(fields.get(name), default);
        }
        put_targets(&mut packed[RHYTHM_V1_FIELDS.len()..], &targets);
        return RhythmConfig::from_packed(&packed);
    }
    let mut packed: [i32; RHYTHM_CONFIG_LEN] = RhythmConfig::default().to_packed();
    // The core loads an unknown stored version as the default; no version at
    // all is the current one.
    packed[CFG_VERSION] = match fields.get("version") {
        Some(Value::Bool(_)) => 0,
        Some(version) => slot(Some(version), 0),
        None => packed[CFG_VERSION],
    };
    for (at, name) in RHYTHM_FIELDS.iter().enumerate().skip(1) {
        packed[at] = slot(fields.get(*name), packed[at]);
    }
    put_targets(&mut packed[CFG_TARGET_COUNT..], &targets);
    RhythmConfig::from_packed(&packed)
}

fn put_targets(slots: &mut [i32], targets: &[i32]) {
    slots[0] = targets.len() as i32;
    slots[1..=targets.len()].copy_from_slice(targets);
}

/// The stored form of a config: every slot by name.
pub fn rhythm_to_fields(config: &RhythmConfig) -> Map<String, Value> {
    let packed = config.to_packed();
    let mut fields: Map<String, Value> = RHYTHM_FIELDS
        .iter()
        .enumerate()
        .map(|(at, name)| {
            let value = if RHYTHM_SWITCHES.contains(&at) {
                Value::Bool(packed[at] != 0)
            } else {
                packed[at].into()
            };
            ((*name).to_owned(), value)
        })
        .collect();
    let count = usize::try_from(packed[CFG_TARGET_COUNT]).unwrap_or(0);
    let targets = &packed[CFG_TARGETS..CFG_TARGETS + count];
    fields.insert("targets".to_owned(), targets.into());
    fields
}

pub fn look(raw: Option<&Value>) -> StoredLook {
    let Some(Value::Object(fields)) = raw else {
        return StoredLook::default();
    };
    let number = |name: &str| strict_i64(fields.get(name)).unwrap_or(UNSET);
    sanitize_look(&StoredLook {
        font: text_of(fields, "font").unwrap_or_default().to_owned(),
        digit_rgba: number("digit_rgba"),
        ground_rgba: number("ground_rgba"),
        opacity_pct: number("opacity_pct"),
    })
}

pub fn sanitize_look(look: &StoredLook) -> StoredLook {
    StoredLook {
        font: timer_font_id(timer_font_index(&look.font).into()).to_owned(),
        digit_rgba: sanitize_rgba(look.digit_rgba),
        ground_rgba: sanitize_ground_rgba(look.ground_rgba),
        opacity_pct: sanitize_opacity_pct(look.opacity_pct),
    }
}

// ------------------------------------------------------------------ fields

fn text_of<'a>(map: &'a Map<String, Value>, key: &str) -> Option<&'a str> {
    map.get(key).and_then(Value::as_str)
}

/// A stored choice by its own name.
fn choice<T: serde::de::DeserializeOwned>(map: &Map<String, Value>, key: &str) -> Option<T> {
    serde_json::from_value(Value::from(text_of(map, key)?)).ok()
}

pub const OVERLAY_SCALE_MIN: u32 = 50;
pub const OVERLAY_SCALE_MAX: u32 = 300;

fn overlay_scale(raw: Option<&Value>, size: SizeKey) -> u32 {
    match raw.and_then(loose_int) {
        Some(scale) => scale.clamp(OVERLAY_SCALE_MIN.into(), OVERLAY_SCALE_MAX.into()) as u32,
        None => match size {
            SizeKey::Small => 100,
            SizeKey::Medium => 125,
            SizeKey::Large => 155,
        },
    }
}

/// Bad entries drop first, so they do not use up a place.
fn offsets(raw: Option<&Value>) -> Vec<i32> {
    let Some(Value::Array(items)) = raw else {
        return Vec::new();
    };
    items
        .iter()
        .filter_map(|item| i64::try_from(loose_int(item)?).ok())
        .filter(|ms| offset_in_range(*ms))
        .filter_map(|ms| i32::try_from(ms).ok())
        .take(MAX_OFFSETS)
        .collect()
}

/// A stored fps is a preset as it is, or the default: never cut to fit.
pub fn overlay_fps(raw: Option<&Value>) -> u32 {
    let fps = strict_i64(raw).unwrap_or(OVERLAY_FPS_DEFAULT);
    u32::try_from(sanitize_overlay_fps(fps)).unwrap_or(OVERLAY_FPS_DEFAULT as u32)
}

fn selector(raw: Option<&Value>, sanitize: fn(i64) -> i64) -> i32 {
    let value = match raw {
        None | Some(Value::Null) => 0,
        raw => strict_i64(raw).unwrap_or(UNSET),
    };
    i32::try_from(sanitize(value)).unwrap_or(0)
}

/// Three decimals, as every release stored them.
pub fn round_cache(cache: WarmCache) -> WarmCache {
    let round = |v: f64| format!("{v:.3}").parse().unwrap_or(v);
    WarmCache {
        offset_ms: round(cache.offset_ms),
        uncertainty_ms: round(cache.uncertainty_ms),
        drift_ppm: round(cache.drift_ppm),
        saved_wall_ms: cache.saved_wall_ms,
    }
}

/// The warm clock cache by shape only; the core judges age and bounds.
pub fn offset_cache(raw: Option<&Value>) -> Option<WarmCache> {
    let Some(Value::Object(fields)) = raw else {
        return None;
    };
    let number = |name: &str, default: f64| match fields.get(name) {
        Some(value) => loose_f64(value).filter(|v| v.is_finite()),
        None => Some(default),
    };
    Some(round_cache(WarmCache {
        offset_ms: number("offset_ms", 0.0)?,
        uncertainty_ms: number("uncertainty_ms", 999.0)?,
        drift_ppm: number("drift_ppm", 0.0)?,
        saved_wall_ms: match fields.get("wallclock_at_save_utc_ms") {
            Some(value) => i64::try_from(loose_int(value)?).ok()?,
            None => 0,
        },
    }))
}

pub fn mascot(raw: Option<&Value>) -> MascotPrefs {
    let field = |name: &str| raw.and_then(|raw| raw.get(name));
    let mut seen: Vec<MascotTopic> = Vec::new();
    if let Some(Value::Array(topics)) = field("seen") {
        for topic in topics {
            if let Ok(topic) = serde_json::from_value(topic.clone()) {
                if !seen.contains(&topic) {
                    seen.push(topic);
                }
            }
        }
    }
    let on = |name: &str| field(name) != Some(&Value::Bool(false));
    MascotPrefs {
        shown: on("shown"),
        voice: on("voice"),
        seen,
    }
}

/// Three dot-separated parts of one to three digits each.
pub fn is_wizard_version(text: &str) -> bool {
    let mut parts = 0;
    text.split('.').all(|part| {
        parts += 1;
        (1..=3).contains(&part.len()) && part.bytes().all(|b| b.is_ascii_digit())
    }) && parts == 3
}

/// Keys written on every save that were absent from 1.2.x settings.
const V130_KEYS: [&str; 5] = [
    "appearance",
    "offset_layout",
    "offset_tags",
    "rhythm",
    "mascot",
];

/// `(wizard_seen, wizard_upgrade)`. A 1.2.x file, which gets the short
/// "what's new" flow, is known by the keys it lacks, and the first save adds
/// them all: so the answer is taken from the raw file once and then stored.
pub fn wizard_state(map: &Map<String, Value>) -> (String, bool) {
    if !map.contains_key("wizard_seen") {
        let upgrade = !V130_KEYS.iter().any(|key| map.contains_key(*key));
        return (String::new(), upgrade);
    }
    let seen = text_of(map, "wizard_seen").filter(|text| is_wizard_version(text));
    (
        seen.unwrap_or_default().to_owned(),
        map.get("wizard_upgrade") == Some(&Value::Bool(true)),
    )
}

/// The tracker's stored preferences. Pins were the deck's ancestor. The same
/// rules as `normalizePrefs` in `packages/shared/src/orders/prefs.ts`.
pub fn order_prefs(raw: &Value) -> OrderPrefs {
    let side = |name: &str| {
        let side = raw.get(name);
        let list = |name: &str| {
            side.and_then(|side| side.get(name))
                .filter(|v| v.is_array())
        };
        SidePrefs {
            deck: order_ids(list("deck").or_else(|| list("pinned"))),
            recent: order_ids(list("recent")),
        }
    };
    OrderPrefs {
        us: side("us"),
        enemy: side("enemy"),
        layout: if raw.get("layout").and_then(Value::as_str) == Some("list") {
            OrderLayout::List
        } else {
            OrderLayout::Tiles
        },
    }
}

fn order_ids(raw: Option<&Value>) -> Vec<i64> {
    let items = raw.and_then(Value::as_array).into_iter().flatten();
    usable_order_ids(items.filter_map(|item| {
        let number = match item {
            Value::String(text) if marked(text).is_none() => {
                text.trim().parse().ok().map(Num::Float)
            }
            item => Num::of(item),
        };
        i64::try_from(number?.truncated()?).ok()
    }))
}

/// `ORDER_IDS_MAX` in `packages/shared/src/orders/prefs.ts`.
pub const ORDER_IDS_MAX: usize = 1024;

/// What a list of orders may hold, read from the file or sent to be saved:
/// each possible id once, and no more than anyone could have picked.
pub fn usable_order_ids(ids: impl IntoIterator<Item = i64>) -> Vec<i64> {
    let mut kept = Vec::new();
    // The page holds ids in doubles.
    for id in ids.into_iter().filter(|id| (1..1 << 53).contains(id)) {
        if kept.len() < ORDER_IDS_MAX && !kept.contains(&id) {
            kept.push(id);
        }
    }
    kept
}

/// Practice's records. The page checks what is in them.
fn practice(raw: Option<&Value>) -> PracticeRecords {
    let record = |name: &str| raw.and_then(|raw| raw.get(name)).cloned();
    PracticeRecords {
        revision: None,
        acked_client: None,
        acked_seq: None,
        preferences: record("preferences").filter(Value::is_object),
        history: record("history").filter(Value::is_array),
        timer_spot: record("timer_spot").filter(Value::is_object),
    }
}

// --------------------------------------------------------------- placement

/// No real desktop reaches this far, in logical px.
pub const COORDINATE_LIMIT: f64 = 100_000.0;
pub const MAX_PLACES: usize = 64;
const MAX_MONITOR_KEY: usize = 512;

pub fn is_monitor_key(key: &str) -> bool {
    !key.is_empty() && key.len() <= MAX_MONITOR_KEY
}

fn coordinate(raw: Option<&Value>) -> Option<f64> {
    let value = Num::of(raw?)?.as_f64();
    (value.abs() <= COORDINATE_LIMIT).then_some(value)
}

/// Legacy Linux positions use screen pixels on X11 and output margins on
/// layer-shell. Retain the mode so only the matching backend can use them.
fn legacy_position(raw: Option<&Value>) -> Option<LegacyPosition> {
    let fields = raw?.as_object()?;
    let mode = text_of(fields, "mode").filter(|m| (1..=32).contains(&m.chars().count()))?;
    let axis = |name: &str| {
        let value = strict_i64(fields.get(name))?;
        (value.unsigned_abs() <= COORDINATE_LIMIT as u64).then_some(value as i32)
    };
    Some(LegacyPosition {
        mode: mode.to_owned(),
        x: axis("x")?,
        y: axis("y")?,
    })
}

fn place(raw: &Value) -> Option<Place> {
    let place = Place {
        x: coordinate(raw.get("x"))?,
        y: coordinate(raw.get("y"))?,
        work_area: raw.get("workArea").and_then(|area| {
            let area: Vec<f64> = area
                .as_array()?
                .iter()
                .map(|v| coordinate(Some(v)))
                .collect::<Option<_>>()?;
            <[f64; 4]>::try_from(area).ok()
        }),
        scale: raw.get("scale").and_then(|v| Some(Num::of(v)?.as_f64())),
    };
    Some(place.checked())
}

fn placement(map: &Map<String, Value>) -> Placement {
    let monitor = text_of(map, "overlay_monitor")
        .filter(|key| is_monitor_key(key))
        .map(str::to_owned);
    let mut places: BTreeMap<String, Place> = map
        .get("overlay_positions")
        .and_then(Value::as_object)
        .into_iter()
        .flatten()
        .filter(|(key, _)| is_monitor_key(key))
        .filter_map(|(key, value)| Some((key.clone(), place(value)?)))
        .take(MAX_PLACES)
        .collect();
    // The two scalars mirror the active entry: they bring it back when the
    // map itself is damaged.
    if let (Some(key), Some(x), Some(y)) = (
        &monitor,
        coordinate(map.get("overlay_x")),
        coordinate(map.get("overlay_y")),
    ) {
        if places.len() < MAX_PLACES {
            places.entry(key.clone()).or_insert(Place {
                x,
                y,
                work_area: None,
                scale: None,
            });
        }
    }
    Placement {
        monitor,
        places,
        locked: map.get("overlay_locked") == Some(&Value::Bool(true)),
        legacy: legacy_position(map.get("overlay_position")),
    }
}

// ---------------------------------------------------------------- the file

/// What a field without a usable value reads as, where that is not a constant.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Seed {
    pub battle_time: String,
    /// The system language, for a first run. An existing file with an unknown
    /// language reads as English.
    pub locale: LocaleTag,
}

impl Seed {
    pub fn new(local_hour: u8, languages: impl IntoIterator<Item = String>) -> Self {
        Seed {
            battle_time: default_battle_time(local_hour)
                .to_text()
                .as_str()
                .to_owned(),
            locale: languages
                .into_iter()
                .find_map(|tag| locale_of(&tag))
                .unwrap_or(LocaleTag::En),
        }
    }
}

/// The app language for a system language tag (`zh-Hant-HK`, `zh_TW.UTF-8`).
/// A script says which Chinese it is; only without one does the region.
pub fn locale_of(tag: &str) -> Option<LocaleTag> {
    let tag = tag.split(['.', '@']).next()?.to_ascii_lowercase();
    let mut parts = tag.split(['-', '_']);
    match parts.next()? {
        "en" => Some(LocaleTag::En),
        "ja" => Some(LocaleTag::Ja),
        "zh" => {
            let parts: Vec<&str> = parts.collect();
            let has = |names: &[&str]| parts.iter().any(|part| names.contains(part));
            Some(if has(&["hans"]) {
                LocaleTag::ZhHans
            } else if has(&["hant"]) || has(&["tw", "hk", "mo"]) {
                LocaleTag::ZhHant
            } else {
                LocaleTag::ZhHans
            })
        }
        _ => None,
    }
}

/// Every key this version reads and writes itself, and the retired one. Any
/// other key in the file is kept as it is.
const OWN_KEYS: [&str; 28] = [
    "battle_time",
    "overlay_size",
    "overlay_scale",
    "locale",
    "theme",
    "advanced_mode_enabled",
    "offsets_ms",
    "calibration_ms",
    "overlay_fps",
    "overlay_fps_schema",
    "show_ms",
    "sync_region",
    "appearance",
    "offset_layout",
    "offset_tags",
    "rhythm",
    "mascot",
    "wizard_seen",
    "wizard_upgrade",
    "offset_cache",
    "order_tracker",
    "practice",
    "overlay_position",
    "overlay_monitor",
    "overlay_x",
    "overlay_y",
    "overlay_positions",
    "overlay_locked",
];

/// The settings in an existing file, whichever release wrote it.
pub fn read(mut map: Map<String, Value>, seed: &Seed) -> Settings {
    let overlay_size = choice(&map, "overlay_size").unwrap_or(SizeKey::Small);
    let (wizard_seen, wizard_upgrade) = wizard_state(&map);
    let calibration = map.get("calibration_ms").and_then(loose_f64).unwrap_or(0.0);
    let mut settings = Settings {
        battle_time: text_of(&map, "battle_time")
            .and_then(migrate_battle_time)
            .unwrap_or_else(|| seed.battle_time.clone()),
        overlay_size,
        overlay_scale: overlay_scale(map.get("overlay_scale"), overlay_size),
        locale: choice(&map, "locale").unwrap_or(LocaleTag::En),
        theme: choice(&map, "theme").unwrap_or(ThemeKey::System),
        advanced_mode_enabled: map.get("advanced_mode_enabled").is_some_and(truthy),
        offsets_ms: offsets(map.get("offsets_ms")),
        calibration_ms: i32::try_from(sanitize_calibration_ms(calibration)).unwrap_or(0),
        overlay_fps: overlay_fps(map.get("overlay_fps")),
        show_ms: map.get("show_ms").is_none_or(truthy),
        sync_region: choice(&map, "sync_region").unwrap_or(SyncRegion::Detect),
        look: look(map.get("appearance").and_then(|a| a.get("overlay"))),
        offset_layout: selector(map.get("offset_layout"), sanitize_offset_layout),
        offset_tags: selector(map.get("offset_tags"), sanitize_offset_tags),
        rhythm: rhythm(map.get("rhythm")),
        mascot: mascot(map.get("mascot")),
        wizard_seen,
        wizard_upgrade,
        offset_cache: offset_cache(map.get("offset_cache")),
        order_tracker: map.get("order_tracker").filter(|v| v.is_object()).cloned(),
        practice: practice(map.get("practice")),
        placement: placement(&map),
        extra: Map::new(),
    };
    for key in OWN_KEYS {
        map.remove(key);
    }
    settings.extra = map;
    settings
}
